! A module for the card firmware, ../card-firmwares/card-firmware-asm/card-firmware.s, that reads
! the CD-block firmware's own ROM, the SH7034's 64 KB at address 0 of the SH-1's map: its CRC-32,
! or a copy of it into the CD buffer for the host to take through the data port. Its package is its
! image, linked into the module slot by rom-module.ld, with the CRC that ../../tools/package.py
! writes.
!
! The argument: bits 31..24 the operation, bits 7..0 the copy's filter, up to 23. Both operations
! take the ROM a 2048-byte page a pass, so a job ends in its 32nd pass.
! - 0, CRC: the result is the CRC-32 of the ROM, as zlib computes it. The loop and table are the
!   card firmware's own, from its package check.
! - 1, copy: each pass files one page through the filter, in order, as a sector that reads as a
!   mode 0 sector, so 61 with get sector length 0 sends its 2048 bytes. The result is the pages
!   filed, 32. The sectors stay in the filter's partition for the host to take after MPED.
! - A failed job's result is the reason in the high byte and the pages filed below it. Reasons:
!   5 no free slot, 7 an argument out of range.
!
! The frame is transform-module.s's: the same header, entry, services and job record.

    .equ    import_count, 3
    .equ    stack_depth, 4                  ! PR in a copy pass, which calls services
    .equ    rom_pages, 32                   ! 2048-byte pages in the ROM's 64 KB
    .equ    op_crc, 0
    .equ    op_copy, 1
    .equ    filter_most, 23
    .equ    reason_slot, 5
    .equ    reason_argument, 7

! The services, by offset in the import table once the load has bound it.
    .equ    sector_data, 0
    .equ    take, 4
    .equ    file, 8

! The job, in the BSS after the image, by offset from its start.
    .equ    job_result_at, 0                ! the result word's address, from the entry's r6
    .equ    job_operation, 4
    .equ    job_filter, 8
    .equ    job_crc, 12                     ! the CRC so far
    .equ    job_size, 16

! For the linker script's check that the BSS fits the slot.
    .global module_bss_bytes
    .set    module_bss_bytes, job_size

    .text
    .global module_start
module_start:
! The package header.
    .long   0x444f534d                      ! +0 "DOSM"
    .word   0                               ! +4
    .word   import_count                    ! +6
    .long   module_end - module_start       ! +8 the image's bytes
    .long   job_size                        ! +12 BSS
    .long   stack_depth                     ! +16
    .long   module_entry                    ! +20
    .long   module_imports                  ! +24
    .long   0                               ! +28

! The services by number. The load replaces each with its address.
module_imports:
    .long   2                               ! sector_data
    .long   3                               ! take
    .long   4                               ! file

! The entry, once per pass: r4 the pass, r5 the argument, r6 the result word's address. Pass 0
! keeps the job's operation and filter, checked, then every pass takes page r4.
module_entry:
    mov.l   job_address,r13
    tst     r4,r4
    bf      rom_dispatch
    mov.l   r6,@(job_result_at,r13)
    mov     #-1,r0
    mov.l   r0,@(job_crc,r13)
    extu.b  r5,r0
    mov.l   r0,@(job_filter,r13)
    mov     r5,r0
    shlr16  r0
    shlr8   r0
    mov.l   r0,@(job_operation,r13)
    cmp/eq  #op_copy,r0
    bf      rom_dispatch
    mov.l   @(job_filter,r13),r0
    mov     #filter_most,r1
    cmp/hi  r1,r0
    bt      rom_refused

rom_dispatch:
    mov.l   @(job_operation,r13),r0
    cmp/eq  #op_crc,r0
    bt      crc_page
    cmp/eq  #op_copy,r0
    bt      copy_page

! An unknown operation or a filter out of range: reason 7, before any page.
rom_refused:
    mov     #reason_argument,r0
    shll16  r0
    shll8   r0
    mov.l   @(job_result_at,r13),r1
    mov.l   r0,@r1
    rts
    mov     #2,r0                           ! failed

! The CRC, one page a pass: r8 the page's next byte, r9 the bytes left, r10 the CRC, r11 the table.
crc_page:
    mov     r4,r8
    shll8   r8
    shll2   r8
    shll    r8                              ! the pass * 2048
    mov.w   page_bytes,r9
    mov.l   @(job_crc,r13),r10
    mov.l   crc_table_address,r11

! CRC-32, reflected, four bits at a time from the table.
crc_byte:
    tst     r9,r9
    bt      crc_page_end
    mov.b   @r8+,r0
    extu.b  r0,r0
    xor     r0,r10
    mov     r10,r0
    and     #15,r0
    shll2   r0
    mov.l   @(r0,r11),r1
    shlr2   r10
    shlr2   r10
    xor     r1,r10
    mov     r10,r0
    and     #15,r0
    shll2   r0
    mov.l   @(r0,r11),r1
    shlr2   r10
    shlr2   r10
    xor     r1,r10
    bra     crc_byte
    add     #-1,r9

! The page's end: the CRC kept, and after the last page inverted into the result word.
crc_page_end:
    mov.l   r10,@(job_crc,r13)
    mov     #(rom_pages-1),r0
    cmp/eq  r0,r4
    bt      crc_done
    rts
    mov     #0,r0                           ! called again

crc_done:
    not     r10,r10
    mov.l   @(job_result_at,r13),r1
    mov.l   r10,@r1
    rts
    mov     #1,r0                           ! done

! The copy, one page a pass. The services keep r8..r14: r8 the pass, r9 the page's next longword,
! r12 the slot, r13 the job.
copy_page:
    sts.l   pr,@-r15
    mov     r4,r8
    mov     r4,r9
    shll8   r9
    shll2   r9
    shll    r9                              ! the pass * 2048
! A free slot that reads as a mode 0 sector. No free slot: reason 5.
    mov.l   imports_address,r1
    mov.l   @(take,r1),r0
    jsr     @r0
    nop
    cmp/eq  #-1,r0
    bt      copy_no_slot
    mov     r0,r12
    mov     r0,r4
    mov.l   imports_address,r1
    mov.l   @(sector_data,r1),r0
    jsr     @r0
    nop
! The page's 512 longwords into the slot's data, r0 its address.
    mov.w   page_longs,r1
copy_long:
    mov.l   @r9+,r2
    mov.l   r2,@r0
    add     #4,r0
    add     #-1,r1
    tst     r1,r1
    bf      copy_long
! Filed through the job's filter. A job that is no longer its own has had the slot returned, and
! ends with nothing published.
    mov     r12,r4
    mov.l   @(job_filter,r13),r5
    mov.l   imports_address,r1
    mov.l   @(file,r1),r0
    jsr     @r0
    nop
    lds.l   @r15+,pr
    tst     r0,r0
    bt      copy_dropped
    mov     #(rom_pages-1),r0
    cmp/eq  r0,r8
    bt      copy_done
    rts
    mov     #0,r0                           ! called again

copy_done:
    mov     #rom_pages,r0
    mov.l   @(job_result_at,r13),r1
    mov.l   r0,@r1
    rts
    mov     #1,r0                           ! done

! No free slot: reason 5 over the pages filed, this pass's number.
copy_no_slot:
    lds.l   @r15+,pr
    mov     #reason_slot,r0
    shll16  r0
    shll8   r0
    or      r8,r0
    mov.l   @(job_result_at,r13),r1
    mov.l   r0,@r1
    rts
    mov     #2,r0                           ! failed

copy_dropped:
    rts
    mov     #2,r0                           ! failed, nothing published

page_bytes:
    .word   2048
page_longs:
    .word   512
    .balign 4
job_address:
    .long   module_end
imports_address:
    .long   module_imports
crc_table_address:
    .long   crc_table

! CRC-32's reflected polynomial 0xedb88320 applied to each four-bit value.
crc_table:
    .long   0x00000000, 0x1db71064, 0x3b6e20c8, 0x26d930ac, 0x76dc4190, 0x6b6b51f4, 0x4db26158, 0x5005713c
    .long   0xedb88320, 0xf00f9344, 0xd6d6a3e8, 0xcb61b38c, 0x9b64c2b0, 0x86d3d2d4, 0xa00ae278, 0xbdbdf21c

! The image's last longword, the CRC the package tool writes.
    .long   0
    .global module_end
module_end:
