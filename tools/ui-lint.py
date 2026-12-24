#!/usr/bin/env python3
"""Static UI ownership guard for XTools.

The guard protects the boundaries the v9 component contract cares about:
page files compose shared controls instead of defining private button chrome,
motion stays behind the shared motion layer, and tool identities come from
model owners. It is deliberately small and
deterministic so it can run in build.sh and in UILintContractTests.

Exit code 0 = clean, 1 = violations, 2 = configuration/IO error.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import unicodedata
from dataclasses import asdict, dataclass
from pathlib import Path

from swift_syntax import SyntaxFact, scan as scan_syntax


APP_SOURCES = Path("Sources/XTools")
TOOL_PAGES = APP_SOURCES / "ToolPages"
MOTION_OWNER = APP_SOURCES / "Shared" / "ToolMotion.swift"


@dataclass(frozen=True)
class Violation:
    rule: str
    path: str
    line: int
    message: str


# App-shell AppKit animation is allowed only in these two files because they
# wrap their timing values in ToolMotion.AppKitPreset.
APPKIT_MOTION_ALLOWLIST = {
    "Sources/XTools/AppShell/SidebarNavigationListCoordinator.swift",
    "Sources/XTools/AppShell/SidebarScrollIndicatorView.swift",
}

# Functional color-spectrum sliders may use NSGradient for color-space tracks.
COLOR_GRADIENT_ALLOWLIST = {
    "Sources/XTools/ToolPages/Workbench/Controls/IndexSliderAndNumberInput.swift",
}


def is_comment(line: str) -> bool:
    stripped = line.lstrip()
    return stripped.startswith("//") or stripped.startswith("///")


def scan_files(root: Path) -> list[Path]:
    sources = root / APP_SOURCES
    if not sources.is_dir():
        raise FileNotFoundError(f"missing source root: {sources}")
    return sorted(sources.rglob("*.swift"))


def is_page_file(path: Path) -> bool:
    if TOOL_PAGES not in path.parents:
        return False
    page_path = path.relative_to(TOOL_PAGES)
    # Shared controls implement styles. Workbench page shells still compose them.
    return page_path.parts[0] != "Workbench" or page_path.name.endswith("Page.swift")


def add(violations: list[Violation], rule: str, path: Path, root: Path, line: int, message: str) -> None:
    violations.append(
        Violation(rule=rule, path=str(path.relative_to(root)), line=line, message=message)
    )


def scan(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    files = scan_files(root)
    tests = sorted((root / "Tests" / "XToolsTests").rglob("*.swift"))
    facts = []
    for fact in scan_syntax(files + tests):
        path = Path(fact.path)
        if fact.kind == "import" and fact.name in {"SwiftUI", "SwiftUICore"}:
            add(violations, "ui-forbidden-import", path, root, fact.line,
                f"use native AppKit views instead of importing {fact.name}")
        if fact.kind == "ui-bridge":
            add(violations, "ui-bridge", path, root, fact.line,
                f"replace {fact.name} with a native view or controller")
        if APP_SOURCES in path.relative_to(root).parents:
            facts.append(fact)
    # This index is derived from declarations on every run; it is not an ID list.
    owners: dict[str, list[SyntaxFact]] = {}
    for fact in facts:
        if fact.kind == "tool-id-owner" and fact.conditional is False and fact.value is not None:
            owners.setdefault(unicodedata.normalize("NFC", fact.value), []).append(fact)
    for declarations in owners.values():
        if len(declarations) > 1:
            locations = ", ".join(
                f"{owner.owner}.toolID ({Path(owner.path).relative_to(root)}:{owner.line})"
                for owner in declarations
            )
            for owner in declarations:
                add(violations, "duplicate-tool-id-owner", Path(owner.path), root, owner.line,
                    f"ToolID {owner.value!r} has multiple unconditional owners: {locations}")

    for fact in facts:
        path = Path(fact.path)
        relative_path = path.relative_to(root)
        if fact.value is not None:
            declarations = owners.get(unicodedata.normalize("NFC", fact.value), [])
            references = ", ".join(f"{owner.owner}.toolID" for owner in declarations)
            if fact.kind == "tool-id-argument" and TOOL_PAGES in relative_path.parents:
                suggestion = references or "the model's static toolID"
                add(violations, "page-tool-id-literal", path, root, fact.line,
                    f"use {suggestion} instead of repeating ToolID {fact.value!r}")
            if fact.kind == "registered-tool-id" and declarations:
                add(violations, "registry-owned-tool-id-literal", path, root, fact.line,
                    f"use {references} instead of repeating ToolID {fact.value!r}")
        if fact.kind == "call" and fact.name == "raw-with-animation" and relative_path != MOTION_OWNER:
            add(violations, fact.name, path, root, fact.line,
                "use ToolMotion.AppKitPreset")
        if fact.kind == "call" and fact.name == "page-plain-button-style" and is_page_file(relative_path):
            add(violations, fact.name, path, root, fact.line,
                "use a shared AppKit button")

    forbidden_suite = root / "Tests" / "XToolsTests" / "MotionSourceContractTests.swift"
    if forbidden_suite.exists():
        violations.append(
            Violation(
                rule="forbidden-source-contract-suite",
                path=str(forbidden_suite.relative_to(root)),
                line=1,
                message="source-scanning pseudo-contract suite was retired; use ui-lint plus behavior tests",
            )
        )

    for path in files:
        relative_path = path.relative_to(root)
        rel = str(relative_path)
        text = path.read_text(encoding="utf-8", errors="replace")
        lines = text.splitlines()
        page = is_page_file(relative_path)
        for number, line in enumerate(lines, start=1):
            if is_comment(line):
                continue

            if page and re.search(r"\bstruct\s+\w+\s*:\s*ButtonStyle\b", line):
                add(violations, "page-private-button-style", path, root, number,
                    "page files must compose shared button styles")
            if page and re.search(r"\bProgressView\s*\(", line):
                add(violations, "page-bare-progress-view", path, root, number,
                    "use NSProgressIndicator")
            if page and re.search(r"\.font\(\s*\.system\(size:\s*[0-9]", line):
                add(violations, "page-raw-font-size", path, root, number,
                    "use ToolTypography instead of numeric system font sizes")
            if re.search(r"\brunModal\s*\(", line) or "NSApp.runModal" in line:
                add(violations, "run-modal", path, root, number,
                    "use FileInputPanelClient / FileOutputPanelClient")

            if relative_path != MOTION_OWNER:
                if re.search(r"\bAnimation\.(spring|ease|linear|timingCurve|interpolatingSpring)\b", line):
                    add(violations, "raw-animation-curve", path, root, number,
                        "use ToolMotion.AppKitPreset / ToolMotion.Curve")
                if re.search(r"(?<!ToolMotion)\.animation\((?!minimumInterval:)", line):
                    add(violations, "raw-animation-modifier", path, root, number,
                        "use ToolMotion.AppKitPreset")
                if re.search(r"\bCASpringAnimation\s*\(", line):
                    add(violations, "raw-spring-animation", path, root, number,
                        "define spring presets in ToolMotion.AppKitPreset")

            if rel not in COLOR_GRADIENT_ALLOWLIST and re.search(r"\b(NSGradient|CAGradientLayer)\b", line):
                add(violations, "decorative-gradient", path, root, number,
                    "avoid decorative gradients; use the neutral surface ladder")

            if page and re.search(r"\bToolTheme\.Shadow\.", line):
                add(violations, "page-static-shadow", path, root, number,
                    "static page surfaces separate by surface luminance, not shadow")

            if re.search(r"\bNSSegmentedControl\s*\(", line):
                add(violations, "raw-segmented-control", path, root, number,
                    "use NumberConversionOptions for unified segmented control appearance and motion")

            if rel not in APPKIT_MOTION_ALLOWLIST and "NSAnimationContext.runAnimationGroup" in line:
                add(violations, "raw-appkit-animation", path, root, number,
                    "wrap AppKit animation in the shared AppKit motion entry")

    return sorted(violations, key=lambda v: (v.path, v.line, v.rule))


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="XTools UI ownership guard")
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="repository root")
    parser.add_argument("--json", action="store_true", help="emit machine-readable JSON")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    try:
        violations = scan(root)
    except OSError as error:
        print(f"ui-lint: {error}", file=sys.stderr)
        return 2

    if args.json:
        print(json.dumps([asdict(v) for v in violations], ensure_ascii=False, indent=2))
    elif violations:
        for violation in violations:
            print(f"{violation.path}:{violation.line}: {violation.rule}: {violation.message}")
    else:
        print(f"ui-lint: clean ({len(scan_files(root))} Swift files)")

    return 1 if violations else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
