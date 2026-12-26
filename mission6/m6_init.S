# Static Linux RV32 userspace. Each test uses clone(SIGCHLD) without CLONE_VM.
# All output comes from write(1, ...). No simulator calls or libc.
.section .text
.globl _start
.option norelax
.macro print msg
    li a0,1
    la a1,\msg
    la a2,\msg\()_end
    sub a2,a2,a1
    li a7,64
    ecall
.endm
.macro message label, text
\label:
    .ascii "\text\n"
\label\()_end:
.endm
_start:
    print online
    # mmap(NULL,4096,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS,-1,0)
    li a0,0
    li a1,4096
    li a2,3
    li a3,34
    li a4,-1
    li a5,0
    li a7,222
    ecall
    li t0,-4095
    bgeu a0,t0,fail
    mv s0,a0
    li s1,0x13579bdf
    sw s1,0(s0)
    # A valid RET on the same non-executable page. Execution must fault.
    li t0,0x8067
    sw t0,4(s0)
    fence.i
    li s2,0
next:
    li a0,17
    li a1,0
    li a2,0
    li a3,0
    li a4,0
    li a7,220
    ecall
    bltz a0,fail
    beqz a0,child
    mv s3,a0
    # waitid(P_PID,child,&info,WEXITED,NULL). RV32 uses the time64 ABI.
    addi sp,sp,-128
    li a0,1
    mv a1,s3
    mv a2,sp
    li a3,4
    li a4,0
    li a7,95
    ecall
    bnez a0,fail
    lw t2,12(sp)
    bne t2,s3,fail
    lw t2,8(sp)
    lw t0,20(sp)
    addi sp,sp,128
    lw t1,0(s0)
    bne t1,s1,fail
    bnez s2,signal
    li t1,1
    bne t2,t1,fail
    li t1,42
    bne t0,t1,fail
    print cow
    j again
signal:
    # CLD_KILLED (2) or CLD_DUMPED (3), with si_status SIGSEGV.
    addi t2,t2,-2
    li t1,1
    bgtu t2,t1,fail
    li t1,11
    bne t0,t1,fail
    li t1,1
    beq s2,t1,ro_ok
    li t1,2
    beq s2,t1,kernel_ok
    print nx
    print pass
park:
    j park
ro_ok:
    print ro
    j again
kernel_ok:
    print kernel
again:
    addi s2,s2,1
    j next

child:
    lw t0,0(s0)
    bne t0,s1,unexpected
    beqz s2,private_write
    li t1,1
    beq s2,t1,readonly
    li t1,2
    beq s2,t1,supervisor
    jalr ra,4(s0)
    j unexpected
private_write:
    li t1,0x2468ace0
    sw t1,0(s0)
    lw t2,0(s0)
    bne t1,t2,unexpected
    li a0,42
    j terminate
readonly:
    mv a0,s0
    li a1,4096
    li a2,1
    li a7,226
    ecall
    bnez a0,unexpected
    sw zero,0(s0)
    j unexpected
supervisor:
    li t0,0xc0400000
    lw t1,0(t0)
unexpected:
    li a0,1
terminate:
    li a7,93
    ecall
fail:
    print failed
    j park

.section .rodata
message online, "M6 init online"
message cow, "PASS child private write isolated from parent"
message ro, "PASS read-only store SIGSEGV"
message kernel, "PASS kernel-range load SIGSEGV"
message nx, "PASS non-executable instruction fetch SIGSEGV"
message pass, "M6_ISOLATION_PASS"
message failed, "M6_FAIL"
