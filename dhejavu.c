/* SPDX-License-Identifier: GPL-3.0-or-later */
/* DHejaVu - does this CPU core use the wrong half of a register?
 *
 * mov %dh, mem   should store the high byte of DX. On some Raptor Lake cores it sometimes stores
 *                the low byte (DL) instead. The same goes for AH, BH and CH, and other instructions
 *                that use these registers go wrong too: and, movzbl and test.
 *
 * One thread of the core runs such instructions and checks the results. The core's other thread switches at random
 * between copying memory with AVX, reading memory and doing nothing, because the fault hardly ever
 * shows up without the copying. Both take short pauses. Halfway, they swap roles.
 * As a control, the same loop also runs with "shr $8, %edx ; mov %dl, mem" and "test $0x8000, %edx", which
 * give the same results without using a high-byte register. The loops are in loops.S, the other work is in
 * work.S.
 *
 * Build:  cmake -B build && cmake --build build
 * dhejavu.sh runs this program on the chosen cores, one at a time.
 * Run:    ./dhejavu CPUS [SECONDS]      CPUS = the two threads of one core, e.g.  ./dhejavu 4,5 60
 * Exit:   0 = all correct, 1 = wrong results, 2 = could not run
 */
#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define RECORDS 32768 /* per call of a loop */
#define SEEDS 64

typedef void check_loop(uint64_t seed, uint8_t *scratch, uint8_t *out);
check_loop store_ah, store_bh, store_ch, store_dh;
check_loop and_ah, and_bh, and_ch, and_dh;
check_loop movzbl_ah, movzbl_bh, movzbl_ch, movzbl_dh;
check_loop test_ah, test_bh, test_ch, test_dh;
check_loop shift_ah, shift_bh, shift_ch, shift_dh;
check_loop testl_ah, testl_bh, testl_ch, testl_dh;

/* work.S and the loops rely on this layout */
struct buffers {
    _Alignas(64) uint8_t a[65536 + 64], b[65536 + 64], c[131072 + 64];
    uint32_t tab[4096];
};

void work_copy(uint64_t seed, struct buffers *w);
void work_read(uint64_t seed, struct buffers *w);

/* What is checked: first the instructions that use a high-byte register, then the controls */
static const struct {
    check_loop *loop[4]; /* for AX, BX, CX and DX */
    const char *code;    /* '?' stands for the letter of the register */
    int one_bit;         /* 1: the result is only the top bit of the high byte */
} kinds[] = {
    {{store_ah, store_bh, store_ch, store_dh}, "mov %?h, mem", 0},
    {{and_ah, and_bh, and_ch, and_dh}, "and $0xff, %?h", 0},
    {{movzbl_ah, movzbl_bh, movzbl_ch, movzbl_dh}, "movzbl %?h, reg", 0},
    {{test_ah, test_bh, test_ch, test_dh}, "test $0x80, %?h", 1},
    {{shift_ah, shift_bh, shift_ch, shift_dh}, "shr $8, %e?x; mov %?l, mem", 0},
    {{testl_ah, testl_bh, testl_ch, testl_dh}, "test $0x8000, %e?x", 1},
};

#define KINDS 6
#define CONTROLS 4 /* the first control in kinds */

static uint8_t expected[2][SEEDS][4 * RECORDS]; /* [one_bit][seed] */
static struct buffers *mine, *others; /* for the tested thread and the other thread */
static atomic_int stop, working;

/* Returns the time in seconds, from a clock that never goes back. */
static double now(void) {
    struct timespec t;

    clock_gettime(CLOCK_MONOTONIC, &t);

    return t.tv_sec + t.tv_nsec * 1e-9;
}

/* Returns the next pseudo-random number (splitmix64) and advances the state s. */
static uint64_t rnd(uint64_t *s) {
    uint64_t x = *s += 0x9e3779b97f4a7c15u;

    x = (x ^ x >> 30) * 0xbf58476d1ce4e5b9u;
    x = (x ^ x >> 27) * 0x94d049bb133111ebu;

    return x ^ x >> 31;
}

/* Returns the time at which a burst of work that starts now must end: in 2 to 128 ms. */
static double burst_end(uint64_t *s) {
    return now() + 0.002 * (1 + (rnd(s) & 63));
}

/* Sleeps for 0 to 4 ms, the pause between two bursts. */
static void take_a_break(uint64_t *s) {
    usleep(rnd(s) & 4095);
}

/* Moves the calling thread to one CPU, or exits with 2 if it cannot run there. */
static void pin(int cpu) {
    cpu_set_t set;

    CPU_ZERO(&set);
    CPU_SET(cpu, &set);

    if (sched_setaffinity(0, sizeof set, &set)) {
        printf("CPU %d: cannot run here: %s (is it switched on, and allowed for this process?)\n", cpu, strerror(errno));
        exit(2);
    }
}

/* Writes to p what a loop must produce for this seed. Each record is 1, tag, low byte, and the high byte or
 * only its top bit. */
static void expect(uint64_t seed, int one_bit, uint8_t *p) {
    for (int i = 0; i < RECORDS; i++, p += 4) {
        uint64_t x = 0;

        /* the loops use only the last of eight numbers */
        for (int j = 0; j < 8; j++) {
            x = rnd(&seed);
        }

        p[0] = 1;
        p[1] = x >> 40;
        p[2] = x >> 20;
        p[3] = x >> 28;

        if (one_bit) {
            p[3] >>= 7;
        }
    }
}

/* Thread function: runs the side load on the given CPU, in bursts, until stop is set. */
static void *worker(void *cpu) {
    uint64_t s = 78;

    pin((int)(intptr_t)cpu);
    working = 1;

    while (!stop) {
        double end = burst_end(&s);

        while (!stop && now() < end) {
            uint64_t x = rnd(&s) >> 8;
            uint64_t seed = (x >> 2) % SEEDS + 1;

            /* 1 and 3: nothing */
            if ((x & 3) == 0) {
                work_read(seed, others);
            }
            if ((x & 3) == 2) {
                work_copy(seed, others);
            }
        }

        take_a_break(&s);
    }

    return NULL;
}

/* Prints the text of an instruction, with the letter of the register (a, b, c or d) in place of each '?'. */
static void print_code(const char *code, char letter) {
    for (; *code; code++) {
        putchar(*code == '?' ? letter : *code);
    }
}

/* Runs and checks the loops on cpu, with the side load on other. Prints the first wrong result of each kind
 * and the totals. Returns the number of errors. */
static unsigned long test(int cpu, int other, double seconds) {
    unsigned long checks[4][KINDS] = {{0}}, wrong[4][KINDS] = {{0}}; /* [register][kind] */
    unsigned long other_wrong = 0, total = 0;
    int described[KINDS] = {0};
    pthread_t thread;
    uint64_t s = 77;
    uint8_t *out = mine->c;

    /* start the side load and wait until it is on its CPU */
    pin(cpu);
    stop = working = 0;

    int error = pthread_create(&thread, NULL, worker, (void *)(intptr_t)other);

    if (error) {
        printf("cannot start a thread: %s\n", strerror(error));
        exit(2);
    }

    while (!working) {
        sched_yield();
    }

    double end = now() + seconds;
    double burst = burst_end(&s);

    for (unsigned round = 0; now() < end; round++) {
        if (now() > burst) {
            take_a_break(&s);
            burst = burst_end(&s);
        }

        /* the kinds take turns, then the next register */
        int kind = round % KINDS;
        int reg = round / KINDS % 4;
        int seed = rnd(&s) >> 32 & (SEEDS - 1);
        const uint8_t *right = expected[kinds[kind].one_bit][seed];

        kinds[kind].loop[reg](seed, mine->a, out);
        checks[reg][kind] += RECORDS;

        /* something is wrong: check record by record */
        if (memcmp(out, right, 4 * RECORDS)) {
            for (int i = 0; i < 4 * RECORDS; i += 4) {
                const uint8_t *want = right + i;
                const uint8_t *got = out + i;

                if (memcmp(got, want, 3)) {
                    other_wrong++;
                }

                if (got[3] == want[3]) {
                    continue;
                }

                wrong[reg][kind]++;

                /* describe only the first one */
                if (described[kind]++) {
                    continue;
                }

                printf("CPU %d: %cX=%02x%02x, \"", cpu, 'A' + reg, expected[0][seed][i + 3], want[2]);
                print_code(kinds[kind].code, 'a' + reg);

                if (kinds[kind].one_bit) {
                    printf("\" should have given %d but gave %d", want[3], got[3]);
                } else {
                    printf("\" should have given %02x but gave %02x", want[3], got[3]);

                    if (got[3] == want[2]) {
                        printf(", the LOW byte of %cX", 'A' + reg);
                    }
                }

                printf("\n");
            }
        }
    }

    stop = 1;
    pthread_join(thread, NULL);

    for (int r = 0; r < 4; r++) {
        unsigned long all[2] = {0}, bad[2] = {0}; /* [0 = high-byte register, 1 = control] */

        for (int k = 0; k < KINDS; k++) {
            all[k >= CONTROLS] += checks[r][k];
            bad[k >= CONTROLS] += wrong[r][k];
        }

        printf("CPU %d: %cH: %lu checks, %lu wrong (mov %lu, and %lu, movzbl %lu, test %lu); controls: %lu checks, %lu wrong\n",
               cpu, 'A' + r, all[0], bad[0], wrong[r][0], wrong[r][1], wrong[r][2], wrong[r][3], all[1], bad[1]);
        total += bad[0] + bad[1];
    }

    if (other_wrong) {
        printf("CPU %d: other bytes were wrong in %lu records\n", cpu, other_wrong);
    }

    return total + other_wrong;
}

/* Returns 1 if CPUs a and b are threads of the same core, 0 if not. Exits with 2 if that cannot be read.
 * The fault needs work on the core's other thread, so the test makes no sense on two different cores. */
static int same_core(int a, int b) {
    char path[100], list[2][100];

    for (int i = 0; i < 2; i++) {
        snprintf(path, sizeof path, "/sys/devices/system/cpu/cpu%d/topology/thread_siblings_list", i ? b : a);

        FILE *f = fopen(path, "r");

        if (!f) {
            printf("cannot open %s: %s\n", path, strerror(errno));
            exit(2);
        }

        if (!fgets(list[i], sizeof list[i], f)) {
            printf("cannot read %s: %s\n", path, ferror(f) ? strerror(errno) : "it is empty");
            exit(2);
        }

        fclose(f);
    }

    return !strcmp(list[0], list[1]);
}

/* Checks the arguments and the CPU, then tests both threads of the core for half of the time each. */
int main(int argc, char **argv) {
    int cpu[2] = {-1, -1}, n = 0;
    double seconds = argc > 2 ? atof(argv[2]) : 60;

    if (argc > 1) {
        n = sscanf(argv[1], "%d,%d", &cpu[0], &cpu[1]);
    }

    if (n != 2 || cpu[0] < 0 || cpu[0] == cpu[1] || strspn(argv[1], "0123456789,") != strlen(argv[1]) || seconds <= 0) {
        fprintf(stderr, "usage: %s CPUS [SECONDS]\nCPUS are the two threads of one core, e.g. %s 4,5 60\n",
                argv[0], argv[0]);
        return 2;
    }

    if (!same_core(cpu[0], cpu[1])) {
        printf("CPUs %d and %d are not the two threads of one core. This test needs a P-core with Hyper-Threading on.\n",
               cpu[0], cpu[1]);
        return 2;
    }

    if (!__builtin_cpu_supports("avx")) {
        printf("this CPU has no AVX\n");
        return 2;
    }

    /* show each line at once, also when the output goes to a file */
    setvbuf(stdout, NULL, _IOLBF, 0);

    for (int s = 0; s < SEEDS; s++) {
        expect(s, 0, expected[0][s]);
        expect(s, 1, expected[1][s]);
    }

    mine = aligned_alloc(64, sizeof *mine);
    others = aligned_alloc(64, sizeof *others);

    if (!mine || !others) {
        printf("out of memory\n");
        return 2;
    }

    memset(mine, 0, sizeof *mine);
    memset(others, 0, sizeof *others);

    unsigned long wrong = 0;

    for (int i = 0; i < 2; i++) {
        wrong += test(cpu[i], cpu[!i], seconds / 2);
    }

    printf(wrong ? "FAULT: this core gives wrong results.\n" : "OK: every result was correct.\n");

    return wrong != 0;
}
