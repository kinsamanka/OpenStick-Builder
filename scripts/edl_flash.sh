#!/usr/bin/env bash
# Flash the generated firmware entirely over Qualcomm EDL (no fastboot step),
# growing rootfs to the end of the eMMC and verifying every write by read-back.
#
# usage: scripts/edl_flash.sh <files_dir> <backup_dir> <emmc_sectors>
#
#   files_dir     output of the build (gpt_both0.bin, aboot.mbn, hyp.mbn, rpm.mbn,
#                 sbl1.mbn, tz.mbn, boot.bin, rootfs.bin; optional sbc_1.0_8016.bin)
#   backup_dir    fsc.bin fsg.bin modem.bin modemst1.bin modemst2.bin persist.bin sec.bin
#                 read from the original firmware
#   emmc_sectors  eMMC size in 512-byte sectors, e.g. the size of orig_fw.bin / 512
#
# environment:
#   EDL=<path>    edl executable (default: edl)
#   DRY_RUN=1     only build the partition table and print the write plan
#
# Uses `edl ws`/`edl rs` (raw sector writes) on purpose: on some firehose
# loaders `edl e` returns success without erasing anything.

set -euo pipefail

[ $# -eq 3 ] || { sed -n '5,17p' "$0"; exit 1; }
F=$(realpath "$1"); B=$(realpath "$2"); N=$3
EDL=${EDL:-edl}
DRY_RUN=${DRY_RUN:-0}

W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

# --- partition table sized for this eMMC --------------------------------------
head -c $((34 * 512)) "$F/gpt_both0.bin" > "$W/disk.img"
truncate -s $((N * 512)) "$W/disk.img"
sfdisk -d "$W/disk.img" 2>/dev/null > "$W/table"
last=$(grep -c "start=" "$W/table")
# move last-lba to the end of this disk (backup entries + header take the
# final sectors) and grow the last partition (rootfs) up to it; the size is
# given explicitly because sfdisk would otherwise align the end down to 1 MiB
tl=$(awk '/^table-length:/{print $2}' "$W/table"); tl=${tl:-128}
lba=$((N - 2 - (tl * 128 + 511) / 512))
ln=$(grep -n 'start=' "$W/table" | tail -1 | cut -d: -f1)
st=$(sed -n "${ln}s/.*start= *\([0-9]*\).*/\1/p" "$W/table")
sed -i -e "s/^last-lba:.*/last-lba: $lba/" -e "/^device:/d" \
       -E -e "${ln}s/size= *[0-9]+/size=$((lba - st + 1))/" "$W/table"
sfdisk -q --no-reread "$W/disk.img" < "$W/table" >/dev/null 2>&1
dd if="$W/disk.img" of="$W/gpt_primary.bin" bs=512 count=34 status=none
dd if="$W/disk.img" of="$W/gpt_backup.bin" bs=512 skip=$((N - 33)) status=none

sfdisk -J "$W/disk.img" | python3 -c '
import json, sys
for p in json.load(sys.stdin)["partitiontable"]["partitions"]:
    print(p["name"], p["start"], p["size"])' > "$W/layout"

echo "Partition layout for $N sectors ($last partitions):"
column -t "$W/layout"

# --- image list ----------------------------------------------------------------
plan=()
add() { [ -f "$2" ] && plan+=("$1:$2") || echo "skip $1 (no $2)"; }
for p in sbl1 rpm tz hyp aboot; do add $p "$F/$p.mbn"; done
for p in sec modemst1 modemst2 fsc fsg modem persist; do add $p "$B/$p.bin"; done
add boot "$F/boot.bin"
add rootfs "$F/rootfs.bin"
# sbl1 from the DragonBoard 410c needs a matching CDT; a stale one from the
# original layout makes the device fall back to EDL on every boot.
if grep -q '^cdt ' "$W/layout" && [ -f "$F/sbc_1.0_8016.bin" ]; then
    head -c 2048 /dev/zero > "$W/cdt.bin"
    dd if="$F/sbc_1.0_8016.bin" of="$W/cdt.bin" conv=notrunc status=none
    plan+=("cdt:$W/cdt.bin")
fi

# rootfs.bin is an Android sparse image; EDL needs it raw
unsparse() {
    if [ "$(od -An -tx4 -N4 "$1" | tr -d ' ')" = "ed26ff3a" ]; then
        command -v simg2img >/dev/null || { echo "simg2img needed (android-sdk-libsparse-utils)" >&2; exit 1; }
        simg2img "$1" "$W/$(basename "$1").raw"; echo "$W/$(basename "$1").raw"
    else echo "$1"; fi
}

if [ "$DRY_RUN" = 1 ]; then
    echo "Write plan:"
    echo "  gpt primary @0, backup @$((N - 33))"
    for e in "${plan[@]}"; do
        n=${e%%:*}; f=${e#*:}
        s=$(awk -v p="$n" '$1==p{print $2}' "$W/layout")
        printf "  %-9s @%-8s %s\n" "$n" "$s" "$f"
    done
    exit 0
fi

# --- flash ---------------------------------------------------------------------
e() { "$EDL" "$@" > "$W/edl.log" 2>&1 || { tail -5 "$W/edl.log"; exit 1; }; }

wr() { # name start file
    local f=$3 sz n
    sz=$(stat -c%s "$f"); n=$(( (sz + 511) / 512 ))
    printf "%-9s @%-8s %8s sectors  " "$1" "$2" "$n"
    e ws "$2" "$f"
    e rs "$2" "$n" "$W/readback"
    cmp -s <(head -c "$sz" "$W/readback") "$f" && echo OK || { echo "VERIFY FAILED"; exit 1; }
    rm -f "$W/readback"
}

wr gpt 0 "$W/gpt_primary.bin"
wr gpt-bak $((N - 33)) "$W/gpt_backup.bin"
for e in "${plan[@]}"; do
    n=${e%%:*}; f=$(unsparse "${e#*:}")
    wr "$n" "$(awk -v p="$n" '$1==p{print $2}' "$W/layout")" "$f"
done
"$EDL" reset > /dev/null 2>&1 || true
echo "Done. Resize the filesystem after the first boot: resize2fs /dev/disk/by-partlabel/rootfs"
