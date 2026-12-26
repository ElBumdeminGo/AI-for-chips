# Mission 6 Linux boot assets

Run from `mission6` with Python 3.10+ and GNU RISC-V binutils that support
`elf32lriscv`. Choose a dedicated output directory outside this repository.
The example uses a relative path from `mission6`.

```sh
python m6_guest.py ../../m6-boot
python m6_guest.py ../../m6-boot --offline
```

The first command assembles [firmware](m6_sbi.S) and a [static Linux
process](m6_init.S), creates `initramfs.cpio`, verifies or downloads `Image`,
and builds `board.dtb`. The second repeats the build with a verified local
kernel. Use `--prefix` for a tool prefix other than `riscv64-unknown-elf-`.
The assembler, linker and objcopy come from that toolchain. The Python
helpers use the standard library.

## Kernel provenance

The external [RISCVBox raw Image](https://raw.githubusercontent.com/bane9/RISCVBox/8ccc4da0b7c44c4365a5640f34b1e585fae79944/linux/prebuilt/Image)
reports Linux 5.15.43, build 11. Its [kernel configuration](https://github.com/bane9/RISCVBox/blob/8ccc4da0b7c44c4365a5640f34b1e585fae79944/linux/config/riscvbox_linux_defconfig)
enables the MMU, legacy SBI, the 8250 console, external initramfs and ELF
loading. The kernel itself was configured without compressed instructions
or floating point. The board advertises RV32IMAC to support compressed
userspace instructions.

* Length in bytes is `6118088`.
* SHA-256 is `9feee94f9fbb3f9a761485fb982c78977594d9c0db8b0b411b5677dfb5efc325`.

[m6_image.py](m6_image.py) checks the length and digest on every run. An
unexpected kernel stops the build and stays untouched. The pin identifies
the exact third-party binary used here. There is no claim of a reproducible
source rebuild. Keep downloaded artifacts outside Git. The [Linux kernel
license](https://docs.kernel.org/process/license-rules.html) and the licenses
of bundled userspace components apply independently of this project's RTL.

## Board handoff

The simulator loads these files into 128 MiB of zeroed RAM. All addresses
are physical.

| File | Address | Role |
| --- | --- | --- |
| `sbi.bin` | `0x80000000` | M-mode reset and SBI v0.1 services |
| `Image` | `0x80400000` | S-mode Linux entry, aligned to 4 MiB |
| `initramfs.cpio` | `0x86000000` | External uncompressed `newc` archive |
| `board.dtb` | `0x87f00000` | Flattened device tree, version 17 |

The first 4 MiB are reserved for firmware. At [Linux entry](https://docs.kernel.org/arch/riscv/boot.html),
`a0 = 0` identifies the hart, `a1 = 0x87f00000` points at the DTB, and
`satp = 0`. Linux enables Sv32. The timebase is 1 MHz. The NS16550A UART at
`0x10000000` runs without an interrupt line. The M-mode timer stays behind
the SBI. The device tree supplies this command line.

```text
earlycon=uart8250,mmio,0x10000000 console=ttyS0,115200 rdinit=/init
```

## Alternate userspace

The kernel already contains an initramfs. Linux [unpacks the external
archive](https://docs.kernel.org/filesystems/ramfs-rootfs-initramfs.html)
over it. Include an executable `init` at the root of the archive to replace
the bundled program. A static little-endian RV32 Linux ELF can use Linux
system calls directly. The bundled filesystem's other files remain present.
Regenerate the DTB if the archive size changes.

```sh
python m6_image.py ../../m6-boot --initrd ../../custom.cpio --offline
```

Pass the same `custom.cpio` to the simulator. The helper reads the length
and leaves the archive in place. Alternatively use `--initrd-size BYTES`
with an exact decimal or hexadecimal length, including archive padding.
The DTB records an exclusive end address. Accepted sizes range from 1 byte
through 31 MiB. This command rewrites `board.dtb` and rechecks the kernel.
