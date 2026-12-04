#!/usr/bin/env bash
# H918 PMOS03: incremental Kconfig migration. No partition writes or flashing.
set -euo pipefail
mode=${1:---configure-only}
case "$mode" in --configure-only|--build) ;; *) echo "Usage: $0 [--configure-only|--build]" >&2; exit 2;; esac
P=$(realpath "${H918_ROOT:-$HOME/h918-mainline}")
K="$P/linux-h918"; O="$P/build-h918-native"; C="$O/.config"
R="$P/h918-stage6-pmos/rootfs"; E="$P/h918-stage5-native/gpu-firmware"
D="$P/h918-stage6-pmos/backups"
fail(){ echo "ERROR: $*" >&2; exit 1; }
[[ $E != *' '* ]] || fail 'Whitespace in embedded firmware directory is unsupported'
[[ -s $C && -x $K/scripts/config && -f $K/Makefile ]] || fail 'Existing kernel/config not found'
[[ -f $R/etc/os-release && -f $R/etc/h918-rootfs ]] || fail 'Exported, marked H918 rootfs not found'
for path in "$R/lib" "$R/lib/firmware" "$R/etc"; do
    resolved=$(realpath -e "$path") || fail "Missing $path"
    [[ $resolved == "$R/"* ]] || fail "Path escapes staged rootfs: $path -> $resolved"
done
# Do not trust an absolute symlink in the staging tree to point inside it.
for f in brcmfmac4358-pcie.bin brcmfmac4358-pcie.txt BCM.lg,h918.hcd; do
    [[ -s $R/lib/firmware/brcm/$f ]] || fail "Missing target firmware $f"
    resolved=$(realpath -e "$R/lib/firmware/brcm/$f")
    [[ $resolved == "$R/"* ]] || fail "Firmware path escapes rootfs: $f"
done
for f in adsp.mbn slpi.mbn modem.mbn mba.mbn venus.mbn; do
    [[ -s $R/lib/firmware/qcom/msm8996/$f ]] || fail "Missing consolidated $f"
done
gpu=(qcom/a530_pm4.fw qcom/a530_pfp.fw qcom/a530v3_gpmu.fw2 qcom/a530_zap.mdt)
for f in "${gpu[@]}"; do [[ -s $E/$f ]] || fail "Missing embedded GPU firmware: $E/$f"; done
if ! compgen -G "$R/lib/firmware/regulatory.db*" >/dev/null; then
    echo 'WARNING: regulatory.db not found; check wireless-regdb package before deployment' >&2
fi
mkdir -p "$D"
stamp=$(date +%Y%m%d-%H%M%S)-$$
B="$D/pmos03-before-$stamp.config"
cp -p "$C" "$B"
git -C "$K" diff --binary HEAD > "$D/pmos03-source-$stamp.patch"
# The source diff does not include untracked files; we never edit source files.
sc(){ "$K/scripts/config" --file "$C" "$@"; }
val(){ sed -n "s/^CONFIG_$1=//p" "$2"; }
assert_y(){ [[ $(val "$1" "$C") == y ]] || fail "CONFIG_$1 must be built in (actual: $(val "$1" "$C"))"; }
assert_m(){ [[ $(val "$1" "$C") == m ]] || fail "CONFIG_$1 must be a module (actual: $(val "$1" "$C"))"; }
# Validate known boot-critical settings BEFORE changing anything.
critical=(BLK_DEV_INITRD DEVTMPFS SCSI BLK_DEV_SD SCSI_UFSHCD SCSI_UFSHCD_PLATFORM SCSI_UFS_QCOM PHY_QCOM_QMP_UFS EXT4_FS MMC MMC_BLOCK MMC_SDHCI_MSM USB_GADGET USB_DWC3 USB_CONFIGFS USB_CONFIGFS_ACM USB_CONFIGFS_ECM CONFIGFS_FS PHY_QCOM_QUSB2 DRM DRM_MSM DRM_MSM_DPU DRM_MSM_DSI DRM_PANEL_LG_SW49407 BACKLIGHT_QCOM_WLED BACKLIGHT_H918_SECOND TOUCHSCREEN_LG_SW49407 INPUT_EVDEV I2C_QUP SPI_QUP SPMI_MSM_PMIC_ARB PINCTRL_MSM8996 PINCTRL_QCOM_SPMI_PMIC REGULATOR_QCOM_SMD_RPM QCOM_SMD_RPM RPMSG_QCOM_SMD QCOM_SMEM QCOM_SCM ARM_SMMU MSM_GCC_8996 MSM_MMCC_8996 QCOM_CLK_SMD_RPM PCIE_QCOM SERIAL_MSM SERIAL_DEV_BUS SERIAL_DEV_CTRL_TTYPORT)
for k in "${critical[@]}"; do assert_y "$k"; done
# Preserve every existing built-in power, clock, storage, graphics, bus and USB symbol.
# These families are not candidates for this pass.
mapfile -t protected < <(sed -n 's/^CONFIG_\([^=]*\)=y$/\1/p' "$B" | grep -E '^(DRM_|BACKLIGHT_|TOUCHSCREEN_|REGULATOR_|PINCTRL_|GPIOLIB|GPIO_|MFD_|SPMI|QCOM_CLK_|MSM_GCC_|MSM_MMCC_|ARM_SMMU|IOMMU_|PHY_QCOM_|PCIE_QCOM|USB_|SCSI_UFS|MMC_|I2C_|SPI_|SERIAL_|QCOM_SMD_RPM|RPMSG_QCOM_(SMD|GLINK_RPM)|QCOM_(SMEM|SMP2P|RPMPD))' || true)
committed=0
restore(){ rc=$?; if (( ! committed )); then cp -p "$B" "$C"; echo "Restored original .config: $B" >&2; fi; exit "$rc"; }
trap restore EXIT
# systemd infrastructure and firmware loading remain built in.
core=(MODULES MODULE_UNLOAD FW_LOADER CGROUPS MEMCG CGROUP_PIDS CGROUP_SCHED BPF_SYSCALL CGROUP_BPF NAMESPACES UTS_NS IPC_NS USER_NS PID_NS NET_NS DEVTMPFS DEVTMPFS_MOUNT TMPFS TMPFS_XATTR TMPFS_POSIX_ACL FHANDLE INOTIFY_USER SIGNALFD TIMERFD EPOLL SECCOMP SECCOMP_FILTER PROC_FS SYSFS UNIX UNIX98_PTYS POSIX_MQUEUE BLK_DEV_LOOP AUTOFS_FS)
for k in "${core[@]}"; do sc --enable "$k"; done
# Bool protocol flags stay y even when their parent driver is a module.
for k in CFG80211 BRCMFMAC BRCMUTIL BT BT_HCIUART BT_BCM BT_RFCOMM BT_BNEP BT_HIDP; do sc --module "$k"; done
for k in BRCMFMAC_PCIE BT_HCIUART_H4 BT_HCIUART_BCM BT_HCIUART_SERDEV BT_BREDR; do sc --enable "$k"; done
# If enabled already, move these later subsystems to modules. Do not turn on
# disabled drivers or touch DT nodes/reserved memory. Leave transport cores alone.
optional=(MAC80211 QRTR QRTR_SMD QRTR_TUN QCOM_Q6V5_COMMON QCOM_Q6V5_ADSP QCOM_Q6V5_MSS QCOM_Q6V5_PAS QCOM_SYSMON QCOM_RPROC_COMMON RPMSG_CHAR RPMSG_CTRL RPMSG_QCOM_GLINK_SMEM SND_SOC_MSM8996 SND_SOC_QDSP6 SND_SOC_WCD9335 SND_SOC_WSA881X VIDEO_QCOM_VENUS VIDEO_QCOM_CAMSS)
requested=()
for k in "${optional[@]}"; do
    case $(val "$k" "$B") in y|m) sc --module "$k"; requested+=("$k");; esac
done
sc --set-str EXTRA_FIRMWARE "${gpu[*]}"
sc --set-str EXTRA_FIRMWARE_DIR "$E"
sc --set-str LOCALVERSION "-h918-pmos03-$stamp"
sc --disable LOCALVERSION_AUTO
make -C "$K" O="$O" ARCH=arm64 LLVM=1 olddefconfig
for k in "${critical[@]}" "${protected[@]}" "${core[@]}" BRCMFMAC_PCIE BT_HCIUART_H4 BT_HCIUART_BCM BT_HCIUART_SERDEV BT_BREDR; do assert_y "$k"; done
for k in CFG80211 BRCMFMAC BRCMUTIL BT BT_HCIUART BT_BCM BT_RFCOMM BT_BNEP BT_HIDP; do assert_m "$k"; done
[[ $(val EXTRA_FIRMWARE "$C") == \""${gpu[*]}"\" ]] || fail 'Embedded firmware list changed unexpectedly'
for k in "${requested[@]}"; do
    v=$(val "$k" "$C")
    [[ $v == m ]] || echo "REVIEW: CONFIG_$k resolved to ${v:-disabled}; check dependency before enabling that subsystem" >&2
    [[ $v == m || $v == y ]] || fail "Previously enabled CONFIG_$k disappeared"
done
# Audit all changes; no automatic activation of new remoteproc DT nodes.
report="$D/pmos03-config-$stamp.diff"
if [[ -x $K/scripts/diffconfig ]]; then "$K/scripts/diffconfig" "$B" "$C" > "$report"; else diff -u "$B" "$C" > "$report" || [[ $? == 1 ]]; fi
cat "$report"
committed=1
trap - EXIT
echo "Configuration ready. Original: $B; changes: $report"
if [[ $mode == --configure-only ]]; then
    echo 'No compilation, rootfs module installation or partition writes performed.'
    exit 0
fi
make -C "$K" O="$O" ARCH=arm64 LLVM=1 -j"$(nproc)" Image dtbs modules
KREL=$(make -s -C "$K" O="$O" ARCH=arm64 LLVM=1 kernelrelease)
[[ $KREL == *h918-pmos03-* && $KREL != */* ]] || fail "Unexpected kernelrelease: $KREL"
# Refuse to reuse a module directory belonging to a different build.
[[ ! -e $R/lib/modules/$KREL ]] || fail "Module directory already exists: $KREL"
if [[ -e $R/lib/modules ]]; then
    resolved=$(realpath -e "$R/lib/modules")
    [[ $resolved == "$R/"* ]] || fail 'Module path escapes rootfs'
fi
sudo make -C "$K" O="$O" ARCH=arm64 LLVM=1 INSTALL_MOD_PATH="$R" modules_install
sudo depmod -b "$R" "$KREL"
for m in brcmfmac brcmutil cfg80211 bluetooth hci_uart btbcm; do
    modinfo -b "$R" -k "$KREL" -F filename "$m" || fail "Missing module: $m"
    vermagic=$(modinfo -b "$R" -k "$KREL" -F vermagic "$m")
    [[ ${vermagic%% *} == "$KREL" ]] || fail "Vermagic mismatch for $m: $vermagic"
done
sudo mkdir -p "$R/etc/modules-load.d"
printf '%s\n' brcmfmac hci_uart | sudo tee "$R/etc/modules-load.d/90-h918-wireless.conf" >/dev/null
printf '%s\n' "$KREL" > "$P/h918-stage6-pmos/kernelrelease-pmos03.txt"
echo "Built and installed modules for $KREL. No LAF or userdata writes performed."
