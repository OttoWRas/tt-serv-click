/* Code and constants in flash, stack and variables in RAM (no .data copy) */
ENTRY(_start)
SECTIONS {
  . = 0x00000000;
  .text : { *(.text.start) *(.text*) *(.rodata*) *(.srodata*) }
  /DISCARD/ : { *(.comment) *(.riscv.attributes) }
  . = 0x01000000;
  .bss (NOLOAD) : { *(.bss*) *(.sbss*) *(COMMON) }
  .data : { *(.data*) *(.sdata*) }
  ASSERT(SIZEOF(.data) == 0, "initialised variables are not supported")
}
