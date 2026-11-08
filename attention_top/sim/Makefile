SHELL := /bin/bash
VERILATOR ?= verilator
PYTHON ?= python3
JOBS ?= 4
TOP := dma_parallel_top
BUILD_DIR := build/verilator
SIM := $(BUILD_DIR)/V$(TOP)
ATTENTION_ROOT := ..
RTL_FILELIST := $(ATTENTION_ROOT)/filelists/attention.f
RTL_SOURCES := $(addprefix $(ATTENTION_ROOT)/filelists/,$(shell cat $(RTL_FILELIST)))
RTL_INCLUDES := $(wildcard $(ATTENTION_ROOT)/rtl/softmax/*.svh)
INPUT ?= data/kwt1_layer0_attention.bin
RESULT ?= results/attention_results.json

.PHONY: all run regression plot data lint clean
all: $(SIM)

$(SIM): $(RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) src/attention_main.cpp src/attention_reference.hpp Makefile
	mkdir -p $(BUILD_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) \
		--top-module $(TOP) --Mdir $(BUILD_DIR) \
		-CFLAGS "-std=c++14 -O2" -Wno-fatal +define+USE_ACC \
		-I$(ATTENTION_ROOT)/rtl/softmax \
		-F $(RTL_FILELIST) src/attention_main.cpp

# Preserve the original strict S4 exit status, including its dual-reciprocal
# performance gates. The current single-reciprocal design returns status 2.
run: $(SIM)
	mkdir -p results
	$(SIM) $(INPUT) $(RESULT)

# Migration/current-configuration acceptance: execute the same binary, then
# require exact numerical, protocol, cycle and P-Entry agreement with the
# frozen 128-entry S-FIFO baseline. Legacy performance status is still shown.
regression: $(SIM)
	$(PYTHON) scripts/run_packaged_regression.py --input $(INPUT) --output $(RESULT)

plot:
	$(PYTHON) scripts/plot_s4_dataflow_timeline.py --input $(RESULT)

# Optional regeneration from the archived real KWT-1 layer-0 tensors. The
# checked-in input binary is sufficient for normal RTL-only regression.
data:
	$(PYTHON) scripts/export_attention_inputs.py

lint:
	$(VERILATOR) --lint-only --sv -Wno-fatal +define+USE_ACC \
		-I$(ATTENTION_ROOT)/rtl/softmax --top-module $(TOP) -F $(RTL_FILELIST)

clean:
	rm -rf $(BUILD_DIR)
