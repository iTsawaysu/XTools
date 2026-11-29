"""Exercise deployment metadata through real package-only fixtures.

Fixtures remain in the OS temporary directory. No app is launched.
"""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY = Path(__file__).resolve().parents[2]


class DeploymentVersionTests(unittest.TestCase):
    def test_metadata_uses_numeric_versions_and_rejects_ambiguous_commands(self):
        spec = importlib.util.spec_from_file_location("deployment_version", REPOSITORY / "tools/deployment-version.py")
        deployment = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(deployment)
        self.assertGreater(deployment.version("14.10"), deployment.version("14.9"))
        self.assertGreater(deployment.version("14.0.1"), deployment.version("14.0"))
        self.assertEqual(deployment.version("14"), deployment.version("14.0.0"))
        for invalid in (None, "", "0.1", "14.x", "14.0.0.1", "-14.0"):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                deployment.version(invalid)
        modern = "cmd LC_BUILD_VERSION\n platform MACOS\n minos 14.0\n sdk 27.2\n"
        self.assertEqual(deployment.slice_minimum(modern), (14, 0, 0))
        for invalid in ("", modern + modern, modern + " minos 15.0\n",
                        modern.replace("MACOS", "MACCATALYST"), modern.replace("14.0", "invalid")):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                deployment.slice_minimum(invalid)

    def test_package_only_combines_policy_with_every_real_macho_slice(self):
        fixture = DeploymentFixture(REPOSITORY)
        host = os.uname().machine
        other = "x86_64" if host == "arm64" else "arm64"
        for slices, expected in (
            ([(host, "13.0")], "14.0"),
            ([(host, "15.0")], "15.0"),
            ([(host, "14.0"), (other, "15.0")], "15.0"),
        ):
            with self.subTest(slices=slices):
                fixture.install_slices(slices)
                source_hash = fixture.binary_hash()
                before = {arch: fixture.version_commands(fixture.binary, arch) for arch, _ in slices}
                result = fixture.package()
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(fixture.minimum(), expected)
                self.assertEqual(fixture.binary_hash(), source_hash)
                for arch, minimum in slices:
                    self.assertRegex(before[arch], rf"(?m)^\s*minos\s+{re.escape(minimum)}(?:\.0)?\s*$")
                    self.assertEqual(
                        fixture.version_commands(fixture.packaged_binary, arch), before[arch]
                    )
        fixture.assert_package_only(self)

    def test_manifest_is_validated_before_cached_package_reuse(self):
        fixture = DeploymentFixture(REPOSITORY)
        fixture.install_slices([(os.uname().machine, "14.0")])
        first = fixture.package()
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertEqual(fixture.minimum(), "14.0")
        source_hash = fixture.binary_hash()
        before = fixture.published_snapshot()
        cached = fixture.package()
        self.assertEqual(cached.returncode, 0, cached.stdout + cached.stderr)
        self.assertIn("Up to date", cached.stdout)
        self.assertEqual(fixture.published_snapshot(), before)

        fixture.write_manifest('[.macOS("14." + "0")]')
        equivalent = fixture.package()
        self.assertEqual(equivalent.returncode, 0, equivalent.stdout + equivalent.stderr)
        self.assertIn("Up to date", equivalent.stdout)
        self.assertEqual(fixture.published_snapshot(), before)

        # Only Package.swift changes; all previous digest inputs stay identical.
        for platforms in ("[]", '[.macOS("not-a-version")]', '[.macOS("14.0"), .macOS("15.0")]'):
            with self.subTest(platforms=platforms):
                fixture.write_manifest(platforms)
                artifacts = fixture.packaging_artifacts()
                failed = fixture.package()
                self.assertNotEqual(failed.returncode, 0, failed.stdout + failed.stderr)
                self.assertEqual(fixture.published_snapshot(), before)
                self.assertEqual(fixture.packaging_artifacts(), artifacts)
                self.assertEqual(fixture.binary_hash(), source_hash)

        fixture.write_manifest('[.macOS("15.0")]')
        updated = fixture.package()
        self.assertEqual(updated.returncode, 0, updated.stdout + updated.stderr)
        self.assertNotIn("Up to date", updated.stdout)
        self.assertEqual(fixture.minimum(), "15.0")
        self.assertEqual(fixture.binary_hash(), source_hash)
        self.assertNotEqual(fixture.published_snapshot()[0], before[0])
        fixture.assert_package_only(self)

    def test_target_replaced_during_manifest_query_is_preserved(self):
        fixture = DeploymentFixture(REPOSITORY)
        fixture.install_slices([(os.uname().machine, "14.0")])
        first = fixture.package()
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        replacement = fixture.work / "replacement.app"
        shutil.copytree(fixture.app, replacement)
        (replacement / "keep.txt").write_text("replacement from another packager")
        expected = (
            replacement.stat().st_ino,
            {str(p.relative_to(replacement)): hashlib.sha256(p.read_bytes()).hexdigest()
             for p in replacement.rglob("*") if p.is_file()},
        )
        tools = fixture.work / "metadata-tools"
        tools.mkdir()
        host_swift = fixture.run(["xcrun", "--find", "swift"]).stdout.strip()
        metadata = tools / "metadata-swift"
        metadata.write_text(
            "#!/usr/bin/env python3\nimport os, sys\n"
            f"os.rename({str(fixture.app)!r}, {str(fixture.work / 'retained.app')!r})\n"
            f"os.rename({str(replacement)!r}, {str(fixture.app)!r})\n"
            f"os.execv({host_swift!r}, [{host_swift!r}, *sys.argv[1:]])\n"
        )
        metadata.chmod(0o755)
        xcrun = tools / "xcrun"
        xcrun.write_text(
            "#!/usr/bin/env python3\nimport os, sys\n"
            "if sys.argv[1:] == ['--find', 'swift']:\n"
            f"    print({str(metadata)!r})\n"
            "else:\n    os.execv('/usr/bin/xcrun', ['/usr/bin/xcrun', *sys.argv[1:]])\n"
        )
        xcrun.chmod(0o755)
        register = tools / "register"
        register_log = tools / "registered"
        register.write_text(f"#!/usr/bin/env python3\nfrom pathlib import Path\nPath({str(register_log)!r}).write_text('registered')\n")
        register.chmod(0o755)
        fixture.environment.update(PATH=f"{tools}:{os.environ['PATH']}", LSREGISTER=str(register))
        fixture.write_manifest('[.macOS("15.0")]')
        result = fixture.package()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Destination changed", result.stderr)
        self.assertEqual(fixture.published_snapshot(), expected)
        self.assertFalse(register_log.exists())
        fixture.assert_package_only(self)

    def test_missing_and_non_macos_slice_metadata_preserve_the_previous_app(self):
        fixture = DeploymentFixture(REPOSITORY)
        host = os.uname().machine
        other = "x86_64" if host == "arm64" else "arm64"
        fixture.install_slices([(host, "14.0")])
        initial = fixture.package()
        self.assertEqual(initial.returncode, 0, initial.stdout + initial.stderr)
        published = fixture.published_snapshot()
        normal = fixture.work / "normal-macos"
        shutil.copy2(fixture.binary, normal)

        # Official vtool creates invalid-input fixtures, never edits a packaged app.
        no_version = fixture.work / "missing-version"
        fixture.run(["xcrun", "vtool", "-remove-build-version", "macos",
                     "-output", str(no_version), str(normal)])
        self.assertNotIn("LC_BUILD_VERSION", fixture.vtool(no_version))
        self.assertNotIn("LC_VERSION_MIN_MACOSX", fixture.vtool(no_version))
        shutil.copy2(no_version, fixture.binary)
        artifacts = fixture.packaging_artifacts()
        missing = fixture.package()
        self.assertNotEqual(missing.returncode, 0, missing.stdout + missing.stderr)
        self.assertEqual(fixture.published_snapshot(), published)
        self.assertEqual(fixture.packaging_artifacts(), artifacts)

        other_macos = fixture.compile_slice(other, "15.0")
        other_platform = fixture.work / "non-macos-slice"
        fixture.run(["xcrun", "vtool", "-set-build-version", "iossim", "15.0", "15.0",
                     "-replace", "-output", str(other_platform), str(other_macos)])
        self.assertIn("IOSSIMULATOR", fixture.vtool(other_platform))
        fixture.run(["xcrun", "lipo", "-create", str(normal), str(other_platform),
                     "-output", str(fixture.binary)])
        artifacts = fixture.packaging_artifacts()
        wrong_platform = fixture.package()
        self.assertNotEqual(wrong_platform.returncode, 0, wrong_platform.stdout + wrong_platform.stderr)
        self.assertEqual(fixture.published_snapshot(), published)
        self.assertEqual(fixture.packaging_artifacts(), artifacts)
        fixture.assert_package_only(self)

    def test_legacy_macos_version_load_command_is_supported_without_rewriting(self):
        fixture = DeploymentFixture(REPOSITORY)
        fixture.install_slices([("x86_64", "10.13")])
        fixture.environment["ARCH"] = "x86_64"
        before = fixture.version_commands(fixture.binary, "x86_64")
        self.assertIn("cmd LC_VERSION_MIN_MACOSX", before)
        self.assertRegex(before, r"(?m)^\s*version\s+10\.13(?:\.0)?\s*$")
        source_hash = fixture.binary_hash()
        result = fixture.package()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(fixture.minimum(), "14.0")
        self.assertEqual(fixture.version_commands(fixture.packaged_binary, "x86_64"), before)
        self.assertEqual(fixture.binary_hash(), source_hash)
        fixture.assert_package_only(self)


class DeploymentFixture:
    def __init__(self, repository):
        self.work = Path(tempfile.mkdtemp(prefix="xtools-deployment-version-"))
        self.project = self.work / "project"
        self.project.mkdir()
        for relative in (
            "build.sh", "tools/deployment-version.py", "tools/packaging-app.js",
            "LICENSE", "ThirdPartyNotices.txt",
            "Sources/XTools/Resources/Localizable.xcstrings", "Assets/AppIcon/XTools.icns",
        ):
            destination = self.project / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(repository / relative, destination)
        self.write_manifest('[.macOS("14.0")]')
        self.products = self.work / "products"
        self.products.mkdir()
        self.binary = self.products / "XTools"
        core = self.products / "XTools_XToolsCore.bundle/Contents/Resources"
        core.mkdir(parents=True)
        (core / "Readability-0.6.0.js").write_text("// fixture\n")
        (core / "emoji-catalog-v1.plist").write_bytes(plistlib.dumps({"fixture": True}))
        language = self.products / "XTools_XTools.bundle/Contents/Resources/zh-Hans.lproj"
        language.mkdir(parents=True)
        (language / "Localizable.strings").write_bytes(plistlib.dumps({"key": "值"}))
        self.swift_log = self.work / "wrapper.jsonl"
        wrapper = self.work / "swift-wrapper"
        wrapper.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "args = sys.argv[1:]\n"
            "with open(os.environ['SWIFT_LOG'], 'a') as output:\n"
            "    output.write(json.dumps(args) + '\\n')\n"
            "if not args or args[0] != 'build' or '--show-bin-path' not in args:\n"
            "    sys.exit(93)\n"
            "print(os.environ['PRODUCTS'])\n"
        )
        wrapper.chmod(0o755)
        self.output = self.work / "output"
        self.archive = self.work / "archive"
        self.app = self.output / "XTools.app"
        self.packaged_binary = self.app / "Contents/MacOS/XTools"
        self.environment = {
            **os.environ,
            "SWIFT_BIN": str(wrapper), "SWIFT_LOG": str(self.swift_log),
            "PRODUCTS": str(self.products), "ARCH": os.uname().machine,
            "SWIFTPM_BUILD_DIR": str(self.work / "cache"),
            "OUTPUT_DIR": str(self.output), "TRASH_DIR": str(self.archive),
            "BUNDLE_ID": "com.sun.xtools.deploymentfixture",
            "LSREGISTER": "/usr/bin/true", "KEEP_RUNNING_APP": "1",
        }
        self.source = self.work / "fixture.c"
        # Real local symbols give strip useful work, satisfying the existing size budget.
        self.source.write_text(
            "".join(f"__attribute__((used)) static const char fixture_local_{i} = 1;\n"
                    for i in range(4096))
            + "int main(void) { return 0; }\n"
        )

    def write_manifest(self, platforms):
        (self.project / "Package.swift").write_text(
            "// swift-tools-version: 6.0\nimport PackageDescription\n"
            f'let package = Package(name: "DeploymentFixture", platforms: {platforms})\n'
        )

    def compile_slice(self, arch, minimum):
        target = self.work / f"fixture-{arch}-{minimum}"
        self.run(["xcrun", "clang", "-arch", arch, f"-mmacosx-version-min={minimum}",
                  "-g", str(self.source), "-o", str(target)])
        return target

    def install_slices(self, slices):
        thin = [self.compile_slice(arch, minimum) for arch, minimum in slices]
        if len(thin) == 1:
            shutil.copy2(thin[0], self.binary)
        else:
            self.run(["xcrun", "lipo", "-create", *map(str, thin),
                      "-output", str(self.binary)])

    def package(self):
        return subprocess.run(
            ["bash", str(self.project / "build.sh"), "package", "debug"],
            env=self.environment, text=True, capture_output=True, timeout=120,
        )

    def minimum(self):
        with (self.app / "Contents/Info.plist").open("rb") as source:
            return plistlib.load(source)["LSMinimumSystemVersion"]

    def binary_hash(self):
        return hashlib.sha256(self.binary.read_bytes()).hexdigest()

    def published_snapshot(self):
        return (
            self.app.stat().st_ino,
            {str(path.relative_to(self.app)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in self.app.rglob("*") if path.is_file()},
        )

    def packaging_artifacts(self):
        return (
            sorted(str(path.relative_to(self.output)) for path in self.output.glob(".xtools-package.*")),
            sorted(str(path.relative_to(self.archive)) for path in self.archive.rglob("*")),
        )

    def assert_package_only(self, testcase):
        requests = [json.loads(line) for line in self.swift_log.read_text().splitlines()]
        testcase.assertTrue(requests)
        for request in requests:
            testcase.assertEqual(request[0], "build")
            testcase.assertIn("--show-bin-path", request)
            testcase.assertNotIn("package", request)

    @staticmethod
    def run(command):
        return subprocess.run(command, check=True, text=True, capture_output=True, timeout=120)

    @classmethod
    def vtool(cls, binary, arch=None):
        command = ["xcrun", "vtool"]
        if arch is not None:
            command += ["-arch", arch]
        return cls.run([*command, "-show-build", str(binary)]).stdout

    @classmethod
    def version_commands(cls, binary, arch):
        text = cls.vtool(binary, arch)
        return "\n".join(
            line.strip() for line in text.splitlines()
            if line.strip().startswith((
                "cmd LC_BUILD_VERSION", "cmd LC_VERSION_MIN_", "platform ", "minos ",
                "version ", "sdk ",
            ))
        )


if __name__ == "__main__":
    unittest.main()
