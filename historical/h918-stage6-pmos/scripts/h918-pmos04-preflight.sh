#!/usr/bin/env bash
# Collect H918 native-root deployment evidence. No device or config writes.
set -euo pipefail
P=$(realpath "${H918_ROOT:-$HOME/h918-mainline}")
R="$P/h918-stage6-pmos/rootfs"
O="$P/build-h918-native"
RAM="$P/build-h918-hw/h918-hw-initramfs.cpio.gz"
mode=${1:---host}
case "$mode" in --host|--with-phone|--phone-only) ;; *) echo "Usage: $0 [--host|--with-phone|--phone-only]" >&2; exit 2;; esac
section(){ printf '\n========== %s ==========\n' "$*"; }
phone_probe(){
cat <<'PHONE'
set -u
printf '\n=== LIVE BOOT ===\n'
uname -a
cat /proc/cmdline
cat /proc/mounts
printf '\n=== UFS USERDATA ===\n'
found=0
for p in /sys/class/block/sd*; do
    [ -f "$p/partition" ] || continue
    grep -qx 'PARTNAME=userdata' "$p/uevent" || continue
    found=$((found + 1))
    d="/dev/${p##*/}"
    echo "DEVICE=$d"
    cat "$p/uevent"
    printf 'START_512='; cat "$p/start"
    printf 'SIZE_512='; cat "$p/size"
    readlink -f "$p"
    if command -v blkid >/dev/null 2>&1; then blkid "$d" || true; fi
    if [ -d "$p/holders" ]; then ls -la "$p/holders"; fi
    if command -v blockdev >/dev/null 2>&1; then blockdev --getsize64 "$d" || true; fi
done
printf 'USERDATA_MATCHES=%s\n' "$found"
printf '\n=== PARTITION TABLE ===\n'
if command -v lsblk >/dev/null 2>&1; then
    lsblk -o NAME,MAJ:MIN,SIZE,TYPE,FSTYPE,PARTLABEL,PARTUUID,MOUNTPOINT || lsblk || true
fi
cat /proc/partitions
ls -l /dev/disk/by-partlabel /dev/disk/by-partuuid 2>/dev/null || true
printf '\n=== RESCUE TOOLS ===\n'
for cmd in blkid blockdev mkfs.ext4 e2fsck resize2fs mount umount switch_root tar dd sha256sum findmnt ip sshd dropbear; do
    printf '%s: ' "$cmd"
    command -v "$cmd" || echo MISSING
done
printf '\n=== REMOVABLE SD ===\n'
cat /sys/block/mmcblk0/device/type 2>/dev/null || true
if command -v blkid >/dev/null 2>&1; then blkid /dev/mmcblk0p1 /dev/mmcblk0p2 || true; fi
printf '\n=== USB ===\n'
ip link show usb0 2>/dev/null || true
ls -l /dev/ttyGS0 2>/dev/null || true
ls -l /sys/kernel/config/usb_gadget/ 2>/dev/null || true
PHONE
}
if [[ $mode == --phone-only ]]; then
    phone_probe
    exit 0
fi
[[ -f "$R/etc/h918-rootfs" && -s "$O/.config" && -s "$RAM" ]] || { echo 'Missing staged rootfs marker, kernel config or current rescue archive' >&2; exit 1; }
section 'HOST AND CONFIGURATION'
printf 'PROJECT=%s\nROOTFS=%s\n' "$P" "$R"
cat "$P/h918-stage6-pmos/kernelrelease-pmos03.txt" 2>/dev/null || true
cat "$O/include/config/kernel.release" 2>/dev/null || true
ls -lh "$O/arch/arm64/boot/Image" "$RAM"
sha256sum "$O/arch/arm64/boot/Image" "$RAM"
section 'RESCUE AUDIT'
if [[ -f "$P/h918-stage6-pmos/scripts/h918-pmos03-rescue-audit.sh" ]]; then
    bash "$P/h918-stage6-pmos/scripts/h918-pmos03-rescue-audit.sh" --audit || echo 'REVIEW: rescue audit failed'
fi
section 'ROOTFS MOUNTS (must be empty below staging directory)'
findmnt -rn -o TARGET | awk -v p="$R" '$0==p || index($0,p"/")==1'
section 'ROOTFS IDENTITY AND INIT'
sudo cat "$R/etc/os-release"
sudo ls -l "$R/sbin/init"
sudo file -L "$R/sbin/init"
sudo du -sh "$R" "$R/lib/firmware" "$R/lib/modules" 2>/dev/null || true
section 'ROOTFS FSTAB, DEVICEINFO AND PACKAGE WORLD'
for f in etc/fstab etc/deviceinfo etc/apk/world; do
    echo "--- $f ---"
    sudo cat "$R/$f" 2>/dev/null || true
done
section 'SYSTEMD UNIT INVENTORY'
sudo systemctl --root="$R" list-unit-files --no-pager | grep -Ei 'ssh|usb|network|bluetooth|qemu|modem|serial|getty|postmarket|nura|growfs|resize|mount|udev' || true
section 'SYSTEMD UNIT CONTENTS (selected names, no private key material)'
for d in etc/systemd/system usr/lib/systemd/system lib/systemd/system; do
    for n in sshd.service ssh.service sshd-keygen.service sshdgenkeys.service usb-moded.service systemd-networkd.service NetworkManager.service serial-getty@.service; do
        f="$R/$d/$n"
        if sudo test -f "$f" && ! sudo test -L "$f"; then
            echo "--- $d/$n ---"
            sudo cat "$f"
        fi
    done
done
section 'USB NETWORK CONFIGURATION'
for d in etc/systemd/network usr/lib/systemd/network etc/NetworkManager/conf.d usr/lib/NetworkManager/conf.d; do
    echo "--- $d ---"
    sudo ls -la "$R/$d" 2>/dev/null || true
done
section 'SSH KEY PRESENCE (names only)'
sudo ls -ld "$R/home/doitaljosh/.ssh" "$R/home/doitaljosh/.ssh/authorized_keys" "$R/root/.ssh/authorized_keys" 2>/dev/null || true
section 'WIRELESS AND CONSOLIDATED FIRMWARE'
for f in brcm/brcmfmac4358-pcie.bin brcm/brcmfmac4358-pcie.txt brcm/BCM.lg,h918.hcd qcom/msm8996/adsp.mbn qcom/msm8996/slpi.mbn qcom/msm8996/modem.mbn qcom/msm8996/mba.mbn qcom/msm8996/venus.mbn; do
    sudo ls -lh "$R/lib/firmware/$f" 2>/dev/null || echo "MISSING: $f"
done
sudo find "$R/lib/firmware" -maxdepth 1 -name 'regulatory.db*' -ls
section 'MATCHING MODULES'
krel=$(cat "$O/include/config/kernel.release")
for m in brcmfmac cfg80211 hci_uart bluetooth btbcm; do
    modinfo -b "$R" -k "$krel" -F filename "$m" || true
    modinfo -b "$R" -k "$krel" -F vermagic "$m" || true
done
section 'CURRENT INITRAMFS /init'
gzip -dc "$RAM" | cpio -i --quiet --to-stdout 'init' './init'
section 'CURRENT LAF PACKER'
cat "$P/h918-stage5-native/build_native.sh"
if [[ $mode == --with-phone ]]; then
    section 'LIVE PHONE READ-ONLY INVENTORY'
    if ! phone_probe | ssh -o BatchMode=yes -o ConnectTimeout=5 root@192.168.7.2 /bin/sh; then
        echo 'Live SSH unavailable. Run --phone-only | ssh manually, or execute the probe in the serial shell.'
    fi
fi
section 'DONE'
echo 'No partition, kernel config, initramfs or LAF modifications performed.'
