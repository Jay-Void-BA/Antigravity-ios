"""Record license and source metadata from the installed Alpine package database."""

import json
import re
import sys
from pathlib import Path


def main(root: Path, branch: str, checksum_file: Path) -> None:
    release = (root / "etc/alpine-release").read_text().strip()
    if not release.startswith(f"{branch}."):
        raise ValueError(f"Unexpected guest release {release}")

    database = (root / "lib/apk/db/installed").read_text()
    recipe_repo = "https://gitlab.alpinelinux.org/alpine/aports"
    packages = []
    for record in database.split("\n\n"):
        fields = {line[0]: line[2:] for line in record.splitlines() if line[1:2] == ":"
                  and line[0] in "PVALocU"}
        if "P" not in fields:
            continue
        commit = fields.get("c", "")
        package = {
            "name": fields["P"],
            "version": fields["V"],
            "architecture": fields["A"],
            "license": fields["L"],
            "origin": fields.get("o", fields["P"]),
            "upstream": fields.get("U"),
            "aports_commit": commit if re.fullmatch(r"[0-9a-f]{40}", commit) else None,
        }
        if package["aports_commit"]:
            package["source_ref"] = f"{recipe_repo}/-/tree/{commit}"
        packages.append(package)

    required = {"apk-tools", "busybox", "bash", "curl", "git", "jq", "openssh-client-default", "python3", "py3-pip", "ripgrep"}
    names = {pkg["name"] for pkg in packages}
    if not required <= names:
        raise ValueError(f"Missing packages in guest inventory: {sorted(required - names)}")
    result = {
        "alpine_release": release,
        "minirootfs_sha256": checksum_file.read_text().strip(),
        "aports_branch": f"{recipe_repo}/-/tree/{branch}-stable",
        "packages": sorted(packages, key=lambda package: package["name"]),
    }
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]))
