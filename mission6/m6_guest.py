"""Assemble M-mode firmware and a deterministic newc archive with a static /init."""
from pathlib import Path
import argparse
import subprocess
from hashlib import sha256
from m6_image import prepare

HERE = Path(__file__).resolve().parent

def archive(elf):
    buf = bytearray()
    def append(data):
        buf.extend(data)
        buf.extend(bytes(-len(buf) % 4))

    def entry(name, ino, mode, data):
        fields = (ino, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name)+1, 0)
        append(b"070701" + "".join(f"{x:08x}" for x in fields).encode()
               + name.encode() + bytes(1))
        append(data)

    entry("init", 50001, 0o100755, elf)
    entry("TRAILER!!!", 0, 0, b"")
    return buf + bytes(-len(buf) % 512)

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("directory", type=Path)
    p.add_argument("--prefix", default="riscv64-unknown-elf-")
    p.add_argument("--offline", action="store_true")
    args = p.parse_args()
    d = args.directory
    d.mkdir(parents=True, exist_ok=True)

    def run(tool, *args2):
        subprocess.run([args.prefix+tool, *args2], check=True)

    for name, address in [("sbi", "0x80000000"), ("init", "0x10000")]:
        obj, elf = d/(name+".o"), d/(name+".elf")
        run("as", "-march=rv32imac_zicsr_zifencei", "-mabi=ilp32",
            "-o", obj, HERE/("m6_"+name+".S"))
        run("ld", "-m", "elf32lriscv", "--no-relax", "-s", "-Ttext="+address,
            "-o", elf, obj)
    run("objcopy", "-O", "binary", d/"sbi.elf", d/"sbi.bin")
    initrd = archive((d/"init.elf").read_bytes())
    (d/"initramfs.cpio").write_bytes(initrd)
    for name in ("sbi.bin", "initramfs.cpio"):
        b = (d/name).read_bytes()
        print(f"{name}  {len(b)} bytes  SHA-256 {sha256(b).hexdigest()}")
    prepare(d, len(initrd), args.offline)

if __name__ == "__main__":
    main()
