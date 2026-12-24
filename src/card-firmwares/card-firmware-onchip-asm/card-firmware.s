! Experimental, not stable: ../card-firmware-asm/card-firmware.s with a sixth service, which copies
! a module's routine into the SH-1's on-chip RAM. An instruction there costs 1 cycle, 2 in the
! module slot, and the CD buffer's DRAM keeps its row open on the routine's data.
!
! The contract is that file's, with one more service:
! - 6 on_chip, r4 a routine's address and r5 its bytes, both multiples of 4: the address of the
!   routine's on-chip copy, or 0 with nothing copied when it is over 140 bytes or not aligned.
!
! Notes for a module that uses it:
! - The routine must run at any address: relative branches, and no address of its own in a literal.
!   A literal pool copied with it works.
! - There is one place, so a second copy replaces the first. The copy lasts from pass to pass, and
!   each job makes its own in pass 0.
! - ../card-firmware-asm/ has no service 6, so a load there fails with reason 5.
!
! The place is 0x0f0007b4..0x0f00083f, 140 bytes that the ROM does not appear to use, in any of its
! four known revisions: CDB104, CDB105, CDB106 and YGR022. If it does use them, the CD block can
! crash.

    .equ    onchip_service, 1
    .include "../card-firmware-asm/card-firmware.s"
