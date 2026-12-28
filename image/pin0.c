/* SPDX-License-Identifier: GPL-3.0-or-later */
/* pin0 - run a program on CPU 0 only. Keeps the boot script off the core under test. */
#define _GNU_SOURCE
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    cpu_set_t set;

    if (argc < 2) {
        fprintf(stderr, "usage: pin0 PROGRAM [ARGUMENTS]\n");
        return 127;
    }

    CPU_ZERO(&set);
    CPU_SET(0, &set);

    /* not fatal: the program is started anyway, on any CPU */
    if (sched_setaffinity(0, sizeof set, &set)) {
        fprintf(stderr, "pin0: cannot move to CPU 0: %s\n", strerror(errno));
    }

    execv(argv[1], argv + 1);
    fprintf(stderr, "pin0: cannot run %s: %s\n", argv[1], strerror(errno));

    return 127;
}
