// Verilator testbench. The host provides RAM and a serial cable only.
// All instructions, CSRs, interrupts, timers and MMIO run inside the RTL.
#include "Vm5_soc.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

using u32 = std::uint32_t;
using u64 = std::uint64_t;
// Legacy link hook for Verilator builds that enable SystemC time queries.
// No timed processes or host timestamps participate in this design.
double sc_time_stamp() { return 0.0; }
static constexpr u32 base = 0x80000000, size = 64u << 20, tree = 0x83fff000;

static void load(const char* path, u32* dest, size_t limit) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    auto n = f.tellg();
    if (n <= 0 || size_t(n) > limit) throw std::runtime_error(path);
    f.seekg(0);
    if (!f.read(reinterpret_cast<char*>(dest), n)) throw std::runtime_error(path);
}

static bool suffix(const std::string& s, const std::string& tail) {
    return s.size() >= tail.size() && s.compare(s.size()-tail.size(), tail.size(), tail)==0;
}

int main(int argc, char** argv) try {
    if (argc < 4 || (std::string(argv[3])!="1" && std::string(argv[3])!="2")) {
        std::fprintf(stderr,"usage: sim Image board.dtb 1|2 [cycle-limit]\n");
        return 2;
    }
    const u32 endian = 1;
    if (*reinterpret_cast<const unsigned char*>(&endian)!=1)
        throw std::runtime_error("requires little-endian host");
    const u64 limit = argc>4 ? std::stoull(argv[4]) : 500000000ull;
    std::vector<u32> ram(size/4 + 1, 0);
    load(argv[1], ram.data(), tree-base);
    load(argv[2], ram.data() + (tree-base)/4, base+size-tree);
    VerilatedContext context;
    context.threads(1);
    Vm5_soc cpu{&context};
    cpu.wide = argv[3][0]=='2';
    cpu.reset=1; cpu.clk=0; cpu.code=0; cpu.ramq=0; cpu.rxvalid=0; cpu.rx=0;
    cpu.eval(); cpu.clk=1; cpu.eval(); cpu.reset=0;
    u64 instructions=0, pairs=0, users=0, syscalls=0, timers=0, exceptions=0, first_user=0;
    u64 banner=0, login=0, shell=0, marker=0, send_at=0;
    std::string output, input;
    size_t cursor=0;
    bool linux_seen=false, init_seen=false;
    bool tracing=std::getenv("M5_TRACE")!=nullptr;
    auto report = [&](const char* event,u64 cycle){
        std::fprintf(stderr,"%s width=%s cycles=%llu retired=%llu pairs=%llu user=%llu"
            " ecalls=%llu timer_irqs=%llu exceptions=%llu banner=%llu first_user=%llu"
            " login=%llu shell=%llu pc=%08x\n",event,argv[3],(unsigned long long)cycle,
            (unsigned long long)instructions,(unsigned long long)pairs,
            (unsigned long long)users,(unsigned long long)syscalls,(unsigned long long)timers,
            (unsigned long long)exceptions,(unsigned long long)banner,
            (unsigned long long)first_user,(unsigned long long)login,(unsigned long long)shell,cpu.pc);
        std::fflush(stderr);
    };
    for (u64 n=1;n<=limit;++n) {
        u32 pc=cpu.pc;
        u32 index=((pc-base)&(size-1))/4;
        cpu.code = u64(ram[index]) | (u64(ram[index+1])<<32);
        cpu.rxvalid = n>=send_at && cursor<input.size();
        cpu.rx = cpu.rxvalid ? input[cursor] : 0;
        cpu.clk=0;
        cpu.eval();
        const u32 at=((cpu.addr-base)&(size-1))/4;
        const u32 before=ram[at];
        cpu.ramq=before;
        // RAM read data can affect write data on an atomic read/modify/write.
        if (cpu.strobes && (cpu.code & 127)==0x2f) cpu.eval();
        const u32 data=cpu.data, lanes=cpu.strobes;
        if (tracing && n<=160)
            std::fprintf(stderr,"%llu pc=%08x code=%016llx addr=%08x out=%08x mask=%x count=%u\n",
                (unsigned long long)n,pc,(unsigned long long)cpu.code,cpu.addr,data,lanes,cpu.retired);
        if (cpu.trap) {
            if (cpu.reason==0x80000007u) ++timers;
            else if (cpu.reason==8) ++syscalls;
            else if (++exceptions<=24)
                std::fprintf(stderr,"TRAP cycle=%llu pc=%08x instruction=%08x cause=%x tval=%08x\n",
                    (unsigned long long)n,pc,u32(cpu.code),cpu.reason,cpu.bad);
        }
        if (!cpu.machine && cpu.retired) {
            users+=cpu.retired;
            if (!first_user) first_user=n;
        }
        instructions+=cpu.retired;
        pairs+=(cpu.retired==2);
        if (cpu.rxack && cpu.rxvalid) { ++cursor; send_at=n+1600; }
        const bool power=cpu.power, tx=cpu.txvalid;
        const char ch=cpu.tx;
        cpu.clk=1; cpu.eval();
        if (lanes) {
            u32 mask=0;
            for (int i=0;i<4;i++) if (lanes&(1u<<i)) mask |= 255u<<(8*i);
            ram[at]=(before&~mask)|(data&mask);
        }
        if (tx) {
            std::putchar(ch);
            if (ch=='\n' || ch==' ') std::fflush(stdout);
            if (ch!='\r') output+=ch;
            if (output.size()>32768) output.erase(0,16384);
            if (!linux_seen && suffix(output,"Linux version ")) {
                linux_seen=true; banner=n; report("BANNER",n);
            }
            if (!init_seen && (suffix(output," as init process") ||
                               suffix(output,"Welcome to mini-rv32ima"))) init_seen=true;
            if (!login && users && suffix(output,"login: ")) {
                login=n; report("LOGIN",n);
                input="root\r"; cursor=0; send_at=n+160000;
            }
            if (!shell && users && suffix(output,"# ")) {
                shell=n; report("SHELL",n);
                // The expected output string never appears in serial input.
                input="uname -s; echo M5_''Linux_PASS\r"; cursor=0; send_at=n+160000;
            }
            if (shell && suffix(output,"\nLinux\nM5_Linux_PASS\n")) { marker=n; break; }
            if (suffix(output,"Kernel panic - not syncing")) { report("PANIC",n); return 3; }
        }
        if (power || exceptions>100000) { report("STOP",n); return 4; }
        if (!(n%5000000)) report("PROGRESS",n);
    }
    cpu.final();
    if (!marker || !linux_seen || !init_seen || !users || !syscalls || !timers) {
        report("INCOMPLETE",marker ? marker : limit);
        return 1;
    }
    report("PASS",marker);
    return 0;
} catch (const std::exception& e) {
    std::fprintf(stderr,"simulation error: %s\n",e.what());
    return 2;
}
