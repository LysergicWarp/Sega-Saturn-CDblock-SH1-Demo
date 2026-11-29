/*
 * CD-block ROM dump, with the card firmware off the disc, for a console with no MPEG card. Two jobs
 * of the ROM module (src/modules-asm/rom-module.s) run on the CD block's SH-1:
 *
 * - CRC: the CRC-32 of the CD-block firmware's ROM, 64 KB. Line 1 shows it, line 2 the known dump
 *   it matches, or none for a ROM none of them has.
 * - Copy: the ROM filed into the CD buffer, 32 sectors of 2048 bytes, then taken through the data
 *   port into rom_copy in the master's work RAM. The first 40 bytes follow line 2, and a line gives
 *   the copy's address with its own CRC-32 checked against the SH-1's.
 *
 * rom_copy then holds the whole firmware for whatever storage a console has.
 *
 * The SH-1 comes up as in tests/disc-sh1-timing: this disc's header names
 * src/disc-extensions/firmware-boot-asm as its disc extension, E0 runs it, then 93, AD, and the
 * ROM module uploaded. The last lines show E1's result, 01's CD block revision, hardware flag and
 * version number, and the step that failed, if one did.
 */

#include <yaul.h>

#include <string.h>

#include <sh1-client.h>

/* The CD block's interrupt flags register, for E0's end, EFLS. */
#define CD_HIRQ (*(volatile uint16_t *)0x25890008UL)
#define HIRQ_EFLS 0x0200

/* Frames E0 may take, past the firmware's own 20 s limit on the disc check. */
#define AUTH_FRAMES 1500

/* The CD block revision the disc extension sets, its byte +0x44. */
#define EXTENSION_REVISION 0xB0

/* The partition the module's package is put through, and the most sectors a package takes. */
#define PACKAGE_PARTITION 1
#define PACKAGE_SECTORS_MOST 1

/* The ROM module's operations, in its argument's bits 31..24, and the copy's filter in bits 7..0.
 * 48 connects filter 2 to partition 2. */
#define OP_CRC 0x00000000UL
#define OP_COPY 0x01000000UL
#define COPY_FILTER 2
#define COPY_PARTITION 2

/* The ROM's bytes and sectors, and the sectors one 63 takes. */
#define ROM_BYTES 65536
#define ROM_SECTORS (ROM_BYTES / SH1_SECTOR_BYTES)
#define TAKE_MOST 8

/* The bytes shown from the copy's start, and per row. */
#define SHOWN_BYTES 40
#define ROW_BYTES 8

/* The screen's rows. */
#define ROW_CRC 2
#define ROW_MATCH 3
#define ROW_BYTES_FIRST 5
#define ROW_COPY 11
#define ROW_SH1 13
#define ROW_STATUS 14

/* The known dumps' CRC-32s. */
static const struct {
        uint32_t crc;
        const char *name;
} known[] = {
        { 0x246F7697UL, "CDB104" },
        { 0x2A2CED5CUL, "CDB105" },
        { 0x3681D3B0UL, "CDB106" },
        { 0x1C8B9F38UL, "YGR022" }
};

/* CRC-32's reflected polynomial 0xedb88320 applied to each four-bit value. */
static const uint32_t crc_table[16] = {
        0x00000000UL, 0x1DB71064UL, 0x3B6E20C8UL, 0x26D930ACUL,
        0x76DC4190UL, 0x6B6B51F4UL, 0x4DB26158UL, 0x5005713CUL,
        0xEDB88320UL, 0xF00F9344UL, 0xD6D6A3E8UL, 0xCB61B38CUL,
        0x9B64C2B0UL, 0x86D3D2D4UL, 0xA00AE278UL, 0xBDBDF21CUL
};

/* The ROM module's package. */
extern const uint8_t asset_rom[];
extern const uint8_t asset_rom_end[];

/* The package is put into the CD block in whole sectors, so its copy is padded to them. */
static uint8_t package[PACKAGE_SECTORS_MOST * SH1_SECTOR_BYTES] __aligned(16);

/* The firmware's copy. */
static uint8_t rom_copy[ROM_BYTES] __aligned(16);

/* The module's handle, and the ID of the SH-1's last job. */
static uint8_t rom_handle;
static uint16_t job_id;

/* Ends a frame: the text written so far goes to VDP2 at the next vertical blank. Interrupts are
 * masked across the flush: a vertical blank inside it would leave it unmarked, and libyaul drops
 * every flush after that. */
static void
frame_end(void)
{
        const uint32_t mask = cpu_intc_mask_get();

        cpu_intc_mask_set(15);
        dbgio_flush();
        cpu_intc_mask_set(mask);

        vdp2_sync();
        vdp2_sync_wait();
}

/* CRC-32 as zlib computes it, four bits at a time. */
static uint32_t
crc32(const uint8_t *data, uint32_t bytes)
{
        uint32_t crc = 0xFFFFFFFFUL;

        for (uint32_t i = 0; i < bytes; i++) {
                crc ^= data[i];
                crc = (crc >> 4) ^ crc_table[crc & 15];
                crc = (crc >> 4) ^ crc_table[crc & 15];
        }

        return ~crc;
}

/* E0 subcode 0 on partition 0, as the BIOS sends it, then its end, EFLS, a frame at a time. */
static bool
authenticate(void)
{
        CD_HIRQ = (uint16_t)~HIRQ_EFLS;

        if (!sh1_command(0xE000, 0x0000, 0x0000, 0x0000, 0) ||
            ((sh1_answer[0] >> 8) == SH1_STATUS_REJECT)) {
                return false;
        }

        for (uint32_t i = 0; i < AUTH_FRAMES; i++) {
                if ((CD_HIRQ & HIRQ_EFLS) != 0) {
                        return true;
                }

                frame_end();
        }

        return false;
}

/*
 * The SH-1 up from the disc: E0, E1's result and 01's revision, hardware flag and version number,
 * then 93, AD, the selector reset and the ROM module's load. NULL once the module is installed,
 * its handle in rom_handle, or the step that failed.
 */
static const char *
sh1_start(void)
{
        uint8_t result = 0xFF;
        uint8_t revision = 0xFF;
        uint8_t flag = 0xFF;
        uint8_t version = 0xFF;
        const char *failed = NULL;

        dbgio_printf("\x1b[%u;2HE0, disc check\n", ROW_STATUS);
        frame_end();

        if (!authenticate()) {
                failed = "E0";
        }

        if (sh1_command(0xE100, 0x0000, 0x0000, 0x0000, 0) &&
            ((sh1_answer[0] >> 8) != SH1_STATUS_REJECT)) {
                result = sh1_answer[1] & 0xFF;
        }

        if (sh1_command(0x0100, 0x0000, 0x0000, 0x0000, 0) &&
            ((sh1_answer[0] >> 8) != SH1_STATUS_REJECT)) {
                flag = sh1_answer[1] >> 8;
                version = sh1_answer[1] & 0xFF;
                revision = sh1_answer[3] & 0xFF;
        }

        dbgio_printf("\x1b[%u;2HE1 %02X rev %02X hw %02X ver %02X\n", ROW_SH1, result, revision,
            flag, version);

        if ((failed == NULL) && (revision != EXTENSION_REVISION)) {
                failed = "no extension";
        } else if ((failed == NULL) && ((flag & 0x02) == 0)) {
                failed = "no card bit";
        }

        uint16_t activations;
        sh1_job_t job;

        if ((failed == NULL) && !sh1_card_on()) {
                failed = "93";
        } else if ((failed == NULL) && !sh1_identity(&activations)) {
                failed = "AD";
        } else if ((failed == NULL) && !sh1_reset_selector()) {
                failed = "48";
        }

        if (failed == NULL) {
                const uint32_t bytes = (uint32_t)(asset_rom_end - asset_rom);
                const uint16_t sectors =
                    (uint16_t)((bytes + SH1_SECTOR_BYTES - 1) / SH1_SECTOR_BYTES);

                if ((bytes == 0) || (bytes > sizeof(package))) {
                        failed = "package";
                } else {
                        memcpy(package, asset_rom, bytes);

                        if (!sh1_module_load(PACKAGE_PARTITION, package, sectors, ++job_id,
                                &job) || (job.state != SH1_JOB_DONE)) {
                                failed = "module load";
                        } else {
                                rom_handle = (uint8_t)job.result;
                        }
                }
        }

        return failed;
}

/* One job of the ROM module: its result into *value. False when the job fails or never ends. */
static bool
job_run(uint32_t argument, uint32_t *value)
{
        sh1_job_t job;

        if (!sh1_submit(rom_handle, ++job_id, argument) || !sh1_wait(job_id, &job) ||
            (job.state != SH1_JOB_DONE)) {
                return false;
        }

        *value = job.result;

        return true;
}

/* The CRC job: lines 1 and 2. True with the CRC in *crc. */
static bool
crc_show(uint32_t *crc)
{
        if (!job_run(OP_CRC, crc)) {
                dbgio_printf("\x1b[%u;2HCRC-32 --------\n", ROW_CRC);
                dbgio_printf("\x1b[%u;2HMatches: --, CRC job failed\n", ROW_MATCH);
                frame_end();
                return false;
        }

        const char *name = "none";

        for (uint32_t i = 0; i < (sizeof(known) / sizeof(known[0])); i++) {
                if (known[i].crc == *crc) {
                        name = known[i].name;
                }
        }

        dbgio_printf("\x1b[%u;2HCRC-32 %08lX\n", ROW_CRC, (unsigned long)*crc);
        dbgio_printf("\x1b[%u;2HMatches: %s\n", ROW_MATCH, name);
        frame_end();

        return true;
}

/* The copy job, then its 32 sectors taken into rom_copy. NULL when all arrived, or the step that
 * failed. */
static const char *
copy_take(void)
{
        uint32_t filed = 0;

        if (!job_run(OP_COPY | COPY_FILTER, &filed) || (filed != ROM_SECTORS)) {
                return "copy job";
        }

        uint16_t count = 0;

        if (!sh1_sectors(COPY_PARTITION, &count) || (count != ROM_SECTORS)) {
                return "copy sectors";
        }

        for (uint32_t sector = 0; sector < ROM_SECTORS; sector += TAKE_MOST) {
                if (!sh1_get_start(COPY_PARTITION, 0, TAKE_MOST,
                        &rom_copy[sector * SH1_SECTOR_BYTES], true) || !sh1_transfer_end()) {
                        return "copy transfer";
                }
        }

        return NULL;
}

/* The copy's first bytes, its address and its CRC against the SH-1's. */
static void
copy_show(bool crc_ok, uint32_t crc)
{
        for (uint32_t offset = 0; offset < SHOWN_BYTES; offset += ROW_BYTES) {
                const uint8_t *const b = &rom_copy[offset];

                dbgio_printf("\x1b[%lu;2H%04lX %02X %02X %02X %02X %02X %02X %02X %02X\n",
                    (unsigned long)(ROW_BYTES_FIRST + (offset / ROW_BYTES)),
                    (unsigned long)offset, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]);
        }

        const uint32_t copy_crc = crc32(rom_copy, ROM_BYTES);
        char check[24];

        if (!crc_ok) {
                snprintf(check, sizeof(check), "CRC %08lX", (unsigned long)copy_crc);
        } else if (copy_crc == crc) {
                strcpy(check, "CRC ok");
        } else {
                snprintf(check, sizeof(check), "CRC %08lX BAD", (unsigned long)copy_crc);
        }

        dbgio_printf("\x1b[%u;2HCopy %08lX 64 KB, %s\n", ROW_COPY,
            (unsigned long)(uintptr_t)rom_copy, check);
        frame_end();
}

int
main(void)
{
        dbgio_init();
        dbgio_dev_default_init(DBGIO_DEV_VDP2_ASYNC);
        dbgio_dev_font_load();

        /* libyaul's cd_block_init() restarts the CD block, so it goes before the SH-1 start */
        cd_block_init();

        const char *failed = sh1_start();
        uint32_t crc = 0;
        bool crc_ok = false;

        if (failed == NULL) {
                crc_ok = crc_show(&crc);
                failed = copy_take();
        }

        if (failed == NULL) {
                copy_show(crc_ok, crc);
        }

        dbgio_printf("\x1b[%u;2H%-38s\n", ROW_STATUS, "");
        dbgio_printf("\x1b[%u;2H%s%s\n", ROW_STATUS, (failed == NULL) ? "Done." : "Failed: ",
            (failed == NULL) ? "" : failed);
        frame_end();

        while (true) {
        }

        return 0;
}

void
user_init(void)
{
        vdp2_tvmd_display_res_set(VDP2_TVMD_INTERLACE_NONE, VDP2_TVMD_HORZ_NORMAL_A,
            VDP2_TVMD_VERT_224);

        vdp2_scrn_back_color_set(VDP2_VRAM_ADDR(3, 0x01FFFE),
            RGB1555(1, 0, 0, 7));

        vdp2_tvmd_display_set();
}
