#!/usr/bin/env bash
# H918 userdata installer through TWRP/ADB. No GPT or LAF changes.
set -euo pipefail
ADB=(adb -s LGH9182db4203e)
mode=${1:---preflight}
case "$mode" in --preflight) [[ $# -le 1 ]] ;; --flash) [[ $# == 4 ]] ;; *) false ;; esac || { echo 'Usage: --preflight OR --flash IMAGE EXPECTED_START_512 EXPECTED_SIZE_512' >&2; exit 2; }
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
report=$(probe) || die 'TWRP probe failed; no writes made'
printf '%s\n' "$report"
[[ $mode == --flash ]] || exit 0
img=$(realpath -e "$2")
[[ -f $img ]] || die 'Image is not a regular file'
[[ $3 =~ ^[0-9]+$ && $4 =~ ^[0-9]+$ ]] || die 'Expected sector values must be decimal integers'
field(){ sed -n "s/^$1=//p" <<< "$report"; }
dev=$(field DEVICE); start=$(field START_512); size=$(field SIZE_512)
[[ $dev =~ ^/dev/block/sd[a-z][0-9]+$ && $start == "$3" && $size == "$4" ]] || die 'TWRP userdata geometry does not match supplied mainline inventory'
[[ $(field BUSY) == 0 && $(field HOLDERS) == 0 ]] || die 'Unmount data and deactivate dm-crypt/holders in recovery before retrying'
bytes=$(stat -c %s "$img"); block=1048576
(( bytes > 0 && bytes % block == 0 && bytes <= size * 512 )) || die 'Image must fit userdata and be aligned to 1 MiB'
[[ $(blkid -p -s TYPE -o value "$img") == ext4 ]] || die 'Expected raw ext4 image, not a GPT or Android sparse image'
e2fsck -fn "$img" || die 'Host ext4 check failed'
debugfs -R 'cat /etc/h918-rootfs' "$img" 2>/dev/null | grep -q 'LG-H918' || die 'Missing H918 rootfs marker'
# Test non-PTY binary stdin before any block write.
localtest=$(head -c 1048576 /dev/zero | sha256sum | awk '{print $1}')
remotetest=$(head -c 1048576 /dev/zero | "${ADB[@]}" shell -T 'sha256sum' | tr -d '\r' | awk '{print $1}')
[[ $localtest == "$remotetest" ]] || die 'ADB binary transfer test failed'
expected=$(sha256sum "$img" | awk '{print $1}')
echo "Image: $img ($bytes bytes) SHA256=$expected"
echo "Target: $dev (start=$start size=$size sectors)"
echo 'This erases Android userdata. LAF, recovery and GPT are not written.'
read -r -p 'Type FLASH H918 USERDATA to continue: ' answer
[[ $answer == 'FLASH H918 USERDATA' ]] || die 'Cancelled'
# Check identity and mount status again immediately before writing.
newreport=$(probe) || die 'Recheck failed'
[[ $(grep -E '^(DEVICE|START_512|SIZE_512|BUSY|HOLDERS)=' <<< "$report") == "$(grep -E '^(DEVICE|START_512|SIZE_512|BUSY|HOLDERS)=' <<< "$newreport")" ]] || die 'Target changed'
"${ADB[@]}" shell -T "dd of=$dev bs=$block && sync" < "$img"
# Hash only the number of bytes written, not the entire larger partition.
actual=$("${ADB[@]}" exec-out "dd if=$dev bs=$block count=$((bytes/block)) 2>/dev/null" | sha256sum | awk '{print $1}')
[[ $actual == "$expected" ]] || die 'Readback mismatch; do not flash LAF or boot userdata'
echo "PASS: userdata image readback SHA256=$actual"
echo 'Filesystem is not expanded yet. Resize offline using the known-good mainline rescue and compatible e2fsprogs.'
