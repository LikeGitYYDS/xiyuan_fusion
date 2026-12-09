"""Build the offline campus map from the checked-in source geometry."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parent.parent
SOURCE_DIR = ROOT / "tools" / "campus_map"
OUTPUT = ROOT / "android/app/src/main/assets/campus_nav/campus_graph.geojson"
OSM_LICENSE = "https://www.openstreetmap.org/copyright"


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def write_rows(path, data):
    """Keep each traced feature on one reviewable line."""
    fields = []
    for key, value in data.items():
        if isinstance(value, list) and key != "pixelToWgs84":
            rows = ",\n".join("    " + json.dumps(row, ensure_ascii=False)
                              for row in value)
            fields.append(f'  "{key}": [\n{rows}\n  ]')
        else:
            fields.append(f'  "{key}": {json.dumps(value, ensure_ascii=False)}')
    path.write_text("{\n" + ",\n".join(fields) + "\n}\n", encoding="utf-8")


def extract_osm(path, wanted):
    tree = ET.parse(path)
    nodes = {
        node.attrib["id"]: [float(node.attrib["lon"]), float(node.attrib["lat"])]
        for node in tree.iterfind("node")
    }
    geometry = {}
    for way in tree.iterfind("way"):
        way_id = int(way.attrib["id"])
        if way_id in wanted:
            refs = [node.attrib["ref"] for node in way.findall("nd")]
            assert refs[0] == refs[-1], f"OSM way {way_id} is not a closed outline"
            geometry[str(way_id)] = [nodes[ref] for ref in refs]
    assert set(map(int, geometry)) == wanted, "Source extract is missing OSM ways"
    return dict(sorted(geometry.items()))


def feature(feature_type, geometry, coordinates, **properties):
    return {
        "type": "Feature",
        "properties": {"featureType": feature_type, **properties},
        "geometry": {"type": geometry, "coordinates": coordinates},
    }


def ring(points):
    return points if points[0] == points[-1] else [*points, points[0]]


def inside(point, polygon):
    x, y = point
    parity = False
    for (ax, ay), (bx, by) in zip(polygon, polygon[1:]):
        if (ay > y) != (by > y) and x < ax + (y - ay) * (bx - ax) / (by - ay):
            parity = not parity
    return parity


def intersection_fraction(a, b, c, d):
    """Fraction along AB at an intersection with CD, or None."""
    ux, uy = b[0] - a[0], b[1] - a[1]
    vx, vy = d[0] - c[0], d[1] - c[1]
    wx, wy = c[0] - a[0], c[1] - a[1]
    cross = ux * vy - uy * vx
    if abs(cross) < 1e-16:
        return None
    t = (wx * vy - wy * vx) / cross
    s = (wx * uy - wy * ux) / cross
    return t if 0 < t < 1 and 0 <= s <= 1 else None


def crosses_polygon(line, polygon):
    for a, b in zip(line, line[1:]):
        fractions = [0.0, 1.0]
        for c, d in zip(polygon, polygon[1:]):
            t = intersection_fraction(a, b, c, d)
            if t is not None:
                fractions.append(t)
        fractions.sort()
        for lo, hi in zip(fractions, fractions[1:]):
            if hi - lo <= 1e-8:
                continue
            t = (lo + hi) / 2
            point = (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]))
            if inside(point, polygon):
                return True
    return False


def build(plan, osm):
    features = []
    nodes = {}
    adjacency = defaultdict(set)
    segments = {}
    obstacles = {}

    def geo(point):
        x, y = point
        return [round(a * x + b * y + c, 7) for a, b, c in plan["pixelToWgs84"]]

    def edge(start, end, points):
        assert start != end
        for node_id, point in ((start, points[0]), (end, points[-1])):
            assert nodes.setdefault(node_id, point) == point, f"Conflicting coordinate for {node_id}"
        points = [geo(point) for point in points]
        assert all(a != b for a, b in zip(points, points[1:])), f"Zero-length segment {start}/{end}"
        edge_id = f"{start}--{end}"
        assert edge_id not in segments
        segments[edge_id] = points
        adjacency[start].add(end)
        adjacency[end].add(start)
        return feature("edge", "LineString", points, edgeId=edge_id, **{
            "from": start, "to": end, "direction": "both", "access": "open",
            "source": plan["officialMap"],
        })

    for area_id, kind, name, points in plan["areas"]:
        coordinates = ring([geo(point) for point in points])
        if kind == "water":
            obstacles[area_id] = coordinates
        features.append(feature("area", "Polygon", [coordinates],
                                areaId=area_id, kind=kind, name=name))

    roads = [edge(*row) for row in plan["roads"]]
    endpoint_properties = {}
    for place_id, name, region, category, floors, outline, link, approach, *aliases in plan["places"]:
        endpoint_id = f"at_{place_id}"
        props = dict(placeId=place_id, name=name, region=region, category=category,
                     aliases=aliases[0] if aliases else [],
                     entranceIds=[endpoint_id] if approach else [],
                     height=round(floors * 3.2, 1))
        if isinstance(outline, int):
            coordinates = osm[str(outline)]
            props["outlineSource"] = f"https://www.openstreetmap.org/way/{outline}"
        elif outline:
            coordinates = ring([geo(point) for point in outline])
            props["outlineSource"] = plan["officialMap"]
        else:
            coordinates = None
        if coordinates:
            obstacles[place_id] = coordinates
            features.append(feature("place", "Polygon", [coordinates], **props))
        else:
            assert approach, f"A point-only place needs an approach: {place_id}"
            features.append(feature("place", "Point", geo(approach[-1]), **props))
        if approach:
            roads.append(edge(link, endpoint_id, approach))
            endpoint_properties[endpoint_id] = dict(
                kind="approach",
                name=f"{name} · {'场外步道' if coordinates is None else '楼外步道'}",
                placeId=place_id,
                note="已到达目的地附近的室外步道，请按现场标识前往入口。",
            )

    for gate_id, name, aliases in plan["gates"]:
        assert gate_id in nodes, f"Gate must connect to a road: {gate_id}"
        features.append(feature("place", "Point", geo(nodes[gate_id]), placeId=gate_id,
                                name=name, region="gate", category="gate",
                                aliases=aliases, entranceIds=[gate_id]))
        endpoint_properties[gate_id] = dict(
            kind="entrance", name=name, placeId=gate_id,
            note="路线到校内侧步道，请以现场通行安排为准。",
        )

    conflicts = [
        f"{edge_id} crosses {obstacle}"
        for edge_id, line in segments.items()
        for obstacle, polygon in obstacles.items()
        if crosses_polygon(line, polygon)
    ]
    if conflicts:
        raise ValueError("Roads cross water or building interiors:\n" + "\n".join(conflicts))

    start = plan["defaultStart"]
    assert start in endpoint_properties
    connected = {start}
    pending = [start]
    while pending:
        new_nodes = adjacency[pending.pop()] - connected
        connected.update(new_nodes)
        pending.extend(new_nodes)
    assert connected == set(nodes), f"Disconnected road nodes: {set(nodes) - connected}"
    assert all(len(adjacency[node]) > 1 or node in endpoint_properties for node in nodes), (
        "A road dead end must be a selectable destination"
    )

    junction_names = plan.get("junctionNames", {})
    assert junction_names.keys() <= nodes.keys(), "Unknown named road junction"
    for node_id, point in nodes.items():
        props = endpoint_properties.get(node_id, {"kind": "junction"})
        if node_id in junction_names:
            props["name"] = junction_names[node_id]
        features.append(feature("node", "Point", geo(point), nodeId=node_id, **props))
    features.extend(roads)
    return dict(
        type="FeatureCollection", name="wuxi_university_walk_graph", schemaVersion=1,
        dataVersion="2026-11-23-wuxi-university.2", defaultStartNodeId=start,
        note="楼栋轮廓来自 OpenStreetMap 和无锡学院校园总图，楼高按楼层估算。"
             "步行路网按校方总图描绘，楼栋终点设在室外步道。地图尚未经现场走测，"
             "校门开放、施工与临时封路以现场为准。",
        attribution="© OpenStreetMap contributors", attributionUrl=OSM_LICENSE,
        sources=[plan["officialMap"], plan["osmMap"], plan["researchProjectSource"],
                 plan["researchOpeningSource"]], features=features,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--osm-xml", type=Path, help="Refresh the curated OSM outline extract")
    args = parser.parse_args()
    plan_file = SOURCE_DIR / "official-plan.json"
    plan = read_json(plan_file)
    osm_file = SOURCE_DIR / "osm-footprints.json"
    if args.osm_xml:
        wanted = {row[5] for row in plan["places"] if isinstance(row[5], int)}
        write_rows(osm_file, extract_osm(args.osm_xml, wanted))
    data = build(plan, read_json(osm_file))
    write_rows(plan_file, plan)
    write_rows(OUTPUT, data)
    print(f"Wrote {OUTPUT.name} with {len(data['features'])} features.")


if __name__ == "__main__":
    main()
