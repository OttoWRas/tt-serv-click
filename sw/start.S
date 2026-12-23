.section .text.start
.globl _start
_start:
  li sp, 0x01010000      # top of the first 64 KB of RAM
  call main
1: j 1b
