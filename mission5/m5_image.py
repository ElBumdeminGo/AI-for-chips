"""Fetch or verify the external mini-rv32ima Linux demo in a local directory.

Run `python m5_image.py DIRECTORY` once, then add `--offline` to require
the cached files. Keep both artifacts outside the source repository.
"""

import argparse
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from urllib.request import urlopen
from zipfile import BadZipFile, ZipFile


IMAGE_URL = (
    "https://raw.githubusercontent.com/cnlohr/mini-rv32ima-images/"
    "7da8c6e486b7d510426b5c2283cd338abcf04eb7/images/linux-6.1.14-rv32nommu-cnl-1.zip"
)
DTB_URL = (
    "https://raw.githubusercontent.com/cnlohr/mini-rv32ima/"
    "84858f58cb41899705e2ff2d6ee3b2d5c0795bfe/mini-rv32ima/sixtyfourmb.dtb"
)
# Check the archive before decompression, and both raw files on every run.
ZIP_SHA256 = "add651195348b538c309becb39c5f8ef4f9d15ec275a2954b02016fc38091393"
IMAGE_SHA256 = "5f596134705d5aa8e7c8c406695a560d08faaff4a86bc715659e53cbebba6c7e"
DTB_SHA256 = "0a840b89dc793b0e9d781b69e0c2df7640747708dd2e212acd9667da6c1760d8"


def verify(label, data, size, digest):
    actual = sha256(data).hexdigest()
    if len(data) != size or actual != digest:
        raise ValueError(f"{label}: expected {size} bytes, SHA-256 {digest}, "
                         f"got {len(data)} bytes, SHA-256 {actual}")


def fetch(url, size):
    with urlopen(url, timeout=60) as response:
        if not response.geturl().startswith("https://"):
            raise ValueError(f"non-HTTPS redirect from {url}")
        return response.read(size + 1)


def kernel():
    archive = fetch(IMAGE_URL, 1_507_463)
    verify(IMAGE_URL, archive, 1_507_463, ZIP_SHA256)
    with ZipFile(BytesIO(archive)) as zf:
        return zf.read("Image")  # Only this member, never paths from the archive.


def prepare(directory: Path, offline: bool = False):
    files = [
        (directory / "Image", 3_476_752, IMAGE_SHA256, kernel),
        (directory / "board.dtb", 1_536, DTB_SHA256, lambda: fetch(DTB_URL, 1_536)),
    ]
    pending = {}
    for path, size, digest, download in files:
        if path.exists():
            with path.open("rb") as f:
                data = f.read(size + 1)
        elif offline:
            raise FileNotFoundError(f"{path} missing in offline mode")
        else:
            data = pending[path] = download()
        verify(path, data, size, digest)

    # Both files passed verification. Never overwrite an existing local file.
    if pending:
        directory.mkdir(parents=True, exist_ok=True)
        for path, data in pending.items():
            with path.open("xb") as f:
                f.write(data)
    for path, size, digest, _ in files:
        print(f"{path}  {size} bytes  SHA-256 {digest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="external cache directory")
    parser.add_argument("--offline", action="store_true", help="only verify existing files")
    args = parser.parse_args()
    try:
        prepare(args.directory, args.offline)
    except (OSError, ValueError, BadZipFile) as exc:
        parser.exit(1, f"m5_image: {exc}\n")
