# One-hart M-mode firmware for the simulation board.
# Linux uses the legacy SBI timer and console. BASE is deliberately absent.
.section .text
.globl _start
.option norvc
_start:
    la t0,handler
    csrw mtvec,t0
    li t0,0x80003000
    csrw mscratch,t0
    li t0,0xb1ff
    csrw medeleg,t0
    li t0,0x222
    csrw mideleg,t0
    li t0,7
    csrw mcounteren,t0
    csrw scounteren,t0
    csrw satp,zero
    li t0,0x800
    csrw mstatus,t0
    li t0,0x80400000
    csrw mepc,t0
    mret

.align 2
handler:
    csrrw t0,mscratch,t0
    sw t1,0(t0)
    sw t2,4(t0)
    csrr t1,mcause
    li t2,0x80000007
    beq t1,t2,timer
    li t2,9
    bne t1,t2,unexpected
    csrr t1,mepc
    addi t1,t1,4
    csrw mepc,t1
    beqz a7,set_timer
    li t1,1
    beq a7,t1,putchar
    li t1,2
    beq a7,t1,getchar
    li t1,3
    beq a7,t1,clear_ipi
    li t1,8
    beq a7,t1,shutdown
    bgtu a7,t1,unsupported
    # Remote operations have no other harts to target on this board.
    j success
timer:
    li t1,0x80
    csrc mie,t1
    li t1,0x20
    csrs mip,t1
    j restore
set_timer:
    li t1,0x11004000
    li t2,-1
    sw t2,0(t1)
    sw a1,4(t1)
    sw a0,0(t1)
    li t1,0x20
    csrc mip,t1
    li t1,0x80
    csrs mie,t1
    j success
clear_ipi:
    csrci mip,2
    j success
putchar:
    li t1,0x10000000
    sb a0,0(t1)
    j success
getchar:
    li t1,0x10000000
    lbu t2,5(t1)
    andi t2,t2,1
    li a0,-1
    beqz t2,restore
    lbu a0,0(t1)
    j restore
unsupported:
    li a0,-2
    j restore
success:
    li a0,0
restore:
    lw t1,0(t0)
    lw t2,4(t0)
    csrrw t0,mscratch,t0
    mret
unexpected:
    li t1,0x10000000
    li t2,33
    sb t2,0(t1)
shutdown:
    li t1,0x11100000
    li t2,0x5555
    sw t2,0(t1)
1:  j 1b
