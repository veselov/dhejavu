# DHéjà Vu

A test for a particular Raptor Lake CPU fault: Operating the high byte of certain registers uses a wrong value.

The registers AX, BX, CX and DX have names for their high byte (AH, BH, CH, DH) and their low byte (AL, BL,
CL, DL). On a faulty core, instructions that use a high byte sometimes get a wrong value, often the low byte:

```
mov %dh, mem        should store the high byte of DX, but stores the low byte (DL)
```

For example, if DX is `5381`, DH is `53` and DL is `81`. The instruction should store `53`, but stores `81`.

Storing is only one example. On the faulty core this test was developed on, `and`, `movzbl` and `test` with
a high byte go wrong too.

Others have described the wrong store on Intel 13th/14th gen (Raptor Lake) desktop CPUs, where it breaks
decompression code: see the [Oodle write-up][oodle], [Mozilla bug 1950764][mozilla] and
[zlib-rs issue 306][zlib].

## Test Details

The test uses both threads of one P-core. One runs the check loops and compares the results, the other
runs a side load. Halfway through, they swap roles.

**Check loops** (`loops.S`). Each record takes these steps:

1. Compute eight pseudo-random numbers. Each one picks a letter from a table, which is stored in a
   scratch buffer.
2. Take 16 bits of the last number and put them in the register under test, for example `DX`.
3. Use the high byte with one of the instructions below, and store the result. **This is what goes wrong.**
4. Store the low byte from a different register.

| Instruction, shown for `DX` | Correct result |
|---|---|
| `mov %dh, mem` | The high byte is stored |
| `and $0xff, %dh` | `DX` does not change |
| `movzbl %dh, reg` | The other register holds the high byte |
| `test $0x80, %dh` | Tells whether the top bit of the high byte is set |

One call writes 32,768 records with the same instruction. They are then compared with a table computed
before the test, and every result that differs is counted as wrong. Calls rotate through the instructions
and through `AX`, `BX`, `CX` and `DX`, the only registers with a high byte that can be used directly.

**Side load** (`work.S`). It picks one of these at random, over and over:

| Chance | Work |
|---|---|
| 1 in 4 | Fill 64 KB with pseudo-random numbers, then copy it 32 times with 32-byte AVX loads and stores, one side misaligned by 7 bytes |
| 1 in 4 | Fill 16 KB with pseudo-random numbers, then go over it 16 times, reading each word twice |
| 2 in 4 | Nothing, pick again at once |

The AVX copy is the trigger: on the faulty core this test was developed on, an i9-13900K, wrong stores
were rare without it. Clock speed matters too, see [Run it on a live system](#run-it-on-a-live-system).

Both threads work in bursts of 2 to 128 ms, with pauses of up to 4 ms in between.

**Controls.** Every third call replaces step 3 with instructions that give the same result without using a
high-byte register:

| Control, shown for `DX` | Same result as |
|---|---|
| `shr $8, %edx` then `mov %dl, mem` | `mov`, `and`, `movzbl` |
| `test $0x8000, %edx` | `test` |

Everything else is the same: the other instructions, the register, the kind of data and the side load.
The controls show whether the high-byte register itself is the problem:

- **Only the high-byte instructions are wrong:** using high-byte registers is at fault.
- **Controls are wrong too:** the core or memory has a problem that is not limited to high-byte registers.

**Limits**

- Intel Hyper-Threading Technology must be on, because the side load needs the core's second thread.
  Otherwise the test refuses to start.
- E-cores have only one thread, so they are not tested.
- A pass does not prove that a core is good.

## Run it on a live system

You need an x86-64 Linux PC with bash, cmake, make and gcc.

```
cmake -B build
cmake --build build
./build/dhejavu.sh
```

This opens the menu described in [Menu](#menu). Reports go to `dhejavu-reports` in the current directory.
Without root the test is the same, but the report lacks power limits, turbo speeds, some BIOS data and the
kernel log.

A bad core can also damage your files, so prefer the USB image if you suspect one.

**A live run can miss the fault.** The CPU runs a core at its highest clock speed only while few cores are
busy, and other programs can prevent that. The faulty i9-13900K core passed this way at up to 5.5 GHz, and
failed within a minute when it reached 5.8 GHz. For a reliable answer, use the USB image.

If you have to test on a live system, close other programs and switch off the CPUs of all other cores, which
helps to reproduce the fault. CPU 0 cannot be switched off. For example, to test the core with CPUs 4 and 5
of 32 (in bash):

```
echo 0 | sudo tee /sys/devices/system/cpu/cpu{2,3,{6..31}}/online
```

If the report still says "test incomplete, max freq not reached", see
[Interpreting the Results](#interpreting-the-results). On the i9-13900K, it was enough to switch off the other
P-cores. The menu numbers only the cores that are on, so pick the core by its CPU
numbers. Afterwards, switch all CPUs on again:

```
echo 1 | sudo tee /sys/devices/system/cpu/cpu*/online
```

## Build the USB image

You need an x86-64 Linux PC with podman or docker, and internet access for the first build.

```
./build.sh
```

This creates `out/dhejavu.img` (256 MB). It contains a Fedora kernel, busybox and the test.

## Write it to a USB drive

Use your favorite tool of choice to write the image to a USB drive, for example:

```
sudo dd if=out/dhejavu.img of=/dev/sdX bs=4M conv=fsync status=progress
```

## Run it from the USB drive

Boot the PC from the USB drive (UEFI only). It runs from RAM and does not mount internal disks. The menu
opens by itself.

The image loads the Intel microcode that Fedora ships if it is newer than the one in your BIOS.

## Menu

The menu lists the cores and their CPUs:

- **Enter** tests all P-cores, 60 seconds each, one at a time. This starts by itself after 2 minutes.
- **Core numbers**, such as `2` or `2,5-7`, then Enter, test only those cores. These are core numbers,
  not CPU numbers. Typing stops the countdown.
- **t** changes the time per core.
- **p** powers off (USB drive only).
- **q** quits (live system only).

During a test, **s** skips the current core and **q** stops and returns to the menu. The report keeps
the results so far.

## Reports

Every run gets its own folder, on the USB drive or in `dhejavu-reports`: `run-01`, `run-02` and so on.

| File | Contents |
|---|---|
| `report.txt` | The commit the test was built from, or `(unknown)`; CPU, microcode, BIOS version, power limits, turbo speeds, memory speed; then for each core its CPUs, the command, the result, and the highest clock speed and temperature seen |
| `bios-raw.tar.gz` | Raw UEFI variables, SMBIOS and ACPI tables, CPU registers |
| `kernel.txt` | Kernel log, only if the kernel reported errors (on a live system: during the run) |

A faulty core looks like this (CPU 4 only, and without the lines for BX and CX). It is listed as core 1
because the other P-cores except core 0 were switched off:

```
core 1  (id 8 , CPUs 4,5  ) dhejavu 4,5   60 FAULT: 5.9 billion checks, max 5800 MHz, max 85 C
    CPU 4: AX=7517, "and $0xff, %ah" should have given 75 but gave 17, the LOW byte of AX
    CPU 4: DX=ee2b, "mov %dh, mem" should have given ee but gave 2b, the LOW byte of DX
    CPU 4: AH: 498728960 checks, 2763 wrong (mov 109, and 1786, movzbl 707, test 161); controls: 249364480 checks, 0 wrong
    CPU 4: DH: 498597888 checks, 3597 wrong (mov 174, and 2579, movzbl 642, test 202); controls: 249298944 checks, 0 wrong
```

Only the first wrong result of each instruction is shown in full.

If the PC freezes, the report ends with the unfinished line of the core being tested.

BIOS menu settings are saved only if the BIOS exposes them, and only as raw data.
**Do not publish `bios-raw.tar.gz`:** it can contain serial numbers and possibly password data.

## Interpreting the Results

Each core gets one of these results:

| Result | Meaning |
|---|---|
| `ok` | No wrong results in this run. This does not prove that the core is good |
| `ok, test incomplete, max freq not reached` | No wrong results, but the core never reached its top clock speed, so the test may have missed the fault. See below |
| `FAULT` | Wrong results were found, see below |
| `HUNG` | The test did not finish in time. This alone does not show the high-byte fault |
| `COULD NOT RUN` | The test program failed, so there is no result for this core. Its error message, if any, is below the result |
| `STOPPED BY USER` | No wrong results until the core was skipped or the test was stopped |
| `KERNEL ERROR`, after another result | The kernel reported an error during this test, see `kernel.txt` |

**Test incomplete, max freq not reached.** The fault may show only at the core's top clock speed, see
[Run it on a live system](#run-it-on-a-live-system). During the test, the script reads the core's clock speed
about once a second. If the highest value is below the speed the CPU reports as the core's maximum, an `ok`
means little, and the line shows both, such as `max 5500 of 5800 MHz`. Usual reasons are other busy cores,
heat, or a lower limit set in the BIOS or in Linux. Repeat the test from the USB image, or with the other cores
switched off. The message does not appear if Linux does not report the speeds.

Without the message, the core reached its top speed at least once, but not necessarily for the whole test.

For a `FAULT`, compare the wrong counts of the high-byte registers and the controls:

- **The controls have 0 wrong:** this is the fault this test looks for. Not every instruction has to fail.
- **Controls are wrong too, or the report says "other bytes were wrong":** the problem is not limited to
  high-byte registers. Test the memory as well.

**Run the test several times, from the USB image.** The same core should show as faulty on each run. On a live
system, a faulty core can pass because it does not reach its highest clock speed, see
[Run it on a live system](#run-it-on-a-live-system). If the results from the USB image are not consistent,
for example a different core fails each time, or a core fails only once, further investigation is recommended
before you blame the CPU.

## It's Official, My CPU Failed the Test!

**These are my personal recommendations and statements**

The CPU is faulty and will not recover. You may experience random failures in random software.
Depending on the degradation severity, and the overall system use, the faults may be rare; however,
when one occurs, you may experience application crashes, kernel oops, kernel panic, system freezes, etc.

**Your data is at risk too.** The CPU uses the wrong value without reporting an error, so files can be
damaged silently. Back up your data, keep older backups, and check important files on another system.

### Warranty

If your CPU is still [under warranty][warranty-check], open a warranty claim on the CPU, see [Intel Warranty Policy][warranty].

### Immediate Workarounds

#### BIOS Core Lock-out

If your BIOS supports it, disable the faulty core(s) in BIOS

#### Taking CPUs offline

You can otherwise disable CPUs running on the faulty core. The report lists both CPUs of each core,
for example `CPUs 4,5`. Disable them all by writing `0` to the CPU online file:

```
echo 0 | sudo tee /sys/devices/system/cpu/cpu4/online
echo 0 | sudo tee /sys/devices/system/cpu/cpu5/online
```

Do this as early as possible during the boot process, and on every boot: the setting is lost on restart.

This does not work for CPU 0, which has no `online` file. If the faulty core includes CPU 0, disable the
core in BIOS.

#### Disable Intel Hyper-Threading Technology

This makes the fault less likely, but it is not a guarantee, so prefer disabling the core. I haven't found
a way to reproduce the fault without loading the other thread on the same core: with that thread idle, I saw
no wrong stores in 109 million. That is too few to rule it out, because even a light load on the other
thread gave only 3 in 269 million.

Either do this in BIOS, or add a `nosmt` boot flag.

## Thanks

Special thanks to [@busykai][busykai] for his support.

## License

Copyright (C) 2026 Pawel Veselov

This program is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License as published by the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even
the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public
License for more details.

You should have received a copy of the GNU General Public License along with this program, in
[LICENSE](LICENSE). If not, see <https://www.gnu.org/licenses/>.

This covers the files in this repository. A built image also contains Fedora's kernel, busybox, GRUB,
shim and glibc (linked into the programs), and Intel's microcode, under their own licenses. The image
carries the license as `LICENSE.txt`, and `SOURCE.txt` says where to get the source of this program.

[oodle]: https://fgiesen.wordpress.com/2025/05/21/oodle-2-9-14-and-intel-13th-14th-gen-cpus/
[mozilla]: https://bugzilla.mozilla.org/show_bug.cgi?id=1950764
[zlib]: https://github.com/trifectatechfoundation/zlib-rs/issues/306
[warranty]: https://www.intel.com/content/www/us/en/support/articles/000024255/processors.html
[warranty-check]: https://supporttickets.intel.com/s/warrantyinfo
[busykai]: https://github.com/busykai
