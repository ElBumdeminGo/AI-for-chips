# GNU Make, POSIX shell. Third-party boot assets stay outside the repository.
PYTHON ?= python3
CROSS ?= riscv64-unknown-elf-
JOBS ?= 3
OUT ?= build
M5 ?= $(HOME)/.cache/ai-for-chips-m5
M6 ?= $(HOME)/.cache/ai-for-chips-m6
RTL = m6_math.v m6_lane.v m6_csr.v m6_rvc.v m6_mmu.v m6_rv32.v m6_soc.v
SIM = $(OUT)/Vm6_soc

.PHONY: all images synth test replay bench boot
all: $(SIM)

$(SIM): $(RTL) m6_sim.cpp
	mkdir -p "$(OUT)"
	verilator --cc --exe --build --top-module m6_soc --Mdir "$(OUT)" -j $(JOBS) \
	  -CFLAGS "-O3 -std=c++20" $(RTL) "$(abspath m6_sim.cpp)"

images:
	$(PYTHON) -B ../mission5/m5_image.py "$(M5)"
	$(PYTHON) -B m6_guest.py "$(M6)" --prefix "$(CROSS)"

boot: $(SIM)
	"$(SIM)" 4 350000000 "$(M6)/Image" "$(M6)/board.dtb" "$(M6)/sbi.bin" "$(M6)/initramfs.cpio"

bench: $(SIM)
	$(PYTHON) -B m6_bench.py --sim "$(SIM)" --m5 "$(M5)" --m6 "$(M6)" --out "$(OUT)/runs"

replay:
	$(PYTHON) -B m6_bench.py --replay

test: replay
	mkdir -p "$(OUT)"
	iverilog -g2005 -Wall -s tb_m6_csr -o "$(OUT)/csr.vvp" m6_csr.v tb_m6_csr.v
	vvp "$(OUT)/csr.vvp"
	iverilog -g2005 -Wall -s tb_m6_mmu -o "$(OUT)/mmu.vvp" m6_mmu.v tb_m6_mmu.v
	vvp "$(OUT)/mmu.vvp"
	iverilog -g2005 -Wall -s tb_m6_protect -o "$(OUT)/protect.vvp" $(RTL) tb_m6_protect.v
	vvp "$(OUT)/protect.vvp"
	$(PYTHON) -B m6_rvc_test.py
	$(PYTHON) -B m6_diff.py

synth:
	yosys -s m6_synth.ys
