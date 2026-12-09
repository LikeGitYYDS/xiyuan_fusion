#!/usr/bin/env python3
"""生成合成路网回放轨迹（GPX + JSON）。

轨迹按合成测试路网插值，供 `test/campus_navigation_replay_test.dart`
回归跟走、漂移、偏航与信号中断。真实校园路网独立维护。

用法：
    python tools/gen_walk_tracks.py
"""

import heapq
import json
import math
import os
from datetime import datetime, timedelta, timezone

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GRAPH_PATH = os.path.join(
    ROOT, "test", "fixtures", "campus_graph_synthetic.geojson"
)
OUT_DIR = os.path.join(ROOT, "tools", "walk_tracks")

START_AT = datetime(2026, 11, 22, 8, 0, 0, tzinfo=timezone.utc)
STEP_METERS = 1.4          # 约 1 Hz、正常步速
M_PER_DEG_LAT = 111320.0

# 走测主线：图书馆东门 → 敏学楼南门（全校路网里最短的那条）
MAIN_NODES = ("e_lib", "e_minxue")


def load_graph():
    with open(GRAPH_PATH, encoding="utf-8") as fh:
        data = json.load(fh)
    edges = {}
    nodes = {}
    for feature in data["features"]:
        props = feature["properties"]
        geom = feature["geometry"]
        if props["featureType"] == "edge":
            edges[props["edgeId"]] = {
                "from": props["from"],
                "to": props["to"],
                # GeoJSON 是 [经度, 纬度]，这里统一转成 (纬度, 经度)
                "points": [(c[1], c[0]) for c in geom["coordinates"]],
            }
        elif props["featureType"] == "node":
            lon, lat = geom["coordinates"][:2]
            nodes[props["nodeId"]] = (lat, lon)
    return data, edges, nodes


def edge_between(edges, a, b):
    for edge in edges.values():
        if edge["from"] == a and edge["to"] == b:
            return edge, False
        if edge["from"] == b and edge["to"] == a:
            return edge, True
    raise KeyError(f"没有连接 {a} → {b} 的路段")


def path_polyline(edges, node_path):
    line = []
    for a, b in zip(node_path, node_path[1:]):
        edge, reversed_ = edge_between(edges, a, b)
        pts = list(reversed(edge["points"])) if reversed_ else edge["points"]
        if line:
            pts = pts[1:]
        line.extend(pts)
    return line


def shortest(edges, src, dst, banned=()):
    """Dijkstra：返回 (节点序列, 边序列)。改路网后轨迹自动跟着变。"""
    adj = {}
    for eid, e in edges.items():
        if eid in banned:
            continue
        w = sum(meters_between(p, q) for p, q in zip(e["points"], e["points"][1:]))
        adj.setdefault(e["from"], []).append((e["to"], w, eid))
        adj.setdefault(e["to"], []).append((e["from"], w, eid))
    dist = {src: 0.0}
    prev = {}
    heap = [(0.0, src)]
    while heap:
        d, u = heapq.heappop(heap)
        if u == dst:
            break
        if d > dist.get(u, float("inf")):
            continue
        for v, w, eid in adj.get(u, []):
            nd = d + w
            if nd < dist.get(v, float("inf")):
                dist[v] = nd
                prev[v] = (u, eid)
                heapq.heappush(heap, (nd, v))
    if dst not in dist:
        raise KeyError(f"{src} → {dst} 不可达")
    nodes, eids = [dst], []
    cur = dst
    while cur != src:
        u, eid = prev[cur]
        eids.append(eid)
        nodes.append(u)
        cur = u
    return list(reversed(nodes)), list(reversed(eids))


def meters_between(a, b):
    lat = math.radians((a[0] + b[0]) / 2)
    dy = (b[0] - a[0]) * M_PER_DEG_LAT
    dx = (b[1] - a[1]) * M_PER_DEG_LAT * math.cos(lat)
    return math.hypot(dx, dy)


def densify(polyline, step=STEP_METERS):
    """按固定步长重采样，返回 [(lat, lon, 累计米数)]。"""
    out = [(polyline[0][0], polyline[0][1], 0.0)]
    total = 0.0
    for a, b in zip(polyline, polyline[1:]):
        seg = meters_between(a, b)
        if seg <= 0:
            continue
        n = max(1, int(round(seg / step)))
        for i in range(1, n + 1):
            t = i / n
            lat = a[0] + (b[0] - a[0]) * t
            lon = a[1] + (b[1] - a[1]) * t
            out.append((lat, lon, total + seg * t))
        total += seg
    return out


def heading_between(a, b):
    lat = math.radians((a[0] + b[0]) / 2)
    dx = (b[1] - a[1]) * math.cos(lat)
    dy = b[0] - a[0]
    return (math.degrees(math.atan2(dx, dy)) + 360) % 360


def build_points(samples, lateral=None, accuracy=lambda i, d: 6.0, speed=1.4):
    """把 (lat, lon, d) 采样序列变成带时间戳的轨迹点。

    lateral(d) 返回 (米数, 侧向) —— 侧向 1 表示行进方向右侧，-1 左侧。
    """
    points = []
    for i, (lat, lon, d) in enumerate(samples):
        if lateral is not None:
            offset, side = lateral(d)
            if abs(offset) > 0.01:
                if i + 1 < len(samples):
                    brg = heading_between(samples[i], samples[i + 1])
                else:
                    brg = heading_between(samples[i - 1], samples[i])
                rad = math.radians(brg)
                # 行进方向向量是 (east, north) = (sinθ, cosθ)，
                # 右侧法向量是它顺时针转 90° = (cosθ, -sinθ)。
                east = math.cos(rad) * offset * side
                north = -math.sin(rad) * offset * side
                lat += north / M_PER_DEG_LAT
                lon += east / (M_PER_DEG_LAT * math.cos(math.radians(lat)))
        points.append(
            {
                "t": i,
                "lat": round(lat, 7),
                "lon": round(lon, 7),
                "accuracy": round(accuracy(i, d), 1),
                "heading": round(heading_between(samples[max(i - 1, 0)], samples[min(i + 1, len(samples) - 1)]), 1),
                "speed": speed,
            }
        )
    return points


def write_track(name, note, points):
    os.makedirs(OUT_DIR, exist_ok=True)
    payload = {
        "name": name,
        "note": note,
        "startedAt": START_AT.isoformat().replace("+00:00", "Z"),
        "source": "synthetic",
        "stepMeters": STEP_METERS,
        "points": points,
    }
    json_path = os.path.join(OUT_DIR, f"{name}.json")
    with open(json_path, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=1)
        fh.write("\n")

    gpx_path = os.path.join(OUT_DIR, f"{name}.gpx")
    with open(gpx_path, "w", encoding="utf-8") as fh:
        fh.write('<?xml version="1.0" encoding="UTF-8"?>\n')
        fh.write('<gpx version="1.1" creator="xiyuan-pocket campus nav"\n')
        fh.write('     xmlns="http://www.topografix.com/GPX/1/1">\n')
        fh.write(f"  <trk><name>{name}</name><trkseg>\n")
        for p in points:
            when = (START_AT + timedelta(seconds=p["t"])).strftime("%Y-%m-%dT%H:%M:%SZ")
            fh.write(
                f'    <trkpt lat="{p["lat"]:.7f}" lon="{p["lon"]:.7f}">'
                f"<time>{when}</time></trkpt>\n"
            )
        fh.write("  </trkseg></trk>\n</gpx>\n")
    print(f"{name}: {len(points)} 点，{points[-1]['t']} 秒")


def main():
    data, edges, nodes = load_graph()
    src, dst = MAIN_NODES
    main_nodes, main_edges = shortest(edges, src, dst)
    main_samples = densify(path_polyline(edges, main_nodes))

    # 持续偏航轨迹：把主线中段的两条边封掉，走实际会绕的另一条路。
    detour_ban = set(main_edges[2:4])
    west_nodes, _ = shortest(edges, src, dst, banned=detour_ban)
    west_samples = densify(path_polyline(edges, west_nodes))
    print("主线", main_edges, len(main_samples), "点")
    print("备选", detour_ban, len(west_samples), "点")

    write_track(
        "walk_normal",
        "正常走完主线：图书馆东门 → 敏学楼南门，精度 5–9 米。",
        build_points(main_samples, accuracy=lambda i, d: 5.0 + (i % 5)),
    )

    # 短时漂移：中段向右侧偏 12 米、持续约 8 秒后回正。
    # 阈值 max(18 m, 2×精度) 在精度 6 米时是 18 米，所以这里不该触发重算。
    mid = main_samples[-1][2] * 0.45

    def drift(d):
        if mid <= d <= mid + 12:
            phase = (d - mid) / 12
            return 12.0 * math.sin(phase * math.pi), 1
        return 0.0, 1

    write_track(
        "walk_drift",
        "中段短时漂到路右侧 12 米再回正：不应重算，也不该频繁提示。",
        build_points(main_samples, lateral=drift, accuracy=lambda i, d: 6.0),
    )

    # 持续偏航：故意走西侧备选路，偏离主线约 58 米。
    # 连续样本应触发一次「从当前位置重算」，重算后路线改走西侧步道。
    write_track(
        "walk_offroute",
        "从广场改走西侧步道（偏离主线约 40 米以上）：应触发一次重算，之后沿新路线继续。",
        build_points(west_samples, accuracy=lambda i, d: 6.0),
    )

    # 信号中断：中段删掉 25 秒的样本（约 35 米），恢复后位置正常。
    # 不能因为「进度一下跳了 35 米」就重算或误判到达。
    kept = []
    gap_start = int(len(main_samples) * 0.4)
    gap_points = 25
    for idx, p in enumerate(main_samples):
        if gap_start <= idx < gap_start + gap_points:
            continue
        # 时间按真实间隔推进：删除的样本占掉了 25 秒
        kept.append((p[0], p[1], p[2], idx))
    points = []
    for lat, lon, d, idx in kept:
        t = idx if idx < gap_start else idx  # 1 Hz 时间轴不变，缺样本就是缺口
        points.append(
            {
                "t": t,
                "lat": round(lat, 7),
                "lon": round(lon, 7),
                "accuracy": 6.0,
                "heading": None,
                "speed": 1.4,
            }
        )
    write_track(
        "walk_signal_loss",
        "中段缺 25 秒样本（约 35 米）：恢复后应继续跟走，不误判到达、不无谓重算。",
        points,
    )

    print(f"数据版本 {data.get('dataVersion')}，输出目录 {OUT_DIR}")


if __name__ == "__main__":
    main()
