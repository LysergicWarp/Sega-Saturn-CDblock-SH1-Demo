# Adding the SH-1 to a game

The extension turns the CD block's SH-1 into a job runner. The game uploads a module, which is SH-1
code of its own, and sends it jobs. A game needs three things:

| Piece | What it is | Where it goes |
| --- | --- | --- |
| The extension, `ASH1EXT.BIN` | The job runner. | A file on the disc that the disc's header points to |
| A module's package | Your SH-1 code | In the program, or a file on the disc |
| The client, `sh1-client.c` and `.h` | The SH-2's side of the commands | In the program |

No MPEG card is needed. The console's drive has to pass the CD block's own disc check, which a
burned disc does on MODE and Fenrir.

The examples use libyaul 0.3.1 and a game in a folder `game/` beside this repository:

```text
game/
  Makefile
  main.c
  sh1/sum-module.s, sum-module.ld    the module's source
  assets/sum-package.bin             the module's package
  cd/ASH1EXT.BIN                     the extension
```

## Build the extension

There are three versions. Pick one folder of `src/card-firmwares/`:

| Folder | Version |
| --- | --- |
| `card-firmware-asm` | The standard one. |
| `card-firmware-bus-asm` | Experimental. Runs any module up to twice as fast, with no change to the module. |
| `card-firmware-onchip-asm` | Experimental. Lets a module run one loop of up to 140 bytes from the SH-1's on-chip RAM, about twice as fast. |

All three are expected to work with every known CD-block firmware: CDB104, CDB105, CDB106 and
YGR022.

The experimental ones are unstable. Read [what they risk](../README.md#experimental-faster-extensions) before a game ships with one.

Run these from the repository's top folder, with the folder in place of `FOLDER`. `IMAGE` stands for
the libyaul image that `build.py` pins,
`ijacquez/yaul@sha256:b6d272204767cd0a734139dd3a2ab298ef5912fb7b7224b78e6d9fac1a7825a6`.

```sh
docker run --rm -v "${PWD}:/work" -w /work/src/card-firmwares/FOLDER IMAGE make build/card-firmware.bin
docker run --rm -v "${PWD}:/work" -w /work/src/disc-extensions/firmware-boot-asm IMAGE make -B FIRMWARE=../../card-firmwares/FOLDER/build
python tools/payload.py encode src/disc-extensions/firmware-boot-asm/build/firmware-boot.bin ../game/cd/ASH1EXT.BIN
```

The game's code is the same with all three.

## Write a module

The extension calls the module's entry again and again until it says the job is done. Each call is
one pass: a short step, so that the drive's work goes on in between.

This one adds up the longwords of the sectors in a partition of the CD buffer, a sector a pass. Save
it as `sum-module.s`:

```asm
! Adds up the longwords of a partition's sectors. The argument's high byte is the partition, and the
! result is the sum.

    .text
    .global module_start
module_start:
    .long   0x444f534d                      ! "DOSM"
    .word   0
    .word   (imports_end - module_imports) / 4
    .long   module_end - module_start       ! the image's bytes
    .long   0                               ! bytes of zeroed RAM after the image
    .long   4                               ! stack bytes used, up to 32
    .long   module_entry
    .long   module_imports
    .long   0

! A pass: r4 its number from 0, r5 the job's argument, r6 the address of the job's result. Returns
! r0 0 for another pass, 1 for done, 2 for failed.
module_entry:
    sts.l   pr,@-r15
    mov     r4,r10
    mov     r5,r9
    mov     r6,r8
    tst     r4,r4
    bf      sum_sector
! The job's first pass.
    mov     #0,r0
    mov.l   r0,@r8

! The sector at this pass's position. None left ends the job.
sum_sector:
    mov     r9,r4
    shlr16  r4
    shlr8   r4
    mov     #24,r0
    cmp/hs  r0,r4
    bt      sum_failed
    mov.l   slot_at,r0
    jsr     @r0
    mov     r10,r5
    cmp/pz  r0
    bf      sum_done
    mov.l   sector_data,r1
    jsr     @r1
    mov     r0,r4
    tst     r0,r0
    bt      sum_failed
    mov     r0,r4
    mov.w   sector_longwords,r5
    mov.l   loop_at,r1
    jsr     @r1
    mov.l   @r8,r0
    mov.l   r0,@r8
    bra     sum_return
    mov     #0,r0

sum_done:
    bra     sum_return
    mov     #1,r0

sum_failed:
    mov     #2,r0

sum_return:
    lds.l   @r15+,pr
    rts
    nop

! Adds r5 longwords from r4 to r0.
    .balign 4
sum_loop:
    mov.l   @r4+,r1
    add     r1,r0
    add     #-1,r5
    tst     r5,r5
    bf      sum_loop
    rts
    nop
    .balign 4
sum_loop_end:

sector_longwords:
    .word   512
    .balign 4
loop_at:
    .long   sum_loop

! The services used, by number. The load puts their addresses here.
module_imports:
slot_at:
    .long   1
sector_data:
    .long   2
imports_end:

    .long   0                               ! the CRC, which package.py writes
    .global module_end
module_end:
```

And as `sum-module.ld`:

```ld
ENTRY(module_start)
SECTIONS
{
    .text 0x0907c000 : { *(.text) }
    /DISCARD/ : { *(.data) *(.bss) *(.comment) }
}
ASSERT(module_end <= 0x09080000, "module image exceeds the module slot")
```

- A module and its zeroed RAM fit in 16 KB.
- It may change any register but r14, r15 and GBR, and leaves SR as it found it.
- What must last from pass to pass goes in RAM. Here that is the result itself.
- There are five services: find a sector, get its data, take a free sector, file it in a partition,
  and give it back. `src/card-firmwares/card-firmware-asm/card-firmware.s` describes them, under
  "Services", and the rest of what a module may rely on.
- `src/modules-asm/transform-module.s` is an example that writes sectors too, with notes on SH-1
  assembly.

### Run the loop on-chip

`card-firmware-onchip-asm` has a sixth service, which copies a routine into the SH-1's on-chip RAM
and gives its address there. The module above needs two changes to use it.

The service, after `sector_data` in the imports:

```asm
on_chip:
    .long   6
```

The copy, at the end of the job's first pass, before `sum_sector`:

```asm
    mov.l   loop_from,r4
    mov.l   loop_bytes,r5
    mov.l   on_chip,r0
    jsr     @r0
    nop
    tst     r0,r0
    bt      sum_sector                      ! it did not fit: the loop runs where it is
    mov     r0,r1
    mova    loop_at,r0
    bra     sum_sector
    mov.l   r1,@r0
    .balign 4
loop_from:
    .long   sum_loop
loop_bytes:
    .long   sum_loop_end - sum_loop
```

- The routine is up to 140 bytes, a multiple of 4. It runs from another address than it was built
  for, so it may only jump within itself by relative branches.
- There is one place for it, so a second copy replaces the first.
- The other two versions have no sixth service, and refuse to load a module that asks for it.

## Build the module

The libyaul image builds SH-1 code too. Run these from this repository's top folder, as for the
extension:

```sh
docker run --rm -v "${PWD}:/work" -v "${PWD}/../game:/game" -w /game/sh1 IMAGE make -f /work/src/modules-asm/Makefile build/sum-module.bin
python tools/package.py ../game/sh1/build/sum-module.bin ../game/assets/sum-package.bin
```

- The first assembles `sum-module.s` and links it with `sum-module.ld`. The second turns the result
  into the package, with the CRC that the load checks.
- For a module of your own, name its files `NAME-module.s` and `NAME-module.ld`, and put `NAME` for
  `sum` in both commands.
- The assembler refuses instructions that only the SH-2 has, such as `dt` and `bf/s`.
- Build the package before the game, which carries it as an asset.

With the SH toolchain installed, these do the same as the first command, in the module's folder:

```sh
sh2eb-elf-as --big --isa=sh -o sum-module.o sum-module.s
sh2eb-elf-ld --no-relax -T sum-module.ld -o sum-module.elf sum-module.o
sh2eb-elf-objcopy -O binary sum-module.elf sum-module.bin
```

## Link the client

Copy `src/sh1-client/sh1-client.c` and `sh1-client.h` into the game, and add the client and the
package to its Makefile:

```make
BUILTIN_ASSETS= \
	assets/sum-package.bin;asset_module

SH_SRCS:= \
	main.c \
	sh1-client.c
```

With another SDK, replace the `cpu_dmac_*` and `cpu_cache_area_purge` calls in `sh1-client.c` with
its own.

## Put the extension on the disc

The extension is an ordinary file. What makes the console run it are two fields in the disc's
header, in the image's first sector:

| Offset | Value, big-endian longword |
| --- | --- |
| `0xf8` | The file's frame address: its sector in the image plus 150 |
| `0xfc` | The file's length in bytes |

libyaul leaves both at 0. This script fills them in. Save it as `point-extension.py`:

```python
import struct
import sys

path, name = sys.argv[1], sys.argv[2].encode()

with open(path, 'r+b') as image:
    if image.read(16) != b'SEGA SEGASATURN ':
        sys.exit('no Saturn header: not a 2048-byte image')
    image.seek(16 * 2048 + 156)
    root = image.read(34)
    image.seek(struct.unpack_from('<I', root, 2)[0] * 2048)
    files = image.read(struct.unpack_from('<I', root, 10)[0])
    at = 0
    while at < len(files):
        length = files[at]
        if length == 0:     # no more in this sector
            at = (at // 2048 + 1) * 2048
            continue
        if files[at + 33:at + 33 + files[at + 32]].split(b';')[0] == name:
            break
        at += length
    else:
        sys.exit(f'{sys.argv[2]} is not in the root directory')
    sector, = struct.unpack_from('<I', files, at + 2)
    size, = struct.unpack_from('<I', files, at + 10)
    image.seek(0xF8)
    image.write(struct.pack('>II', sector + 150, size))
    print(f'{sys.argv[2]}: frame address {sector + 150}, {size} bytes')
```

Run it each time the image is built:

```sh
python point-extension.py game.iso ASH1EXT.BIN
```

For the disc to boot on an ODE:

- Keep the file near the front, ahead of anything large. A disc with it at frame address 1850,
  behind a 3.2 MB file, stopped at a black screen on a console with MODE. Discs with it up to 1470
  boot. The cause is unknown.
- libyaul's image tool writes files in name order, and the program, `A.BIN`, has to stay first. The
  name `ASH1EXT.BIN` puts the extension soon after it. A folder's files go where the folder's name
  sorts, so no large folder should sort before it either. The script prints the frame address.
- Keep it in the first track, a data track in mode 1. Audio tracks can follow.
- Fill in the header before the image is turned into a 2352-byte format. Sectors there carry error
  codes that a later edit would break.

## Start the SH-1

The CD block runs the extension each time it accepts the disc. An ODE's menu may start a game
without that check, so the game asks for it itself.

```c
#include <yaul.h>

#include <string.h>

#include "sh1-client.h"

#define CD_HIRQ (*(volatile uint16_t *)0x25890008UL)
#define HIRQ_EFLS 0x0200

/* The CD block revision that command 01 reports once the extension has run. */
#define EXTENSION_REVISION 0xB0

/* Past the 20 s the CD block gives a disc check. */
#define CHECK_FRAMES 1500

static void
frame_wait(void)
{
        vdp2_sync();
        vdp2_sync_wait();
}

/* E0 checks the disc, which runs its extension. */
static bool
extension_run(void)
{
        CD_HIRQ = (uint16_t)~HIRQ_EFLS;

        if (!sh1_command(0xE000, 0x0000, 0x0000, 0x0000, 0) ||
            ((sh1_answer[0] >> 8) == SH1_STATUS_REJECT)) {
                return false;
        }

        for (uint32_t i = 0; i < CHECK_FRAMES; i++) {
                if ((CD_HIRQ & HIRQ_EFLS) != 0) {
                        return sh1_command(0x0100, 0x0000, 0x0000, 0x0000, 0) &&
                            ((sh1_answer[3] & 0xFF) == EXTENSION_REVISION);
                }

                frame_wait();
        }

        return false;
}

/* True once the SH-1 takes jobs. */
static bool
sh1_start(void)
{
        uint16_t activations;

        /* Still up from before, as after a restart of the program alone */
        if (!sh1_identity(&activations)) {
                if (!extension_run() || !sh1_card_on() || !sh1_identity(&activations)) {
                        return false;
                }
        }

        return sh1_reset_selector();
}
```

Call it once, after `cd_block_init()` and before the game reads any file:

```text
cd_block_init();
frame_wait();
const bool sh1_up = sh1_start();
```

- Leave the frame between the two. Without it the CD block can stop answering, and a second try
  fails too.
- `sh1_start()` empties every partition of the CD buffer.
- When it is false, the game runs the same work on the SH-2s, or tells the player.
- Never call `sh1_card_load()` on a disc without the card. It checks the empty slot, fails and
  removes the extension.

## Load the module

The package goes to the SH-1 in whole sectors, and the load gives the handle that jobs are sent to.

```c
#define PACKAGE_SECTORS 1

/* Partition 0 is left to the game's file reads. */
#define PACKAGE_PARTITION 1

extern const uint8_t asset_module[];
extern const uint8_t asset_module_end[];

static uint8_t package[PACKAGE_SECTORS * SH1_SECTOR_BYTES] __aligned(16);
static uint16_t job_id;

static bool
module_load(const uint8_t *start, const uint8_t *end, uint8_t *handle)
{
        const uint32_t bytes = (uint32_t)(end - start);
        sh1_job_t job;

        if (bytes > sizeof(package)) {
                return false;
        }

        memset(package, 0, sizeof(package));
        memcpy(package, start, bytes);

        const uint16_t sectors = (uint16_t)((bytes + SH1_SECTOR_BYTES - 1) / SH1_SECTOR_BYTES);

        if (!sh1_module_load(PACKAGE_PARTITION, package, sectors, ++job_id, &job)) {
                return false;
        }

        *handle = (uint8_t)job.result;

        return true;
}
```

- One module is installed at a time. Loading another replaces it, and the old handle is rejected.
- One module can do several kinds of job, told apart by the argument.
- A package takes up to 8 sectors. Raise `PACKAGE_SECTORS` to match yours.

## Run a job

A job is a handle, an ID of your choice and a 32-bit argument, and it ends with a 32-bit result.
What the last two mean is up to the module.

This puts the data in a partition, runs the job and waits for it:

```c
#define INPUT 1

/* data is 4-byte aligned. */
static bool
sum_job(uint8_t handle, const void *data, uint16_t sectors, uint32_t *sum)
{
        sh1_job_t job;

        if (!sh1_put(INPUT, sectors, data) ||
            !sh1_submit(handle, ++job_id, (uint32_t)INPUT << 24) || !sh1_wait(job_id, &job)) {
                return false;
        }

        *sum = job.result;

        return sh1_delete(INPUT, 0, 0xFFFF) && (job.state == SH1_JOB_DONE);
}
```

A game would rather not wait. It submits the job, goes on with the frame, and asks once a frame
whether it has ended:

```c
/* True when the job submitted last has ended, with its state and result in job. */
static bool
job_ended(sh1_job_t *job)
{
        return sh1_status(job) &&
            ((job->state == SH1_JOB_DONE) || (job->state == SH1_JOB_FAILED));
}
```

- A module that writes sectors leaves them in a partition, and `sh1_get()` reads them from there.
- Input can come straight from the disc: `sh1_read()` files sectors into a partition without
  passing them through the SH-2.
- Give each job some frames of work. With one look a frame, the SH-1 sits idle from a job's end to
  the next submit.
- One job runs at a time. A second submit is rejected until the first has ended.
- The drive keeps reading while a job runs.
- Leave a job's partitions alone until it has ended.

## Share the CD block with the game

The client and the game's own CD library use the same registers, so they take turns.

- Send every CD-block command from the master SH-2's main program, none from an interrupt handler
  or the slave.
- Leave partition 0 and filter 0 to libyaul. Its file reads empty partition 0 first.
- Call `cd_block_init()` only once. It empties every partition.
- Do not send commands in a loop without a pause. Each one interrupts the SH-1, and with the next
  one already waiting the SH-1 does not serve the drive, so no sector arrives. Wait for a `HIRQ`
  flag, as `sh1_read()` and `sh1_wait()` do, or ask once a frame.
- Finish a transfer before the next command. `sh1_put()` and `sh1_get()` do, and
  `sh1_put_start()` and `sh1_get_start()` need `sh1_transfer_end()`.
- While a job runs beside file reads, ask with `sh1_status()`. A library can clear the flag that
  `sh1_wait()` waits for, which then takes some seconds to give up and look.
- The buffer holds 200 sectors for both. A stream that fills it leaves a job no room for output.
- A new disc check removes the module, as does a CD-block reset. Start the SH-1 and load the module
  again after either.

## When it does not come up

Run the disc in the emulator first, without a card ROM:

```sh
python launch.py --bios bios.bin --cd-block cdb105.bin --disc ../game/game.cue
```

| What happens | Where to look |
| --- | --- |
| A black screen after the logo, on an ODE only | The extension sits too far into the disc. Move it ahead of large files. |
| `extension_run()` is false, and `E1` gives a CR2 low byte other than 4 | The drive did not pass the disc check. |
| `extension_run()` is false, and `E1` gives 4 | The header does not point at the file. Run `point-extension.py` after the last image build. |
| `sh1_module_load()` is false, and the job failed | The result's high byte is the reason, listed under "Loading" in `src/card-firmwares/card-firmware-asm/card-firmware.s`. 5 is a service this version of the extension does not have. |
| `sh1_submit()` is false | The handle is from before another load, a job is still out, or the module is gone after a disc check. |

`E1` is `sh1_command(0xE100, 0x0000, 0x0000, 0x0000, 0)`, and its answer's CR2 is `sh1_answer[1]`.
