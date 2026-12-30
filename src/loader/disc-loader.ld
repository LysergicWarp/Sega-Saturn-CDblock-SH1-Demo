/* The disc's copy of the loader at the start of the disc extension area, where the CD-block firmware
   decodes it. The loader's image it carries must be whole longwords, and the whole decoded payload
   must stay well inside the area, which ends at 0x09077bff. */
ENTRY(boot_start)
SECTIONS
{
    .text 0x09075800 : { *(.text) }
    /DISCARD/ : { *(.data) *(.bss) *(.comment) }
}
ASSERT(boot_entry == 0x09075848, "entry code must follow the 0x48-byte loader header")
ASSERT((boot_image_end - boot_image) % 4 == 0, "loader image not whole longwords")
ASSERT(boot_end <= 0x09077800, "loader too large for the disc extension area")
