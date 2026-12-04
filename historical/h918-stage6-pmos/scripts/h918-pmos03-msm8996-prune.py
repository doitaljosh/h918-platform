#!/usr/bin/env python3
"""Conservative H918 SoC pruning. Audit by default; never writes phone storage."""
import argparse, datetime, os, pathlib, re, shutil, subprocess, sys

# Explicit candidates from the previous H918 7.4-rc3 configuration.
# No wildcard disabling of QCOM, PHY, MFD, ARM64, DRM or PMIC drivers.
CANDIDATES = set('''
CLK_ELIZA_CAMCC
CLK_ELIZA_DISPCC
CLK_ELIZA_GCC
CLK_ELIZA_GPUCC
CLK_ELIZA_TCSRCC
CLK_ELIZA_VIDEOCC
CLK_GFM_LPASS_SM8250
CLK_GLYMUR_CAMCC
CLK_GLYMUR_DISPCC
CLK_GLYMUR_EVACC
CLK_GLYMUR_GCC
CLK_GLYMUR_GPUCC
CLK_GLYMUR_TCSRCC
CLK_GLYMUR_VIDEOCC
CLK_HAWI_CAMCC
CLK_HAWI_GCC
CLK_HAWI_GPUCC
CLK_HAWI_TCSRCC
CLK_HAWI_VIDEOCC
CLK_KAANAPALI_CAMCC
CLK_KAANAPALI_DISPCC
CLK_KAANAPALI_GCC
CLK_KAANAPALI_GPUCC
CLK_KAANAPALI_TCSRCC
CLK_KAANAPALI_VIDEOCC
CLK_MAILI_VIDEOCC
CLK_NORD_CAMCC
CLK_NORD_DISPCC
CLK_NORD_GCC
CLK_NORD_GPUCC
CLK_NORD_TCSRCC
CLK_NORD_VIDEOCC
CLK_SHIKRA_AUDIOCORECC
CLK_SHIKRA_GCC
CLK_X1E80100_CAMCC
CLK_X1E80100_DISPCC
CLK_X1E80100_GCC
CLK_X1E80100_GPUCC
CLK_X1E80100_TCSRCC
DRM_MSM_DSI_10NM_PHY
DRM_MSM_DSI_20NM_PHY
DRM_MSM_DSI_28NM_8960_PHY
DRM_MSM_DSI_28NM_PHY
DRM_MSM_DSI_7NM_PHY
DWMAC_IPQ806X
INTERCONNECT_QCOM_ELIZA
INTERCONNECT_QCOM_GLYMUR
INTERCONNECT_QCOM_HAWI
INTERCONNECT_QCOM_KAANAPALI
INTERCONNECT_QCOM_MAILI
INTERCONNECT_QCOM_MILOS
INTERCONNECT_QCOM_MSM8916
INTERCONNECT_QCOM_MSM8953
INTERCONNECT_QCOM_NORD
INTERCONNECT_QCOM_QCM2290
INTERCONNECT_QCOM_QCS404
INTERCONNECT_QCOM_QCS615
INTERCONNECT_QCOM_QCS8300
INTERCONNECT_QCOM_QDU1000
INTERCONNECT_QCOM_SA8775P
INTERCONNECT_QCOM_SAR2130P
INTERCONNECT_QCOM_SC7180
INTERCONNECT_QCOM_SC7280
INTERCONNECT_QCOM_SC8180X
INTERCONNECT_QCOM_SC8280XP
INTERCONNECT_QCOM_SDM660
INTERCONNECT_QCOM_SDM670
INTERCONNECT_QCOM_SDM845
INTERCONNECT_QCOM_SDX75
INTERCONNECT_QCOM_SHIKRA
INTERCONNECT_QCOM_SM6115
INTERCONNECT_QCOM_SM6350
INTERCONNECT_QCOM_SM7150
INTERCONNECT_QCOM_SM8150
INTERCONNECT_QCOM_SM8250
INTERCONNECT_QCOM_SM8350
INTERCONNECT_QCOM_SM8450
INTERCONNECT_QCOM_SM8550
INTERCONNECT_QCOM_SM8650
INTERCONNECT_QCOM_SM8750
INTERCONNECT_QCOM_X1E80100
IPQ_APSS_5424
IPQ_APSS_6018
IPQ_APSS_PLL
IPQ_CMN_PLL
IPQ_GCC_5018
IPQ_GCC_5210
IPQ_GCC_5332
IPQ_GCC_5424
IPQ_GCC_6018
IPQ_GCC_8074
IPQ_GCC_9574
IPQ_GCC_9650
IPQ_NSSCC_5424
IPQ_NSSCC_9574
KEYBOARD_IMX_BBM_SCMI
MEDIATEK_MT6359_AUXADC
MMC_DW_EXYNOS
MMC_STM32_SDMMC
MSM_GCC_8916
MSM_GCC_8952
MSM_GCC_8953
MSM_GCC_8976
MSM_GCC_8994
MSM_GCC_8998
MSM_GPUCC_8998
MSM_MMCC_8994
MSM_MMCC_8998
PCI_MESON
PINCTRL_ELIZA
PINCTRL_GLYMUR
PINCTRL_HAWI
PINCTRL_IPQ5018
PINCTRL_IPQ5210
PINCTRL_IPQ5332
PINCTRL_IPQ5424
PINCTRL_IPQ6018
PINCTRL_IPQ8074
PINCTRL_IPQ9574
PINCTRL_IPQ9650
PINCTRL_KAANAPALI
PINCTRL_MAILI
PINCTRL_MILOS
PINCTRL_MILOS_LPASS_LPI
PINCTRL_MSM8916
PINCTRL_MSM8952
PINCTRL_MSM8953
PINCTRL_MSM8976
PINCTRL_MSM8994
PINCTRL_MSM8998
PINCTRL_NORD
PINCTRL_QCM2290
PINCTRL_QCS404
PINCTRL_QCS615
PINCTRL_QCS8300
PINCTRL_QDU1000
PINCTRL_SA8775P
PINCTRL_SC7180
PINCTRL_SC7280
PINCTRL_SC7280_LPASS_LPI
PINCTRL_SC8180X
PINCTRL_SC8280XP
PINCTRL_SC8280XP_LPASS_LPI
PINCTRL_SDM660
PINCTRL_SDM670
PINCTRL_SDM845
PINCTRL_SDX75
PINCTRL_SHIKRA
PINCTRL_SM4450
PINCTRL_SM6115
PINCTRL_SM6115_LPASS_LPI
PINCTRL_SM6125
PINCTRL_SM6350
PINCTRL_SM6350_LPASS_LPI
PINCTRL_SM6375
PINCTRL_SM7150
PINCTRL_SM8150
PINCTRL_SM8250
PINCTRL_SM8250_LPASS_LPI
PINCTRL_SM8350
PINCTRL_SM8450
PINCTRL_SM8450_LPASS_LPI
PINCTRL_SM8550
PINCTRL_SM8550_LPASS_LPI
PINCTRL_SM8650
PINCTRL_SM8650_LPASS_LPI
PINCTRL_SM8750
PINCTRL_X1E80100
QCS_CAMCC_615
QCS_DISPCC_615
QCS_GCC_404
QCS_GCC_615
QCS_GCC_8300
QCS_GPUCC_615
QCS_VIDEOCC_615
QDU_ECPRICC_1000
QDU_GCC_1000
RTC_DRV_IMX_BBM_SCMI
SA_CAMCC_8775P
SA_DISPCC_8775P
SA_GCC_8775P
SA_GPUCC_8775P
SA_VIDEOCC_8775P
SC_CAMCC_7180
SC_CAMCC_7280
SC_CAMCC_8180X
SC_CAMCC_8280XP
SC_DISPCC_7180
SC_DISPCC_7280
SC_DISPCC_8280XP
SC_GCC_7180
SC_GCC_7280
SC_GCC_8180X
SC_GCC_8280XP
SC_GPUCC_7180
SC_GPUCC_7280
SC_GPUCC_8280XP
SC_LPASSCC_7280
SC_LPASSCC_8280XP
SC_LPASS_CORECC_7280
SC_VIDEOCC_7180
SC_VIDEOCC_7280
SDM_CAMCC_845
SDM_DISPCC_845
SDM_GCC_660
SDM_GCC_845
SDM_GPUCC_660
SDM_GPUCC_845
SDM_LPASSCC_845
SDM_MMCC_660
SDM_VIDEOCC_845
SM_CAMCC_4450
SM_CAMCC_6350
SM_CAMCC_7150
SM_CAMCC_8150
SM_CAMCC_8250
SM_CAMCC_8450
SM_CAMCC_8550
SM_CAMCC_8650
SM_CAMCC_8750
SM_CAMCC_MILOS
SM_DISPCC_4450
SM_DISPCC_6115
SM_DISPCC_6125
SM_DISPCC_6350
SM_DISPCC_6375
SM_DISPCC_7150
SM_DISPCC_8250
SM_DISPCC_8450
SM_DISPCC_8550
SM_DISPCC_8750
SM_DISPCC_MILOS
SM_GCC_4450
SM_GCC_6115
SM_GCC_6125
SM_GCC_6350
SM_GCC_6375
SM_GCC_7150
SM_GCC_8150
SM_GCC_8250
SM_GCC_8350
SM_GCC_8450
SM_GCC_8550
SM_GCC_8650
SM_GCC_8750
SM_GCC_MILOS
SM_GPUCC_4450
SM_GPUCC_6115
SM_GPUCC_6125
SM_GPUCC_6350
SM_GPUCC_6375
SM_GPUCC_8150
SM_GPUCC_8250
SM_GPUCC_8350
SM_GPUCC_8450
SM_GPUCC_8550
SM_GPUCC_8650
SM_GPUCC_8750
SM_GPUCC_MILOS
SM_LPASSCC_6115
SM_TCSRCC_8550
SM_TCSRCC_8650
SM_TCSRCC_8750
SM_VIDEOCC_6350
SM_VIDEOCC_7150
SM_VIDEOCC_8150
SM_VIDEOCC_8250
SM_VIDEOCC_8350
SM_VIDEOCC_8450
SM_VIDEOCC_8550
SM_VIDEOCC_8750
SM_VIDEOCC_MILOS
USB_CHIPIDEA_IMX
USB_CHIPIDEA_TEGRA
'''.split())
# Required by the established native/recovery configuration. Other previously
# enabled options are also protected from unexpected Kconfig demotions.
CRITICAL = set('''
ARCH_QCOM ARM64 BLK_DEV_INITRD RD_GZIP DEVTMPFS TMPFS PROC_FS SYSFS
CONFIGFS_FS SCSI BLK_DEV_SD SCSI_UFSHCD SCSI_UFSHCD_PLATFORM SCSI_UFS_QCOM
PHY_QCOM_QMP_UFS EXT4_FS MMC MMC_BLOCK MMC_SDHCI_MSM FAT_FS VFAT_FS
USB_GADGET USB_DWC3 USB_DWC3_QCOM USB_CONFIGFS USB_CONFIGFS_ACM USB_CONFIGFS_ECM
USB_LIBCOMPOSITE USB_U_SERIAL USB_U_ETHER PHY_QCOM_QUSB2
DRM DRM_MSM DRM_MSM_DPU DRM_MSM_DSI DRM_MSM_DSI_14NM_PHY DRM_FBDEV_EMULATION
DRM_PANEL_LG_SW49407 BACKLIGHT_QCOM_WLED BACKLIGHT_H918_SECOND
TOUCHSCREEN_LG_SW49407 INPUT_EVDEV I2C_QUP SPI_QUP SPMI_MSM_PMIC_ARB
PINCTRL_MSM8996 PINCTRL_QCOM_SPMI_PMIC REGULATOR_QCOM_SMD_RPM QCOM_SMD_RPM
RPMSG_QCOM_SMD QCOM_SMEM QCOM_SCM ARM_SMMU MSM_GCC_8996 MSM_MMCC_8996
QCOM_CLK_SMD_RPM INTERCONNECT_QCOM_MSM8996 INTERCONNECT_QCOM_SMD_RPM
QCOM_RPMPD PCIE_QCOM PHY_QCOM_QMP_PCIE SERIAL_MSM SERIAL_DEV_BUS
SERIAL_DEV_CTRL_TTYPORT MODULES FW_LOADER CGROUPS NAMESPACES BPF_SYSCALL
'''.split())
WIRELESS = set('CFG80211 BRCMFMAC BRCMUTIL BT BT_HCIUART'.split())

def read_config(path):
    return dict(re.findall(r'^CONFIG_([A-Za-z0-9_]+)=(.*)$', path.read_text(), re.M))

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument('--audit', action='store_true')
    mode.add_argument('--apply', action='store_true')
    ap.add_argument('--allow-drop', type=pathlib.Path, help='Explicitly reviewed collateral symbol names, one per line')
    ap.add_argument('--project', type=pathlib.Path, default=pathlib.Path(os.environ.get('H918_ROOT', str(pathlib.Path.home()/'h918-mainline'))))
    a = ap.parse_args()
    p = a.project.resolve(); k = p/'linux-h918'; o = p/'build-h918-native'; c = o/'.config'
    if not c.is_file() or not (k/'scripts/config').is_file():
        ap.error('Existing H918 source/config not found')
    before = read_config(c)
    # Only platform selectors declared in the ARM64 platform menu. Never use
    # ARCH_* glob on .config: it includes generic architecture capabilities.
    menu = k/'arch/arm64/Kconfig.platforms'
    if not menu.is_file(): ap.error('Missing ARM64 platform Kconfig')
    arch = set(re.findall(r'^\s*(?:menuconfig|config)\s+(ARCH_[A-Z0-9_]+)\s*$',menu.read_text(),re.M)) - {'ARCH_QCOM','ARCH_MSM8996'}
    targets = {s for s in CANDIDATES | arch if before.get(s) in ('y','m')}
    assert not targets & (CRITICAL | WIRELESS)
    print('Active pruning candidates:', len(targets), flush=True)
    for s in sorted(targets): print(f'CONFIG_{s}={before[s]} -> n')
    missing = sorted(s for s in CRITICAL if before.get(s) != 'y')
    wrong_wireless = sorted(s for s in WIRELESS if before.get(s) != 'm')
    for s in missing: print(f'RESCUE REVIEW: CONFIG_{s}={before.get(s,"n/absent")} (expected y)')
    for s in wrong_wireless: print(f'WIRELESS REVIEW: CONFIG_{s}={before.get(s,"n/absent")} (expected m)')
    if not a.apply:
        print('Audit only; no changes. Resolve rescue/wireless reviews before applying.')
        return 0
    if os.geteuid() == 0: ap.error('Run as your regular build user, not root')
    if missing or wrong_wireless: ap.error('Resolve rescue/wireless checks first; configuration unchanged')
    if not targets:
        print('No active pruning candidates. Nothing changed.'); return 0
    allowed = set()
    if a.allow_drop:
        for line in a.allow_drop.read_text().splitlines():
            s=line.split('#',1)[0].strip().removeprefix('CONFIG_')
            if s:
                if not re.fullmatch(r'[A-Z0-9_]+',s): ap.error(f'Invalid symbol in allow-drop: {s}')
                allowed.add(s)
    if allowed & (CRITICAL | WIRELESS): ap.error('Cannot approve loss of critical or wireless symbols')
    d=p/'h918-stage6-pmos/backups'; d.mkdir(parents=True,exist_ok=True)
    stamp=datetime.datetime.now().strftime('%Y%m%d-%H%M%S')+f'-{os.getpid()}'
    backup=d/f'pmos03-msm8996-before-{stamp}.config'; shutil.copy2(c,backup)
    report=d/f'pmos03-msm8996-{stamp}.diff'; collateral=d/f'pmos03-msm8996-collateral-{stamp}.txt'
    committed=False
    def sc(*args): subprocess.run([str(k/'scripts/config'),'--file',str(c),*args],check=True)
    try:
        for s in sorted(targets): sc('--disable',s)
        sc('--set-str','LOCALVERSION',f'-h918-msm8996-{stamp}')
        sc('--disable','LOCALVERSION_AUTO')
        subprocess.run(['make','-C',str(k),f'O={o}','ARCH=arm64','LLVM=1','olddefconfig'],check=True)
        after=read_config(c)
        lines=[]
        for s in sorted(set(before)|set(after)):
            b=before.get(s,'n'); v=after.get(s,'n')
            if b!=v: lines.append(f'CONFIG_{s}: {b} -> {v}')
        report.write_text('\n'.join(lines)+'\n')
        drops={s for s,v in before.items() if v in ('y','m') and s not in targets and s!='LOCALVERSION_AUTO' and (after.get(s,'n') not in ('y','m') or (v=='y' and after.get(s)=='m'))}
        collateral.write_text('\n'.join('CONFIG_'+s for s in sorted(drops))+'\n')
        for s in sorted(targets):
            if after.get(s) in ('y','m'): print(f'RETAINED BY KCONFIG: CONFIG_{s}={after[s]}')
        for s in sorted(drops): print(f'COLLATERAL: CONFIG_{s}: {before[s]} -> {after.get(s,"n")}')
        for s in CRITICAL:
            if after.get(s)!='y': raise RuntimeError(f'Critical option lost: CONFIG_{s}')
        for s in WIRELESS:
            if after.get(s)!='m': raise RuntimeError(f'Wireless option changed: CONFIG_{s}')
        for s in ('EXTRA_FIRMWARE','EXTRA_FIRMWARE_DIR'):
            if before.get(s)!=after.get(s): raise RuntimeError(f'Firmware configuration changed: CONFIG_{s}')
        if drops-allowed:
            raise RuntimeError(f'Unexpected dependency demotions; review {collateral} and approve only verified harmless entries with --allow-drop FILE')
        committed=True
        print(f'Configuration applied. Disabled {sum(after.get(s) not in ("y","m") for s in targets)} candidates. Backup: {backup}\nReport: {report}\nRebuild kernel and modules; no flash performed.')
        return 0
    finally:
        if not committed:
            shutil.copy2(backup,c)
            print(f'Original .config restored: {backup}\nAttempted changes: {report}',file=sys.stderr)

if __name__=='__main__':
    try: sys.exit(main())
    except (OSError, RuntimeError, subprocess.CalledProcessError) as e:
        print(f'ERROR: {e}',file=sys.stderr);sys.exit(1)
