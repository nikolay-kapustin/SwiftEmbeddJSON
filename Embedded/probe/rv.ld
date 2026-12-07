/* rv32imac under QEMU virt (-bios none): RAM @0x80000000, the stack is the end of the first megabyte. */
MEMORY { RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 1M }
SECTIONS {
  .text : { KEEP(*(.text.start)) *(.text*) *(.rodata*) *(.srodata*) } > RAM
  .data : { *(.data*) *(.sdata*) } > RAM
  .bss  : { *(.bss*) *(.sbss*) *(COMMON) } > RAM
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
  __stack_limit = ADDR(.bss) + SIZEOF(.bss);   /* the stack grows down to the end of .bss */
  /DISCARD/ : { *(.swift_modhash*) }
}
