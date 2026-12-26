# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
PROJECT_SOURCES = project.v click_serv.v click_ctrl.v click_ram.v click_timer.v click_cells.v spi_mem.sv

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl
COMPILE_ARGS    += -DSIM_DELAYS
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate level simulation:
SIM_BUILD				= sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DSIM
# Cell models for the PDK in $(PDK) (ihp-sg13cmos5l or ihp-sg13g2), e.g. sg13cmos5l_stdcell.v
PDK ?= ihp-sg13cmos5l
PDK_CELL_PREFIX = $(patsubst ihp-%,%,$(PDK))
PDK_LIBS_REF = $(PDK_ROOT)/$(PDK)/libs.ref
VERILOG_SOURCES += $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_io/verilog/$(PDK_CELL_PREFIX)_io.v
# Newer PDK versions ship the UDP (user-defined primitive) models in a separate file
VERILOG_SOURCES += $(wildcard $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_udp.v)
# The CPU times itself with gate delays, but the cell models have none. Use a
# copy with 0.4 ns for a delay cell, 0.2 ns for a flip-flop, 0.02 ns for the rest.
CELLS = $(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_stdcell/verilog/$(PDK_CELL_PREFIX)_stdcell.v
CELLS_DELAY = $(PWD)/sim_build/cells_delay.v
$(shell mkdir -p sim_build && awk '/^module/ {d = /_dlygate/ ? "0.4" : /_dfrb/ ? "0.2" : "0.02"} \
	/=>/ {sub(/= *(0|\(0(\.0)?, *0(\.0)?\));/, "= " d ";")} {print}' $(CELLS) > $(CELLS_DELAY))
COMPILE_ARGS    += -gspecify
VERILOG_SOURCES += $(CELLS_DELAY)
# The SRAM: IHP's model, in the wrapper that is in the netlist. A read takes 0.5 ns,
# in proportion to the delays above.
COMPILE_ARGS    += -I$(PDK_LIBS_REF)/$(PDK_CELL_PREFIX)_sram/verilog -DRAM_ACCESS=0.5
VERILOG_SOURCES += $(PWD)/../tb/ram256x8_r90.v

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)

# Include the testbench sources:
VERILOG_SOURCES += $(PWD)/tb.v $(PWD)/../tb/spi_model.sv
TOPLEVEL = tb

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
