#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""重建自动化测试的合成校园路网。

布局依据随包鸟瞰图 `assets/images/campus_map.jpg` 上的楼名与相对方位：
北侧运动场与梅园餐厅，中部教学组团（尚贤/尚善/尚真/尚美、思齐/思泉/思源/思贤），
西侧敏学楼、笃学楼与图书馆，湖在学生活动中心西侧，南侧李园与桃园宿舍。
这份示意数据保留用于回归测试，应用路网由 gen_real_campus_graph.py 生成。

坐标：以锚点为原点的平面米坐标（东 = +x，北 = +y），再换算 WGS84 经纬度。
"""

import json
import math
import os
import sys

ANCHOR_LAT = 31.5900
ANCHOR_LON = 120.4580
M_PER_DEG_LAT = 111320.0
M_PER_DEG_LON = 111320.0 * math.cos(math.radians(ANCHOR_LAT))

SURVEYED_ON = "2026-11-22"
DATA_VERSION = "2026.11-campus.2"

ROAD_HALF_WIDTH = 3.0
FOOTPRINT_MARGIN = 2.0

# 路网骨架：外围环路 + 三条纵路 + 三条横路，建筑都落在格子内部。
VX = [40, 330, 570, 810, 1060]
HY = [40, 250, 410, 560, 650]
XTENT = (40, 1060)
YTENT = (40, 650)


def lonlat(x, y):
    return [round(ANCHOR_LON + x / M_PER_DEG_LON, 7),
            round(ANCHOR_LAT + y / M_PER_DEG_LAT, 7)]


def rect(x0, y0, x1, y1):
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]


def ellipse(cx, cy, rx, ry, n=28):
    return [(cx + rx * math.cos(2 * math.pi * i / n),
             cy + ry * math.sin(2 * math.pi * i / n)) for i in range(n)]


def center(poly):
    return (sum(p[0] for p in poly) / len(poly),
            sum(p[1] for p in poly) / len(poly))


def seg_point_dist(px, py, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    l2 = dx * dx + dy * dy
    if l2 == 0:
        return math.hypot(px - ax, py - ay)
    t = max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / l2))
    return math.hypot(px - (ax + dx * t), py - (ay + dy * t))


def point_in_poly(px, py, poly):
    inside = False
    n = len(poly)
    for i in range(n):
        x1, y1 = poly[i]
        x2, y2 = poly[(i + 1) % n]
        if (y1 > py) != (y2 > py):
            xin = (x2 - x1) * (py - y1) / (y2 - y1) + x1
            if px < xin:
                inside = not inside
    return inside


def segs_cross(a, b, c, d):
    def orient(p, q, r):
        return (q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0])
    o1, o2 = orient(a, b, c), orient(a, b, d)
    o3, o4 = orient(c, d, a), orient(c, d, b)
    return (o1 > 0) != (o2 > 0) and (o3 > 0) != (o4 > 0)


def rects_overlap(r1, r2, margin=0.0):
    return not (r1[2] + margin <= r2[0] or r2[2] + margin <= r1[0] or
                r1[3] + margin <= r2[1] or r2[3] + margin <= r1[1])


def poly_rect_min_dist(poly, r):
    """多边形与轴对齐矩形的最近距离（相交时为 0）。"""
    x0, y0, x1, y1 = r
    best = float("inf")
    # 顶点到边
    for i in range(len(poly)):
        ax, ay = poly[i]
        bx, by = poly[(i + 1) % len(poly)]
        if point_in_poly(ax, ay, rect(x0, y0, x1, y1)):
            return 0.0
        for cx, cy in ((x0, y0), (x1, y0), (x1, y1), (x0, y1)):
            best = min(best, seg_point_dist(cx, cy, ax, ay, bx, by))
    # 矩形边穿过多边形边
    corners = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
    for i in range(len(poly)):
        a = poly[i]
        b = poly[(i + 1) % len(poly)]
        for j in range(4):
            if segs_cross(a, b, corners[j], corners[(j + 1) % 4]):
                return 0.0
    for px, py in corners:
        if point_in_poly(px, py, poly):
            return 0.0
    return best


# ── 建筑：(id, 名称, 别名, 分区, 类别, 层高米, 矩形, 门朝向提示) ────────────
BUILDINGS = [
    # 北：运动与餐饮
    ("gym", "体育馆", ["风雨操场"], "sports", "sports", 26, (150, 580, 290, 640), "s"),
    ("stadium", "主体育场", ["操场", "田径场"], "sports", "sports", 8, (350, 565, 540, 640), "s"),
    ("canteen_m", "梅园餐厅", ["梅园食堂", "北食堂"], "living", "dining", 12, (600, 580, 690, 620), "s"),
    # 北中：教学组团
    ("shangxian", "尚贤楼", ["尚贤"], "teaching", "teaching", 22, (590, 505, 670, 545), "s"),
    ("shangshan", "尚善楼", ["尚善"], "teaching", "teaching", 22, (700, 505, 780, 545), "s"),
    ("shangzhen", "尚真楼", ["尚真"], "teaching", "teaching", 22, (830, 505, 910, 545), "s"),
    ("shangmei", "尚美楼", ["尚美"], "teaching", "teaching", 22, (930, 505, 1010, 545), "s"),
    ("siqi", "思齐楼", ["思齐"], "teaching", "teaching", 20, (590, 430, 670, 470), "s"),
    ("siquan", "思泉楼", ["思泉"], "teaching", "teaching", 20, (700, 430, 780, 470), "s"),
    ("siyuan", "思源楼", ["思源"], "teaching", "teaching", 20, (835, 350, 915, 390), "s"),
    ("sixian", "思贤楼", ["思贤"], "teaching", "teaching", 20, (930, 350, 1010, 390), "s"),
    # 中：图书馆与公共
    ("lib", "图书馆", ["图书信息中心", "图书馆东门"], "teaching", "library", 28, (390, 170, 510, 240), "e"),
    ("auditorium", "滨江大礼堂", ["大礼堂", "报告厅"], "teaching", "hall", 20, (715, 262, 790, 300), "s"),
    ("activity", "学生活动中心", ["活动中心", "社团楼"], "living", "service", 18, (640, 318, 740, 395), "w"),
    # 西：教学
    ("minxue", "敏学楼", ["敏学", "敏学楼A座"], "teaching", "teaching", 24, (115, 340, 225, 400), "s"),
    ("duxue", "笃学楼", ["笃学"], "teaching", "teaching", 20, (120, 265, 220, 315), "s"),
    # 东北：科研
    ("research", "南京信息工程大学无锡研究院", ["无锡研究院", "研究院"], "research", "research", 30, (820, 180, 980, 240), "s"),
    ("iccenter", "集成电路工艺联合创新中心", ["集成电路中心", "创新中心"], "research", "research", 24, (830, 270, 940, 320), "n"),
    # 生活
    ("teacher", "教师公寓", ["教工宿舍"], "living", "dorm", 34, (860, 120, 920, 160), "e"),
    ("police", "警务室", ["保卫处"], "service", "service", 6, (470, 100, 520, 130), "e"),
]

DORMS = [
    ("li", "李园", 11, (100, 320), 52, 16, [226, 190, 154, 118]),
    ("tao", "桃园", 4, (600, 780), 56, 16, [196, 160]),
]

GATES = [
    ("gate_n", "北门", (560, 645), "n"),
    ("gate_s", "南门", (560, 45), "s"),
    ("gate_e", "东门", (1052, 320), "e"),
    ("gate_w", "西门", (48, 320), "w"),
]

# 大一点的楼常有两个门，学生从哪个方向来都能进；也用来验证「同楼不同门」算路。
EXTRA_ENTRANCES = {
    "minxue": ["n"],
    "shangshan": ["n"],
    "lib": ["s"],
}

AREAS = [
    ("a_lake", "water", "锡院湖", ellipse(450, 330, 95, 60)),
    ("a_track", "sports", "田径场", [(850, 570), (1000, 570), (1000, 640), (850, 640)]),
    ("a_basketball", "sports", "篮球场", [(100, 425), (300, 425), (300, 475), (100, 475)]),
    ("a_lawn_lake", "green", "湖畔草坪", [(350, 430), (540, 430), (540, 545), (350, 545)]),
    ("a_lawn_south", "green", "南门草坪", [(600, 250), (760, 250), (760, 300), (600, 300)]),
]


def dorm_rects(prefix, name, count, x_range, w, h, rows):
    """宿舍组团：按行排布，行内从西往东编号。"""
    out = []
    idx = 1
    x_start, x_end = x_range
    span = x_end - w - x_start
    for y in rows:
        if idx > count:
            break
        n_in_row = min(3, count - idx + 1)
        gap = span / max(1, n_in_row - 1) if n_in_row > 1 else 0
        for i in range(n_in_row):
            x0 = x_start + (gap * i if n_in_row > 1 else span / 2)
            out.append((f"{prefix}{idx}", f"{name}{idx}号", (x0, y, x0 + w, y + h)))
            idx += 1
    return out[:count]


def door_point(r, side):
    x0, y0, x1, y1 = r
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    return {"n": (cx, y1), "s": (cx, y0), "e": (x1, cy), "w": (x0, cy)}[side]


SIDE_LABEL = {"n": "北门", "s": "南门", "e": "东门", "w": "西门"}
SIDE_NEIGHBOR = {"n": (0, 1), "s": (0, -1), "e": (1, 0), "w": (-1, 0)}


def build():
    nodes = {}          # nodeId -> {"x","y","kind","name","placeId","note"}
    edges = []          # (edgeId, from, to, [pts])
    features = []
    node_by_coord = {}

    def node_at(x, y, kind="junction", name="路口", place=None, note=None,
                nid_hint=None):
        key = (int(round(x / 2.0)), int(round(y / 2.0)))
        if key in node_by_coord:
            nid = node_by_coord[key]
            # 同一位置不要出现两个名字不同的节点
            if place and not nodes[nid].get("placeId"):
                nodes[nid].update(kind="entrance", name=name,
                                  placeId=place, note=note)
            return nid
        nid = nid_hint or f"n{int(round(x))}_{int(round(y))}"
        if nid in nodes:
            nid = f"{nid}_{int(round(x))}_{int(round(y))}"
        nodes[nid] = {"x": x, "y": y, "kind": kind, "name": name,
                      "placeId": place, "note": note}
        node_by_coord[key] = nid
        return nid

    # ── 路网：纵横主路，节点按 ~80 m 加密，方便建筑就近接入 ──────────────
    def ladder(fixed, is_vertical):
        lo, hi = (YTENT if is_vertical else XTENT)
        cross = HY if is_vertical else VX
        ts = sorted(set(list(cross) + [lo, hi] +
                        [v for v in range(lo, hi + 1, 80)]))
        pts = [(fixed, t) if is_vertical else (t, fixed) for t in ts]
        return [p for p in pts if lo <= (p[1] if is_vertical else p[0]) <= hi]

    for x in VX:
        pts = ladder(x, True)
        ids = [node_at(px, py) for px, py in pts]
        for i in range(len(ids) - 1):
            edges.append((f"rd_v{int(x)}_{i}", ids[i], ids[i + 1],
                          [pts[i], pts[i + 1]]))
    for y in HY:
        pts = ladder(y, False)
        ids = [node_at(px, py) for px, py in pts]
        for i in range(len(ids) - 1):
            edges.append((f"rd_h{int(y)}_{i}", ids[i], ids[i + 1],
                          [pts[i], pts[i + 1]]))

    all_nodes = list(nodes.items())

    # ── 地点 ────────────────────────────────────────────────────────────────
    places = []   # (id, 名称, 别名, 分区, 类别, 高, 多边形, 入口节点列表)

    def add_place(pid, name, aliases, region, category, height, poly, side=None):
        r = (min(p[0] for p in poly), min(p[1] for p in poly),
             max(p[0] for p in poly), max(p[1] for p in poly))
        if side is None:
            # 门开在离最近路最近的那一侧，避免绕楼半圈
            best = None
            for s in ("s", "n", "e", "w"):
                dp = door_point(r, s)
                d = min(math.hypot(dp[0] - nx, dp[1] - ny)
                        for _, n in all_nodes)
                if best is None or d < best[1]:
                    best = (s, d)
            side = best[0]
        dp = door_point(r, side)
        nid = node_at(dp[0] + SIDE_NEIGHBOR[side][0] * 4,
                      dp[1] + SIDE_NEIGHBOR[side][1] * 4,
                      kind="entrance", name=f"{name}{SIDE_LABEL[side]}",
                      place=pid, note="示意入口，待现场核实",
                      nid_hint=f"e_{pid}")
        nearest = min(all_nodes, key=lambda kv: math.hypot(
            kv[1]["x"] - dp[0], kv[1]["y"] - dp[1]))
        ex, ey = nodes[nid]["x"], nodes[nid]["y"]
        nx, ny = nearest[1]["x"], nearest[1]["y"]
        if math.hypot(ex - nx, ey - ny) > 1.0:
            edges.append((f"ed_link_{pid}", nid, nearest[0], [(ex, ey), (nx, ny)]))
        entrances = [nid]
        for extra in EXTRA_ENTRANCES.get(pid, []):
            ep = door_point(r, extra)
            ex2 = ep[0] + SIDE_NEIGHBOR[extra][0] * 4
            ey2 = ep[1] + SIDE_NEIGHBOR[extra][1] * 4
            nid2 = node_at(ex2, ey2, kind="entrance",
                           name=f"{name}{SIDE_LABEL[extra]}", place=pid,
                           note="示意入口，待现场核实",
                           nid_hint=f"e_{pid}_{extra}")
            near2 = min(all_nodes, key=lambda kv: math.hypot(
                kv[1]["x"] - ex2, kv[1]["y"] - ey2))
            n2x, n2y = near2[1]["x"], near2[1]["y"]
            if math.hypot(ex2 - n2x, ey2 - n2y) > 1.0:
                edges.append((f"ed_link_{pid}_{extra}", nid2, near2[0],
                              [(ex2, ey2), (n2x, n2y)]))
            entrances.append(nid2)
        places.append((pid, name, aliases, region, category, height, poly,
                       entrances))
        return r

    rects = {}
    for pid, name, aliases, region, cat, height, r, side in BUILDINGS:
        poly = rect(*r)
        rects[pid] = r
        add_place(pid, name, aliases, region, cat, height, poly,
                  None if side is None else side)

    for prefix, name, count, x_range, w, h, rows in DORMS:
        for pid, dname, r in dorm_rects(prefix, name, count, x_range, w, h, rows):
            rects[pid] = r
            add_place(pid, dname, [dname.replace("号", "")], "living", "dorm",
                      18, rect(*r), "s")

    # 校门：本身是入口节点，紧贴环路
    gate_nodes = []
    for pid, name, (gx, gy), _side in GATES:
        nid = node_at(gx, gy, kind="entrance", name=name, place=pid,
                      note="示意校门，待现场核实", nid_hint=f"e_{pid}")
        nearest = min(all_nodes, key=lambda kv: math.hypot(
            kv[1]["x"] - gx, kv[1]["y"] - gy))
        nx, ny = nearest[1]["x"], nearest[1]["y"]
        if math.hypot(gx - nx, gy - ny) > 1.0:
            edges.append((f"ed_gate_{pid}", nid, nearest[0], [(gx, gy), (nx, ny)]))
        gate_nodes.append(nid)
        # 校门用 10×6 的小体块表示，不做门楼
        half_w, half_h = (5, 3) if abs(gx - VX[0]) < 20 or abs(gx - VX[-1]) < 20 else (5, 3)
        poly = [(gx - half_w, gy - half_h), (gx + half_w, gy - half_h),
                (gx + half_w, gy + half_h), (gx - half_w, gy + half_h)]
        places.append((pid, name, [], "gate", "gate", 8, poly, [nid]))

    # ── 路口命名：接上最近的地标，别让提示变成「在路口左转」×10 ────────────
    #
    # 逐段提示里路口名会直接念给学生听。全是「路口」等于没说，所以取最近的楼 +
    # 方位：站在图书馆东南边那个路口就叫「图书馆东南路口」。离所有楼都超过
    # LANDMARK_RADIUS 的路口老实叫「路口」，不硬编一个不存在的地标。
    LANDMARK_RADIUS = 80.0

    def label_junctions():
        # 先算出每个路口想叫的名字和到最近楼的距离，再按「谁离得近谁拿名字」
        # 分配——一栋楼只有一个东南角，两个路口抢同一个名字时留给近的那个，
        # 远的退回「路口」，免得导航念出一个离你 150 米远的地标。
        claims = []
        for nid, n in nodes.items():
            if n["kind"] != "junction" or n["name"] != "路口":
                continue
            best = None
            for pid, name, _, _, _, _, poly, _ in places:
                cx = sum(p[0] for p in poly) / len(poly)
                cy = sum(p[1] for p in poly) / len(poly)
                d = math.hypot(n["x"] - cx, n["y"] - cy)
                if best is None or d < best[0]:
                    best = (d, name, n["x"] - cx, n["y"] - cy)
            d, name, dx, dy = best
            if d > LANDMARK_RADIUS:
                continue
            sx = "东" if dx > 0 else "西"
            sy = "北" if dy > 0 else "南"
            if abs(dx) < abs(dy) * 0.45:
                side = sy
            elif abs(dy) < abs(dx) * 0.45:
                side = sx
            else:
                side = sx + sy   # 「东北」而不是「北东」
            claims.append((d, nid, f"{name}{side}侧路口"))

        used = set()
        for _, nid, label in sorted(claims):
            if label in used:
                continue
            used.add(label)
            nodes[nid]["name"] = label

    label_junctions()

    # ── 校验：楼不压路、不越界、不互相重叠、不压水面 ──────────────────────
    problems = []
    road_segments = []
    for eid, a, b, pts in edges:
        if eid.startswith("rd_"):
            for i in range(len(pts) - 1):
                road_segments.append(pts[i] + pts[i + 1])

    lake = next(p for aid, kind, _, p in AREAS if aid == "a_lake")
    for pid, name, _, region, _, _, poly, _ in places:
        r = (min(p[0] for p in poly), min(p[1] for p in poly),
             max(p[0] for p in poly), max(p[1] for p in poly))
        if r[0] < XTENT[0] or r[1] < YTENT[0] or r[2] > XTENT[1] or r[3] > YTENT[1]:
            problems.append(f"{name} 超出校园边界 {r}")
        if region != "gate":
            for ax, ay, bx, by in road_segments:
                d = min(seg_point_dist(px, py, ax, ay, bx, by)
                        for px, py in poly)
                if d < ROAD_HALF_WIDTH + FOOTPRINT_MARGIN:
                    problems.append(f"{name} 压到道路，最近 {d:.1f} m")
                    break
        if poly_rect_min_dist(lake, r) <= 0:
            problems.append(f"{name} 压到湖面")

    for i in range(len(places)):
        for j in range(i + 1, len(places)):
            a, b = places[i], places[j]
            ra = (min(p[0] for p in a[6]), min(p[1] for p in a[6]),
                  max(p[0] for p in a[6]), max(p[1] for p in a[6]))
            rb = (min(p[0] for p in b[6]), min(p[1] for p in b[6]),
                  max(p[0] for p in b[6]), max(p[1] for p in b[6]))
            if rects_overlap(ra, rb, 1.0):
                problems.append(f"{a[1]} 与 {b[1]} 重叠")

    # 连通性：从图书馆东门出发能否走到全部入口
    adj = {}
    for eid, a, b, _ in edges:
        adj.setdefault(a, set()).add(b)
        adj.setdefault(b, set()).add(a)
    start = "e_lib"
    if start not in adj:
        problems.append("找不到默认起点 e_lib")
    seen, stack = set(), [start]
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        stack.extend(adj.get(cur, ()))
    for pid, name, _, _, _, _, _, entrances in places:
        for nid in entrances:
            if nid not in seen:
                problems.append(f"{name} 的入口 {nid} 无法从图书馆东门走到")

    if problems:
        print("布局校验失败：", file=sys.stderr)
        for p in problems:
            print(" -", p, file=sys.stderr)
        raise SystemExit(1)

    # ── 输出 GeoJSON ───────────────────────────────────────────────────────
    for aid, kind, name, poly in AREAS:
        props = {"featureType": "area", "areaId": aid, "kind": kind}
        if name:
            props["name"] = name
        coords = [lonlat(x, y) for x, y in poly]
        features.append({
            "type": "Feature",
            "properties": props,
            "geometry": {"type": "Polygon", "coordinates": [[*coords, coords[0]]]},
        })

    for pid, name, aliases, region, cat, height, poly, _ in places:
        coords = [lonlat(x, y) for x, y in poly]
        features.append({
            "type": "Feature",
            "properties": {
                "featureType": "place",
                "placeId": pid,
                "name": name,
                "aliases": aliases,
                "category": cat,
                "region": region,
                "height": height,
                "entranceIds": [e for p2, _, _, _, _, _, _, ents in places
                                if p2 == pid for e in ents],
            },
            "geometry": {"type": "Polygon",
                         "coordinates": [[*coords, coords[0]]]},
        })

    for nid, n in nodes.items():
        props = {"featureType": "node", "nodeId": nid, "kind": n["kind"],
                 "name": n["name"]}
        if n.get("placeId"):
            props["placeId"] = n["placeId"]
            props["note"] = n.get("note")
        features.append({
            "type": "Feature",
            "properties": props,
            "geometry": {"type": "Point", "coordinates": lonlat(n["x"], n["y"])},
        })

    for eid, a, b, pts in edges:
        features.append({
            "type": "Feature",
            "properties": {
                "featureType": "edge",
                "edgeId": eid,
                "from": a,
                "to": b,
                "direction": "both",
                "access": "open",
                "verifiedOn": SURVEYED_ON,
                "source": "synthetic",
            },
            "geometry": {"type": "LineString",
                         "coordinates": [lonlat(x, y) for x, y in pts]},
        })

    return {
        "type": "FeatureCollection",
        "name": "campus_walk_graph",
        "schemaVersion": 1,
        "dataVersion": DATA_VERSION,
        "surveyedOn": SURVEYED_ON,
        "crs": "WGS84",
        "defaultStartNodeId": "e_lib",
        "note": ("全校示意路网：楼名与相对方位取自随包鸟瞰图，"
                 "尺寸、道路、入口均为示意，未经现场核实。"),
        "features": features,
    }


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.normpath(os.path.join(
        here, "..", "test", "fixtures", "campus_graph_synthetic.geojson"))
    os.makedirs(os.path.dirname(out), exist_ok=True)
    data = build()
    with open(out, "w", encoding="utf-8", newline="\n") as fp:
        json.dump(data, fp, ensure_ascii=False, indent=2)
        fp.write("\n")
    kinds = {}
    for f in data["features"]:
        k = f["properties"]["featureType"]
        kinds[k] = kinds.get(k, 0) + 1
    print("wrote", out, kinds)
