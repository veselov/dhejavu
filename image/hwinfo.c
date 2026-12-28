/* SPDX-License-Identifier: GPL-3.0-or-later */
/* hwinfo - print the CPU and memory settings in effect; write raw CPU registers to argv[1]. Only reads. */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static char why[200]; /* the reason why the last rd() failed */

/* Reads register r of a CPU into v. Returns 0, or -1 with the reason in why. */
static int rd(int cpu, uint32_t r, uint64_t *v) {
    char p[40];

    snprintf(p, sizeof p, "/dev/cpu/%d/msr", cpu);

    int f = open(p, O_RDONLY);

    if (f < 0) {
        snprintf(why, sizeof why, "cannot open %s: %s", p, strerror(errno));
        return -1;
    }

    int n = pread(f, v, 8, r);

    if (n != 8) {
        snprintf(why, sizeof why, "cannot read register 0x%x: %s", r, n < 0 ? strerror(errno) : "too short");
    }

    close(f);

    return n == 8 ? 0 : -1;
}

static long num(const char *fmt, int c) {
    char p[120]; long v = -1; snprintf(p, sizeof p, fmt, c);
    FILE *f = fopen(p, "r"); if (f) { if (fscanf(f, "%ld", &v) != 1) v = -1; fclose(f); } return v;
}
static void ratios(const char *what, int cpu, uint32_t a, uint32_t b) {
    uint64_t r, n;

    if (rd(cpu, a, &r) || rd(cpu, b, &n)) {
        printf("%s: %s\n", what, why);
        return;
    }

    if (!r) {
        printf("%s: register 0x%x is 0\n", what, a);
        return;
    }

    printf("%s:", what);
    for (int i = 0; i < 8; i++) if (r >> i * 8 & 255) printf(" %.1f(<=%d)", (r >> i * 8 & 255) / 10.0, (int)(n >> i * 8 & 255));
    printf("\n");
}
int main(int argc, char **argv) {
    static const uint32_t R[] = {0x17, 0x8b, 0xce, 0xe2, 0x194, 0x198, 0x199, 0x19c, 0x1a0, 0x1a2, 0x1ad, 0x1ae, 0x1b0, 0x1b1, 0x1fc,
        0x601, 0x606, 0x610, 0x614, 0x620, 0x638, 0x640, 0x64b, 0x64c, 0x64f, 0x650, 0x651, 0x65c, 0x6b0, 0x6b1, 0x770, 0x771, 0x774};
    FILE *o = argc > 1 ? fopen(argv[1], "w") : NULL; uint64_t v, u;
    if (o) {
        for (int c = 0; c < 256; c++) if (num("/sys/devices/system/cpu/cpu%d/topology/core_id", c) >= 0)
            for (unsigned i = 0; i < sizeof R / sizeof *R; i++) {
                if (rd(c, R[i], &v)) fprintf(o, "cpu %d msr 0x%03x unreadable\n", c, R[i]);
                else fprintf(o, "cpu %d msr 0x%03x %016lx\n", c, R[i], v);
            }
        fclose(o);
    } else if (argc > 1) {
        printf("CPU registers: not saved, cannot create %s: %s\n", argv[1], strerror(errno));
    }

    if (rd(0, 0x610, &v) || rd(0, 0x606, &u)) {
        printf("Power limits: %s\n", why);
    } else if (!v) {
        printf("Power limits: register 0x610 is 0\n");
    } else {
        printf("Power limits: long %.0f W (%s), short %.0f W (%s)\n", (double)(v & 0x7fff) / (1 << (u & 15)), v >> 15 & 1 ? "on" : "off",
               (double)(v >> 32 & 0x7fff) / (1 << (u & 15)), v >> 47 & 1 ? "on" : "off");
    }

    ratios("P-core turbo GHz (<=active cores)", 0, 0x1ad, 0x1ae);
    ratios("E-core turbo GHz (<=active cores)", 0, 0x650, 0x651);
    printf("Max MHz per CPU:"); long prev = -2; int start = 0, last = -1;
    for (int c = 0; c <= 256; c++) {
        long m = c < 256 ? num("/sys/devices/system/cpu/cpu%d/cpufreq/cpuinfo_max_freq", c) : -2;
        if (m == -1 && num("/sys/devices/system/cpu/cpu%d/topology/core_id", c) < 0) { if (c < 256) continue; }
        if (m != prev) { if (last >= 0) { printf(start == last ? " %d=" : " %d-", start); if (start != last) printf("%d=", last); if (prev < 0) printf("?"); else printf("%ld", prev / 1000); } start = c; prev = m; }
        last = c;
    }
    printf("\n");

    static uint8_t d[1 << 20];
    const char *dmi = "/sys/firmware/dmi/tables/DMI";
    long n = 0, k;
    int f = open(dmi, O_RDONLY);

    if (f < 0) {
        printf("Memory: cannot open %s: %s\n", dmi, strerror(errno));
        return 0;
    }

    while ((k = read(f, d + n, sizeof d - n)) > 0) {
        n += k;
    }

    if (k < 0) {
        printf("Memory: cannot read %s: %s\n", dmi, strerror(errno));
        return 0;
    }

    int any = 0;
    for (long i = 0; i + 4 < n && d[i + 1] >= 4;) {
        uint8_t *s = d + i; int len = s[1];
        long e = i + len; while (e + 1 < n && (d[e] || d[e + 1])) e++;
        if (s[0] == 17 && len >= 0x22 && (s[0x0c] | s[0x0d] << 8)) {
            const char *part = "?"; int want = s[0x1a]; char *q = (char *)d + i + len;
            for (int j = 1; want && *q; j++, q += strlen(q) + 1) if (j == want) { part = q; break; }
            int w = strlen(part); while (w && part[w - 1] == ' ') w--;
            printf("Memory: %.*s, rated %d MT/s, running %d MT/s", w, part, s[0x15] | s[0x16] << 8, s[0x20] | s[0x21] << 8);
            if (len >= 0x28) printf(", %.2f V", (s[0x26] | s[0x27] << 8) / 1000.0);
            printf("\n"); any = 1;
        }
        if (s[0] == 127) break;
        i = e + 2;
    }
    if (!any) printf("Memory: no details from the BIOS\n");
    return 0;
}
