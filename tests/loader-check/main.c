/*
 * Checks that the loader takes only a whole extension. A line on screen for each step: the client's
 * start with a damaged package, which has to leave the loader on, requests it rejects, then
 * packages it refuses, each damaged in one place, with the reason its load gives in the result's
 * high byte. Then a second load sent during one, and the card turned off in the middle of one,
 * after which the loader still answers. Last, the extension started, the loader brought back after
 * it, the extension loaded from a file of the disc, and a job run on it.
 *
 * The loader comes from this disc, whose header names it, or from a card ROM that holds it. The
 * package is the scroller's extension, in this program and on the disc as EXT.BIN.
 */

#include <yaul.h>

#include <string.h>

#include <sh1-client.h>

/* The partition the packages go to, filled through the filter of the same number. */
#define INPUT 0

/* The most sectors the loader takes, and one more. */
#define PACKAGE_MOST 8
#define SECTORS_MOST (PACKAGE_MOST + 1)

/* The package's longwords: its header, then the image's first two. */
#define PACKAGE_MAGIC 0
#define PACKAGE_BYTES 1
#define PACKAGE_ZERO 3
#define IMAGE_VERSION 4
#define IMAGE_ENTRY 5

#define HEADER_LONGS 4

/* Where the image runs, and its version, load entry and table, which its code follows. */
#define EXPANSION 0x0907B000UL
#define TABLE_BYTES 0x16CUL

/* The reasons a load fails with. */
#define REASON_SECTORS 1
#define REASON_FORM2 2
#define REASON_HEADER 3
#define REASON_BOUNDS 4
#define REASON_CRC 6

/* The data port, and the longwords of a sector put from its header on: the header, the subheader
 * twice and 2,328 bytes of data. */
#define CD_DATA_LONG (*(volatile uint32_t *)0x25818000UL)
#define RAW_LONGS 585

#define FILE_NAME "EXT.BIN"

extern const uint8_t asset_extension[];
extern const uint8_t asset_extension_end[];

static uint32_t package[SECTORS_MOST * SH1_SECTOR_BYTES / 4] __aligned(16);

/* The whole package's sectors, and the frame address of the same package on the disc. */
static uint16_t whole;
static uint32_t file_fad;

/* Each load's ID, new for every one so a stale answer cannot pass for its own. */
static uint16_t job_id;

static unsigned line = 4;

/* The line to the screen at the next vertical blank. Interrupts are masked across the flush: a
 * vertical blank inside it would leave it unmarked, and libyaul drops every flush after that. */
static void
frame_end(void)
{
        const uint32_t mask = cpu_intc_mask_get();

        cpu_intc_mask_set(15);
        dbgio_flush();
        cpu_intc_mask_set(mask);

        vdp2_sync();
        vdp2_sync_wait();
        line++;
}

static void
report(const char *step, bool passed)
{
        dbgio_printf("\x1b[%u;2H%s %-11s %04X %04X %04X %04X\n", line, passed ? "PASS" : "FAIL",
            step, sh1_answer[0], sh1_answer[1], sh1_answer[2], sh1_answer[3]);
        frame_end();
}

static void
report_job(const char *step, bool passed, const sh1_job_t *job)
{
        dbgio_printf("\x1b[%u;2H%s %-20s %02X %08lX\n", line, passed ? "PASS" : "FAIL", step,
            job->state, (unsigned long)job->result);
        frame_end();
}

/* The disc was not built as the check needs it. */
static void
stop(const char *why)
{
        dbgio_printf("\x1b[%u;2HFAIL %s\n", line, why);
        frame_end();

        while (true) {
        }
}

/* The package's file, from the disc's ISO 9660 file table. True when it is the package's size. */
static bool
file_find(void)
{
        static cdfs_filelist_entry_t entries[16];
        static cdfs_filelist_t filelist;

        cdfs_config_default_set();
        cdfs_filelist_init(&filelist, entries, 16);
        cdfs_filelist_root_read(&filelist);

        for (uint32_t i = 0; i < filelist.entries_count; i++) {
                if ((entries[i].type == CDFS_ENTRY_TYPE_FILE) &&
                    (strcmp(entries[i].name, FILE_NAME) == 0) &&
                    (entries[i].size == (uint32_t)whole * SH1_SECTOR_BYTES)) {
                        file_fad = entries[i].starting_fad;
                }
        }

        return file_fad != 0;
}

/* The whole package into the buffer, zeros after it. */
static void
package_reset(void)
{
        memset(package, 0, sizeof(package));
        memcpy(package, asset_extension, (uint32_t)whole * SH1_SECTOR_BYTES);
}

/* AD's answer is the loader's, version 1. */
static bool
loader_answers(void)
{
        return sh1_command(0xAD00, 0x0000, 0x0000, 0x0000, 0) &&
            ((sh1_answer[0] >> 8) != SH1_STATUS_REJECT) && ((sh1_answer[0] & 0xFF) == 1) &&
            (sh1_answer[2] == 0x444F) && (sh1_answer[3] == 0x5342);
}

/* The client's start with a damaged package: it finds the loader, wherever it is, and the package
 * refused leaves the loader on. */
static bool
start_refused(void)
{
        package[PACKAGE_MAGIC] ^= 1;

        const bool found = (sh1_extension_start(INPUT, package, whole) == SH1_EXTENSION_REFUSED);

        package_reset();

        return found && loader_answers();
}

/* AB with an operation and a partition the loader rejects. */
static bool
rejected(uint8_t operation, uint8_t partition)
{
        return !sh1_submit(operation, ++job_id, (uint32_t)partition << 24) &&
            ((sh1_answer[0] >> 8) == SH1_STATUS_REJECT);
}

/* Waits for the load of job id, which has to fail for the reason. */
static bool
fails(uint16_t id, uint8_t reason, sh1_job_t *job)
{
        return sh1_wait(id, job) && (job->state == SH1_JOB_FAILED) &&
            (job->result == (uint32_t)reason << 24);
}

/* Loads what INPUT holds and empties it. ready is whether the sectors went in. */
static void
refused(const char *step, bool ready, uint8_t reason)
{
        sh1_job_t job = { .state = SH1_JOB_NONE };
        const uint16_t id = ++job_id;
        const bool passed = ready && sh1_submit(SH1_OP_LOAD, id, (uint32_t)INPUT << 24) &&
            fails(id, reason, &job);

        (void)sh1_delete(INPUT, 0, 0xFFFF);
        report_job(step, passed, &job);
}

/* The buffer's first sectors as a package the loader refuses, then the buffer whole again. */
static void
damaged(const char *step, uint16_t sectors, uint8_t reason)
{
        refused(step, sh1_put(INPUT, sectors, package), reason);
        package_reset();
}

/*
 * Puts the package's first sector as mode 2 form 2. 60 sets the length of a put's sectors to 2,340
 * bytes, which start at the sector's header, so the mode and the submode come from here. The
 * client's puts are of 2,048 bytes, so this one writes the data port itself. 60 then sets the
 * length back.
 */
static bool
put_form2(void)
{
        if (!sh1_command(0x60FF, 0x0200, 0x0000, 0x0000, SH1_ESEL)) {
                return false;
        }

        bool passed = sh1_command(0x6400, 0x0000, INPUT << 8, 1, SH1_DRDY | SH1_EHST);

        if (passed) {
                CD_DATA_LONG = 0x00000002;      /* the address, then mode 2 */
                CD_DATA_LONG = 0x00002000;      /* file, channel, submode with form 2, coding */
                CD_DATA_LONG = 0x00002000;

                for (uint32_t i = 0; i < RAW_LONGS - 3; i++) {
                        CD_DATA_LONG = package[i];
                }

                passed = sh1_command(0x0600, 0x0000, 0x0000, 0x0000, SH1_EHST) &&
                    (sh1_answer[1] == RAW_LONGS * 2);
        }

        return sh1_command(0x60FF, 0x0000, 0x0000, 0x0000, SH1_ESEL) && passed;
}

/* A second AB while a load is out is rejected, and the first load goes on to its own end. */
static void
second_load(void)
{
        sh1_job_t job = { .state = SH1_JOB_NONE };
        const uint16_t id = ++job_id;

        package[HEADER_LONGS + TABLE_BYTES / 4] ^= 1;

        const bool submitted = sh1_put(INPUT, whole, package) &&
            sh1_submit(SH1_OP_LOAD, id, (uint32_t)INPUT << 24);
        const bool second = rejected(SH1_OP_LOAD, INPUT);
        const bool first = submitted && fails(id, REASON_CRC, &job);

        (void)sh1_delete(INPUT, 0, 0xFFFF);
        package_reset();
        report_job("Load during a load", second && first, &job);
}

/* The card turned off right after AB, so in the middle of the whole package's load, and on again.
 * The load is gone without a trace: the loader is still there, with no load since it was turned
 * on. */
static void
load_stopped(void)
{
        sh1_job_t job = { .state = SH1_JOB_SUBMITTED };
        const bool stopped = sh1_put(INPUT, whole, package) &&
            sh1_submit(SH1_OP_LOAD, ++job_id, (uint32_t)INPUT << 24) && sh1_card_off();
        const bool passed = stopped && sh1_card_on() && loader_answers() && sh1_status(&job) &&
            (job.state == SH1_JOB_NONE) && (job.result == 0);

        (void)sh1_delete(INPUT, 0, 0xFFFF);
        report_job("Card off in a load", passed, &job);
}

/* The loader brought back after an extension. With no card in the slot, E0's card load fails and
 * clears what the disc installed, so the start has to check the disc again. With the loader's card,
 * it comes from there. */
static bool
loader_again(void)
{
        const bool off = sh1_card_off();

        (void)sh1_card_load();

        return start_refused() && off;
}

/*
 * The extension loaded as a game does that keeps it in a file: the drive files its sectors in INPUT
 * and AB takes them from there. They are mode 1 sectors, whose data the loader finds in another
 * place than a put's. The load leaves the card off, so AC is rejected after it, and 93 turns the
 * extension on.
 */
static bool
disc_load(void)
{
        sh1_job_t job;
        uint16_t activations;
        const uint16_t id = ++job_id;

        const bool filed = sh1_read(INPUT, file_fad, whole);

        sh1_disconnect();

        const bool ended = filed && sh1_submit(SH1_OP_LOAD, id, (uint32_t)INPUT << 24) &&
            !sh1_wait(id, &job) && ((sh1_answer[0] >> 8) == SH1_STATUS_REJECT);

        (void)sh1_delete(INPUT, 0, 0xFFFF);

        return ended && sh1_card_on() && sh1_identity(&activations);
}

int
main(void)
{
        dbgio_init();
        dbgio_dev_default_init(DBGIO_DEV_VDP2_ASYNC);
        dbgio_dev_font_load();

        dbgio_puts("\x1b[2;2HLoader check\n");

        const uint32_t sectors =
            (uint32_t)(asset_extension_end - asset_extension) / SH1_SECTOR_BYTES;

        /* One of the packages is a sector short, so it takes two */
        if ((sectors < 2) || (sectors > PACKAGE_MOST)) {
                stop("Extension's sectors");
        }

        whole = (uint16_t)sectors;
        package_reset();

        const uint32_t image_bytes = package[PACKAGE_BYTES];

        /* The damage goes by the image's size, so inside the package */
        if ((image_bytes <= TABLE_BYTES) ||
            (image_bytes > sectors * SH1_SECTOR_BYTES - HEADER_LONGS * 4)) {
                stop("Extension's size");
        }

        /* libyaul's CD reads first, as its cd_block_init() restarts the CD block */
        cd_block_init();

        if (!file_find()) {
                stop(FILE_NAME " missing or bad");
        }

        (void)sh1_reset_selector();

        report("Start, bad", start_refused());
        report("Operation 2", rejected(SH1_OP_UNLOAD, INPUT));
        report("Partition", rejected(SH1_OP_LOAD, 24));

        refused("No sector", true, REASON_SECTORS);
        damaged("9 sectors", SECTORS_MOST, REASON_SECTORS);
        refused("Form 2 sector", put_form2(), REASON_FORM2);

        package[PACKAGE_MAGIC] ^= 1;
        damaged("Magic", whole, REASON_HEADER);
        package[PACKAGE_ZERO] = 1;
        damaged("Header +12", whole, REASON_HEADER);

        package[PACKAGE_BYTES] = image_bytes + 2;
        damaged("Size not by 4", whole, REASON_BOUNDS);
        /* With the header and rounded up, this wraps around to the one sector put */
        package[PACKAGE_BYTES] = 0xFFFFFFFC;
        damaged("Size too big", 1, REASON_BOUNDS);
        damaged("Last sector missing", (uint16_t)(whole - 1), REASON_BOUNDS);
        package[IMAGE_VERSION] &= 0x00FFFFFF;
        damaged("Version 0", whole, REASON_BOUNDS);
        package[IMAGE_ENTRY] |= 1;
        damaged("Entry odd", whole, REASON_BOUNDS);
        package[IMAGE_ENTRY] = EXPANSION + 8;
        damaged("Entry in the table", whole, REASON_BOUNDS);
        package[IMAGE_ENTRY] = EXPANSION + image_bytes;
        damaged("Entry past the end", whole, REASON_BOUNDS);

        package[HEADER_LONGS + TABLE_BYTES / 4] ^= 1;
        damaged("CRC, first sector", whole, REASON_CRC);
        package[HEADER_LONGS + image_bytes / 4 - 1] ^= 1;
        damaged("CRC, last longword", whole, REASON_CRC);

        second_load();
        load_stopped();

        report("AD loader", loader_answers());
        report("Start, good", sh1_extension_start(INPUT, package, whole) == SH1_EXTENSION_READY);
        report("Loader back", loader_again());
        report("From a file", disc_load());

        /* The ping's result is its argument with every bit turned over */
        sh1_job_t job = { .state = SH1_JOB_NONE };
        const uint16_t id = ++job_id;
        const bool passed = sh1_submit(SH1_OP_PING, id, 0x89ABCDEF) && sh1_wait(id, &job) &&
            (job.state == SH1_JOB_DONE) && (job.result == 0x76543210);
        report_job("Ping", passed, &job);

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
