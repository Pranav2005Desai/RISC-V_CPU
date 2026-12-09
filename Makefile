# 5-stage RV32IM pipeline
#
#   make lint                     Verilator -Wall lint of the RTL
#   make sim                      build the simulator (build/Vtb_top)
#   make compliance ARCH_TEST=..  riscv-arch-test rv32i_m/I and M
#   make random [N=200 SEED=1]    random programs vs. reference model
#   make bench                    C benchmarks, CPI report
#   make regress                  all of the above
#   make clean

VERILATOR   ?= verilator
PYTHON      ?= python3
RISCV_PREFIX ?= riscv64-unknown-elf-
ARCH_TEST   ?= ../riscv-arch-test
N           ?= 200
SEED        ?= 1

export RISCV_PREFIX

RTL := rtl/rv32_pkg.sv rtl/decoder.sv rtl/regfile.sv rtl/alu.sv \
       rtl/branch_unit.sv rtl/muldiv.sv rtl/lsu.sv rtl/hazard_unit.sv \
       rtl/rv32_core.sv

SVA := rtl/rv32_core_sva.sv
TB  := tb/tb_top.sv

SIM := build/Vtb_top


# The VK_PCH_* override works around a precompiled-header race in some
# Verilator packages; it only affects build speed.
PCH_FIX := -MAKEFLAGS "VK_PCH_I_FAST= VK_PCH_I_SLOW="

VFLAGS := --binary --timing --assert -j 0 -O3 -Wno-fatal -CFLAGS -std=c++20 $(PCH_FIX) \
          --top-module tb_top -Mdir build/obj -o ../Vtb_top

.PHONY: all lint sim compliance random bench regress clean

all: sim

lint:
	$(VERILATOR) --lint-only -Wall --top-module rv32_core $(RTL)

$(SIM): $(RTL) $(SVA) $(TB)
	@mkdir -p build
	$(VERILATOR) $(VFLAGS) $(RTL) $(SVA) $(TB)

sim: $(SIM)

compliance: $(SIM)
	$(PYTHON) scripts/run_compliance.py $(ARCH_TEST)

random: $(SIM)
	$(PYTHON) scripts/run_random.py -n $(N) --seed $(SEED)

bench: $(SIM)
	$(PYTHON) scripts/run_bench.py

regress: lint compliance random bench

clean:
	rm -rf build
