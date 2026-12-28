#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Menu, tests on the chosen cores, reports.
#   dhejavu.sh          on a running Linux; writes to ./dhejavu-reports
#   dhejavu.sh --usb    on the USB image only, started by image/init: runs from RAM, does not mount
#                       internal disks, writes only to its own USB partition
# bash runs it on a live system, busybox sh on the USB image.

PROG=dhejavu
SECS=60     # per core
GRACE=30    # extra time before a test counts as hung
WAIT=120    # the menu starts a test of all cores after this many seconds
VERBOSE=    # set to 1 to show the full output for cores that pass too
UUID=D4E7-A5B1
INCOMPLETE="test incomplete, max freq not reached"

SYS_CPU=/sys/devices/system/cpu
SYS_DMI=/sys/class/dmi/id
MAX_CPUS=256

# what the keyboard sends for these keys
KEY_ESC=$(printf '\033')
KEY_CTRL_C=$(printf '\003')
KEY_DELETE=$(printf '\177')
KEY_BACKSPACE=$(printf '\010')

here=$(cd "$(dirname "$0")" && pwd)   # the programs are next to this script


# ---------------------------------------------------------------- setup

# Prints a message to stderr and exits with 2.
fail() {
    echo "$*" >&2
    exit 2
}

# Prepares the USB image: file systems, kernel modules, keyboard. Goes to the USB partition.
setup_usb() {
    export PATH=/bin

    mount -t proc p /proc
    mount -t sysfs s /sys
    mount -t devtmpfs d /dev 2>/dev/null
    mkdir -p /tmp /usb
    mount -t tmpfs t /tmp
    echo 1 > /proc/sys/kernel/printk

    for module in $(cat /mods/order); do
        insmod /mods/$module 2>/dev/null
    done

    for word in $(cat /proc/cmdline); do
        case $word in
            dhejavu.secs=*)
                SECS=${word#*=}
                ;;
            dhejavu.wait=*)
                WAIT=${word#*=}
                ;;
        esac
    done

    stty -isig   # Ctrl-C reaches the script as a key
    clear

    # find our USB partition, which can take a while to appear
    base=/tmp
    tmp=/tmp
    try=0

    while [ $try -lt 20 ]; do
        device=$(blkid | grep "UUID=\"$UUID\"" | cut -d: -f1 | head -n1)

        if [ -n "$device" ] && mount -t vfat -o iocharset=iso8859-1 $device /usb; then
            base=/usb
            break
        fi

        try=$((try + 1))
        sleep 1
    done

    if [ $base != /usb ]; then
        echo "WARNING: USB partition not found, results are on this screen only"
    fi

    cd $base
    mount -t efivarfs -o ro e /sys/firmware/efi/efivars 2>/dev/null
}

# Prepares a live system: checks, temporary directory, keyboard. Goes to the reports directory.
setup_live() {
    for file in $PROG hwinfo pin0 commit; do
        if [ ! -f "$here/$file" ]; then
            fail "$here/$file is missing. Build with cmake, then run dhejavu.sh from the build directory."
        fi
    done

    if [ ! -t 0 ] || [ ! -t 1 ]; then
        fail "This needs a terminal."
    fi

    # start again on CPU 0, to stay off the core under test, as on the USB image
    if [ -z "$DHEJAVU_PINNED" ]; then
        DHEJAVU_PINNED=1 exec "$here/pin0" "$(command -v bash)" "$here/dhejavu.sh"
    fi

    if ! mkdir -p dhejavu-reports || ! cd dhejavu-reports || [ ! -w . ]; then
        fail "Cannot write to dhejavu-reports in the current directory"
    fi

    tmp=$(mktemp -d /tmp/dhejavu.XXXXXX) || exit 2
    tty=$(stty -g)
    trap cleanup_live EXIT
    trap 'exit 2' HUP INT TERM

    # Ctrl-C reaches the script as a key; not with -isig, which bash's read -n undoes
    stty intr undef quit undef susp undef

    if [ "$(id -u)" != 0 ]; then
        echo "Not running as root: the report will lack power limits, turbo speeds, some BIOS data and the kernel log."
    fi
}

# Undoes setup_live when the script ends.
cleanup_live() {
    stop_test
    stty "$tty" 2>/dev/null
    rm -rf "$tmp"
}

# Powers off the PC. USB image only.
power_off() {
    echo
    echo "Powering off, may take a few minutes"
    umount /usb 2>/dev/null
    sync
    poweroff -f
}


# ---------------------------------------------------------------- output

# Writes the report to disk. On a live system only the report, because flushing every disk can take long.
flush() {
    if [ -n "$live" ]; then
        sync $log $out
    else
        sync
    fi
}

# Prints a line on the screen and in the report.
say() {
    echo "$*"
    echo "$*" >> $log
    flush
}

# Clears the screen, but not the user's terminal on a live system.
clear_screen() {
    if [ -z "$live" ]; then
        clear
    fi
}


# ---------------------------------------------------------------- cores
# Cores are numbered from 0 in the order Linux lists them. Their id is the kernel's core_id.

# Prints the CPUs of the core with id $1, such as "4,5".
cpus_of() {
    list=
    n=0

    while [ $n -lt $MAX_CPUS ]; do
        if [ "$(cat $SYS_CPU/cpu$n/topology/core_id 2>/dev/null)" = "$1" ]; then
            list=$list,$n
        fi

        n=$((n + 1))
    done

    echo ${list#,}
}

# Prints the file with the temperature of the core with id $1, or nothing.
sensor_of() {
    for label in /sys/class/hwmon/hwmon*/temp*_label; do
        if [ "$(cat $label 2>/dev/null)" = "Core $1" ]; then
            echo ${label%_label}_input
            return
        fi
    done
}

# Prints the highest current clock speed, in MHz, of the CPUs in $1, such as "4,5".
mhz_of() {
    best=0

    for n in $(echo $1 | tr , ' '); do
        khz=$(cat $SYS_CPU/cpu$n/cpufreq/scaling_cur_freq 2>/dev/null)

        if [ "${khz:-0}" -gt $best ]; then
            best=$khz
        fi
    done

    echo $((best / 1000))
}

# Prints the top clock speed in MHz that the CPUs $1, such as "4,5", are rated for. 0 if unknown.
limit_of() {
    best=0

    for n in $(echo $1 | tr , ' '); do
        khz=$(cat $SYS_CPU/cpu$n/cpufreq/cpuinfo_max_freq 2>/dev/null)

        if [ "${khz:-0}" -gt $best ]; then
            best=$khz
        fi
    done

    echo $((best / 1000))
}

# Prints the id of core number $1. The ids follow as the other arguments: id_of NUMBER $ids
id_of() {
    shift $1
    echo $2
}

# Succeeds if CPU $1 belongs to a P-core.
is_p() {
    # not a CPU with two kinds of cores: all are the same kind
    if [ -z "$pcpus" ]; then
        return 0
    fi

    for range in $(echo $pcpus | tr , ' '); do
        if [ $1 -ge ${range%-*} ] && [ $1 -le ${range#*-} ]; then
            return 0
        fi
    done

    return 1
}

# Finds the P-cores, because the test needs two threads per core, and E-cores have one. Sets:
#   ids       the ids of the P-cores
#   total     how many there are
#   ecores    how many E-cores there are
#   single    the numbers of the P-cores without a second thread
find_cores() {
    # on CPUs with both kinds, Linux lists the P-cores' CPUs in this file, such as "0-15"
    pcpus=$(cat /sys/devices/cpu_core/cpus 2>/dev/null)

    ids=
    ecores=0
    n=0

    while [ $n -lt $MAX_CPUS ]; do
        id=$(cat $SYS_CPU/cpu$n/topology/core_id 2>/dev/null)

        if [ -z "$id" ]; then
            :   # no such CPU
        elif ! is_p $n; then
            ecores=$((ecores + 1))
        else
            case " $ids " in
                *" $id "*)
                    ;;   # another thread of a core that is in the list
                *)
                    ids="$ids $id"
                    ;;
            esac
        fi

        n=$((n + 1))
    done

    single=
    total=0

    for id in $ids; do
        case $(cpus_of $id) in
            *,*)
                ;;
            *)
                single="$single $total"
                ;;
        esac

        total=$((total + 1))
    done
}

# Explains that the test needs Hyper-Threading. Does not return.
need_ht() {
    echo
    echo "DHéjà Vu: CANNOT TEST, Hyper-Threading is not on"
    echo
    echo "  P-cores with only one thread:$single (of $total)"
    echo
    echo "  The fault only shows up while the core's other thread is busy, so a test without"
    echo "  Hyper-Threading would pass even on a bad core."
    echo "  Turn on Hyper-Threading for all P-cores in the BIOS, then start this again."
    echo "  If this CPU does not have Hyper-Threading, this test cannot check it."
    echo

    if [ -n "$live" ]; then
        exit 2
    fi

    echo "  p             power off"

    while :; do
        get_key 60

        case $key in
            p|P)
                power_off
                ;;
        esac
    done
}


# ---------------------------------------------------------------- keyboard and menu

# Waits up to $1 seconds for a key and sets $key: a character, or enter, back or ignore. Ctrl-C counts as q.
# Fails if nothing was pressed.
get_key() {
    key=
    IFS= read -r -s -n 1 -t $1 key || return 1

    case "$key" in
        "$KEY_ESC")
            # an arrow or function key: skip the rest of what it sends
            while IFS= read -r -s -n 1 -t 1 key; do
                case "$key" in
                    [A-Za-z~])
                        break
                        ;;
                esac
            done

            key=ignore
            ;;
        "$KEY_CTRL_C")
            key=q
            ;;
        "$KEY_DELETE"|"$KEY_BACKSPACE")
            key=back
            ;;
        "")
            key=enter
            ;;
    esac

    return 0
}

# Turns core numbers such as "2,5-7" into " 2 5 6 7", in $picked. Fails with a message if they make no sense.
parse() {
    picked=

    for word in $(echo "$1" | tr ',' ' '); do
        case $word in
            *[!0-9-]*|-*|*-|*-*-*)
                echo "I don't understand \"$word\"."
                return 1
                ;;
        esac

        first=${word%-*}
        last=${word#*-}

        # drop leading zeros; longer numbers are too large anyway
        if [ ${#first} -le 3 ] && [ ${#last} -le 3 ]; then
            first=$(expr $first + 0)
            last=$(expr $last + 0)
        fi

        if [ "$first" -gt "$last" ] || [ "$last" -ge $total ]; then
            echo "There is no P-core $word. P-cores are 0 to $((total - 1))."
            return 1
        fi

        while [ $first -le $last ]; do
            case " $picked " in
                *" $first "*)
                    ;;   # already picked
                *)
                    picked="$picked $first"
                    ;;
            esac

            first=$((first + 1))
        done
    done
}

# Asks for the time per core and sets $SECS. Enter alone keeps it.
set_time() {
    typed=

    while :; do
        printf '\r\033[KSeconds per core, 5 to 3600 (now %s): %s' $SECS "$typed"
        get_key 60 || continue

        case $key in
            enter)
                echo

                if [ -z "$typed" ]; then
                    return
                fi

                if [ ${#typed} -le 4 ]; then
                    number=$(expr $typed + 0)

                    if [ "$number" -ge 5 ] && [ "$number" -le 3600 ]; then
                        SECS=$number
                        return
                    fi
                fi

                echo "Please type a number from 5 to 3600."
                typed=
                ;;
            back)
                typed=${typed%?}
                ;;
            [0-9])
                typed="$typed$key"
                ;;
        esac
    done
}

# Prints the title, the cores and the commands.
show_menu() {
    echo
    echo "DHéjà Vu: does a CPU core use the wrong half of a register?"
    echo "Copyright (C) 2026 Pawel Veselov. This program comes with ABSOLUTELY NO WARRANTY."
    echo "It is free software: you may redistribute it under the GNU GPL, version 3 or later."

    if [ -n "$live" ]; then
        echo "See the file LICENSE in the source."
    else
        echo "See LICENSE.txt and SOURCE.txt on the USB drive."
    fi

    echo

    # four cores per line
    core=0

    for id in $ids; do
        printf '  core %-3s CPUs %-8s' $core $(cpus_of $id)
        core=$((core + 1))

        if [ $((core % 4)) = 0 ]; then
            echo
        fi
    done

    if [ $((core % 4)) != 0 ]; then
        echo
    fi

    echo

    if [ $ecores != 0 ]; then
        echo "  The $ecores E-cores are not tested: they have no second thread, which this test needs."
        echo
    fi

    echo "  Enter         test all cores, $SECS s each"
    echo "  2 or 2,5-7    test only these cores (core numbers, not CPUs), then Enter"
    echo "  t             change the time per core"

    if [ -n "$live" ]; then
        echo "  q             quit"
    else
        echo "  p             power off"
    fi

    echo
}

# Shows the menu until cores are chosen, and sets $picked to their numbers.
menu() {
    show_menu
    typed=

    while :; do
        if [ $WAIT -gt 0 ]; then
            printf '\r\033[KCores to test (all, in %s s): %s' $WAIT "$typed"
        else
            printf '\r\033[KCores to test: %s' "$typed"
        fi

        if ! get_key 1; then
            # nothing pressed: continue the countdown, whose end counts as Enter
            if [ $WAIT = 0 ]; then
                continue
            fi

            WAIT=$((WAIT - 1))

            if [ $WAIT -gt 0 ]; then
                continue
            fi

            key=enter
        fi

        if [ "$key" = ignore ]; then
            continue
        fi

        # any key stops the countdown
        WAIT=0

        case $key in
            enter)
                echo

                if [ -z "$(echo $typed | tr -d ' ,')" ]; then
                    parse 0-$((total - 1))
                    return
                fi

                if parse "$typed"; then
                    return
                fi

                typed=
                ;;
            back)
                typed=${typed%?}
                ;;
            t|T)
                echo
                set_time
                show_menu
                typed=
                ;;
            p|P)
                if [ -z "$live" ]; then
                    echo
                    power_off
                fi
                ;;
            q|Q)
                if [ -n "$live" ]; then
                    echo
                    exit 0
                fi
                ;;
            [0-9,\ -])
                typed="$typed$key"
                ;;
        esac
    done
}


# ---------------------------------------------------------------- report

# Saves the raw BIOS data and CPU registers, and reports the settings that hwinfo reads from them.
save_bios_data() {
    raw=$tmp/bios-raw
    rm -rf $raw
    mkdir -p $raw/efivars $raw/smbios $raw/acpi

    "$here/hwinfo" $raw/msr.txt > $tmp/hw 2>&1

    while read -r line; do
        say "$line"
    done < $tmp/hw

    variables=0
    unreadable=0

    for file in /sys/firmware/efi/efivars/*; do
        if [ ! -f "$file" ]; then
            continue
        fi

        variables=$((variables + 1))

        if ! cat "$file" > "$raw/efivars/${file##*/}" 2>/dev/null; then
            unreadable=$((unreadable + 1))
            echo "${file##*/}" >> $raw/unreadable.txt
        fi
    done

    for file in DMI smbios_entry_point; do
        cat /sys/firmware/dmi/tables/$file > $raw/smbios/$file 2>/dev/null
    done

    for file in /sys/firmware/acpi/tables/*; do
        if [ -f $file ]; then
            cat $file > $raw/acpi/${file##*/} 2>/dev/null
        fi
    done

    cat /proc/cpuinfo > $raw/cpuinfo.txt

    # only the owner may read it, because it can contain serial numbers
    archive=$out/bios-raw.tar.gz

    if (umask 077; tar -C $tmp -czf $archive bios-raw) && tar -tzf $archive > /dev/null; then
        result=saved
    else
        result="SAVE FAILED"
    fi

    say "BIOS raw data: $result in bios-raw.tar.gz, $variables variables ($unreadable unreadable)"

    menus=$(ls $raw/efivars | grep '[Ss]etup' | grep -vc '^SetupMode-')

    if [ $menus -gt 0 ]; then
        say "BIOS menu settings: exposed, $menus setup variables"
    else
        say "BIOS menu settings: not exposed by this BIOS"
    fi
}

# Makes a new folder for this run, so that nothing is overwritten, and starts its report with the
# details of the machine. Sets $run, $out, $log and $mark.
new_report() {
    n=1

    while [ $n -lt 1000 ] && ! mkdir run-$(printf %02d $n) 2>/dev/null; do
        n=$((n + 1))
    done

    run=run-$(printf %02d $n)
    out=$run   # relative to the reports directory
    log=$out/report.txt

    # a live system may have old kernel errors: remember where its log ends now
    mark=

    if [ -n "$live" ]; then
        mark=$(dmesg 2>/dev/null | tail -n 1)
    fi

    say "=== DHéjà Vu, $run, started $(date '+%Y-%m-%d %H:%M') (PC clock)"

    model=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ //')
    microcode=$(grep -m1 microcode /proc/cpuinfo | cut -d: -f2 | tr -d ' ')
    say "CPU: $model, microcode $microcode, CPUs on: $(cat $SYS_CPU/online)"

    board=$(cat $SYS_DMI/board_name 2>/dev/null)
    bios_version=$(cat $SYS_DMI/bios_version 2>/dev/null)
    bios_date=$(cat $SYS_DMI/bios_date 2>/dev/null)
    say "Board: $board, BIOS $bios_version $bios_date"

    save_bios_data

    left_out=

    if [ $ecores != 0 ]; then
        left_out=", $ecores E-cores left out"
    fi

    say "Hyper-Threading: on. Testing P-cores only ($total)$left_out"
    say "Built from commit: $(cat "$here/commit")"
    say "Kernel $(uname -r), $PROG sha256 $(sha256sum < "$here/$PROG" | cut -c1-64)"
    say ""
}

# Reports the errors that the kernel logged, and saves its log if there are any.
report_kernel_errors() {
    if ! dmesg > $tmp/dmesg 2>/dev/null; then
        say "Kernel errors: unknown, the kernel log is not readable (needs root)"
        return
    fi

    # everything after the marked line, or all of it if that line is gone or there is no mark
    MARK=$mark awk '
        {
            lines[NR] = $0

            if (ENVIRON["MARK"] != "" && $0 == ENVIRON["MARK"]) {
                marked = NR
            }
        }

        END {
            for (i = marked + 1; i <= NR; i++) {
                print lines[i]
            }
        }
    ' $tmp/dmesg > $tmp/dmesg-new

    errors=$(grep -E 'Hardware Error|mce: \[|BUG:|Oops|WARNING:|RIP: 0010' $tmp/dmesg-new | head -n 20)
    say "Kernel errors: ${errors:-none}"

    if [ -n "$errors" ]; then
        cat $tmp/dmesg > $out/kernel.txt
    fi
}


# ---------------------------------------------------------------- tests

# Starts the test program in the background on the CPUs in $1. Its output goes to $tmp/out, its process id
# to $tmp/pid while it runs, and its exit code to $tmp/rc when it is done.
start_test() {
    rm -f $tmp/rc

    (
        "$here/$PROG" $1 $SECS > $tmp/out 2>&1 < /dev/null &
        echo $! > $tmp/pid
        wait $!
        code=$?
        rm -f $tmp/pid
        echo $code > $tmp/rc
    ) 2>/dev/null &
}

# Kills the test program, if it is running.
stop_test() {
    pid=$(cat $tmp/pid 2>/dev/null)

    if [ -n "$pid" ]; then
        kill -9 $pid 2>/dev/null
    fi
}

# Prints how long the system has been up, in seconds.
uptime_seconds() {
    cut -d. -f1 /proc/uptime
}

# Shows the progress of the test and handles keys, until the test ends or has to be stopped. Sets:
#   elapsed              seconds since the start
#   max_mhz, max_temp    the highest clock speed and temperature seen
#   hung                 1 if the test took too long
#   skip                 1 if the user skipped this core or stopped
#   stopped              1 if the user stopped the whole run
watch_test() {
    started=$(uptime_seconds)
    elapsed=0
    max_mhz=0
    max_temp=0
    hung=
    skip=

    while [ ! -f $tmp/rc ]; do
        printf '\r\033[K%srunning %ss, %s of %s ' "$head" $elapsed $num $count

        if get_key 1; then
            case $key in
                q|Q)
                    skip=1
                    stopped=1
                    ;;
                s|S)
                    skip=1
                    ;;
            esac
        fi

        elapsed=$(($(uptime_seconds) - started))

        temp=$(cat ${sensor:-/dev/null} 2>/dev/null)   # in thousandths of a degree
        temp=$((${temp:-0} / 1000))

        if [ $temp -gt $max_temp ]; then
            max_temp=$temp
        fi

        mhz=$(mhz_of $cpus)

        if [ $mhz -gt $max_mhz ]; then
            max_mhz=$mhz
        fi

        if [ $elapsed -gt $((SECS + GRACE)) ]; then
            hung=1
        fi

        if [ -n "$hung$skip" ]; then
            stop_test
            sleep 1
            break
        fi
    done
}

# Tests one core, given by its number, and adds the result to the report.
test_core() {
    core=$1
    id=$(id_of $core $ids)
    cpus=$(cpus_of $id)
    sensor=$(sensor_of $id)
    head=$(printf 'core %-2s (id %-2s, CPUs %-5s) %s %-5s %s ' $core $id $cpus $PROG $cpus $SECS)

    # written before the test: if the PC freezes, the report ends with this unfinished line
    printf '%s' "$head" >> $log
    flush

    tainted=$(cat /proc/sys/kernel/tainted)
    start_test $cpus
    watch_test

    case "$(cat $tmp/rc 2>/dev/null)" in
        0)
            result=ok
            ;;
        1)
            result=FAULT
            ;;
        *)
            result="COULD NOT RUN"
            ;;
    esac

    if [ -n "$hung" ]; then
        result=HUNG
    fi

    if [ -n "$skip" ]; then
        # a stopped test may still have found something
        if grep -q 'should have given' $tmp/out; then
            result="FAULT, stopped by user after $elapsed s"
        else
            result="STOPPED BY USER after $elapsed s"
        fi
    fi

    # The fault may show only at the top clock speed. Every full run on the USB image, on an i9-13900K, reached
    # the rated speed or slightly more, so there is no tolerance. An unknown limit is 0 and never marks a test.
    limit=$(limit_of $cpus)
    clock="$max_mhz MHz"

    if [ "$result" = ok ] && [ $max_mhz -lt $limit ]; then
        result="ok, $INCOMPLETE"
        clock="$max_mhz of $limit MHz"
        slow="$slow $core (CPUs $cpus)"
    fi

    if [ "$(cat /proc/sys/kernel/tainted)" != "$tainted" ]; then
        result="$result, KERNEL ERROR"
    fi

    if [ -n "$skip" ]; then
        line="$result, max $clock, max $max_temp C"
    else
        # add up the numbers in front of "checks,"
        checks=$(awk '
            / checks, / {
                for (i = 2; i <= NF; i++) {
                    if ($i == "checks,") {
                        sum += $(i - 1)
                    }
                }
            }

            END {
                printf "%.1f", sum / 1e9
            }
        ' $tmp/out)

        line="$result: $checks billion checks, max $clock, max $max_temp C"
    fi

    printf '\r\033[K%s%s\n' "$head" "$line"
    echo "$line" >> $log

    details=1

    case $result in
        ok|"ok, $INCOMPLETE")
            details=$VERBOSE
            ;;
        "STOPPED BY USER after "*" s")
            ;;
        *)
            bad="$bad $core (CPUs $cpus)"
            ;;
    esac

    if [ -n "$details" ]; then
        grep -v '^Killed' $tmp/out | sed 's/^/    /' | tee -a $log
    fi

    flush
}

# Tests the picked cores, one at a time, and finishes the report.
run_tests() {
    set -- $picked
    count=$#
    num=0
    bad=
    slow=
    stopped=

    echo "Keys: s = skip this core, q = stop and go back to the menu"
    echo

    for number in $picked; do
        num=$((num + 1))
        test_core $number

        if [ -n "$stopped" ]; then
            break
        fi
    done

    say ""
    report_kernel_errors

    if [ -n "$stopped" ]; then
        say "Stopped by user at core $num of $count"
    fi

    if [ -n "$slow" ]; then
        say "Test incomplete, max freq not reached: core$slow"
    fi

    if [ -n "$bad" ]; then
        say "=== DONE. NOT ok: core$bad"
    else
        say "=== DONE. No fault found in completed tests"
    fi
}

# Says where the report is and waits for Enter. On a live system, q quits.
wait_for_enter() {
    place=$run

    if [ -n "$live" ]; then
        place=$PWD/$run
    fi

    echo
    echo "Saved in $place. Press Enter for the menu."

    while :; do
        get_key 60

        case $key in
            enter)
                return
                ;;
            q|Q)
                if [ -n "$live" ]; then
                    exit 0
                fi
                ;;
        esac
    done
}


# ---------------------------------------------------------------- main

case "$#$1" in
    0)
        live=1
        setup_live
        ;;
    1--usb)
        # it mounts file systems and can power off, so it must be the first process of the USB image
        if [ $$ != 1 ]; then
            fail "--usb is only for the USB image, run this without options here"
        fi

        live=
        setup_usb
        ;;
    *)
        echo "usage: $0          test this running system" >&2
        echo "       $0 --usb    used by the USB image" >&2
        exit 2
        ;;
esac

find_cores

if [ -n "$single" ]; then
    need_ht
fi

while :; do
    menu
    clear_screen
    new_report
    run_tests
    wait_for_enter
done
