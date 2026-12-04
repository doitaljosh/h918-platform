#!/usr/bin/env bash
# Audit or restore H918 rescue-critical built-in drivers. No partition writes.
set -euo pipefail
mode=${1:---audit}
case "$mode" in --audit|--fix) ;; *) echo "Usage: $0 [--audit|--fix]" >&2; exit 2;; esac
P=$(realpath "${H918_ROOT:-$HOME/h918-mainline}")
K="$P/linux-h918"; O="$P/build-h918-native"; C="$O/.config"
D="$P/h918-stage6-pmos/backups"
[[ -s $C && -x $K/scripts/config ]] || { echo 'Missing kernel/config'; exit 1; }
# Exact symbols from PMOS03 and the earlier working H918 configuration.
critical=(
 BLK_DEV_INITRD RD_GZIP DEVTMPFS DEVTMPFS_MOUNT TMPFS PROC_FS SYSFS CONFIGFS_FS
 TTY UNIX98_PTYS NET NETDEVICES UNIX INET PACKET IPV6
 SCSI BLK_DEV_SD SCSI_UFSHCD SCSI_UFSHCD_PLATFORM SCSI_UFS_QCOM PHY_QCOM_QMP_UFS
 EXT4_FS MMC MMC_BLOCK MMC_SDHCI MMC_SDHCI_PLTFM MMC_SDHCI_MSM
 FAT_FS VFAT_FS NLS NLS_CODEPAGE_437 NLS_ISO8859_1 BLK_DEV_LOOP
 USB_GADGET USB_DWC3 USB_DWC3_QCOM USB_CONFIGFS USB_CONFIGFS_ACM USB_CONFIGFS_ECM
 USB_LIBCOMPOSITE USB_F_ACM USB_U_SERIAL USB_U_ETHER USB_F_ECM PHY_QCOM_QUSB2
 DRM DRM_MSM DRM_MSM_DPU DRM_MSM_DSI DRM_PANEL_LG_SW49407 DRM_FBDEV_EMULATION
 BACKLIGHT_QCOM_WLED BACKLIGHT_H918_SECOND VT VT_CONSOLE FRAMEBUFFER_CONSOLE
 INPUT INPUT_EVDEV KEYBOARD_GPIO INPUT_PM8941_PWRKEY TOUCHSCREEN_LG_SW49407
 I2C_QUP SPI_QUP SPMI_MSM_PMIC_ARB MFD_SPMI_PMIC PINCTRL_MSM8996 PINCTRL_QCOM_SPMI_PMIC
 REGULATOR_QCOM_SMD_RPM QCOM_SMD_RPM RPMSG_QCOM_SMD QCOM_SMEM QCOM_SCM
 ARM_SMMU MSM_GCC_8996 MSM_MMCC_8996 QCOM_CLK_SMD_RPM QCOM_RPMPD QCOM_SMP2P
 INTERCONNECT_QCOM_MSM8996 INTERCONNECT_QCOM_SMD_RPM
 THERMAL QCOM_TSENS QCOM_SPMI_TEMP_ALARM QCOM_SPMI_VADC POWER_SUPPLY
 SERIAL_MSM SERIAL_MSM_CONSOLE SERIAL_DEV_BUS SERIAL_DEV_CTRL_TTYPORT
 PCIE_QCOM PHY_QCOM_QMP_PCIE FW_LOADER MODULES
)
# Preserve host-side class drivers if already supported by the old config.
# Does not change DWC3's gadget/host role selection or DT wiring.
optional=(USB_STORAGE USB_XHCI_HCD USB_XHCI_PLATFORM HID HID_GENERIC USB_HID RTC_DRV_PM8XXX)
val(){ sed -n "s/^CONFIG_$1=//p" "$2"; }
audit(){
 local k v n=0
 for k in "${critical[@]}"; do
   v=$(val "$k" "$C")
   if [[ $v != y ]]; then printf 'NEEDS REVIEW: CONFIG_%s=%s\n' "$k" "${v:-unset}"; n=$((n+1)); fi
 done
 for k in "${optional[@]}"; do printf 'OPTIONAL: CONFIG_%s=%s\n' "$k" "$(val "$k" "$C")"; done
 printf 'Required built-in checks failing: %s\n' "$n"
 return "$((n != 0))"
}
# Report all prior built-ins demoted, including hidden dependency changes.
base=$(find "$D" -maxdepth 1 -name 'pmos03-before-*.config' -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2- || true)
if [[ -n $base && -f $base ]]; then
 echo "Comparing against $base (check that this is your first PMOS03 backup)"
 awk -F= 'NR==FNR {if ($2=="y" && $1 ~ /^CONFIG_/) old[$1]=1; next} /^CONFIG_/ {now[$1]=$2} END {for(k in old) if(now[k]!="y") print k " y -> " (now[k]==""?"unset":now[k])}' "$base" "$C" | sort
else echo 'No PMOS03 baseline found; checking explicit recovery requirements only.'; fi
if [[ $mode == --audit ]]; then audit; exit $?; fi
# Run only after all kernel builds in this output directory have completed.
mkdir -p "$D"
stamp=$(date +%Y%m%d-%H%M%S)-$$
backup="$D/pmos03-rescue-before-$stamp.config"
cp -p "$C" "$backup"
committed=0
trap 'rc=$?; if (( ! committed )); then cp -p "$backup" "$C"; echo "Restored $backup" >&2; fi; exit "$rc"' EXIT
for k in "${critical[@]}"; do "$K/scripts/config" --file "$C" --enable "$k"; done
# New release for the rebuilt kernel and matching modules.
"$K/scripts/config" --file "$C" --set-str LOCALVERSION "-h918-rescue-$stamp"
"$K/scripts/config" --file "$C" --disable LOCALVERSION_AUTO
make -C "$K" O="$O" ARCH=arm64 LLVM=1 olddefconfig
audit
for k in CFG80211 BRCMFMAC BRCMUTIL BT BT_HCIUART; do
 [[ $(val "$k" "$C") == m ]] || { echo "Unexpected wireless config: $k"; exit 1; }
done
[[ $(val EXTRA_FIRMWARE "$C") == $(val EXTRA_FIRMWARE "$backup") ]] || { echo 'Embedded firmware list changed'; exit 1; }
committed=1
trap - EXIT
echo "Rescue config validated. Backup: $backup"
echo 'Rebuild Image dtbs modules and install matching modules before packaging. No build or flash performed.'
