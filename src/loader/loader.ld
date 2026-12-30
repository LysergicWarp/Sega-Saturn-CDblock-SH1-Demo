/* loader.s at the start of the expansion area, where the expansion loader decodes it from a card and
   disc-loader.s copies it from a disc. It must end before the scratch at 0x0907f000. */
ENTRY(loader_start)
SECTIONS
{
    .text 0x0907b000 : { *(.text) }
    /DISCARD/ : { *(.data) *(.bss) *(.comment) }
}
ASSERT(loader_end <= 0x0907f000, "loader reaches its scratch")
