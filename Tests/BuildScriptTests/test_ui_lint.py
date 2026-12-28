import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[2]


class UIMotionOwnerTests(unittest.TestCase):
    def test_native_ui_boundary_includes_test_hosts_and_ignores_literals(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-appkit-boundary-"))
        for directory in ("Sources/XTools", "Tests/XToolsTests"):
            path = root / directory / "Fixture.swift"
            path.parent.mkdir(parents=True)
            path.write_text(
                'import AppKit\n// import SwiftUI\nlet message = "NSHostingView"\n'
                '@_exported import struct SwiftUI.View\n'
                'import `SwiftUICore`\nlet view = NSHostingView(rootView: example)\n'
                'let controller: NSHostingController<Page>\n'
                'struct Fixture: NSViewRepresentable {}\n', encoding="utf-8"
            )
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(x["path"], x["line"], x["rule"]) for x in json.loads(result.stdout)],
            [(f"{directory}/Fixture.swift", line, "ui-forbidden-import" if line <= 5 else "ui-bridge")
             for directory in ("Sources/XTools", "Tests/XToolsTests") for line in range(4, 9)],
        )

    def test_combine_import_and_symbols_are_rejected(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-combine-ban-"))
        path = root / "Sources/XTools/Fixture.swift"
        path.parent.mkdir(parents=True)
        path.write_text(
            'import Foundation\n'
            '// import Combine\n'
            'import Combine\n'
            'final class M: ObservableObject {\n'
            '    @Published var x = 1\n'
            '    var bag = Set<AnyCancellable>()\n'
            '}\n',
            encoding="utf-8",
        )
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(x["line"], x["rule"]) for x in json.loads(result.stdout)],
            [
                (3, "ui-forbidden-import"),
                (4, "combine-symbol"),
                (5, "combine-symbol"),
                (6, "combine-symbol"),
            ],
        )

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
            [(1, "ui-forbidden-import"), (8, "raw-with-animation"), (9, "raw-with-animation"),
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
        self.assertEqual(len(records), 901)
        self.assertEqual(records[0]["rule"], "ui-forbidden-import")
        records = records[1:]
        self.assertEqual(len(records), 900)
        self.assertEqual([x["line"] for x in records], list(range(4, 904)))
        self.assertEqual({x["rule"] for x in records}, {"page-plain-button-style"})



class ToolIdentityOwnerTests(unittest.TestCase):
    def test_invalid_optional_fact_fields_are_configuration_errors_for_both_guards(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-tool-id-schema-"))
        app = self.write_source(root, "Sources/XTools/Fixture.swift", "import Foundation\n")
        self.write_source(root, "Sources/XToolsCore/Fixture.swift", "import Foundation\n")
        tools = root / "tools"
        tools.mkdir()
        for name in ("ui-lint.py", "core-import-lint.py", "swift_syntax.py"):
            shutil.copy2(REPO_ROOT / "tools" / name, tools / name)
        for field, invalid in (("value", 123), ("owner", 123), ("conditional", "false")):
            fact = {"kind": "import", "path": str(app.resolve()), "line": 1, "name": "Foundation", field: invalid}
            (tools / "swift-syntax-facts.swift").write_text(
                'print(#"' + json.dumps([fact]) + '"#)\n', encoding="utf-8",
            )
            for script in ("ui-lint.py", "core-import-lint.py"):
                with self.subTest(field=field, script=script):
                    result = subprocess.run(
                        [sys.executable, "-B", tools / script, "--root", root, "--json"],
                        capture_output=True, text=True, timeout=60,
                    )
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertEqual(result.stdout, "")
                    self.assertIn("invalid Swift syntax output", result.stderr)
                    self.assertIn(field, result.stderr)

    def write_source(self, root, relative, source):
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source, encoding="utf-8")
        return path

    def lint(self, root):
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/ui-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.stderr, "")
        return result, json.loads(result.stdout)

    def test_static_tool_id_arguments_are_decoded_without_treating_text_as_code(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-tool-id-syntax-"))
        owner = "Sources/XTools/ToolPages/Feature/Owner.swift"
        page = "Sources/XTools/ToolPages/Feature/Fixture.swift"
        controls = "Sources/XTools/ToolPages/Workbench/Controls.swift"
        registry = "Sources/XTools/ToolRegistry/ToolRegistry.swift"
        elsewhere = "Sources/XTools/Elsewhere/ToolRegistry.swift"
        self.write_source(root, owner, r'''enum Outer {
    struct Workspace {
        static let toolID: ToolID = ((ToolID.init(rawValue: "own\u{65}d")))
    }
}
''')
        self.write_source(root, page, r'''let fake = #"""
struct Phantom { static let toolID: ToolID = "owned" }
consume(toolID: "owned")
"""#
/* consume(toolID: "owned") */
func consume(toolID: ToolID) {}
let dynamic = "owned"
consume(toolID: Outer.Workspace.toolID)
consume(toolID: dynamic)
consume(toolID: "\(dynamic)")
consume(toolID: Something(rawValue: "owned"))
consume(toolID: ToolID(rawValue: dynamic))
consume(toolID: ("owned"))
consume(toolID: ((ToolID(rawValue: "owned"))))
consume(toolID: ToolID(stringLiteral: #"owned"#))
consume(toolID: (ToolID.init)(rawValue: ("owned")))
consume(toolID: ToolID.init(stringLiteral: "own\u{65}d"))
consume(toolID: .init(rawValue: "owned"))
consume(toolID: .init(stringLiteral: "owned"))
consume(toolID: #"own\#u{65}d"#)
consume(toolID: #"""
    owned
    """#)
ToolWorkspaceKey<Int>(`toolID`: "\u{6f}wned", slot: "unchanged")
#if compiler(>=10000)
consume(toolID: "branch-a")
#else
consume(toolID: "branch-b")
#endif
''')
        self.write_source(root, controls, 'consume(toolID: "owned")\n')
        self.write_source(root, registry, r'''RegisteredTool(id: "owned")
(RegisteredTool)(id: (ToolID.init(stringLiteral: #"owned"#)))
RegisteredTool(id: .init(rawValue: "owned"))
RegisteredTool(id: "registry-only-one")
RegisteredTool(id: "registry-only-two")
Other(id: "owned")
let fake = #"RegisteredTool(id: "owned")"#
RegisteredTool(id: dynamic)
RegisteredTool(id: "\(dynamic)")
RegisteredTool(id: Something(rawValue: "owned"))
RegisteredTool.init(id: ToolID(stringLiteral: "owned"))
Other.init(id: "owned")
.init(id: "owned")
''')
        self.write_source(
            root, elsewhere,
            'RegisteredTool(id: "owned")\nconsume(toolID: "owned")\nRegisteredTool.init(id: "owned")\n',
        )

        result, records = self.lint(root)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(item["path"], item["line"], item["rule"]) for item in records],
            [(elsewhere, line, "registry-owned-tool-id-literal") for line in (1, 3)]
            + [(page, line, "page-tool-id-literal") for line in
               (13, 14, 15, 16, 17, 18, 19, 20, 21, 24, 26, 28)]
            + [(controls, 1, "page-tool-id-literal")]
            + [(registry, line, "registry-owned-tool-id-literal") for line in (1, 2, 3, 11)],
        )
        for record in records:
            if record["path"] != page or record["line"] not in (26, 28):
                self.assertIn("Outer.Workspace.toolID", record["message"])
                self.assertIn("'owned'", record["message"])

    def test_only_unconditional_nominal_static_typed_constants_own_ids(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-tool-id-owner-"))
        owners = "Sources/XTools/ToolPages/Feature/Owners.swift"
        registry = "Sources/XTools/ToolRegistry/ToolRegistry.swift"
        page = "Sources/XTools/ToolPages/Workbench/EmptyControl.swift"
        self.write_source(root, owners, r'''struct StructOwner { static let toolID: ToolID = "struct" }
enum Namespace { enum Nested { static let toolID: ToolID = ToolID(stringLiteral: "enum") } }
class ClassOwner { static let toolID: ToolID = .init(rawValue: "class") }
actor ActorOwner { static let toolID: ToolID = ToolID.init(stringLiteral: "actor") }
struct EmptyOwner { static let toolID: ToolID = "" }
let toolID: ToolID = "global"
struct Instance { let toolID: ToolID = "instance" }
struct Mutable { static var toolID: ToolID = "mutable" }
struct Untyped { static let toolID = "untyped" }
typealias Identity = ToolID
struct Aliased { static let toolID: Identity = "aliased" }
let indirect = "indirect"
struct Indirect { static let toolID: ToolID = indirect }
struct OtherConstructor { static let toolID: ToolID = Something(rawValue: "other") }
func local() {
    let toolID: ToolID = "local"
    enum Local { static let toolID: ToolID = "local-type" }
}
let closure = { () -> Void in
    enum Local { static let toolID: ToolID = "closure-type" }
}
extension Extended { static let toolID: ToolID = "extension" }
#if compiler(>=10000)
struct Conditional { static let toolID: ToolID = "conditional" }
#else
struct Conditional { static let toolID: ToolID = "conditional" }
#endif
struct MemberConditional {
#if compiler(>=10000)
    static let toolID: ToolID = "conditional-member"
#else
    static let toolID: ToolID = "conditional-member"
#endif
}
#if compiler(>=10000)
struct ConditionalDuplicate { static let toolID: ToolID = "struct" }
#endif
''')
        self.write_source(root, registry, r'''RegisteredTool(id: "struct")
RegisteredTool(id: "enum")
RegisteredTool(id: "class")
RegisteredTool(id: "actor")
RegisteredTool(id: "")
RegisteredTool(id: "global")
RegisteredTool(id: "instance")
RegisteredTool(id: "mutable")
RegisteredTool(id: "untyped")
RegisteredTool(id: "aliased")
RegisteredTool(id: "indirect")
RegisteredTool(id: "other")
RegisteredTool(id: "local")
RegisteredTool(id: "local-type")
RegisteredTool(id: "closure-type")
RegisteredTool(id: "extension")
RegisteredTool(id: "conditional")
RegisteredTool(id: "conditional-member")
RegisteredTool(id: "registry-only-one")
RegisteredTool(id: "registry-only-two")
''')
        self.write_source(root, page, 'consume(toolID: "")\n')

        result, records = self.lint(root)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(item["path"], item["line"], item["rule"]) for item in records],
            [(page, 1, "page-tool-id-literal")]
            + [(registry, line, "registry-owned-tool-id-literal") for line in range(1, 6)],
        )
        references = ["EmptyOwner", "StructOwner", "Namespace.Nested", "ClassOwner", "ActorOwner", "EmptyOwner"]
        for record, owner in zip(records, references):
            self.assertIn(f"{owner}.toolID", record["message"])

    def test_owner_comparison_uses_canonical_equivalence_without_case_or_compatibility_folding(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-tool-id-unicode-"))
        owners = "Sources/XTools/ToolPages/Owners.swift"
        registry = "Sources/XTools/ToolRegistry/ToolRegistry.swift"
        self.write_source(root, owners, r'''struct Composed { static let toolID: ToolID = "é" }
struct Decomposed { static let toolID: ToolID = "e\u{301}" }
struct Upper { static let toolID: ToolID = "A" }
struct Lower { static let toolID: ToolID = "a" }
struct Circled { static let toolID: ToolID = "①" }
struct Digit { static let toolID: ToolID = "1" }
''')
        self.write_source(root, registry, r'''RegisteredTool(id: "e\u{301}")
''')

        result, records = self.lint(root)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(item["path"], item["line"], item["rule"]) for item in records],
            [(owners, 1, "duplicate-tool-id-owner"), (owners, 2, "duplicate-tool-id-owner"),
             (registry, 1, "registry-owned-tool-id-literal")],
        )
        self.assertIn(repr("é"), records[0]["message"])
        self.assertIn(repr("e\u0301"), records[1]["message"])
        for record in records:
            self.assertIn("Composed.toolID", record["message"])
            self.assertIn("Decomposed.toolID", record["message"])
        for record in records[:2]:
            self.assertIn(f"{owners}:1", record["message"])
            self.assertIn(f"{owners}:2", record["message"])

    def test_build_modes_reject_identity_literals_before_invoking_swift(self):
        fixture = Path(tempfile.mkdtemp(prefix="xtools-tool-id-build-route-"))
        project = fixture / "project"
        for relative in (
            "build.sh", "tools/packaging-app.js", "tools/ui-lint.py",
            "tools/core-import-lint.py", "tools/swift_syntax.py", "tools/swift-syntax-facts.swift",
        ):
            target = project / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO_ROOT / relative, target)
        self.write_source(project, "Sources/XToolsCore/Fixture.swift", "import Foundation\n")
        self.write_source(
            project, "Sources/XTools/ToolPages/Owner.swift",
            'struct FixtureOwner { static let toolID: ToolID = "owned" }\n',
        )
        page = "Sources/XTools/ToolPages/Workbench/Controls.swift"
        registry = "Sources/XTools/ToolRegistry/ToolRegistry.swift"
        self.write_source(project, page, 'ToolWorkspaceKey<Int>(toolID: "owned", slot: "fixture")\n')
        registry_only = 'RegisteredTool(id: "registry-only-one")\nRegisteredTool(id: "registry-only-two")\n'
        self.write_source(project, registry, registry_only + 'RegisteredTool(id: "owned")\n')
        wrapper = fixture / "swift"
        wrapper.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$SWIFT_LOG"\nexit 42\n')
        wrapper.chmod(0o755)
        log = fixture / "swift.log"
        environment = {
            **os.environ, "SWIFT_BIN": str(wrapper), "SWIFT_LOG": str(log),
            "SWIFTPM_BUILD_DIR": str(project / ".build"),
            "OUTPUT_DIR": str(fixture / "output"), "TRASH_DIR": str(fixture / "archive"),
        }
        environment.pop("ARCH", None)
        modes = ([], ["dev"], ["build-dev"], ["build"], ["release"], ["rebuild"])
        for arguments in modes:
            with self.subTest(mode=arguments, source="rejected"):
                result = subprocess.run(
                    ["bash", project / "build.sh", *arguments], env=environment,
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(
                    f"{page}:1: page-tool-id-literal: use FixtureOwner.toolID",
                    result.stdout,
                )
                self.assertIn(
                    f"{registry}:3: registry-owned-tool-id-literal: use FixtureOwner.toolID",
                    result.stdout,
                )
                self.assertFalse(log.exists())

        self.write_source(project, page, 'ToolWorkspaceKey<Int>(toolID: FixtureOwner.toolID, slot: "fixture")\n')
        self.write_source(project, registry, registry_only + 'RegisteredTool(id: FixtureOwner.toolID)\n')
        for arguments in modes:
            with self.subTest(mode=arguments, source="accepted"):
                result = subprocess.run(
                    ["bash", project / "build.sh", *arguments], env=environment,
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
                self.assertIn("ui-lint: clean", result.stdout)
                self.assertIn("core-import-lint: clean", result.stdout)
        self.assertEqual(
            log.read_text().splitlines(),
            ["build --configuration release --product XTools",
             "build --configuration debug --product XTools",
             "build --configuration debug --product XTools",
             "build --configuration release --product XTools",
             "build --configuration release --product XTools",
             "build --configuration release --product XTools"],
        )


    def test_qualified_type_names_and_constructors_preserve_owner_boundaries(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-tool-id-qualified-"))
        owners = "Sources/XTools/ToolPages/Feature/QualifiedOwners.swift"
        page = "Sources/XTools/ToolPages/Workbench/QualifiedControls.swift"
        registry = "Sources/XTools/ToolRegistry/Moved.swift"
        self.write_source(root, owners, r'''enum Outer {
    struct RawOwner { static let toolID: XTools.ToolID = XTools.ToolID(rawValue: "qualified-raw") }
    struct InitOwner { static let toolID: XTools.ToolID = (XTools.ToolID.init)(stringLiteral: "qualified-init") }
}
extension Outer {
    struct Inner { static let toolID: ToolID = "extension-nested" }
}
struct OtherAnnotation { static let toolID: XTools.OtherType = "other-type" }
struct OtherConstructor { static let toolID: XTools.ToolID = XTools.OtherType(rawValue: "other-constructor") }
''')
        self.write_source(root, page, r'''consume(toolID: XTools.ToolID(rawValue: "qualified-raw"))
consume(toolID: (XTools.ToolID)(stringLiteral: ("qualified-raw")))
consume(toolID: (XTools.ToolID.init)(rawValue: "qualified-init"))
consume(toolID: ((XTools.ToolID).init)(stringLiteral: "qualified-init"))
consume(toolID: XTools.OtherType(rawValue: "qualified-raw"))
consume(toolID: XTools.OtherType.init(stringLiteral: "qualified-init"))
consume(toolID: Outer.RawOwner.toolID)
consume(toolID: Outer.InitOwner.toolID)
''')
        self.write_source(root, registry, r'''XTools.RegisteredTool(id: XTools.ToolID(rawValue: "qualified-raw"))
XTools.RegisteredTool.init(id: "qualified-init")
((XTools.RegisteredTool).init)(id: (XTools.ToolID.init)(rawValue: "qualified-raw"))
(XTools.RegisteredTool.init)(id: .init(stringLiteral: "qualified-init"))
XTools.OtherType.init(id: "qualified-raw")
XTools.RegisteredTool.init(id: "extension-nested")
XTools.RegisteredTool.init(id: "registry-only-one")
XTools.RegisteredTool.init(id: "registry-only-two")
XTools.RegisteredTool.init(id: "other-type")
XTools.RegisteredTool.init(id: "other-constructor")
''')

        result, records = self.lint(root)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(
            [(item["path"], item["line"], item["rule"]) for item in records],
            [(page, line, "page-tool-id-literal") for line in range(1, 5)]
            + [(registry, line, "registry-owned-tool-id-literal") for line in range(1, 5)],
        )
        expected_owners = [
            "Outer.RawOwner", "Outer.RawOwner", "Outer.InitOwner", "Outer.InitOwner",
            "Outer.RawOwner", "Outer.InitOwner", "Outer.RawOwner", "Outer.InitOwner",
        ]
        for record, owner in zip(records, expected_owners):
            self.assertIn(f"{owner}.toolID", record["message"])
