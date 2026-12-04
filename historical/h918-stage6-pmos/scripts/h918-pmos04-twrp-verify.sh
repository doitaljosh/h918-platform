#!/usr/bin/env bash
# H918: read-only verification of the existing userdata write.
set -euo pipefail
ADB=(adb -s LGH9182db4203e)
mode=${1:---verify}
case "$mode" in --verify|--chunks) ;; *) echo 'Usage: --verify|--chunks [IMAGE]' >&2; exit 2;; esac
img=$(realpath -e "${2:-$HOME/h918-mainline/h918-stage6-pmos/h918-pmos-rootfs.ext4}")
die(){ echo "ERROR: $*" >&2; exit 1; }
remote(){ "${ADB[@]}" shell -T "$1" | tr -d '\r'; }
probe(){
remote 'set -e
v=$(getprop ro.twrp.version); [ -n "$v" ] || { echo "Not TWRP" >&2; exit 1; }
[ "$(id -u)" = 0 ] || exit 1
p=""
for f in $(find /dev/block -name userdata 2>/dev/null); do
    q=$(readlink -f "$f")
    [ -b "$q" ] || continue
    [ -z "$p" ] || [ "$p" = "$q" ] || { echo "Ambiguous userdata links" >&2; exit 1; }
    p=$q
done
[ -n "$p" ] || { echo "No userdata block device" >&2; exit 1; }
n=${p##*/}; s=/sys/class/block/$n
[ -f "$s/partition" ] || exit 1
grep -qx PARTNAME=userdata "$s/uevent" || { echo "GPT partition label not verified" >&2; exit 1; }
case "$p" in /dev/block/sd[a-z][0-9]*) ;; *) echo "Unexpected UFS path $p" >&2; exit 1;; esac
mm=$(cat "$s/dev")
echo TWRP="$v"
echo DEVICE="$p"
echo START_512=$(cat "$s/start")
echo SIZE_512=$(cat "$s/size")
echo MAJMIN="$mm"
echo "--- Mounts ---"
cat /proc/mounts
echo "--- Identification ---"
blkid "$p" 2>/dev/null || true
if awk -v mm="$mm" '\''$3==mm || $5=="/data" || $5 ~ /^\/data\// {found=1} END {exit !found}'\'' /proc/self/mountinfo; then echo BUSY=1; else echo BUSY=0; fi
if [ -n "$(ls -A "$s/holders")" ]; then echo HOLDERS=1; else echo HOLDERS=0; fi
if [ -r /proc/swaps ]; then cat /proc/swaps; fi
for x in dd sha256sum sync; do command -v "$x" >/dev/null || exit 1; done'
}
report=$(probe) || die 'TWRP probe failed'
printf '%s\n' "$report"
field(){ sed -n "s/^$1=//p" <<< "$report"; }
dev=$(field DEVICE)
[[ $dev == /dev/block/sda20 && $(field START_512) == 14804016 && $(field SIZE_512) == 109559808 ]] || die 'Unexpected H918 userdata geometry'
[[ $(field BUSY) == 0 && $(field HOLDERS) == 0 ]] || die 'Userdata must be unmounted with no holders'
block=1048576
bytes=$(stat -c %s "$img")
[[ -f $img && $bytes == 4294967296 ]] || die 'Expected original 4 GiB image'
expected=$(sha256sum "$img" | awk '{print $1}')
[[ $expected == 107f4a8c82f4de4a83e1285134ffe8fd2d7bf595cb956aa2f79f07d502ff762f ]] || die "Host image differs from original flash hash: $expected"
count=$((bytes/block))
remote_hash(){
    local skip=$1 n=$2 raw hash
    raw=$(remote "set -e; set -o pipefail; dd if=$dev bs=$block skip=$skip count=$n | sha256sum") || return 1
    hash=$(awk 'NR==1 {print $1}' <<< "$raw")
    [[ $hash =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$hash"
}
# No block-device writes are made. dd's record counts remain on stderr.
if [[ $mode == --verify ]]; then
    actual=$(remote_hash 0 "$count") || die 'On-device hash command failed'
    printf 'Host SHA256:   %s\nDevice SHA256: %s\n' "$expected" "$actual"
    [[ $actual == "$expected" ]] || die 'On-device hash mismatch; run --chunks for localization. Do not mount or resize.'
    echo 'PASS: original 4 GiB image matches userdata. No reflash required.'
    exit 0
fi
chunk=64
bad=0
for ((off=0;off<count;off+=chunk)); do
    n=$chunk; if ((off+n>count)); then n=$((count-off)); fi
    want=$(dd if="$img" bs=$block skip=$off count=$n status=none | sha256sum | awk '{print $1}')
    got=$(remote_hash "$off" "$n") || die "Read failed at $off MiB"
    if [[ $want == "$got" ]]; then
        printf 'PASS: offset=%s MiB length=%s MiB\n' "$off" "$n"
    else
        printf 'MISMATCH: offset=%s MiB length=%s MiB host=%s device=%s\n' "$off" "$n" "$want" "$got"
        bad=$((bad+1))
    fi
done
printf 'Mismatched chunks: %s\n' "$bad"
((bad==0)) || exit 1
