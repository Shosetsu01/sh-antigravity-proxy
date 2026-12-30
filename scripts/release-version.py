"""Validate release ordering and update the plist and download links together."""
import plistlib
import re
import sys
from pathlib import Path


def components(version: str) -> tuple:
    if not re.fullmatch(r"(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", version):
        raise SystemExit("Expected a stable version such as 1.12.0")
    return tuple(map(int, version.split(".")))


def prepare(version: str, latest: str) -> None:
    path = Path("Resources/Info.plist")
    info = plistlib.loads(path.read_bytes())
    current = info["CFBundleShortVersionString"]
    if components(version) < components(current) or components(version) <= components(latest):
        raise SystemExit("Refusing to overwrite an existing version or downgrade")
    if version == current:
        return
    changes = {}
    for file in ("README.md", "README.en.md"):
        readme = Path(file)
        intro, section, rest = readme.read_text().partition("## ")
        if f"Antigravity-Proxy-{current}.dmg" not in intro:
            raise SystemExit(f"Unexpected download links in {file}")
        changes[readme] = (intro.replace(current, version) + section +
                           rest.replace(f"Antigravity-Proxy-{current}.dmg", f"Antigravity-Proxy-{version}.dmg"))
    info["CFBundleShortVersionString"] = version
    info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + 1)
    changes[path] = plistlib.dumps(info, sort_keys=False).decode().replace("\t", "    ")
    for file, text in changes.items():
        file.write_text(text)


if __name__ == "__main__":
    prepare(*sys.argv[1:])
