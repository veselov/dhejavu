#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs inside the build container: /src is this repository (read-only), /out receives the image.
set -euo pipefail
work=$(mktemp -d)
root=$work/root
kernel=$(ls /lib/modules)
mkdir -p "$root"/{bin,mods,proc,sys,dev}

# programs
cmake -S /src -B "$work/build" -DDHEJAVU_STATIC=ON
cmake --build "$work/build"
cp "$work/build"/{dhejavu,hwinfo,pin0,dhejavu.sh,commit} "$root/bin/"
cp "$(command -v busybox)" "$root/bin/busybox"
for a in $("$root/bin/busybox" --list); do ln -sf busybox "$root/bin/$a"; done
install -m 755 /src/image/init "$root/init"

# kernel modules, in load order
for m in $(cat /src/image/modules.txt); do
    modprobe -S "$kernel" --show-depends "$m" | awk '$1 == "insmod" {print $2}'
done | awk '!seen[$0]++' | while read -r f; do
    name=$(basename "$f" .xz)
    if [[ $f == *.xz ]]; then xz -dc "$f" > "$root/mods/$name"; else cp "$f" "$root/mods/$name"; fi
    echo "$name" >> "$root/mods/order"
done

# initrd: Intel microcode first (uncompressed), then the root file system
mkdir -p "$work/ucode/kernel/x86/microcode"
cat /usr/lib/firmware/intel-ucode/* > "$work/ucode/kernel/x86/microcode/GenuineIntel.bin"
(cd "$work/ucode" && find . | cpio -o -H newc --quiet) > "$work/initrd.img"
(cd "$root" && find . | cpio -o -H newc --quiet -R 0:0 | zstd -q -10) >> "$work/initrd.img"

# disk image: one FAT32 partition, UEFI boot through Fedora's signed shim and GRUB
img=$work/dhejavu.img
part=$img@@1M
truncate -s 256M "$img"
sfdisk -q "$img" < /src/image/partitions.sfdisk
mformat -i "$part" -F -v DHEJAVU -N D4E7A5B1 -T 522240 -h 255 -s 63 -H 2048 ::
mmd -i "$part" ::EFI ::EFI/BOOT ::EFI/fedora ::dhejavu
mcopy -i "$part" /usr/lib/efi/shim/*/EFI/fedora/shimx64.efi ::EFI/BOOT/BOOTX64.EFI
mcopy -i "$part" /usr/lib/efi/shim/*/EFI/fedora/mmx64.efi /usr/lib/efi/grub2/*/EFI/fedora/grubx64.efi /src/image/grub.cfg ::EFI/BOOT/
mcopy -i "$part" /src/image/grub.cfg ::EFI/fedora/
mcopy -i "$part" "/lib/modules/$kernel/vmlinuz" ::dhejavu/vmlinuz
mcopy -i "$part" "$work/initrd.img" ::dhejavu/initrd.img

# licence, and where to get the source
cat > "$work/SOURCE.txt" <<EOF
DHejaVu, Copyright (C) 2026 Pawel Veselov
License: GNU GPL version 3 or later, see LICENSE.txt
Source:  https://github.com/veselov/dhejavu
Commit:  $(cat "$work/build/commit")
EOF
mcopy -i "$part" /src/LICENSE ::LICENSE.txt
mcopy -i "$part" "$work/SOURCE.txt" ::SOURCE.txt
cp --sparse=always "$img" /out/dhejavu.img
sha256sum "$root/bin/dhejavu" /out/dhejavu.img | sed "s#$root/bin/##"
