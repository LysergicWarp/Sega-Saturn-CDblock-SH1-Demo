! Experimental, not stable: ../card-firmware-asm/card-firmware.s with the CD buffer's DRAM on a
! shorter cycle. Modules run from that DRAM, so every module runs faster, unchanged.
!
! The contract is that file's. The activation (93) also writes two bus registers:
! - DCR 0x5d00 for the ROM's 0x7500: 1 state of RAS precharge for 2, and CAS high for 35% of a short
!   pitch state for 50%.
! - WCR1 0xfdfd for the ROM's 0xffff: short pitch, a 1-state column cycle for 2, for reads and
!   writes.
! - WCR2 is left alone, so the ROM's DMA transfers keep their cycle.
!
! The ROM's own accesses to the DRAM take the short cycle too, and it stays, through 93's stop as
! well, until the ROM's startup runs again.
!
! The DRAM must give a read's data 55 ns after RAS falls, where the ROM's setting leaves 105 (SH7034
! hardware manual, Table 20.6). Whether every board's does is unknown. On one that does not, results
! are wrong or the CD block stops answering.

    .equ    bus_short, 1
    .include "../card-firmware-asm/card-firmware.s"
