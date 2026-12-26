SRC  := src/project.v src/click_serv.v src/click_ctrl.v src/click_ram.v src/click_timer.v src/click_cells.v src/spi_mem.sv
B    := build/tb_serv

.PHONY: all lint sw build sim clean
all: lint sim

lint:
	verilator --lint-only -Wall -Wno-DECLFILENAME --timing -DSIM_DELAYS --top-module tt_um_serv_click $(SRC)

sw:
	$(MAKE) -C sw

build: sw
	mkdir -p $(B)
	verilator --binary -j 0 --timing --trace-vcd -O3 -DSIM_DELAYS -Wno-fatal -Wno-lint --top-module tb_serv --Mdir $(B) $(SRC) tb/tb_serv.sv tb/spi_model.sv

# The self-test at the fastest and slowest delay setting, in parallel
sim: build
	@$(MAKE) --no-print-directory -j2 run-0 run-3

run-%:
	@$(B)/Vtb_serv +dly=$* | grep -v '^-'

clean:
	rm -rf $(B) build/sw
