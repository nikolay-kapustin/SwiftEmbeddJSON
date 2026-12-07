/* Cortex-M0 under QEMU microbit: 256K flash @0, 16K RAM @0x20000000.
 * .data is loaded straight into RAM (QEMU loads the ELF by segment addresses); RAM starts zeroed.
 * On a real board (RP2040), Pico SDK takes care of the layout and of copying .data. */
MEMORY { FLASH (rx) : ORIGIN = 0x0, LENGTH = 256K  RAM (rwx) : ORIGIN = 0x20000000, LENGTH = 16K }
SECTIONS {
  .text : { KEEP(*(.vectors)) *(.text*) *(.rodata*) } > FLASH
  .data : { *(.data*) } > RAM
  .bss  : { *(.bss*) *(COMMON) } > RAM
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
  __stack_limit = ADDR(.bss) + SIZEOF(.bss);   /* the stack grows down to the end of .bss */
  /DISCARD/ : { *(.ARM.exidx*) *(.swift_modhash*) }
}
