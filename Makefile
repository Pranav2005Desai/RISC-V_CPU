# 5-stage RV32IM pipeline
#
#   make lint                     Verilator -Wall lint of the RTL
#   make sim                      build the simulator (build/Vtb_top)
#   make compliance ARCH_TEST=..  riscv-arch-test rv32i_m/I and M
#   make random [N=200 SEED=1]    random programs vs. reference model
#   make bench                    C benchmarks, CPI report
#   make regress                  all of the above
#
#   Cached system (rv32_soc: core + L1 I/D caches + AXI4):
#   make soc                      build build/Vtb_soc (D_SETS/D_WAYS/D_LINE, I_*)
#   make soc-compliance           compliance through the caches
#   make soc-random [N=200]       random programs + final-memory check, random memory stalls
#   make soc-bench                CPI with caches (MEMLAT=20)
#   make cache-study              D-cache size / ways / line sweep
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

SOC_RTL := $(RTL) rtl/cache.sv rtl/axi_rd_arbiter.sv rtl/rv32_soc.sv
SOC_TB  := tb/axi_protocol_checker.sv tb/tb_soc.sv

I_SETS ?= 64
I_WAYS ?= 2
I_LINE ?= 4
D_SETS ?= 128
D_WAYS ?= 2
D_LINE ?= 4
SOC_CFG := +define+I_SETS=$(I_SETS) +define+I_WAYS=$(I_WAYS) +define+I_LINE=$(I_LINE) \
           +define+D_SETS=$(D_SETS) +define+D_WAYS=$(D_WAYS) +define+D_LINE=$(D_LINE)
SOC_SIM ?= build/Vtb_soc

# The VK_PCH_* override works around a precompiled-header race in some
# Verilator packages; it only affects build speed.
PCH_FIX := -MAKEFLAGS "VK_PCH_I_FAST= VK_PCH_I_SLOW="

VFLAGS := --binary --timing --assert -j 0 -O3 -Wno-fatal -CFLAGS -std=c++20 $(PCH_FIX) \
          --top-module tb_top -Mdir build/obj -o ../Vtb_top

.PHONY: all lint sim compliance random bench regress clean \
        soc soc-compliance soc-random soc-bench cache-study

all: sim

lint:
	$(VERILATOR) --lint-only -Wall --top-module rv32_core $(RTL)
	$(VERILATOR) --lint-only -Wall --top-module rv32_soc $(SOC_RTL)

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

soc:
	@mkdir -p $(dir $(SOC_SIM))
	$(VERILATOR) --binary --timing --assert -j 0 -O3 -Wno-fatal -CFLAGS -std=c++20 $(PCH_FIX) \
	  --top-module tb_soc -Mdir $(SOC_SIM).obj -o $(abspath $(SOC_SIM)) $(SOC_CFG) \
	  $(SOC_RTL) $(SVA) $(SOC_TB)

soc-compliance: soc
	SIM=$(SOC_SIM) $(PYTHON) scripts/run_compliance.py $(ARCH_TEST)

soc-random: soc
	SIM=$(SOC_SIM) $(PYTHON) scripts/run_random.py -n $(N) --seed $(SEED) --soc

soc-bench: soc
	SIM=$(SOC_SIM) $(PYTHON) scripts/run_bench.py --soc

cache-study:
	$(PYTHON) scripts/cache_study.py

clean:
	rm -rf build
