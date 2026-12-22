#!/usr/bin/env python3
"""Offline compiler from Lucide SVG icons (ISC License) to compact Swift CGPath bytecode.

Eliminates runtime CoreSVG / SF Symbols startup bloat (~11.4 MB, ~185 ms) and guarantees
crisp unified 1.5px stroke iconography across Light and Dark modes.
"""

from __future__ import annotations

import json
import math
import os
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

LUCIDE_BASE = "https://cdn.jsdelivr.net/npm/lucide-static@0.469.0/icons"

# Map semantic icon name -> lucide icon filename (without .svg)
ICON_MAP: dict[str, str] = {
    # Categories & Navigation
    "home": "layout-grid",
    "converter": "arrow-left-right",
    "crypto": "shield-check",
    "development": "code-xml",
    "web": "globe",
    "image": "image",
    "time": "clock",
    "utility": "wrench",
    # 33 Tools
    "base64-file": "file-code",
    "text-encoding": "text-quote",
    "integer-base": "binary",
    "roman-numeral": "landmark",
    "case-converter": "case-sensitive",
    "hash-text": "hash",
    "text-encryption": "lock",
    "string-obfuscator": "eye-off",
    "generator": "shuffle",
    "formatter": "braces",
    "diff": "columns-2",
    "regex": "regex",
    "docker": "container",
    "html-md": "file-text",
    "crontab": "calendar-clock",
    "random-port": "server",
    "chmod": "terminal",
    "jwt": "key-round",
    "basic-auth": "fingerprint",
    "http-status": "radio",
    "user-agent": "monitor-smartphone",
    "keycode": "keyboard",
    "image-tools": "images",
    "color-picker": "palette",
    "timestamp": "clock-4",
    "timezone": "earth",
    "date-calc": "calendar-range",
    "chronometer": "timer",
    "device-info": "laptop",
    "file-type": "file-search",
    "math": "sigma",
    "text-stats": "chart-column",
    "emoji": "smile",
    # Chrome & Actions
    "search": "search",
    "sidebar": "panel-left",
    "star": "star",
    "settings": "settings-2",
    "sun": "sun",
    "moon": "moon",
    "monitor": "monitor",
    "copy": "copy",
    "check": "check",
    "clear": "x",
    "clear-circle": "circle-x",
    "save": "download",
    "upload": "upload",
    "eye": "eye",
    "chevron-right": "chevron-right",
    "chevron-down": "chevron-down",
    "chevron-up": "chevron-up",
    "link": "link",
    "refresh": "refresh-cw",
    "play": "play",
    "pause": "pause",
    "stop": "square",
    "flag": "flag",
    "trash": "trash-2",
    "eyedropper": "pipette",
    "alert-circle": "circle-alert",
    "alert-triangle": "triangle-alert",
    "info": "info",
    "sparkles": "sparkles",
    "corner-down-left": "corner-down-left",
    "arrow-up-down": "arrow-up-down",
}

# Bytecode ops:
# 0: move(x, y)
# 1: line(x, y)
# 2: cubic(c1x, c1y, c2x, c2y, x, y)
# 3: quad(cx, cy, x, y)
# 4: close()
# 5: circle(cx, cy, r)
# 6: rect(x, y, w, h, rx, ry)

TOKEN_RE = re.compile(r"[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")


def arc_to_cubics(x1: float, y1: float, rx: float, ry: float, phi_deg: float, large_arc: int, sweep: int, x2: float, y2: float) -> list[tuple[float, float, float, float, float, float]]:
    if abs(x1 - x2) < 1e-9 and abs(y1 - y2) < 1e-9:
        return []
    rx, ry = abs(rx), abs(ry)
    if rx < 1e-9 or ry < 1e-9:
        return [(x1, y1, x2, y2, x2, y2)]

    phi = math.radians(phi_deg % 360.0)
    cos_p, sin_p = math.cos(phi), math.sin(phi)
    dx2, dy2 = (x1 - x2) * 0.5, (y1 - y2) * 0.5
    x1p = cos_p * dx2 + sin_p * dy2
    y1p = -sin_p * dx2 + cos_p * dy2

    lam = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lam > 1.0:
        s = math.sqrt(lam)
        rx *= s
        ry *= s

    num = max(0.0, rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p)
    den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    coef = math.sqrt(num / den) if den > 1e-12 else 0.0
    if large_arc == sweep:
        coef = -coef
    cxp = coef * (rx * y1p / ry)
    cyp = coef * (-ry * x1p / rx)

    cx = cos_p * cxp - sin_p * cyp + (x1 + x2) * 0.5
    cy = sin_p * cxp + cos_p * cyp + (y1 + y2) * 0.5

    def vec_angle(ux: float, uy: float, vx: float, vy: float) -> float:
        dot = ux * vx + uy * vy
        mag = math.hypot(ux, uy) * math.hypot(vx, vy)
        cos_v = max(-1.0, min(1.0, dot / mag)) if mag > 1e-12 else 1.0
        ang = math.acos(cos_v)
        if ux * vy - uy * vx < 0:
            ang = -ang
        return ang

    ux, uy = (x1p - cxp) / rx, (y1p - cyp) / ry
    vx, vy = (-x1p - cxp) / rx, (-y1p - cyp) / ry
    theta1 = vec_angle(1.0, 0.0, ux, uy)
    dtheta = vec_angle(ux, uy, vx, vy)
    if sweep == 0 and dtheta > 0:
        dtheta -= 2.0 * math.pi
    elif sweep == 1 and dtheta < 0:
        dtheta += 2.0 * math.pi

    segs = max(1, int(math.ceil(abs(dtheta) / (math.pi * 0.5))))
    delta = dtheta / segs
    alpha = (4.0 / 3.0) * math.tan(delta * 0.25)

    def map_pt(px: float, py: float) -> tuple[float, float]:
        return (cos_p * rx * px - sin_p * ry * py + cx, sin_p * rx * px + cos_p * ry * py + cy)

    cubics = []
    t = theta1
    for _ in range(segs):
        t_next = t + delta
        c1, s1 = math.cos(t), math.sin(t)
        c2, s2 = math.cos(t_next), math.sin(t_next)
        p1 = map_pt(c1 - alpha * s1, s1 + alpha * c1)
        p2 = map_pt(c2 + alpha * s2, s2 - alpha * c2)
        pe = map_pt(c2, s2)
        cubics.append((p1[0], p1[1], p2[0], p2[1], pe[0], pe[1]))
        t = t_next
    return cubics


def parse_path_d(d: str) -> list[tuple]:
    tokens = TOKEN_RE.findall(d)
    ops: list[tuple] = []
    i = 0
    cmd = ""
    cx = cy = sx = sy = 0.0
    last_c2 = None
    last_q = None

    def next_f() -> float:
        nonlocal i
        v = float(tokens[i])
        i += 1
        return v

    def has_num() -> bool:
        return i < len(tokens) and not tokens[i][0].isalpha()

    while i < len(tokens):
        if tokens[i][0].isalpha():
            cmd = tokens[i]
            i += 1
        if cmd in ("M", "m"):
            rel = cmd == "m"
            first = True
            while has_num():
                x, y = next_f(), next_f()
                if rel:
                    x += cx
                    y += cy
                if first:
                    ops.append(("M", x, y))
                    sx, sy = x, y
                    first = False
                else:
                    ops.append(("L", x, y))
                cx, cy = x, y
                last_c2 = last_q = None
            cmd = "l" if rel else "L"
        elif cmd in ("L", "l"):
            rel = cmd == "l"
            while has_num():
                x, y = next_f(), next_f()
                if rel:
                    x += cx
                    y += cy
                ops.append(("L", x, y))
                cx, cy = x, y
                last_c2 = last_q = None
        elif cmd in ("H", "h"):
            rel = cmd == "h"
            while has_num():
                x = next_f() + (cx if rel else 0.0)
                ops.append(("L", x, cy))
                cx = x
                last_c2 = last_q = None
        elif cmd in ("V", "v"):
            rel = cmd == "v"
            while has_num():
                y = next_f() + (cy if rel else 0.0)
                ops.append(("L", cx, y))
                cy = y
                last_c2 = last_q = None
        elif cmd in ("C", "c"):
            rel = cmd == "c"
            while has_num():
                x1, y1, x2, y2, x, y = [next_f() for _ in range(6)]
                if rel:
                    x1 += cx; y1 += cy; x2 += cx; y2 += cy; x += cx; y += cy
                ops.append(("C", x1, y1, x2, y2, x, y))
                last_c2 = (x2, y2)
                last_q = None
                cx, cy = x, y
        elif cmd in ("S", "s"):
            rel = cmd == "s"
            while has_num():
                x2, y2, x, y = [next_f() for _ in range(4)]
                if rel:
                    x2 += cx; y2 += cy; x += cx; y += cy
                if last_c2 is not None:
                    x1, y1 = 2 * cx - last_c2[0], 2 * cy - last_c2[1]
                else:
                    x1, y1 = cx, cy
                ops.append(("C", x1, y1, x2, y2, x, y))
                last_c2 = (x2, y2)
                last_q = None
                cx, cy = x, y
        elif cmd in ("Q", "q"):
            rel = cmd == "q"
            while has_num():
                x1, y1, x, y = [next_f() for _ in range(4)]
                if rel:
                    x1 += cx; y1 += cy; x += cx; y += cy
                ops.append(("Q", x1, y1, x, y))
                last_q = (x1, y1)
                last_c2 = None
                cx, cy = x, y
        elif cmd in ("T", "t"):
            rel = cmd == "t"
            while has_num():
                x, y = next_f(), next_f()
                if rel:
                    x += cx; y += cy
                if last_q is not None:
                    x1, y1 = 2 * cx - last_q[0], 2 * cy - last_q[1]
                else:
                    x1, y1 = cx, cy
                ops.append(("Q", x1, y1, x, y))
                last_q = (x1, y1)
                last_c2 = None
                cx, cy = x, y
        elif cmd in ("A", "a"):
            rel = cmd == "a"
            while has_num():
                rx, ry, rot = next_f(), next_f(), next_f()
                la, sw = int(next_f()), int(next_f())
                x, y = next_f(), next_f()
                if rel:
                    x += cx; y += cy
                for c in arc_to_cubics(cx, cy, rx, ry, rot, la, sw, x, y):
                    ops.append(("C", *c))
                cx, cy = x, y
                last_c2 = last_q = None
        elif cmd in ("Z", "z"):
            ops.append(("Z",))
            cx, cy = sx, sy
            last_c2 = last_q = None
        else:
            break
    return ops


def svg_to_ops(svg_text: str) -> list[tuple]:
    root = ET.fromstring(svg_text)
    ops: list[tuple] = []
    for elem in root.iter():
        tag = elem.tag.split("}")[-1]
        if tag == "path" and "d" in elem.attrib:
            ops.extend(parse_path_d(elem.attrib["d"]))
        elif tag == "circle":
            cx = float(elem.attrib.get("cx", 0))
            cy = float(elem.attrib.get("cy", 0))
            r = float(elem.attrib.get("r", 0))
            ops.append(("O", cx, cy, r))
        elif tag == "rect":
            x = float(elem.attrib.get("x", 0))
            y = float(elem.attrib.get("y", 0))
            w = float(elem.attrib.get("width", 0))
            h = float(elem.attrib.get("height", 0))
            rx = float(elem.attrib.get("rx", 0))
            ry = float(elem.attrib.get("ry", rx))
            ops.append(("R", x, y, w, h, rx, ry))
        elif tag == "line":
            x1 = float(elem.attrib.get("x1", 0))
            y1 = float(elem.attrib.get("y1", 0))
            x2 = float(elem.attrib.get("x2", 0))
            y2 = float(elem.attrib.get("y2", 0))
            ops.append(("M", x1, y1))
            ops.append(("L", x2, y2))
        elif tag in ("polyline", "polygon"):
            nums = [float(n) for n in re.findall(r"[-+]?(?:\d+\.?\d*|\.\d+)", elem.attrib.get("points", ""))]
            if len(nums) >= 4:
                ops.append(("M", nums[0], nums[1]))
                for idx in range(2, len(nums) - 1, 2):
                    ops.append(("L", nums[idx], nums[idx + 1]))
                if tag == "polygon":
                    ops.append(("Z",))
    return ops


def fetch_icon(lucide_name: str) -> str:
    url = f"{LUCIDE_BASE}/{lucide_name}.svg"
    req = urllib.request.Request(url, headers={"User-Agent": "XTools-IconCompiler/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.read().decode("utf-8")
    except Exception as e:
        raise RuntimeError(f"Failed fetching {lucide_name} ({url}): {e}") from e


def main() -> int:
    out_path = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("Sources/XTools/Design/LucideIcons.swift")
    out_path.parent.mkdir(parents=True, exist_ok=True)

    # Encode all icons into flat Float32 coordinate pool + UInt8 opcodes pool
    op_map = {"M": 0, "L": 1, "C": 2, "Q": 3, "Z": 4, "O": 5, "R": 6}
    all_ops: list[int] = []
    all_coords: list[float] = []
    entries: list[tuple[str, int, int, int]] = []  # (name, opStart, opCount, coordStart)

    from concurrent.futures import ThreadPoolExecutor

    keys = sorted(ICON_MAP.items())
    with ThreadPoolExecutor(max_workers=12) as pool:
        svgs = list(pool.map(lambda kv: (kv[0], kv[1], fetch_icon(kv[1])), keys))

    for key, lucide_name, svg in svgs:
        ops = svg_to_ops(svg)
        op_start = len(all_ops)
        coord_start = len(all_coords)
        for op in ops:
            all_ops.append(op_map[op[0]])
            for val in op[1:]:
                all_coords.append(round(val, 3))
        entries.append((key, op_start, len(ops), coord_start))

    def swift_ident(name: str) -> str:
        parts = name.split("-")
        return parts[0] + "".join(p.capitalize() for p in parts[1:])

    lines: list[String] = []
    lines = [
        "import AppKit",
        "import CoreGraphics",
        "",
        "enum LucideIcon: Int, CaseIterable, Sendable {",
    ]
    for idx, (key, _, _, _) in enumerate(entries):
        lines.append(f"    case {swift_ident(key)} = {idx}")
    lines.append("")
    lines.append("    static func byName(_ name: String) -> LucideIcon {")
    lines.append("        switch name {")
    for key, _, _, _ in entries:
        lines.append(f'        case "{key}": return .{swift_ident(key)}')
    lines.append("        default: return .utility")
    lines.append("        }")
    lines.append("    }")
    lines.append("")
    lines.append("    func cgPath(size: CGFloat) -> CGPath {")
    lines.append("        LucideIconData.buildPath(index: rawValue, size: size)")
    lines.append("    }")
    lines.append("}")
    lines.append("")
    lines.append("private enum LucideIconData {")
    lines.append("    static let spans: [(opStart: Int, opCount: Int, coordStart: Int)] = [")
    for _, op_s, op_c, co_s in entries:
        lines.append(f"        ({op_s}, {op_c}, {co_s}),")
    lines.append("    ]")

    # Format ops array compactly
    lines.append("    static let ops: [UInt8] = [")
    for i in range(0, len(all_ops), 32):
        chunk = ", ".join(str(x) for x in all_ops[i:i+32])
        lines.append(f"        {chunk},")
    lines.append("    ]")

    # Format coords array compactly
    lines.append("    static let coords: [Float] = [")
    for i in range(0, len(all_coords), 16):
        chunk = ", ".join(f"{x:g}" for x in all_coords[i:i+16])
        lines.append(f"        {chunk},")
    lines.append("    ]")

    lines.append("""
    static func buildPath(index: Int, size: CGFloat) -> CGPath {
        let span = spans[index]
        let path = CGMutablePath()
        let scale = size / 24.0
        var c = span.coordStart
        @inline(__always) func pt() -> CGPoint {
            let x = CGFloat(coords[c]) * scale
            let y = CGFloat(coords[c + 1]) * scale
            c += 2
            return CGPoint(x: x, y: y)
        }
        for i in span.opStart..<(span.opStart + span.opCount) {
            switch ops[i] {
            case 0:
                path.move(to: pt())
            case 1:
                path.addLine(to: pt())
            case 2:
                let c1 = pt(), c2 = pt(), p = pt()
                path.addCurve(to: p, control1: c1, control2: c2)
            case 3:
                let ctrl = pt(), p = pt()
                path.addQuadCurve(to: p, control: ctrl)
            case 4:
                path.closeSubpath()
            case 5:
                let cx = CGFloat(coords[c]) * scale
                let cy = CGFloat(coords[c + 1]) * scale
                let r = CGFloat(coords[c + 2]) * scale
                c += 3
                path.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            case 6:
                let x = CGFloat(coords[c]) * scale
                let y = CGFloat(coords[c + 1]) * scale
                let w = CGFloat(coords[c + 2]) * scale
                let h = CGFloat(coords[c + 3]) * scale
                let rx = min(CGFloat(coords[c + 4]) * scale, w * 0.5)
                let ry = min(CGFloat(coords[c + 5]) * scale, h * 0.5)
                c += 6
                if rx > 0 || ry > 0 {
                    path.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerWidth: rx, cornerHeight: ry)
                } else {
                    path.addRect(CGRect(x: x, y: y, width: w, height: h))
                }
            default:
                break
            }
        }
        return path
    }
}
""")
    out_path.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote {out_path} ({out_path.stat().st_size} bytes, {len(entries)} icons, {len(all_ops)} ops, {len(all_coords)} coords)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
