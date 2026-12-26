# Run in mission5 with GNU Make. Downloading the image is a separate step.
CACHE ?= $(HOME)/.cache/ai-for-chips-m5
OUT ?= build
PYTHON ?= python3
JOBS ?= 2
RTL = m5_lane.v m5_math.v m5_csr.v m5_rv32.v m5_soc.v
SIM = $(OUT)/Vm5_soc

.PHONY: all image test bench synth direct
all: $(SIM)

image:
	$(PYTHON) -B m5_image.py "$(CACHE)"

$(SIM): $(RTL) m5_sim.cpp
	verilator --cc --exe --build -j $(JOBS) --top-module m5_soc --Mdir "$(OUT)" \
	  -CFLAGS "-O2 -std=c++20" $(RTL) "$(abspath m5_sim.cpp)"

test:
	$(PYTHON) -B m5_test.py
	$(PYTHON) -B m5_bench.py --replay
	$(PYTHON) -B m5_bench.py --replay --direct
	mkdir -p "$(OUT)"
	iverilog -Wall -g2005 -s tb_m5_csr -o "$(OUT)/csr.vvp" m5_csr.v tb_m5_csr.v
	vvp "$(OUT)/csr.vvp"
	iverilog -Wall -g2005 -s tb_m5_uart -o "$(OUT)/uart.vvp" $(RTL) tb_m5_uart.v
	vvp "$(OUT)/uart.vvp"
	iverilog -Wall -g2005 -s tb_m5_queue -o "$(OUT)/queue.vvp" $(RTL) tb_m5_queue.v
	vvp "$(OUT)/queue.vvp"
	iverilog -g2005 -Wall -t null -s m5_cpu -Pm5_cpu.RISCV=1 m5_cpu.v $(RTL)
	iverilog -g2005 -Wall -t null -s m5_cpu -Pm5_cpu.RISCV=0 m5_cpu.v ../mission4/m4_*.v

bench: $(SIM)
	$(PYTHON) -B m5_bench.py "$(SIM)" "$(CACHE)"

direct: $(RTL) m5_sim.cpp
	mkdir -p "$(OUT)/direct"
	verilator --cc --exe --build -j $(JOBS) --top-module m5_soc -GRX_FIFO=0 --Mdir "$(OUT)/direct" \
	  -CFLAGS "-O2 -std=c++20" $(RTL) "$(abspath m5_sim.cpp)"
	$(PYTHON) -B m5_bench.py "$(OUT)/direct/Vm5_soc" "$(CACHE)" --direct

synth:
	yosys -s m5_synth.ys
