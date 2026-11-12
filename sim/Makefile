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

E203_EXPORT_DIR := build/e203_export
E203_EXPORT_SIM := $(E203_EXPORT_DIR)/Vdma_parallel_top
E203_IMAGE_DIR := results/e203_image
E203_DIR := build/e203
E203_SIM := $(E203_DIR)/Vencoder_e203_top
E203_RESULT_DIR := results/e203_run
E203_SAIF_DIR ?= build/e203_saif
E203_SAIF_SIM := $(E203_SAIF_DIR)/Vencoder_e203_top
E203_SAIF_DEFINES ?=
E203_RTL_FILELIST := $(PROJECT_ROOT)/filelists/encoder_e203.f
E203_RTL_SOURCES := $(RTL_SOURCES) $(addprefix $(PROJECT_ROOT)/filelists/,\
	$(filter-out -F%,$(shell cat $(E203_RTL_FILELIST))))

.PHONY: all build run verify regression lint attention e203-export e203-firmware e203-build e203-run clean
all: regression
build: $(SIM)

$(SIM): $(RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) \
	src/encoder_full_2x2_main.cpp src/encoder_n6_main.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_main_2x2.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_reference.hpp Makefile
	mkdir -p $(BUILD_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) \
		--top-module $(TOP) --Mdir $(BUILD_DIR) \
		-CFLAGS "-std=c++14 -O2 $(CPP_DEFINES)" -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-F $(RTL_FILELIST) src/encoder_full_2x2_main.cpp

build/verilator_saif/Vdma_parallel_top: $(RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) \
	src/encoder_full_2x2_main.cpp src/encoder_n6_main.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_main_2x2.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_reference.hpp Makefile
	mkdir -p build/verilator_saif
	$(VERILATOR) --cc --exe --build -j $(JOBS) --trace-saif \
		--top-module $(TOP) --Mdir build/verilator_saif \
		-CFLAGS "-std=c++14 -O2 $(CPP_DEFINES)" -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-F $(RTL_FILELIST) src/encoder_full_2x2_main.cpp

run: $(SIM)
	mkdir -p $(RESULT_DIR)
	FULL_OUT_DIR=$(RESULT_DIR) $(SIM) $(INPUT) $(RESULT)

verify:
	FULL_RESULT_DIR=$(RESULT_DIR) $(PYTHON) ../tools/verify_full_encoder_results.py

regression: run
	FULL_RESULT_DIR=$(RESULT_DIR) $(PYTHON) ../tools/verify_full_encoder_results.py
	$(PYTHON) ../tools/check_encoder_regression.py --result-dir $(RESULT_DIR)

mxe2x2-test:
	mkdir -p build/mxe_2x2
	$(VERILATOR) --binary --timing -j $(JOBS) --top-module tb_mxe_2x2 \
		--Mdir build/mxe_2x2 -Wno-fatal -F ../filelists/mxe_2x2.f unit/tb_mxe_2x2.sv
	build/mxe_2x2/Vtb_mxe_2x2

attention:
	$(MAKE) -C ../attention_top/sim regression

lint:
	$(VERILATOR) --lint-only --sv -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		--top-module $(TOP) -F $(RTL_FILELIST)

$(E203_EXPORT_SIM): $(RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) \
	src/encoder_full_2x2_main.cpp src/encoder_n6_main.cpp src/e203_descriptor_export.hpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_main_2x2.cpp \
	$(PROJECT_ROOT)/attention_top/sim/src/attention_reference.hpp Makefile
	mkdir -p $(E203_EXPORT_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) \
		--top-module dma_parallel_top --Mdir $(E203_EXPORT_DIR) \
		-CFLAGS "-std=c++14 -O2 $(CPP_DEFINES) -DE203_PRELOAD_EXPORT" -Wno-fatal $(RTL_DEFINES) \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-F $(RTL_FILELIST) src/encoder_full_2x2_main.cpp

e203-export: $(E203_EXPORT_SIM)
	mkdir -p $(E203_IMAGE_DIR)
	FULL_OUT_DIR=$(E203_IMAGE_DIR) $(E203_EXPORT_SIM) $(INPUT) $(E203_IMAGE_DIR)/unused.json

e203-firmware:
	$(PYTHON) ../tools/gen_e203_firmware.py

$(E203_SIM): $(E203_RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) $(E203_RTL_FILELIST) \
	src/encoder_e203_main.cpp Makefile
	mkdir -p $(E203_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) --sv --timing \
		--top-module encoder_e203_top --Mdir $(E203_DIR) \
		-CFLAGS "-std=c++14 -O2" -Wno-fatal -Wno-WIDTH -Wno-PINMISSING \
		-Wno-TIMESCALEMOD -Wno-DEFOVERRIDE \
		$(RTL_DEFINES) +define+DISABLE_SV_ASSERTION=1 \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-I$(PROJECT_ROOT)/third_party/hbirdv2/rtl/e203/core \
		-F $(E203_RTL_FILELIST) src/encoder_e203_main.cpp

e203-build: $(E203_SIM)

$(E203_SAIF_SIM): $(E203_RTL_SOURCES) $(RTL_INCLUDES) $(RTL_FILELIST) $(E203_RTL_FILELIST) \
	src/encoder_e203_main.cpp Makefile
	mkdir -p $(E203_SAIF_DIR)
	$(VERILATOR) --cc --exe --build -j $(JOBS) --sv --timing --trace-saif \
		--top-module encoder_e203_top --Mdir $(E203_SAIF_DIR) \
		-CFLAGS "-std=c++14 -O2" -Wno-fatal -Wno-WIDTH -Wno-PINMISSING \
		-Wno-TIMESCALEMOD -Wno-DEFOVERRIDE \
		$(RTL_DEFINES) $(E203_SAIF_DEFINES) +define+DISABLE_SV_ASSERTION=1 \
		-I$(PROJECT_ROOT)/attention_top/rtl/softmax -I$(PROJECT_ROOT)/rtl/gelu \
		-I$(PROJECT_ROOT)/third_party/hbirdv2/rtl/e203/core \
		-F $(E203_RTL_FILELIST) src/encoder_e203_main.cpp

e203-saif-build: $(E203_SAIF_SIM)

e203-run: $(E203_SIM) e203-export e203-firmware
	mkdir -p $(E203_RESULT_DIR)
	$(E203_SIM) $(E203_IMAGE_DIR) $(RESULT_DIR) $(E203_RESULT_DIR)

clean:
	rm -rf $(BUILD_DIR) $(E203_EXPORT_DIR) $(E203_DIR)
