import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[2]


class CoreImportLintTests(unittest.TestCase):
    def test_every_conditional_branch_and_full_appkit_owner_paths_are_checked(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-core-imports-"))
        source = root / "Sources/XToolsCore/Fixture.swift"
        source.parent.mkdir(parents=True)
        source.write_text(
            '// import XTools\n'
            '/* import SwiftUI */\n'
            'let literal = #"""\n'
            'import SwiftUI\n'
            '"""#\n'
            '#if os(Linux)\n'
            '@_exported import struct SwiftUI.View\n'
            '#else\n'
            'import XTools\n'
            '#endif\n'
            'import\n'
            'class\n'
            'AppKit.NSImage\n'
            'import `SwiftUI`\n',
            encoding="utf-8",
        )
        for relative in (
            "Image/ImageProcessorSupport.swift", "Image/ImageWatermarkSizing.swift",
            "Utility/ImageProcessorSupport.swift",
        ):
            path = source.parent / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("import AppKit\n", encoding="utf-8")
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/core-import-lint.py", "--root", root, "--json"],
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        records = json.loads(result.stdout)
        self.assertEqual(
            [(x["path"], x["line"]) for x in records],
            [("Sources/XToolsCore/Fixture.swift", line) for line in (7, 9, 13, 14)]
            + [("Sources/XToolsCore/Utility/ImageProcessorSupport.swift", 1)],
        )
        self.assertEqual({x["rule"] for x in records}, {"core-forbidden-import"})
        self.assertEqual(
            [x["message"] for x in records],
            [f"Core must not directly import {module} here" for module in ("SwiftUI", "XTools", "AppKit", "SwiftUI", "AppKit")],
        )

    def test_host_configuration_and_invalid_fact_output_are_errors(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-syntax-config-"))
        for directory in ("XTools", "XToolsCore"):
            source = root / f"Sources/{directory}/Fixture.swift"
            source.parent.mkdir(parents=True)
            source.write_text("import Foundation\n", encoding="utf-8")
        tools = root / "tools"
        tools.mkdir()
        for name in ("core-import-lint.py", "ui-lint.py", "swift_syntax.py"):
            shutil.copy2(REPO_ROOT / "tools" / name, tools / name)
        (tools / "swift-syntax-facts.swift").write_text('print("{}")\n', encoding="utf-8")

        for script in ("ui-lint.py", "core-import-lint.py"):
            with self.subTest(script=script, failure="toolchain"):
                result = subprocess.run(
                    [sys.executable, "-B", REPO_ROOT / "tools" / script, "--root", root],
                    env={**os.environ, "DEVELOPER_DIR": str(root / "missing-xcode")},
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertIn("Swift syntax command failed", result.stderr)
            with self.subTest(script=script, failure="fact schema"):
                result = subprocess.run(
                    [sys.executable, "-B", tools / script, "--root", root],
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertIn("invalid Swift syntax output", result.stderr)

    def test_selected_host_toolchain_is_independent_of_the_build_wrapper(self):
        root = Path(tempfile.mkdtemp(prefix="xtools-syntax-wrapper-"))
        source = root / "Sources/XToolsCore/Fixture.swift"
        source.parent.mkdir(parents=True)
        source.write_text("import Foundation\n", encoding="utf-8")
        result = subprocess.run(
            [sys.executable, "-B", REPO_ROOT / "tools/core-import-lint.py", "--root", root, "--json"],
            env={**os.environ, "SWIFT_BIN": "/usr/bin/false", "ARCH": "x86_64"},
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout), [])

    def test_build_modes_run_core_guard_before_invoking_swift(self):
        fixture = Path(tempfile.mkdtemp(prefix="xtools-core-build-route-"))
        project = fixture / "project"
        for relative in (
            "build.sh", "tools/packaging-app.js", "tools/ui-lint.py",
            "tools/core-import-lint.py", "tools/swift_syntax.py", "tools/swift-syntax-facts.swift",
        ):
            target = project / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO_ROOT / relative, target)
        for directory, module in (("XTools", "SwiftUI"), ("XToolsCore", "SwiftUI")):
            source = project / f"Sources/{directory}/Fixture.swift"
            source.parent.mkdir(parents=True)
            source.write_text(f"import {module}\n", encoding="utf-8")
        wrapper = fixture / "swift"
        wrapper.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$SWIFT_LOG"\nexit 42\n')
        wrapper.chmod(0o755)
        log = fixture / "swift.log"
        environment = {
            **os.environ, "SWIFT_BIN": str(wrapper), "SWIFT_LOG": str(log),
            "SWIFTPM_BUILD_DIR": str(project / ".build"),
            "OUTPUT_DIR": str(fixture / "output"), "TRASH_DIR": str(fixture / "archive"),
        }
        modes = ([], ["dev"], ["build-dev"], ["build"], ["release"], ["rebuild"])
        for arguments in modes:
            with self.subTest(mode=arguments, source="rejected"):
                result = subprocess.run(
                    ["bash", project / "build.sh", *arguments], env=environment,
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("core-forbidden-import", result.stdout)
                self.assertFalse(log.exists())

        package = subprocess.run(
            ["bash", project / "build.sh", "package", "debug"], env=environment,
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(package.returncode, 1, package.stdout + package.stderr)
        clean = subprocess.run(
            ["bash", project / "build.sh", "clean"], env=environment,
            capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(clean.returncode, 0, clean.stdout + clean.stderr)
        self.assertEqual(len(log.read_text().splitlines()), 1)

        (project / "Sources/XToolsCore/Fixture.swift").write_text("import Foundation\n", encoding="utf-8")
        for arguments in modes:
            with self.subTest(mode=arguments, source="accepted"):
                result = subprocess.run(
                    ["bash", project / "build.sh", *arguments], env=environment,
                    capture_output=True, text=True, timeout=60,
                )
                self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
                self.assertIn("core-import-lint: clean", result.stdout)
        self.assertEqual(len(log.read_text().splitlines()), 1 + len(modes))
