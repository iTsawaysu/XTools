#!/usr/bin/env python3
"""Resolve an honest app minimum from SwiftPM policy and every Mach-O slice."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def run(*arguments):
    return subprocess.run(arguments, check=True, capture_output=True, text=True).stdout


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", value):
        raise ValueError(f"Invalid deployment version: {value!r}")
    parts = tuple(map(int, value.split(".")))
    if parts[0] == 0:
        raise ValueError(f"Invalid deployment version: {value!r}")
    return parts + (0,) * (3 - len(parts))


def project_minimum(project):
    # SWIFT_BIN may be a build-only wrapper; metadata uses the host toolchain.
    swift = run("xcrun", "--find", "swift").strip()
    manifest = json.loads(run(swift, "package", "dump-package", "--package-path", str(project)))
    platforms = [p for p in manifest["platforms"] if p["platformName"] == "macos"]
    if len(platforms) != 1:
        raise ValueError("Package.swift must declare exactly one macOS deployment version")
    return version(platforms[0]["version"])


def slice_minimum(output):
    commands = re.findall(r"^\s*cmd (\S+)\s*$", output, re.MULTILINE)
    if len(commands) != 1:
        raise ValueError("Each Mach-O slice must have exactly one macOS deployment command")
    if commands[0] == "LC_BUILD_VERSION":
        platforms = re.findall(r"^\s*platform (\S+)\s*$", output, re.MULTILINE)
        if platforms != ["MACOS"]:
            raise ValueError("Build product contains a non-macOS deployment platform")
        field = "minos"
    elif commands[0] == "LC_VERSION_MIN_MACOSX":
        field = "version"
    else:
        raise ValueError(f"Unsupported deployment command: {commands[0]}")
    values = re.findall(rf"^\s*{field} (\S+)\s*$", output, re.MULTILINE)
    if len(values) != 1:
        raise ValueError("Mach-O deployment version is missing or ambiguous")
    return version(values[0])


def minimum(project, binary):
    result = project_minimum(project)
    architectures = run("xcrun", "lipo", "-archs", str(binary)).split()
    if not architectures or len(set(architectures)) != len(architectures):
        raise ValueError("Build product has no unambiguous Mach-O architectures")
    for architecture in architectures:
        output = run("xcrun", "vtool", "-arch", architecture, "-show-build", str(binary))
        result = max(result, slice_minimum(output))
    major, minor, patch = result
    return f"{major}.{minor}" + (f".{patch}" if patch else "")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("binary", type=Path)
    arguments = parser.parse_args()
    try:
        print(minimum(arguments.project, arguments.binary))
    except (ValueError, KeyError, TypeError, OSError, subprocess.CalledProcessError) as error:
        detail = (error.stderr.strip() or str(error)) if isinstance(error, subprocess.CalledProcessError) else str(error)
        print(f"Deployment version check failed: {detail}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
