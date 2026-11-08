SHELL := /bin/bash
VERILATOR ?= verilator
PYTHON ?= python3
JOBS ?= 8
BACKPRESSURE ?= 1
TOP := dma_parallel_top
BUILD_DIR := build/verilator
SIM := $(BUILD_DIR)/V$(TOP)
PROJECT_ROOT := ..
RTL_FILELIST := $(PROJECT_ROOT)/filelists/encoder_full.f
RTL_SOURCES := $(addprefix $(PROJECT_ROOT)/filelists/,$(shell cat $(RTL_FILELIST)))
RTL_INCLUDES := $(wildcard $(PROJECT_ROOT)/attention_top/rtl/softmax/*.svh) \
	$(wildcard $(PROJECT_ROOT)/rtl/gelu/*.svh)
INPUT ?= data/kwt1_layer0_full.bin
RESULT_DIR ?= results/encoder_full
RESULT ?= $(RESULT_DIR)/summary.json
RTL_DEFINES := +define+USE_ACC+ENCODER_N6+ENCODER_FULL+ENCODER_GELU_RTL
CPP_DEFINES := -DENCODER_N6 -DENCODER_FULL -DENCODER_GELU_RTL
ifeq ($(BACKPRESSURE),1)
CPP_DEFINES += -DFFN1_BACKPRESSURE_TRACE
endif

.PHONY: all build run verify regression lint attention clean
all: regression
build: $(SIM)

$(SIM): $(RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) \
	src/encoder_full_main.cpp src/encoder_n6_main.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_main.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_reference.hpp Makefile
	mkdir -p $(BUILD_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) \
		--top-module $(TOP) --Mdir $(BUILD_DIR) \
		-CFLAGS "-std=c++14 -O2 $(CPP_DEFINES)" -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-F $(RTL_FILELIST) src/encoder_full_main.cpp

run: $(SIM)
	mkdir -p $(RESULT_DIR)
	FULL_OUT_DIR=$(RESULT_DIR) $(SIM) $(INPUT) $(RESULT)

verify:
	FULL_RESULT_DIR=$(RESULT_DIR) $(PYTHON) ../tools/verify_full_encoder_results.py

regression: run
	FULL_RESULT_DIR=$(RESULT_DIR) $(PYTHON) ../tools/verify_full_encoder_results.py
	$(PYTHON) ../tools/check_encoder_regression.py --result-dir $(RESULT_DIR)

attention:
	$(MAKE) -C ../attention_top/sim regression

lint:
	$(VERILATOR) --lint-only --sv -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		--top-module $(TOP) -F $(RTL_FILELIST)

clean:
	rm -rf $(BUILD_DIR)
