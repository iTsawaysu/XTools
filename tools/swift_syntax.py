"""Read Swift syntax with the selected Xcode toolchain's host parser."""

from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
import subprocess
import tempfile


@dataclass(frozen=True)
class SyntaxFact:
    kind: str
    path: str
    line: int
    name: str
    value: str | None = None
    owner: str | None = None
    conditional: bool | None = None

    def __post_init__(self) -> None:
        for name, expected in (("value", str), ("owner", str), ("conditional", bool)):
            value = getattr(self, name)
            if value is not None and not isinstance(value, expected):
                raise ValueError(f"syntax fact {name} must be {expected.__name__} or null")


def run(command: list[str]) -> str:
    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode != 0:
        detail = result.stderr.strip() or f"exit status {result.returncode}"
        raise OSError(f"Swift syntax command failed: {detail}")
    return result.stdout


def scan(paths: list[Path]) -> list[SyntaxFact]:
    if not paths:
        return []
    swift = Path(run(["xcrun", "--find", "swift"]).strip())
    host = swift.parent.parent / "lib/swift/host"
    sdk = run(["xcrun", "--sdk", "macosx", "--show-sdk-path"]).strip()
    # Host module caches stay outside the repository and SwiftPM's build cache.
    cache = Path(tempfile.gettempdir()) / "XTools-SwiftSyntax"
    command = [
        str(swift), "-sdk", sdk, "-I", str(host), "-L", str(host),
        "-Xlinker", "-rpath", "-Xlinker", str(host),
        "-module-cache-path", str(cache),
        str(Path(__file__).with_name("swift-syntax-facts.swift")),
        *map(str, paths),
    ]
    output = run(command)
    try:
        facts = json.loads(output)
        if not isinstance(facts, list):
            raise ValueError("expected an array of syntax facts")
        return [SyntaxFact(**fact) for fact in facts]
    except (TypeError, ValueError) as error:
        raise OSError(f"invalid Swift syntax output: {error}") from error
