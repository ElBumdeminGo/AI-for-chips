// Tiny two-task preemptive kernel. m4_boot.py assembles each .at block
// at its virtual address and expands the two frame macros. Reset at EL1h.
// Kernel pages 0..3 are identity mapped. SP_EL1 points at the active frame.
// Frame offsets: GPRs 0, V0..31 256, ELR 768, SPSR 776, SP_EL0 784,
// FPSR 792, TLS 800, TTBR0 808. Frames start at 0x3000 and 0x3400.
.at 0
mov x0, #0x3000
mov sp, x0
mov x1, #0x800
msr vbar_el1, x1
mov x1, #0x300000
msr cpacr_el1, x1
mov x1, #25
msr tcr_el1, x1
mov x1, #0xff
msr mair_el1, x1
mov x1, #0x4ffc
str x1, [sp, #768]
mov x1, #0x5400
str x1, [sp, #1792]
mov x1, #0x6ff0
str x1, [sp, #784]
mov x1, #0x6e00
str x1, [sp, #1808]
mov x1, #0x10000
str x1, [sp, #808]
msr ttbr0_el1, x1
add x1, x1, #4, lsl #12
str x1, [sp, #1832]
dsb sy
mov x1, #1
msr sctlr_el1, x1
isb
b #0x1800

// Any unexpected synchronous exception or IRQ in EL1 fails the test.
.at 0xa00
hlt #0
.at 0xa80
hlt #0
.at 0xc00
str x0, [sp]
mov x0, #0
b #0x1000
.at 0xc80
str x0, [sp]
mov x0, #1
b #0x1000

.at 0x1000
.save
mov x8, #0x3800
mov x9, #0x6000
cbnz x0, schedule
mrs x1, esr_el1
lsr x2, x1, #26
cmp x2, #0x15
b.ne fault
ubfx x3, x1, #0, #16
ldr x4, [x8, #8]
lsl x4, x4, #4
add x4, x4, x3
str x4, [x8, #8]
cmp x3, #1
b.eq arm_timer
cmp x3, #2
b.eq switch
cmp x3, #3
b.eq switch
cmp x3, #4
b.eq done
b #0xa00

// Each task first requests a timeslice. Program the timer after restoring
// most of the context so the interrupt occurs inside user code.
arm_timer:
mov x4, #1
str x4, [sp, #816]
b #0x1800
schedule:
mrs x4, cntp_ctl_el0
cmp x4, #5
b.ne #0xa80
msr cntp_ctl_el0, xzr
ldr x4, [x8]
add x4, x4, #1
str x4, [x8]
str x4, [x9]
switch:
mov x4, sp
mov x5, #0x400
eor x4, x4, x5
mov sp, x4
b #0x1800

// Record syndrome, VA and exact restart PC. Demand-map a missing page
// and retry. The other deliberate faults are skipped for this test.
fault:
ldr x3, [x8, #16]
add x3, x3, #1
cmp x3, #12
b.hi #0xa00
str x3, [x8, #16]
add x4, x8, x3, lsl #5
str x1, [x4]
mrs x5, far_el1
str x5, [x4, #8]
mrs x6, elr_el1
str x6, [x4, #16]
cmp x2, #0x20
b.eq execute_fault
cmp x2, #0x24
b.ne skip
cmp x5, #7, lsl #12
b.ne skip
mov x4, #0x10000
add x4, x4, #2, lsl #12
mov x5, #0xc443
movk x5, #0x60, lsl #48
str x5, [x4, #56]
dsb sy
tlbi vmalle1
dsb sy
isb
b #0x1800
execute_fault:
ldr x6, [sp, #240]
b resume
skip:
add x6, x6, #4
resume:
str x6, [sp, #768]
b #0x1800
done:
mov x4, #0x600d
str x4, [x8, #24]
dsb sy
b #0x1f00

.at 0x1800
ldr x0, [sp, #808]
msr ttbr0_el1, x0
isb
.restore
ldr x0, [sp, #816]
cbz x0, no_timer
str xzr, [sp, #816]
mov x0, #512
msr cntp_tval_el0, x0
mov x0, #1
msr cntp_ctl_el0, x0
no_timer:
ldr x0, [sp]
eret
.at 0x1f00
hlt #0

// Task A falls through from page 4 to nonadjacent physical page 13.
.at 0x4ffc
mov x20, #0x1111
.at 0x5000
mov x9, #0x6000
str x20, [x9, #8]
msr tpidr_el0, x20
mov w11, #0x3fc00000
dup v17.4s, w11
mov x12, #16
msr fpsr, x12
cmp x20, x20
svc #1
wait_a:
add x22, x22, #1
ldr x10, [x9]
cbz x10, wait_a
mrs x10, nzcv
str x10, [x9, #16]
fadd v18.4s, v17.4s, v17.4s
str q18, [x9, #32]
mrs x10, fpsr
str x10, [x9, #48]
mrs x10, tpidr_el0
str x10, [x9, #56]
mov x10, sp
str x10, [x9, #64]
str x22, [x9, #72]
str x20, [x9, #80]
b #0x5100

// Check precise fault return, protection, and vector fault suppression.
.at 0x5100
mov x11, #0x7000
ldr x12, [x11]
str x12, [x9, #88]
mov x11, #0x3800
str x20, [x11, #24]
mov x11, #0x5000
str q17, [x11]
mov x11, #0x6001
ldr x12, [x11]
msr sctlr_el1, xzr
hlt #0
blr x9
svc #2
ldr x10, [x9, #8]
str x10, [x9, #96]
svc #4
b #0x5100

// Task B has the same virtual data address, a distinct stack and page
// table, and a different vector width, TLS, NZCV and sticky flag pattern.
.at 0x5400
mov x20, #0x2222
mov x9, #0x6000
str x20, [x9, #8]
msr tpidr_el0, x20
mov x11, #0x4000000000000000
dup v17.2d, x11
mov x12, #1
msr fpsr, x12
cmp xzr, x20
svc #1
wait_b:
add x22, x22, #1
ldr x10, [x9]
cbz x10, wait_b
mrs x10, nzcv
str x10, [x9, #16]
fmul v18.2d, v17.2d, v17.2d
str q18, [x9, #32]
mrs x10, fpsr
str x10, [x9, #48]
mrs x10, tpidr_el0
str x10, [x9, #56]
mov x10, sp
str x10, [x9, #64]
str x22, [x9, #72]
str x20, [x9, #80]
svc #3
b #0x5400
