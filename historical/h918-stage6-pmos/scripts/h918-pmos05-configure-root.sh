#!/bin/bash
# Configure staged or installed H918 userspace without reformatting userdata.
# Device mode runs in the existing Alpine rescue environment, not in TWRP.
set -euo pipefail
umask 022
fail(){ echo "ERROR: $*" >&2; exit 1; }
[[ $(id -u) == 0 ]] || fail 'run as root'
MODE=${1:-}; R=''; MOUNTED=0
case "$MODE" in
 --device) [[ $# == 2 ]] || fail 'usage: --device KERNELRELEASE'; KREL=$2;;
 --staged) [[ $# == 3 ]] || fail 'usage: --staged ROOTFS KERNELRELEASE'; R=$(readlink -f "$2"); KREL=$3; [[ "$R" == */h918-stage6-pmos/rootfs ]] || fail 'unexpected staging path';;
 *) fail 'usage: --device KERNELRELEASE or --staged ROOTFS KERNELRELEASE';;
esac
[[ "$KREL" =~ ^[A-Za-z0-9._+-]+$ ]] || fail 'invalid kernel release'
cleanup(){
 if [[ "$MOUNTED" == 1 ]]; then
   sync
   umount "$R" || { echo "ERROR: could not unmount $R" >&2; return 1; }
 fi
}
trap cleanup EXIT
if [[ "$MODE" == --device ]]; then
 P=''; DEV=''
 for d in /sys/class/block/sd*; do
   [[ -f "$d/partition" ]] || continue
   grep -qx 'PARTNAME=userdata' "$d/uevent" || continue
   grep -qx 'PARTUUID=cf184115-1356-3beb-2036-1b43ba949b04' "$d/uevent" || continue
   [[ -z "$P" ]] || fail 'duplicate userdata identity'
   P=$d; DEV=/dev/${d##*/}
 done
 [[ -n "$P" && -b "$DEV" ]] || fail 'exact userdata not found'
 [[ $(cat "$P/start") == 14804016 && $(cat "$P/size") == 109559808 ]] || fail 'geometry mismatch'
 [[ -z $(ls -A "$P/holders") ]] || fail 'userdata has holders'
 MAJMIN=$(cat "$P/dev")
 if awk -v d="$MAJMIN" '$3==d{f=1} END{exit !f}' /proc/self/mountinfo; then fail 'userdata already mounted; unmount it first'; fi
 ID=$(blkid "$DEV")
 [[ "$ID" == *'UUID="c058f936-31ef-4a7d-9eb7-9462db3562c5"'* && "$ID" == *'TYPE="ext4"'* ]] || fail 'filesystem identity mismatch'
 R=/mnt/h918-pmos-config; mkdir -p "$R"; [[ -z $(ls -A "$R") ]] || fail 'mountpoint not empty'
 mount -t ext4 -o rw,noatime "$DEV" "$R"; MOUNTED=1
fi
[[ -f "$R/etc/os-release" ]] || fail 'not a Linux rootfs'
grep -qx 'LG-H918 Stage6 persistent rootfs' "$R/etc/h918-rootfs" || fail 'installation marker mismatch'
grep -Eq '^UUID=c058f936-31ef-4a7d-9eb7-9462db3562c5[[:space:]]+/[[:space:]]+ext4[[:space:]]' "$R/etc/fstab" || fail 'fstab root UUID mismatch'
[[ -x "$R/usr/lib/systemd/systemd" ]] || fail 'systemd executable missing'
[[ -s "$R/lib/modules/$KREL/modules.dep" ]] || fail "matching modules.dep missing ($KREL)"
for name in brcmfmac hci_uart; do
 [[ -n $(find "$R/lib/modules/$KREL" -type f -name "$name.ko*" -print -quit) ]] || fail "module missing: $name"
done
for f in brcmfmac4358-pcie.bin brcmfmac4358-pcie.txt BCM.lg,h918.hcd; do
 [[ -s "$R/lib/firmware/brcm/$f" ]] || fail "firmware missing: $f"
done
for f in adsp.mbn slpi.mbn modem.mbn mba.mbn venus.mbn; do
 [[ -s "$R/lib/firmware/qcom/msm8996/$f" ]] || fail "firmware missing: $f"
done
# Make sure systemd and getty units are actually installed. usrmerge uses this path.
U=/usr/lib/systemd/system
for u in multi-user.target serial-getty@.service sshd.service NetworkManager.service bluetooth.service; do
 [[ -e "$R$U/$u" ]] || fail "unit missing: $u"
done
for d in dev proc sys run; do
 [[ ! -L "$R/$d" ]] || fail "unsafe mountpoint $d"; mkdir -p "$R/$d"
done
STAMP=$(date +%Y%m%d-%H%M%S)-$$
B="$R/etc/h918-pmos05-backups/$STAMP"; mkdir -p "$B"; chmod 0700 "$B"
backup(){ local p=$1; if [[ -e "$R/$p" || -L "$R/$p" ]]; then mkdir -p "$B/$(dirname "$p")"; cp -a "$R/$p" "$B/$p"; fi; }
write(){ local p=$1; backup "$p"; mkdir -p "$R/$(dirname "$p")"; cat > "$R/$p.h918-tmp-$$"; chmod 0644 "$R/$p.h918-tmp-$$"; mv -f "$R/$p.h918-tmp-$$" "$R/$p"; }
link(){ local p=$1 target=$2; backup "$p"; mkdir -p "$R/$(dirname "$p")"; [[ ! -d "$R/$p" || -L "$R/$p" ]] || fail "directory at $p"; rm -f "$R/$p"; ln -s "$target" "$R/$p"; }
mask(){ link "etc/systemd/system/$1" /dev/null; }
# Remove prior ready flag until all checks/configuration are complete.
backup etc/h918-native-ready; rm -f "$R/etc/h918-native-ready"
write etc/systemd/network/10-h918-usb.link <<'EOF'
[Match]
MACAddress=02:89:96:00:00:01

[Link]
NamePolicy=
Name=usb0
MACAddressPolicy=none
EOF
write etc/NetworkManager/conf.d/90-h918-usb.conf <<'EOF'
[device-h918-usb]
match-device=interface-name:usb0
managed=0
EOF
write etc/systemd/system/h918-usb-network.service <<'EOF'
[Unit]
Description=H918 persistent USB rescue Ethernet address
After=systemd-udev-trigger.service
Before=network-pre.target NetworkManager.service sshd.service
Wants=network-pre.target
ConditionPathExists=/sys/class/net/usb0

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=PATH=/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=/bin/sh -ec 'ip link set dev usb0 up; ip addr replace 192.168.7.2/24 dev usb0'

[Install]
WantedBy=multi-user.target
EOF
write etc/modules-load.d/90-h918-wireless.conf <<'EOF'
brcmfmac
hci_uart
EOF
write etc/modprobe.d/90-h918-remoteproc-defer.conf <<'EOF'
# Prevent OF modalias autoload until remote processor carveouts are verified.
blacklist qcom_q6v5_pas
blacklist qcom_q6v5_mss
blacklist qcom_q6v5_adsp
EOF
write etc/systemd/journald.conf.d/10-h918.conf <<'EOF'
[Journal]
Storage=persistent
SystemMaxUse=128M
RuntimeMaxUse=32M
EOF
mkdir -p "$R/var/log/journal"
# Preserve existing rescue gadget. First-boot policy: static IP, no USB DHCP/routing manager,
# no EFI boot updater or automatic repartitioning. All masks are reversible.
for u in routewrangler.service unudhcpd@.service systemd-boot-update.service systemd-boot-clear-sysfail.service systemd-repart.service systemd-repart@.service systemd-repart.socket; do mask "$u"; done
# Prevent network-online waits from delaying the first console boot.
mask NetworkManager-wait-online.service
# Only mask USB managers if supplied by this bootstrap; the log did not list them.
for u in usb-moded.service postmarketos-usb-moded.service; do
 if [[ -e "$R$U/$u" || -e "$R/etc/systemd/system/$u" ]]; then mask "$u"; fi
done
link etc/systemd/system/default.target "$U/multi-user.target"
link etc/systemd/system/multi-user.target.wants/h918-usb-network.service ../h918-usb-network.service
link etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service "$U/serial-getty@.service"
for u in sshd.service NetworkManager.service bluetooth.service; do
 link "etc/systemd/system/multi-user.target.wants/$u" "$U/$u"
done
# Ensure the configured user has a usable public key. Do not replace existing keys.
USERLINE=$(awk -F: '$1=="doitaljosh" {print; exit}' "$R/etc/passwd")
[[ -n "$USERLINE" ]] || fail 'doitaljosh account missing'
IFS=: read -r user pw uid gid gecos home shell <<< "$USERLINE"
[[ "$home" == /home/doitaljosh && "$uid" =~ ^[0-9]+$ && "$gid" =~ ^[0-9]+$ ]] || fail 'unexpected user account metadata'
[[ ! -L "$R$home/.ssh" ]] || fail 'unexpected ssh directory symlink'
mkdir -p "$R$home/.ssh"; chmod 0700 "$R$home/.ssh"; chown "$uid:$gid" "$R$home/.ssh"
KEY="$R$home/.ssh/authorized_keys"
[[ ! -L "$KEY" ]] || fail 'unexpected authorized_keys symlink'
if [[ ! -s "$KEY" ]]; then
 if [[ "$MODE" == --device && -s /root/.ssh/authorized_keys ]]; then cp /root/.ssh/authorized_keys "$KEY"
 elif [[ "$MODE" == --staged && -s /home/doitaljosh/.ssh/id_ed25519.pub ]]; then cp /home/doitaljosh/.ssh/id_ed25519.pub "$KEY"
 else fail 'no public key found for doitaljosh'; fi
fi
chmod 0600 "$KEY"; chown "$uid:$gid" "$KEY"
# Bootloader-independent rescue uses a file on removable SD. Readiness marker is
# written only after successful configuration; exact release must match uname -r.
printf '%s\n' "$KREL" | write etc/h918-native-ready
sync
printf 'PASS: H918 native configuration ready\nRoot: %s\nKernel release: %s\nBackups: %s\n' "$R" "$KREL" "$B"
