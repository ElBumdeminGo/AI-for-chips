// Verilated board. The host models passive SRAM ports and a serial cable.
// No CPU instruction, syscall, page walk, firmware call or timer is emulated.
#include "Vm6_soc.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>
#include <set>
using u32 = std::uint32_t;
using u64 = std::uint64_t;
double sc_time_stamp() { return 0; }
static constexpr u32 base=0x80000000, span=128u<<20;
static void load(std::vector<u32>& ram,const char* file,u32 addr,u32 end) {
    std::ifstream f(file,std::ios::binary|std::ios::ate);
    auto count=f.tellg();
    if (count<=0 || size_t(count)>end-addr) throw std::runtime_error(file);
    f.seekg(0);
    if (!f.read(reinterpret_cast<char*>(ram.data()+(addr-base)/4),count))
        throw std::runtime_error(file);
}
static bool ends(const std::string& s,const char* tail) {
    auto n=std::strlen(tail);
    return s.size()>=n && !s.compare(s.size()-n,n,tail);
}
int main(int argc,char** argv) try {
    if (argc!=5 && argc!=7) {
        std::fprintf(stderr,"sim width limit Image dtb [sbi.bin initramfs.cpio]\n");
        return 2;
    }
    const bool legacy=argc==5;
    const int width=std::stoi(argv[1]);
    const u64 limit=std::stoull(argv[2]);
    u32 endian=1;
    if (width<1 || width>4 || *reinterpret_cast<char*>(&endian)!=1)
        throw std::runtime_error("width 1..4 and little-endian host required");
    std::vector<u32> ram(span/4+4,0);
    if (legacy) {
        load(ram,argv[3],base,0x83fff000);
        load(ram,argv[4],0x83fff000,0x84000000);
    } else {
        load(ram,argv[5],base,0x80400000);
        load(ram,argv[3],0x80400000,0x86000000);
        load(ram,argv[6],0x86000000,0x87f00000);
        load(ram,argv[4],0x87f00000,0x88000000);
    }
    VerilatedContext ctx;
    ctx.threads(1);
    Vm6_soc cpu{&ctx};
    cpu.legacy=legacy; cpu.width=width; cpu.clk=0; cpu.reset=1;
    cpu.rxvalid=0; cpu.rx=0; cpu.pt_q=0;
    for (int i=0;i<4;i++) cpu.code[i]=cpu.ramq[i]=0;
    cpu.eval(); cpu.clk=1; cpu.eval(); cpu.reset=0;
    u64 cycles=0, retired=0, users=0, s_ticks=0, ticks=0, calls=0, faults=0, traps=0;
    u64 stalls=0, walks=0, fills=0, ad=0, vm=0, usvm=0, user_pf[4]={}, groups[5]={};
    u64 banner=0,first=0,login=0,shell=0,send=0;
    std::set<u32> roots;
    std::string s,input;
    size_t cursor=0;
    bool init=false,done=false;
    const u64 trace=std::getenv("M6_TRACE") ? std::stoull(std::getenv("M6_TRACE")) : 0;
    auto report=[&](const char* event) {
        std::fprintf(stderr,"%s width=%d cycles=%llu retired=%llu user=%llu ecalls=%llu"
            " mtimer=%llu stimer=%llu traps=%llu stalls=%llu walks=%llu fills=%llu ad=%llu"
            " vm=%llu user_vm=%llu roots=%zu faults=%llu u_exec=%llu u_load=%llu u_store=%llu"
            " banner=%llu first_user=%llu login=%llu shell=%llu n1=%llu n2=%llu n3=%llu n4=%llu"
            " pc=%08x priv=%u satp=%08x\n",
            event,width,cycles,retired,users,calls,ticks,s_ticks,traps,stalls,walks,fills,ad,
            vm,usvm,roots.size(),faults,user_pf[0],user_pf[1],user_pf[3],banner,first,login,
            shell,groups[1],groups[2],groups[3],groups[4],cpu.pc,cpu.privilege,cpu.satp);
        std::fflush(stderr);
    };
    while (cycles<limit) {
        ++cycles;
        // The physical fetch and page-table addresses depend only on state.
        std::memcpy(&cpu.code[0],reinterpret_cast<char*>(ram.data())+
                    ((cpu.ipa-base)&(span-1)),16);
        const u32 pt=(cpu.pt_addr-base)&(span-1);
        cpu.pt_q=ram[pt/4];
        cpu.rxvalid=cycles>=send && cursor<input.size();
        cpu.rx=cpu.rxvalid ? input[cursor] : 0;
        cpu.clk=0; cpu.eval();
        u32 at[4], data[4];
        for (int i=0;i<4;i++) {
            at[i]=((cpu.dpa[i]-base)&(span-1))/4;
            cpu.ramq[i]=ram[at[i]];
        }
        // Only atomic read-modify-write can feed RAM data to any write port.
        if (cpu.strobes && (cpu.code[0]&127)==0x2f) cpu.eval();
        // A 32-bit AMO straddling two pages has its low half in an RTL register.
        if (cpu.strobes && (cpu.pc&4095)==4094) cpu.eval();
        for (int i=0;i<4;i++) data[i]=cpu.busdata[i];
        const u32 strobes=cpu.strobes, update=cpu.pt_data;
        const bool write_pte=cpu.pt_write;
        if (write_pte && (cpu.pt_addr-base>=span || strobes || !cpu.stall))
            throw std::runtime_error("invalid page table update");
        if ((cpu.stall || cpu.trap) && (strobes || cpu.retired || cpu.txvalid))
            throw std::runtime_error("side effect on stall or trap");
        if (cpu.retired>width || (!cpu.retired && !cpu.stall && !cpu.trap))
            throw std::runtime_error("invalid retirement");
        if (trace && cycles>=trace && cycles<trace+256)
            std::fprintf(stderr,"%llu p=%u pc=%08x ipa=%08x insn=%08x va_satp=%08x pa=%08x data=%08x mask=%x n=%u\n",
                cycles,cpu.privilege,cpu.pc,cpu.ipa,cpu.code[0],cpu.satp,cpu.dpa[0],data[0],strobes,cpu.retired);
        retired+=cpu.retired;
        ++groups[cpu.retired];
        stalls+=cpu.stall; walks+=cpu.walking; fills+=cpu.refill; ad+=write_pte;
        if (cpu.privilege!=3 && (cpu.satp>>31)) vm+=cpu.retired;
        if (cpu.privilege==0 && cpu.retired) {
            if (!first) first=cycles;
            users+=cpu.retired;
            if (cpu.satp>>31) {
                usvm+=cpu.retired;
                roots.insert(cpu.satp&0x3fffff);
            }
        }
        if (cpu.trap) {
            ++traps;
            u32 cause=cpu.reason;
            if (cause==0x80000007) ++ticks;
            if (cause==0x80000005) ++s_ticks;
            if (cause==8) ++calls;
            bool pf=cause==12 || cause==13 || cause==15;
            if (pf) {
                ++faults;
                if (!cpu.privilege) ++user_pf[cause-12];
            }
            if (traps<14 || (pf && (faults<10 || !cpu.privilege)) ||
                (cause<8 && traps<500))
                std::fprintf(stderr,"TRAP cycle=%llu priv=%u pc=%08x cause=%x tval=%08x satp=%08x\n",
                    cycles,cpu.privilege,cpu.pc,cause,cpu.bad,cpu.satp);
        }
        if (cpu.rxack && cpu.rxvalid) { ++cursor; send=cycles+1600; }
        bool power=cpu.power, tx=cpu.txvalid;
        char ch=cpu.tx;
        cpu.clk=1; cpu.eval();
        if (write_pte) ram[pt/4]=update;
        if (strobes) for (int i=0;i<4;i++) {
            u32 mask=0;
            for (int j=0;j<4;j++) if ((strobes>>(i*4+j))&1) mask|=255u<<(j*8);
            if (mask) ram[at[i]]=(ram[at[i]]&~mask)|(data[i]&mask);
        }
        if (tx) {
            std::putchar(ch);
            if (ch=='\n' || ch==' ') std::fflush(stdout);
            if (ch!='\r') s+=ch;
            if (s.size()>32768) s.erase(0,16384);
            if (!banner && ends(s,"Linux version ")) { banner=cycles; report("BANNER"); }
            if (ends(s," as init process") || ends(s,"M6 init online\n")) init=true;
            if (legacy && users && !login && ends(s,"login: ")) {
                login=cycles; report("LOGIN");
                input="root\r"; cursor=0; send=cycles+160000;
            }
            if (legacy && users && !shell && ends(s,"# ")) {
                shell=cycles; report("SHELL");
                input="uname -s; echo M5_''Linux_PASS\r"; cursor=0; send=cycles+160000;
            }
            if (legacy ? shell && ends(s,"\nLinux\nM5_Linux_PASS\n") :
                         ends(s,"\nM6_ISOLATION_PASS\n")) { done=true; break; }
            if (ends(s,"Kernel panic - not syncing") || ends(s,"M6_FAIL")) break;
        }
        if (power || traps>2000000) break;
        if (!(cycles%10000000)) report("PROGRESS");
    }
    cpu.final();
    bool ok=done && banner && init && users && calls && ticks &&
        retired && cycles==stalls+traps+groups[1]+groups[2]+groups[3]+groups[4] &&
        (legacy ? login && shell && !vm :
         usvm==users && roots.size()>=2 && s_ticks && fills && user_pf[1] && user_pf[3] && user_pf[0]);
    report(ok ? "PASS" : "INCOMPLETE");
    return ok ? 0 : 1;
} catch (const std::exception& e) {
    std::fprintf(stderr,"simulation error: %s\n",e.what());
    return 2;
}
