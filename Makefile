SERV := $(addprefix src/serv/rtl/serv_,alu.v bufreg2.v bufreg.v csr.v ctrl.v decode.v immdec.v mem_if.v rf_if.v state.v top.v rf_ram_if.v )
SRC  := src/project.v src/click_ring.v src/ring_cells.v src/latch_rf.v src/spi_mem.v
B    := build/tb_serv

.PHONY: all lint sw build sim clean
all: lint sim

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM --timing -DSIM_DELAYS --top-module tt_um_serv_click lint.vlt $(SRC) $(SERV)

sw:
	$(MAKE) -C sw

build: sw
	mkdir -p $(B)
	verilator --binary -j 0 --timing --trace-vcd -O3 -DSIM_DELAYS -Wno-fatal -Wno-lint --top-module tb_serv --Mdir $(B) $(SRC) $(SERV) tb/tb_serv.sv tb/spi_model.sv

# The self-test on the ring (two delays) and on the external clock, in parallel
sim: build
	@$(MAKE) --no-print-directory -j3 run-7-0 run-3-0 run-7-1

run-%:
	@$(B)/Vtb_serv +dly=$(word 1,$(subst -, ,$*)) +ext=$(word 2,$(subst -, ,$*)) | grep -v '^-'

clean:
	rm -rf $(B) build/sw
