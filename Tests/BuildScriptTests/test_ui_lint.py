import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[2]


class UIMotionOwnerTests(unittest.TestCase):
    def test_only_shared_motion_owner_is_exempt_from_animation_rules(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-motion-owner-"))
        owner = "Sources/XTools/Shared/ToolMotion.swift"
        impostors = [
            "Sources/XTools/Shared/Nested/ToolMotion.swift",
            "Sources/XTools/ToolPages/Development/ToolMotion.swift",
        ]
        source = (
            "withAnimation(.linear) {}\n"
            "let spring = Animation.spring\n"
            'Button("x") {}.animation(.linear, value: true)\n'
        )
        for relative_path in [owner, *impostors]:
            path = root / relative_path
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(source, encoding="utf-8")

        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True,
            text=True,
            timeout=10,
        )

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")
        rules = ["raw-with-animation", "raw-animation-curve", "raw-animation-modifier"]
        self.assertEqual(
            [(item["path"], item["line"], item["rule"]) for item in json.loads(result.stdout)],
            [(path, line, rule) for path in impostors for line, rule in enumerate(rules, 1)],
        )


    def test_ast_rules_find_calls_without_treating_text_as_code(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-ui-syntax-"))
        path = root / "Sources/XTools/ToolPages/Fixture.swift"
        path.parent.mkdir(parents=True)
        path.write_text(
            'import SwiftUI\n'
            'let literal = #"""\n'
            'withAnimation { }\n'
            '.buttonStyle(.plain)\n'
            '"""#\n'
            '/* withAnimation( .buttonStyle(.plain) */\n'
            'func withAnimation(_ body: () -> Void) { body() }\n'
            'withAnimation { }\n'
            'SwiftUI.withAnimation(nil) { }\n'
            '#if compiler(>=10000)\n'
            'withAnimation\n'
            '{ }\n'
            '#endif\n'
            'Button("x") {}\n'
            '    .buttonStyle(\n'
            '        .plain\n'
            '    )\n'
            'Button("y") {}.buttonStyle(.bordered)\n'
            '`withAnimation` { }\n'
            'Button("escaped") {}.`buttonStyle`(.`plain`)\n'
            '(SwiftUI.withAnimation)(nil, { })\n'
            '((SwiftUI.`withAnimation`))(nil, { })\n'
            'Button("parenthesized") {}.buttonStyle((.plain))\n'
            'Button("nested") {}.`buttonStyle`(((.`plain`)))\n'
            'let reference = (SwiftUI.withAnimation)\n'
            'let escapedReference = ((SwiftUI.`withAnimation`))\n'
            'Button("bordered") {}.buttonStyle((.bordered))\n'
            '(\n'
            '  SwiftUI.withAnimation\n'
            ')(nil, { })\n',
            encoding="utf-8",
        )
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(x["line"], x["rule"]) for x in json.loads(result.stdout)],
            [(8, "raw-with-animation"), (9, "raw-with-animation"),
             (11, "raw-with-animation"), (15, "page-plain-button-style"),
             (19, "raw-with-animation"), (20, "page-plain-button-style"),
             (21, "raw-with-animation"), (22, "raw-with-animation"),
             (23, "page-plain-button-style"), (24, "page-plain-button-style"),
             (29, "raw-with-animation")],
        )

    def test_ast_diagnostics_preserve_all_records_above_pipe_capacity(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-ui-syntax-pipe-"))
        path = root / "Sources/XTools/ToolPages/Fixture.swift"
        path.parent.mkdir(parents=True)
        path.write_text(
            'import SwiftUI\nstruct Fixture: View { var body: some View {\nButton("x") {}\n'
            + ' .buttonStyle( .plain )\n' * 900 + '} }\n',
            encoding="utf-8",
        )
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        records = json.loads(result.stdout)
        self.assertEqual(len(records), 900)
        self.assertEqual([x["line"] for x in records], list(range(4, 904)))
        self.assertEqual({x["rule"] for x in records}, {"page-plain-button-style"})
