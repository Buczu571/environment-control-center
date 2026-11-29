"""Build the single immutable application bundle promoted by GitHub Actions."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


ROOT = Path(__file__).resolve().parents[1]
INCLUDED_FILES = [
    Path("README.md"),
    Path("backend/server.py"),
    Path("frontend/app.js"),
    Path("frontend/index.html"),
    Path("frontend/styles.css"),
]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--revision", required=True)
    args = parser.parse_args()

    output = args.output if args.output.is_absolute() else ROOT / args.output
    output.parent.mkdir(parents=True, exist_ok=True)
    missing = [str(path) for path in INCLUDED_FILES if not (ROOT / path).is_file()]
    if missing:
        raise SystemExit(f"Missing artifact inputs: {', '.join(missing)}")

    build_info = json.dumps(
        {"revision": args.revision, "artifact": "environment-control-center"},
        indent=2,
        sort_keys=True,
    ) + "\n"

    with ZipFile(output, "w", compression=ZIP_DEFLATED, compresslevel=9) as archive:
        for relative_path in INCLUDED_FILES:
            archive.write(ROOT / relative_path, arcname=relative_path.as_posix())
        archive.writestr("build-info.json", build_info)

    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    checksum_path = output.with_suffix(output.suffix + ".sha256")
    checksum_path.write_text(f"{digest}  {output.name}\n", encoding="ascii")
    print(f"Created {output}")
    print(f"SHA-256 {digest}")


if __name__ == "__main__":
    main()
