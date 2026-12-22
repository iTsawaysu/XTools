#!/usr/bin/env python3
"""Keep Core free of XTools/SwiftUI and confine AppKit image adapters.

Exit code 0 = clean, 1 = violations, 2 = configuration/IO error.
"""

import argparse
import json
from pathlib import Path
import sys

from swift_syntax import scan


CORE_SOURCES = Path("Sources/XToolsCore")
APPKIT_OWNERS = {
    "Sources/XToolsCore/Image/ImageProcessorSupport.swift",
    "Sources/XToolsCore/Image/ImageWatermarkSizing.swift",
}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="XTools Core import ownership guard")
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="repository root")
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON")
    args = parser.parse_args(argv)
    root = args.root.resolve()
    try:
        sources = root / CORE_SOURCES
        if not sources.is_dir():
            raise FileNotFoundError(f"missing source root: {sources}")
        files = sorted(sources.rglob("*.swift"))
        violations = []
        for fact in scan(files):
            if fact.kind != "import" or fact.name not in {"SwiftUI", "XTools", "AppKit", "WebKit", "NaturalLanguage", "CoreImage", "Yams", "CYaml", "cmark_gfm"}:
                continue
            path = str(Path(fact.path).relative_to(root))
            if fact.name == "AppKit" and path in APPKIT_OWNERS:
                continue
            violations.append({
                "rule": "core-forbidden-import",
                "path": path,
                "line": fact.line,
                "message": f"Core must not directly import {fact.name} here",
            })
    except OSError as error:
        print(f"core-import-lint: {error}", file=sys.stderr)
        return 2

    violations.sort(key=lambda item: (item["path"], item["line"], item["rule"]))
    if args.json:
        print(json.dumps(violations, ensure_ascii=False, indent=2))
    elif violations:
        for item in violations:
            print(f"{item['path']}:{item['line']}: {item['rule']}: {item['message']}")
    else:
        print(f"core-import-lint: clean ({len(files)} Swift files)")
    return 1 if violations else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
