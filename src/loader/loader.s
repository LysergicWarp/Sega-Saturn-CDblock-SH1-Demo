! Loader for the CD-block SH-1's MPEG card slot. It takes an extension from the host, a card
! firmware's whole image, installs it in its own place and is gone. A game brings its extension and
! its jobs on its own disc, so nothing that changes is ever in a card's ROM.
!
! It reaches the SH-1 in one of two ways, with the same image:
! - From an MPEG card's ROM. The card checks and the expansion loader load it as they load the known
!   cards, when the host sends E0 subcode 1.
! - From a disc whose header names a disc extension. disc-loader.s carries this image and installs it
!   each time the CD block accepts the disc.
!
! The commands and the package below are a contract with every card that carries the loader and every
! game that uses it, so they do not change.
!
! Commands, once 93 has activated the loader:
! - AD, identity: CR1 low byte the loader's version, 1, CR2 the activations since the load, CR3:CR4
!   0x444f5342 ("DOSB"). The known cards answer AD with ffffffff, the demo's extensions "DOSE".
! - AB loads an extension: CR1 low byte 1, CR2 a job ID, CR3's high byte the partition that holds the
!   package, up to 23, the rest 0. Any other operation or partition, or a load already submitted or
!   running, rejects it and nothing is posted.
! - AC reports the load: CR1 low byte the state, CR2 the job ID, CR3:CR4 the result. States: 0 none
!   since activation, 1 submitted, 2 running, 4 failed.
! - The end of each load writes MPED to 0x0a00001e.
! - 90, 91 and 92 stay the ROM's, and 93, AE and AF have handlers of their own. Every other MPEG
!   command is rejected with status ff.
!
! A load that succeeds leaves the CD block as a card load with E0 leaves it: the extension's image at
! 0x0907b000, its load entry called, and the card off, so that AC is rejected. 93 then activates the
! extension. A load that fails leaves the loader on, with the reason in the high byte of AC's result:
! 1 no sector or more than 8, 2 a mode 2 form 2 sector, 3 not a package, 4 a size or an entry out of
! bounds, 6 the CRC. The numbers are those of a module's load, which has a 5 of its own.
!
! Packages. 64 puts one, or a disc read files it, in at most 8 sectors. Each sector's data is found by
! its mode as 61 finds it:
! - +0 0x444f5358 ("DOSX"), +4 the image's bytes, a multiple of 4 up to 0x3ff0, +8 the CRC-32 of the
!   image, as zlib computes it, +12 0.
! - +16 the image: what the expansion loader would decode to 0x0907b000 from a card. That is a nonzero
!   version byte, the load entry's address at +4, the table of 89 entries from +8, then the code.
! The package stays in its partition, and the host deletes it after MPED.
!
! Loading runs in passes of task 9, so the CD tasks go on. The first finds the package's sectors and
! checks the header, one pass per sector then checks the CRC, and the last installs the image. The
! loader is left whole until then.
!
! Installing. The image goes where the loader is, so the copy runs from the end of the expansion area,
! which no image reaches, with the load's record beside it. First the card is turned off as 93 turns it
! off: the card bit, the work requests and the card's lines, so that nothing calls into the table while
! it changes. From there on the load cannot fail.
!
! The assembly follows ../modules-asm/transform-module.s's notes and the rules in
! ../card-firmwares/card-firmware-asm/card-firmware.s, whose load this is cut down from.

    .equ    loader_version, 1
    .equ    operation_load, 1
    .equ    expansion, 0x0907b000           ! where the expansion loader decodes a card's code
    .equ    work_request, 0x09075388        ! bit 0 makes task 9's card work loop call entry 54
    .equ    next_request, 0x09075389        ! bits 0..3 make the loop jump to entries 78, 77, 80 and 79
    .equ    card_flags, 0x0f000892          ! bit 7 the card bit
    .equ    interrupt_flags, 0x0a00001e
    .equ    card_registers, 0x0a100000
    .equ    chip_registers, 0x05ffff00      ! the SH-1's on-chip registers
    .equ    sector_lock_task9, 0x0b090000   ! the sector lock, owner task 9
    .equ    submit_message, 0x09810001      ! task 9, class 0x81, payload 1
    .equ    rom_entry_34, 0xf9c0            ! the ROM table's entry 34
    .equ    stub_task8_wait, 0xf80a         ! entry 32, task 8's wait
    .equ    stub_recheck, 0xf8ba            ! entry 76, the card work loop's recheck
    .equ    stub_reject, 0xf892             ! entry 66, status ff with the MPEG status
    .equ    stub_slot_address, 0xf8da       ! entry 84, a slot's address
    .equ    stub_status_byte, 0xf8ee        ! service 89, the status byte in r12
    .equ    stub_slot_at, 0xf902            ! service 94, the slot at a position of a partition

! The package.
    .equ    package_most, 8                 ! the sectors it takes
    .equ    package_header, 16
    .equ    image_header, 0x16c             ! the image's version, load entry and table

! The end of the expansion area, 4 KB that no image reaches: the load's record, then the installer.
    .equ    scratch, 0x0907f000
    .equ    scratch_install, scratch + 0x80

! The load's record, which only task 9 uses, by offset from scratch.
    .equ    job_pass, 0                     ! the passes so far
    .equ    job_partition, 4                ! the package's partition
    .equ    job_count, 8                    ! the package's sectors
    .equ    job_image, 12                   ! the image's bytes
    .equ    job_left, 16                    ! those the CRC has still to take
    .equ    job_check, 20                   ! the CRC the package gives
    .equ    job_crc, 24                     ! the CRC so far
    .equ    job_data, 28                    ! each package sector's data address

    .text
    .global loader_start
loader_start:
! Expansion header, 0x16c bytes.
    .byte   1                       ! +0 MPEG version, nonzero for 93
    .byte   1                       ! +1 compared with a disc extension's +0x45
    .word   0
    .long   loader_load             ! +4 entry
! +8 expansion entries 0..88. The entry fills each 0 from the ROM table. Entries 3, 30 and 31 stay
! empty, as on the known cards: 93, AE and AF have handlers of their own. Every other entry the ROM
! table leaves empty, and the known cards fill, gets a filler so that no stub jumps to address 0:
! - loader_ignore returns. ROM entry 35 calls 43..49, 73..75 and 85. No ROM code calls 50, 52, 55, 62,
!   63, 65 or 71.
! - loader_task8_ignore goes to task 8's wait, for task 8's message handlers 51, 64 and 72.
! - loader_request_ignore clears the work request's bits 1..3 for 53, 69 and 70.
! - loader_jump_ignore clears bits 0..3 of the next request byte for 77..80, then goes to entry 76.
    .fill   4,4,0                   ! 0..3, commands 90..93
    .rept   23
    .long   loader_reject           ! 4..26, commands 94..AA
    .endr
    .long   loader_submit           ! 27, command AB
    .long   loader_status           ! 28, command AC
    .long   loader_identity         ! 29, command AD
    .fill   2,4,0                   ! 30, 31, commands AE and AF
    .fill   2,4,0                   ! 32, 33
    .long   loader_activate         ! 34, from task 8's activation
    .fill   8,4,0                   ! 35..42
    .rept   8
    .long   loader_ignore           ! 43..50
    .endr
    .long   loader_task8_ignore     ! 51
    .long   loader_ignore           ! 52
    .long   loader_request_ignore   ! 53
    .long   loader_run              ! 54, from task 9's card work loop
    .long   loader_ignore           ! 55
    .fill   6,4,0                   ! 56..61
    .long   loader_ignore           ! 62
    .long   loader_ignore           ! 63
    .long   loader_task8_ignore     ! 64
    .long   loader_ignore           ! 65
    .fill   3,4,0                   ! 66..68
    .long   loader_request_ignore   ! 69
    .long   loader_request_ignore   ! 70
    .long   loader_ignore           ! 71
    .long   loader_task8_ignore     ! 72
    .rept   3
    .long   loader_ignore           ! 73..75
    .endr
    .long   0                       ! 76
    .rept   4
    .long   loader_jump_ignore      ! 77..80
    .endr
    .fill   4,4,0                   ! 81..84
    .long   loader_ignore           ! 85
    .fill   3,4,0                   ! 86..88

! Entry, called from 0x1b42 in task 9 by a card load, or from disc-loader.s, with r0 the entry address
! and r1 the header. Fills each empty entry of the table from the ROM table at 0xf938, as the known
! cards' entries do, so ROM routines and services are reachable through the stubs. Uses r0 and r2..r4
! only.
    .balign 4
loader_load:
    mov.l   load_rom_table,r2
    mov     r1,r3
    add     #8,r3
    mov     #89,r4

loader_load_next:
    mov.l   @r3,r0
    tst     r0,r0
    bf      loader_load_kept
    mov.l   @r2,r0
    mov.l   r0,@r3

loader_load_kept:
    add     #4,r2
    add     #4,r3
    add     #-1,r4
    tst     r4,r4
    bf      loader_load_next
    rts
    nop

! Entry 34, called by task 8's activation through the stub 0xf812, after the MPEG state is cleared.
! Clears the record and counts the activation, then continues in the ROM table's entry 34, as the
! known cards do. It sets the MPEG state, the card bit that opens groups 9 and A among it, and returns.
loader_activate:
    mov.l   state_address,r1
    mov     #0,r0
    mov.l   r0,@r1
    mov.l   r0,@(4,r1)
    mov.l   r0,@(8,r1)
    mov.w   @(12,r1),r0
    add     #1,r0
    mov.w   r0,@(12,r1)
    mov.l   rom_activate,r0
    mov.l   @r0,r0
    jmp     @r0
    nop

! Entry 27, command AB, inside IRQ6 with r1 = CR1:CR2 and r2 = CR3:CR4. The IRQ6 exit writes r12
! and r13 to CR1..CR4 and posts a nonzero r11. PR returns to the IRQ6 handler through service 89 or
! entry 66, so nothing here calls.
loader_submit:
    mov.l   state_address,r8
    mov.b   @(7,r8),r0
    cmp/eq  #1,r0
    bt      loader_reject
    cmp/eq  #2,r0
    bt      loader_reject
! The operation from the CR1 low byte, then the partition from CR3's high byte.
    swap.w  r1,r0
    extu.b  r0,r0
    cmp/eq  #operation_load,r0
    bf      loader_reject
    mov     r2,r0
    shlr16  r0
    shlr8   r0
    mov     #24,r3
    cmp/hs  r3,r0
    bt      loader_reject
! Keep the load, set bit 0 of the work request and post it to task 9. Task 9 changes the work request
! only with interrupts masked, and IRQ6 cannot come between this read and write.
    mov.l   r2,@r8
    mov     r1,r0
    mov.w   r0,@(4,r8)
    mov     #1,r0
    mov.b   r0,@(7,r8)
    mov     #0,r0
    mov.l   r0,@(8,r8)
    mov.l   work_request_address,r3
    mov.b   @r3,r0
    or      #1,r0
    mov.b   r0,@r3
    mov.l   submit_message_word,r11

! The response of AB and AC: the state and the job ID in r12, the result in r13, then the status byte
! through service 89, which returns to the IRQ6 handler.
loader_respond:
    mov.l   state_address,r8
    mov.b   @(7,r8),r0
    extu.b  r0,r12
    shll16  r12
    mov.w   @(4,r8),r0
    extu.w  r0,r0
    or      r0,r12
    mov.l   @(8,r8),r13
    mov.l   status_byte_stub,r0
    jmp     @r0
    nop

! Entry 28, command AC, posts nothing.
loader_status:
    bra     loader_respond
    xor     r11,r11

! Entry 29, command AD: the version and the activations in r12, the identity in r13.
loader_identity:
    xor     r11,r11
    mov.l   state_address,r8
    mov.w   @(12,r8),r0
    extu.w  r0,r12
    mov.l   version_word,r0
    or      r0,r12
    mov.l   identity_word,r13
    mov.l   status_byte_stub,r0
    jmp     @r0
    nop

! Every rejected command: entry 66 answers status ff, and nothing is posted.
loader_reject:
    mov.l   reject_stub,r0
    jmp     @r0
    xor     r11,r11

! The fillers. Called with a return address, return.
loader_ignore:
    rts
    nop

! Jumped to from task 8's message dispatch, go to its wait.
loader_task8_ignore:
    mov.l   task8_wait_stub,r0
    jmp     @r0
    nop

! Called by task 9's card work loop for bit 1, 2 or 3 of the work request: clear all three, or the
! loop calls again. and.b is one instruction, so a submit inside IRQ6 cannot come between the read
! and the write and lose bit 0.
loader_request_ignore:
    stc     gbr,r2
    mov.l   work_request_address,r1
    ldc     r1,gbr
    mov     #0,r0
    and.b   #241,@(r0,gbr)
    ldc     r2,gbr
    rts
    nop

! Jumped to by the loop for bit 0, 1, 2 or 3 of the next request byte: clear all four, then the
! loop's recheck through entry 76. No interrupt handler sets bits in this byte.
loader_jump_ignore:
    mov.l   next_request_address,r1
    mov.b   @r1,r0
    and     #240,r0
    mov.b   r0,@r1
    mov.l   recheck_stub,r0
    jmp     @r0
    nop

! Entry 54, called by task 9's card work loop with PR 0xba6e while bit 0 of the work request is set.
! Each call is one pass of the load, the first its start. The record is read with interrupts masked, so
! that no submit or activation comes between reading it and acting on it.
loader_run:
    sts.l   pr,@-r15
    stc     sr,r3
    mov     r3,r0
    or      #240,r0
    ldc     r0,sr
    mov.l   state_address,r1
    mov.b   @(7,r1),r0
    cmp/eq  #1,r0
    bt      load_start
    cmp/eq  #2,r0
    bt      loader_running
! No load submitted or running: a request bit left from elsewhere. Clear it and return.
    mov.l   work_request_address,r2
    mov.b   @r2,r0
    and     #254,r0
    bra     loader_unmask_return
    mov.b   r0,@r2

loader_running:
    ldc     r3,sr
    bra     load_pass
    nop

! Masks interrupts, keeping the SR to restore in r3, and sets T when the load is still its
! activation's and its request still set: bit 0 of the work request, the record in state 2 and its
! activations those the load started in. Returns r1 the record and r2 the work request. Uses r0 and
! r6.
loader_owned:
    stc     sr,r3
    mov     r3,r0
    or      #240,r0
    ldc     r0,sr
    mov.l   state_address,r1
    mov.l   work_request_address,r2
    mov.b   @r2,r0
    tst     #1,r0
    bt      loader_owned_not
    mov.b   @(7,r1),r0
    cmp/eq  #2,r0
    bf      loader_owned_not
    mov.w   @(12,r1),r0
    mov     r0,r6
    mov.w   @(14,r1),r0
    rts
    cmp/eq  r0,r6

loader_owned_not:
    rts
    clrt

! A failed load, r4 the reason: the record takes it in the result's high byte with state 4, bit 0 is
! cleared and MPED written, all with interrupts masked and only while the load is its own. A stop or an
! activation before that ends the load with nothing published.
load_fail:
    shll16  r4
    shll8   r4
    bsr     loader_owned
    nop
    bf      loader_unmask_return
    mov.l   r4,@(8,r1)
    mov     #4,r0
    mov.b   r0,@(7,r1)
    mov.b   @r2,r0
    and     #254,r0
    mov.b   r0,@r2
    mov.l   interrupt_flags_address,r1
    mov     #8,r0
    shll8   r0
    mov.w   r0,@r1

loader_unmask_return:
    ldc     r3,sr

loader_return:
    lds.l   @r15+,pr
    rts
    nop

! The pass done: the next one comes with the loop's next call.
load_next:
    mov.l   job_address,r13
    mov.l   @(job_pass,r13),r0
    add     #1,r0
    bra     loader_return
    mov.l   r0,@(job_pass,r13)

! The load's start, with interrupts masked: the activations it runs in and state 2. Then its record.
load_start:
    mov.w   @(12,r1),r0
    mov.w   r0,@(14,r1)
    mov.l   @r1,r4
    mov     #2,r0
    mov.b   r0,@(7,r1)
    ldc     r3,sr
    mov.l   job_address,r13
    shlr16  r4
    shlr8   r4
    mov.l   r4,@(job_partition,r13)
    mov     #0,r0
    mov.l   r0,@(job_pass,r13)
    mov.l   r0,@(job_count,r13)
    mov     #-1,r0
    mov.l   r0,@(job_crc,r13)

! Each sector of the partition in turn: its slot under the sector lock, then its data by the mode byte
! at +15, as 61 reads it, 16 bytes into the slot for mode 1 and 24 for any other mode. Mode 2 form 2,
! submode bit 5 at +18, has none. A contended lock acquire resumes with PC and SR only, so nothing is
! kept in a register across it.
load_find:
    mov.l   sector_lock_service,r11
    trapa   #42
    mov.l   job_address,r13
    mov.l   @(job_partition,r13),r1
    mov.l   @(job_count,r13),r2
    mov.l   slot_at_stub,r0
    jsr     @r0
    nop
    mov.l   sector_lock_service,r11
    trapa   #39
    exts.b  r1,r0
    cmp/eq  #-1,r0
    bt      load_found
    mov.l   job_address,r13
    mov.l   @(job_count,r13),r0
    cmp/eq  #package_most,r0
    bt      load_no_sectors
    extu.b  r1,r1
    mov.l   slot_address_stub,r0
    jsr     @r0
    nop
    mov.b   @(15,r1),r0
    add     #16,r1
    cmp/eq  #1,r0
    bt      load_find_data
    cmp/eq  #2,r0
    bf      load_find_other
    mov.b   @(2,r1),r0
    tst     #32,r0
    bf      load_form2

load_find_other:
    add     #8,r1

load_find_data:
    mov.l   job_address,r13
    mov.l   @(job_count,r13),r0
    shll2   r0
    add     #job_data,r0
    mov.l   r1,@(r0,r13)
    mov.l   @(job_count,r13),r0
    add     #1,r0
    bra     load_find
    mov.l   r0,@(job_count,r13)

load_no_sectors:
    bra     load_fail
    mov     #1,r4

load_form2:
    bra     load_fail
    mov     #2,r4

load_bad_header:
    bra     load_fail
    mov     #3,r4

load_bounds:
    bra     load_fail
    mov     #4,r4

! The header, from r8 the first sector's data: a package's.
load_found:
    mov.l   job_address,r13
    mov.l   @(job_count,r13),r0
    tst     r0,r0
    bt      load_no_sectors
    mov.l   @(job_data,r13),r8
    mov.l   @r8,r0
    mov.l   package_magic,r1
    cmp/eq  r1,r0
    bf      load_bad_header
    mov.l   @(12,r8),r0
    tst     r0,r0
    bf      load_bad_header
! r9 the image's bytes: a multiple of 4, some code after the table, below the scratch, and with the
! package's header exactly the sectors put.
    mov.l   @(4,r8),r9
    mov     r9,r0
    tst     #3,r0
    bf      load_bounds
    mov.w   image_most,r1
    cmp/hi  r1,r9
    bt      load_bounds
    mov.w   image_least,r1
    cmp/hi  r1,r9
    bf      load_bounds
    mov.w   sector_round,r0
    add     r9,r0
    shlr8   r0
    shlr2   r0
    shlr    r0
    mov.l   @(job_count,r13),r2
    cmp/eq  r2,r0
    bf      load_bounds
    mov.l   r9,@(job_image,r13)
    mov.l   r9,@(job_left,r13)
    mov.l   @(8,r8),r0
    mov.l   r0,@(job_check,r13)
! The image's version, which 93 needs, and its load entry: even, after the table and within the image.
    add     #package_header,r8
    mov.b   @r8,r0
    tst     r0,r0
    bt      load_bounds
    mov.l   @(4,r8),r0
    tst     #1,r0
    bf      load_bounds
    mov.l   expansion_address,r2
    sub     r2,r0
    cmp/hs  r1,r0
    bf      load_bounds
    cmp/hs  r9,r0
    bt      load_bounds
    bra     load_next
    nop

image_most:
    .word   package_most * 2048 - package_header
image_least:
    .word   image_header
sector_round:
    .word   package_header + 2047

! Every later pass: pass n of the package's count checks the CRC of sector n - 1, and the pass after
! them installs the image.
load_pass:
    mov.l   job_address,r13
    mov.l   @(job_pass,r13),r0
    mov.l   @(job_count,r13),r1
    cmp/hi  r1,r0
    bf      load_check
    bra     load_install
    nop

! r8 the sector's data, r9 its bytes for the CRC: those after the package's header in the first, and
! up to what is left of the image. The sizes come from the record, as the first pass checked them.
load_check:
    mov     r0,r2
    add     #-1,r0
    shll2   r0
    add     #job_data,r0
    mov.l   @(r0,r13),r8
    mov.w   sector_bytes,r9
    mov     r2,r0
    cmp/eq  #1,r0
    bf      load_check_whole
    add     #package_header,r8
    add     #-package_header,r9

load_check_whole:
    mov.l   @(job_left,r13),r0
    cmp/hi  r0,r9
    bf      load_check_counted
    mov     r0,r9

load_check_counted:
    sub     r9,r0
    mov.l   r0,@(job_left,r13)
    mov.l   @(job_crc,r13),r10
    mov.l   crc_table_address,r11

! CRC-32, reflected, four bits at a time from the table.
load_crc_byte:
    tst     r9,r9
    bt      load_crc_sector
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
    bra     load_crc_byte
    add     #-1,r9

load_crc_sector:
    mov.l   r10,@(job_crc,r13)
    mov.l   @(job_pass,r13),r0
    mov.l   @(job_count,r13),r1
    cmp/eq  r1,r0
    bf      load_crc_more
    not     r10,r10
    mov.l   @(job_check,r13),r0
    cmp/eq  r10,r0
    bt      load_crc_more
    bra     load_fail
    mov     #6,r4

load_crc_more:
    bra     load_next
    nop

sector_bytes:
    .word   2048

! The install, while the load is its own. With interrupts masked: the card bit cleared, so that every
! MPEG command but 93 is rejected and the card's events only count, the version cleared, so that 93
! finds nothing loaded, and the work requests cleared, so that task 9's loop ends after this call.
load_install:
    bsr     loader_owned
    nop
    bf      load_install_not
    mov.l   card_flags_address,r4
    mov.b   @r4,r0
    and     #127,r0
    mov.b   r0,@r4
    mov.l   expansion_address,r4
    mov     #0,r0
    mov.b   r0,@r4
    mov.b   r0,@r2
    mov.b   r0,@(1,r2)
    mov.b   r0,@(2,r2)
    ldc     r3,sr
! The card's lines stopped, register by register as 93's stop does it: the card's line control, DMA
! channels 2 and 3 off, ITU0..2's capture interrupts and their flags, then their capture edges.
! Activation sets them all again.
    mov.l   card_registers_address,r2
    mov.w   r0,@(26,r2)
    stc     gbr,r6
    mov.l   chip_registers_address,r2
    ldc     r2,gbr
    mov     #111,r0
    and.b   #248,@(r0,gbr)
    mov     #127,r0
    and.b   #248,@(r0,gbr)
    mov     #6,r0
    and.b   #252,@(r0,gbr)
    mov     #16,r0
    and.b   #252,@(r0,gbr)
    mov     #26,r0
    and.b   #252,@(r0,gbr)
    mov     #7,r0
    and.b   #248,@(r0,gbr)
    mov     #17,r0
    and.b   #248,@(r0,gbr)
    mov     #27,r0
    and.b   #248,@(r0,gbr)
    mov     #0,r0
    mov.b   r0,@(5,gbr)
    mov.b   r0,@(15,gbr)
    mov.b   r0,@(25,gbr)
    ldc     r6,gbr
! The installer to the scratch, then on in it, with r13 the record.
    mov.l   install_address,r1
    mov.l   install_end_address,r2
    mov.l   scratch_install_address,r3

load_install_copy:
    mov.l   @r1+,r0
    mov.l   r0,@r3
    add     #4,r3
    cmp/hs  r2,r1
    bf      load_install_copy
    mov.l   job_address,r13
    mov.l   scratch_install_address,r0
    jmp     @r0
    nop

load_install_not:
    bra     loader_unmask_return
    nop

    .balign 4
load_rom_table:
    .long   0x0000f938
state_address:
    .long   loader_state
job_address:
    .long   scratch
rom_activate:
    .long   rom_entry_34
work_request_address:
    .long   work_request
next_request_address:
    .long   next_request
task8_wait_stub:
    .long   stub_task8_wait
recheck_stub:
    .long   stub_recheck
submit_message_word:
    .long   submit_message
status_byte_stub:
    .long   stub_status_byte
reject_stub:
    .long   stub_reject
interrupt_flags_address:
    .long   interrupt_flags
version_word:
    .long   loader_version << 16
identity_word:
    .long   0x444f5342
sector_lock_service:
    .long   sector_lock_task9
slot_at_stub:
    .long   stub_slot_at
slot_address_stub:
    .long   stub_slot_address
package_magic:
    .long   0x444f5358
expansion_address:
    .long   expansion
crc_table_address:
    .long   crc_table
card_flags_address:
    .long   card_flags
card_registers_address:
    .long   card_registers
chip_registers_address:
    .long   chip_registers
install_address:
    .long   install
install_end_address:
    .long   install_end
scratch_install_address:
    .long   scratch_install

! CRC-32's reflected polynomial 0xedb88320 applied to each four-bit value.
crc_table:
    .long   0x00000000, 0x1db71064, 0x3b6e20c8, 0x26d930ac, 0x76dc4190, 0x6b6b51f4, 0x4db26158, 0x5005713c
    .long   0xedb88320, 0xf00f9344, 0xd6d6a3e8, 0xcb61b38c, 0x9b64c2b0, 0x86d3d2d4, 0xa00ae278, 0xbdbdf21c

! The installer, run at scratch_install with its literals, so it names no address of its own. r13 is
! the record. The image is copied over the loader sector by sector, its first longword last, as that
! holds the version 93 looks for. Then its load entry is called as the expansion loader calls a card's,
! r0 its address and r1 the header, and MPED ends the load. The return is to task 9's card work loop.
    .balign 4
install:
    mov.l   install_expansion,r11
    mov     r13,r12
    add     #job_data,r12
    mov.l   @(job_image,r13),r9
    mov     #package_header,r3

install_sector:
    tst     r9,r9
    bt      install_done
    mov.l   @r12+,r8
    mov.w   install_sector_bytes,r1
    sub     r3,r1
    add     r3,r8
    cmp/hi  r9,r1
    bf      install_counted
    mov     r9,r1

install_counted:
    sub     r1,r9
    shlr2   r1
! In the first sector, past the image's first longword, kept in r10.
    tst     r3,r3
    bt      install_long
    mov.l   @r8+,r10
    add     #4,r11
    add     #-1,r1
    mov     #0,r3

install_long:
    mov.l   @r8+,r0
    mov.l   r0,@r11
    add     #4,r11
    add     #-1,r1
    tst     r1,r1
    bf      install_long
    bra     install_sector
    nop

install_done:
    mov.l   install_expansion,r1
    mov.l   r10,@r1
    mov.l   @(4,r1),r0
    jsr     @r0
    nop
    mov.l   install_flags,r1
    mov     #8,r0
    shll8   r0
    mov.w   r0,@r1
    lds.l   @r15+,pr
    rts
    nop

install_sector_bytes:
    .word   2048
    .balign 4
install_expansion:
    .long   expansion
install_flags:
    .long   interrupt_flags
    .global install_end
install_end:

! The record: +0 AB's argument, +4 the job ID, +7 the state, +8 the result, +12 the activations since
! the load, +14 the activations when the extension's load started.
    .balign 4
loader_state:
    .long   0
    .word   0
    .byte   0
    .byte   0
    .long   0
    .word   0
    .word   0

! The encoder takes whole eight-byte blocks.
    .balign 8
    .global loader_end
loader_end:
