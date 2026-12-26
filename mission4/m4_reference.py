"""Independent, instruction-by-instruction AArch64 oracle (unicorn==2.1.4)."""

import unicorn as uc
from unicorn import arm64_const as arm

PAGE = 4096
HALT = bytes.fromhex("000040d4")  # HLT #0
GPRS = [getattr(arm, f"UC_ARM64_REG_X{i}") for i in range(31)] + [arm.UC_ARM64_REG_SP]
VREGS = [getattr(arm, f"UC_ARM64_REG_Q{i}") for i in range(32)]


def reference(code: bytes, data: bytes):
    """Return pre-HLT PCs, X0..X30 and SP, NZCV, data page, V0..V31, FPSR[4:0]."""
    if not 0 < len(code) <= PAGE or len(code) % 4 or len(data) > PAGE:
        raise ValueError("expected aligned A64 code and at most one page per image")
    cpu = uc.Uc(uc.UC_ARCH_ARM64, uc.UC_MODE_ARM)
    cpu.mem_map(0, PAGE, uc.UC_PROT_READ | uc.UC_PROT_EXEC)
    cpu.mem_map(PAGE, PAGE, uc.UC_PROT_READ | uc.UC_PROT_WRITE)
    cpu.mem_write(0, code)
    cpu.mem_write(PAGE, data.ljust(PAGE, b"\0"))
    for reg in GPRS + VREGS:
        cpu.reg_write(reg, 0)
    # Default NaNs, nearest ties to even, gradual underflow, no enabled traps.
    cpu.reg_write(arm.UC_ARM64_REG_FPCR, 1 << 25)
    cpu.reg_write(arm.UC_ARM64_REG_FPSR, 0)
    cpu.reg_write(arm.UC_ARM64_REG_NZCV, 0)
    cpu.reg_write(arm.UC_ARM64_REG_PC, 0)
    pcs = []
    halted = False

    def instruction(machine, address, size, _):
        nonlocal halted
        if address % 4 or size != 4 or address + size > len(code):
            raise ValueError(f"invalid instruction fetch at {address:#x}")
        if code[address:address + 4] == HALT:
            halted = True
            machine.emu_stop()
        else:
            pcs.append(address)

    def access(machine, kind, address, size, value, _):
        if address < PAGE or address + size > 2 * PAGE or address % size:
            raise ValueError(f"invalid {size}-byte data access at {address:#x}")

    cpu.hook_add(uc.UC_HOOK_CODE, instruction)
    cpu.hook_add(uc.UC_HOOK_MEM_READ | uc.UC_HOOK_MEM_WRITE, access)
    cpu.emu_start(0, 2 * PAGE, count=10000)
    if not halted:
        raise ValueError("missing HLT #0 within 10000 instructions")
    regs = [cpu.reg_read(reg) for reg in GPRS]
    flags = (cpu.reg_read(arm.UC_ARM64_REG_NZCV) >> 28) & 15
    vregs = [cpu.reg_read(reg) for reg in VREGS]
    fpsr = cpu.reg_read(arm.UC_ARM64_REG_FPSR) & 31
    return pcs, regs, flags, bytes(cpu.mem_read(PAGE, PAGE)), vregs, fpsr
