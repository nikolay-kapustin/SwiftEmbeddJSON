MEMORY { RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 1M }
SECTIONS { .text : { KEEP(*(.text.start)) *(.text*) *(.rodata*) *(.srodata*) } > RAM
  .data : { *(.data*) *(.sdata*) } > RAM  .bss : { *(.bss*) *(.sbss*) *(COMMON) } > RAM
  __stack_top = ORIGIN(RAM) + LENGTH(RAM); }
