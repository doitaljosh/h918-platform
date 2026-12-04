#!/usr/bin/env python3
"""Patch the current H918 Stage4 cpio without unpacking or losing metadata.
Run as root only if needed to read staged ARM64 maintenance binaries.
No phone access, no kernel config changes, no partition writes.
"""
import argparse, gzip, hashlib, os, re, shutil, stat, struct, subprocess, tempfile, time
from pathlib import Path

PART='cf184115-1356-3beb-2036-1b43ba949b04'
UUID='c058f936-31ef-4a7d-9eb7-9462db3562c5'
MARK='H918_PMOS05_NATIVE'
HANDOFF=r'''
# H918_PMOS05_NATIVE: exact existing userdata; never formats or repartitions.
h918_try_native() {
    local p dev='' nr=/newroot sd=/run/h918-rescue-marker id m i j
    local -a moved=()
    case " $(cat /proc/cmdline) " in
        *' h918.rescue=1 '*) say 'PMOS05: command-line rescue requested'; return 1;;
    esac
    # FAT partition on a verified removable SD card; no journal replay/writes.
    # Wait briefly for the SD controller if the card is slow to enumerate.
    for ((i=0;i<5;i++)); do
        [[ -b /dev/mmcblk0p1 ]] && break
        sleep 1
    done
    if [[ $(cat /sys/block/mmcblk0/device/type 2>/dev/null) == SD && -b /dev/mmcblk0p1 ]]; then
        mkdir -p "$sd"
        if mount -t vfat -o ro /dev/mmcblk0p1 "$sd"; then
            if [[ -f "$sd/H918-RESCUE" ]]; then
                umount "$sd" || :
                say 'PMOS05: removable SD rescue marker present'; return 1
            fi
            umount "$sd" || { say 'PMOS05: SD unmount failed'; return 1; }
        else
            say 'PMOS05: SD marker partition could not be checked; entering rescue'
            return 1
        fi
    fi
    for ((i=0;i<15;i++)); do
        for p in /sys/class/block/sd*; do
            [[ -f "$p/partition" ]] || continue
            grep -qx 'PARTNAME=userdata' "$p/uevent" || continue
            grep -qx 'PARTUUID=cf184115-1356-3beb-2036-1b43ba949b04' "$p/uevent" || continue
            [[ $(cat "$p/start") == 14804016 && $(cat "$p/size") == 109559808 ]] || continue
            dev=/dev/${p##*/}
            [[ -b "$dev" ]] && break 2
            dev=''
        done
        sleep 1
    done
    [[ -n "$dev" ]] || { say 'PMOS05: exact userdata not found'; return 1; }
    id=$(blkid "$dev" 2>/dev/null) || return 1
    [[ "$id" == *'UUID="c058f936-31ef-4a7d-9eb7-9462db3562c5"'* && "$id" == *'TYPE="ext4"'* ]] || {
        say 'PMOS05: filesystem UUID/type mismatch'; return 1;
    }
    /bin/busybox --list | grep -qx switch_root || { say 'PMOS05: switch_root unavailable'; return 1; }
    mkdir -p "$nr"
    mount -t ext4 -o ro,noload "$dev" "$nr" || { say 'PMOS05: read-only mount failed'; return 1; }
    if ! grep -qx 'LG-H918 Stage6 persistent rootfs' "$nr/etc/h918-rootfs" ||
       ! grep -Fxq "$(uname -r)" "$nr/etc/h918-native-ready" ||
       ! /bin/busybox chroot "$nr" /bin/sh -c 'test -x /sbin/init && test -d "/lib/modules/$(uname -r)" && test -x /usr/lib/systemd/systemd'; then
        say 'PMOS05: root marker, systemd or matching modules not ready'; umount "$nr" || :; return 1
    fi
    for m in dev proc sys run; do
        if [[ ! -d "$nr/$m" || -L "$nr/$m" ]]; then
            say "PMOS05: invalid target mountpoint $m"; umount "$nr" || :; return 1
        fi
    done
    umount "$nr" || return 1
    # Mount normally so the filesystem journal can be replayed if needed.
    mount -t ext4 -o rw,noatime "$dev" "$nr" || { say 'PMOS05: writable mount failed'; return 1; }
    if grep -q ' shared:' /proc/self/mountinfo; then
        mount --make-rprivate / || { say 'PMOS05: shared mount propagation'; umount "$nr" || :; return 1; }
    fi
    # Do not carry the tiny 8 MiB rescue /run limit into the full system.
    mount -o remount,size=64M /run || { say 'PMOS05: /run resize failed'; umount "$nr" || :; return 1; }
    say "PMOS05: verified $dev; transferring mounted kernel filesystems"
    # BusyBox switch_root does not automatically move these trees. Keep configfs,
    # debugfs, devpts and the live gadget with their parent mounts.
    for m in run sys dev proc; do
        if /bin/busybox mount -n -o move "/$m" "$nr/$m"; then
            moved+=("$m")
        else
            for ((j=${#moved[@]}-1;j>=0;j--)); do
                /bin/busybox mount -n -o move "$nr/${moved[j]}" "/${moved[j]}" || :
            done
            say "PMOS05: mount move failed for $m; reverting to rescue"
            umount "$nr" || :
            return 1
        fi
    done
    # PID 1 becomes systemd. No rescue worker has been started yet.
    # Clear RAM-only HOME/TERM/umask for the real init.
    umask 022
    unset HOME TERM
    exec /bin/busybox switch_root "$nr" /sbin/init
}
if h918_try_native; then :; fi
say 'PMOS05: continuing Alpine rescue'
h918_start_rescue_logger
if [[ -e /sys/class/net/usb0 ]] && command -v udhcpc >/dev/null; then
    (udhcpc -i usb0 -n -q -t 3 -T 2 -s /usr/local/sbin/h918-udhcpc-script >/run/udhcpc.log 2>&1 || :) &
fi
'''

def patch_init(s):
    if MARK in s: raise ValueError('already patched; use original backup for updates')
    log="(\n  sleep 8\n  h918_save_boot_report early\n  sleep 65\n  h918_save_boot_report late\n) &\nsay 'H918_UFS_USB_SD_LOG_V1: enabled; logs to removable microSD ext4 p2 only'"
    dhcp=''' # Optional DHCP client - never removes fallback address when no server exists.
 if command -v udhcpc >/dev/null;then
  (udhcpc -i usb0 -n -q -t 3 -T 2 -s /usr/local/sbin/h918-udhcpc-script >/run/udhcpc.log 2>&1 || :) &
 fi
'''
    anchor='# The rootfs is in RAM; start SSH only on the USB-rescue address with pubkey auth.'
    for needle in (log,dhcp,anchor):
        if s.count(needle)!=1: raise ValueError('init anchor missing/ambiguous: '+needle[:80])
    s=s.replace(log,'h918_start_rescue_logger() {\n'+log+'\n}')
    s=s.replace(dhcp,'').replace(anchor,HANDOFF+'\n'+anchor)
    probe='( /usr/local/sbin/h918-usb25-probe ) &'
    if s.count(probe)!=1: raise ValueError('USB25 probe anchor missing/ambiguous')
    s=s.replace(probe,"case \" $(cat /proc/cmdline) \" in\n    *' h918.usb25=1 '*) ( /usr/local/sbin/h918-usb25-probe ) & ;;\nesac")
    subprocess.run(['bash','-n'],input=s.encode(),check=True)
    return s

def align(n): return (n+3)&~3

def parse(data):
    p=0; records=[]
    while True:
        start=p; hdr=data[p:p+110]; p+=110
        if len(hdr)!=110 or hdr[:6]!=b'070701': raise ValueError('expected single uncompressed newc archive')
        v=[int(hdr[6+i*8:14+i*8],16) for i in range(13)]
        ns=v[11]; fs=v[6]; n=data[p:p+ns]; p=align(p+ns)
        if not n.endswith(b'\0'): raise ValueError('invalid cpio name')
        name=n[:-1].decode(); body=data[p:p+fs]; p=align(p+fs)
        if len(body)!=fs: raise ValueError('truncated archive')
        if name=='TRAILER!!!':
            if any(data[p:]): raise ValueError('nonzero data after cpio trailer')
            return records,data[start:p]
        records.append((name,v,body,data[start:p]))

def entry(name,v,body):
    n=name.encode()+b'\0'; v=list(v); v[6]=len(body); v[11]=len(n); v[12]=0
    h=b'070701'+b''.join(f'{x:08x}'.encode() for x in v)+n
    return h+b'\0'*(-len(h)%4)+body+b'\0'*(-len(body)%4)

def target_path(root, p):
    # Resolve absolute symlinks as target-root-relative, not Fedora paths.
    todo=list(Path(p).parts); done=[]; hops=0
    while todo:
        part=todo.pop(0)
        if part in ('/','.',''): continue
        if part=='..':
            if not done: raise ValueError('path escapes target')
            done.pop(); continue
        f=root.joinpath(*done,part)
        if f.is_symlink():
            hops+=1
            if hops>40: raise ValueError('symlink loop')
            link=os.readlink(f)
            if link.startswith('/'): done=[]
            todo=list(Path(link).parts)+todo
        else: done.append(part)
    return root.joinpath(*done)

def elf_info(p):
    # readelf works on AArch64 without executing target binaries.
    raw=p.read_bytes()
    if raw[:4]!=b'\x7fELF' or raw[4:6]!=b'\x02\x01' or struct.unpack_from('<H',raw,18)[0]!=183:
        raise ValueError(f'not AArch64 ELF: {p}')
    s=subprocess.check_output(['readelf','-lW','-dW',str(p)],text=True)
    i=re.search(r'Requesting program interpreter: ([^\]]+)',s)
    return (i.group(1) if i else None),re.findall(r'\(NEEDED\).*?\[([^\]]+)\]',s)

def rescue_tools(root):
    """Isolate the target loader/libraries, do not overwrite Alpine's libc."""
    result={}; libs={}; loader=None
    dirs=['/lib','/usr/lib','/lib64','/usr/lib64','/lib/aarch64-linux-gnu','/usr/lib/aarch64-linux-gnu']
    def locate(name,search):
        for d in search:
            f=target_path(root,d+'/'+name)
            if f.is_file(): return f
        raise FileNotFoundError(name)
    def dep(name):
        if name in libs: return
        p=locate(name,dirs); libs[name]=p.read_bytes()
        _,needed=elf_info(p)
        for n in needed: dep(n)
    for name in ['e2fsck','resize2fs','tune2fs','mke2fs','debugfs']:
        try: p=locate(name,['/sbin','/usr/sbin','/bin','/usr/bin'])
        except FileNotFoundError:
            if name=='debugfs': print('OPTIONAL: debugfs not in staged root'); continue
            raise
        interp,needed=elf_info(p)
        if interp:
            if loader and interp!=loader: raise ValueError('mixed ELF interpreters')
            loader=interp
            if not (Path(loader).name.startswith('ld-musl-') or Path(loader).name.startswith('ld-linux-')):
                raise ValueError('unsupported loader '+loader)
            for n in needed: dep(n)
            command=f'/opt/h918-e2fs/loader --library-path /opt/h918-e2fs/lib /opt/h918-e2fs/bin/{name}'
        elif needed: raise ValueError('dynamic ELF missing interpreter')
        else: command=f'/opt/h918-e2fs/bin/{name}'
        result['opt/h918-e2fs/bin/'+name]=(0o100755,p.read_bytes())
        result['usr/local/sbin/'+name]=(0o100755,('#!/bin/sh\nexec '+command+' "$@"\n').encode())
    if loader:
        p=target_path(root,loader); elf_info(p)
        result['opt/h918-e2fs/loader']=(0o100755,p.read_bytes())
    for n,b in libs.items(): result['opt/h918-e2fs/lib/'+n]=(0o100644,b)
    conf=target_path(root,'/etc/mke2fs.conf')
    if conf.is_file(): result['opt/h918-e2fs/mke2fs.conf']=(0o100644,conf.read_bytes())
    # mke2fs uses a compatible config without altering the base rescue environment.
    if 'opt/h918-e2fs/mke2fs.conf' in result:
        mode,b=result['usr/local/sbin/mke2fs']; result['usr/local/sbin/mke2fs']=(mode,b.replace(b'exec ',b'export MKE2FS_CONFIG=/opt/h918-e2fs/mke2fs.conf\nexec ',1))
    for name in ('opt','opt/h918-e2fs','opt/h918-e2fs/bin','opt/h918-e2fs/lib','usr','usr/local','usr/local/sbin'):
        result[name]=(0o040755,b'')
    return result

def main():
    ap=argparse.ArgumentParser(description=__doc__); ap.add_argument('--project',type=Path,required=True); ap.add_argument('--with-tools',action='store_true'); ap.add_argument('--tools-root',type=Path,help='ARM64 rootfs containing e2fsprogs and e2fsprogs-extra'); ap.add_argument('--check-only',action='store_true'); a=ap.parse_args()
    project=a.project.resolve(); ram=project/'build-h918-hw/h918-hw-initramfs.cpio.gz'; stage=project/'h918-stage6-pmos'; root=stage/'rootfs'
    records,trailer=parse(gzip.decompress(ram.read_bytes()))
    def norm(s): return s.removeprefix('./')
    init=[r for r in records if norm(r[0])=='init']
    if len(init)!=1 or init[0][1][4]!=1 or not stat.S_ISREG(init[0][1][1]): raise ValueError('expected exactly one regular, non-hardlinked /init')
    s=patch_init(init[0][2].decode()); names={norm(r[0]) for r in records}
    if 'bin/busybox' not in names: raise ValueError('missing /bin/busybox')
    add=rescue_tools(a.tools_root.resolve() if a.tools_root else root) if a.with_tools else {}
    for n in list(add):
        if n in names:
            if stat.S_ISDIR(add[n][0]): del add[n]
            else: raise ValueError('refusing to overwrite existing archive file '+n)
    maxino=max(r[1][0] for r in records); pieces=[]
    for n,v,b,raw in records:
        pieces.append(entry(n,v,s.encode()) if norm(n)=='init' else raw)
    for n,(mode,b) in sorted(add.items(),key=lambda x:(x[0].count('/'),x[0])):
        maxino+=1; pieces.append(entry(n,[maxino,mode,0,0,2 if stat.S_ISDIR(mode) else 1,0,0,0,0,0,0,0,0],b))
    pieces.append(trailer)
    new=b''.join(pieces); new+=b'\0'*(-len(new)%512)
    check,_=parse(new); assert len(check)==len(records)+len(add)
    print(f'Validated init syntax and newc structure; added {len(add)} entries')
    if a.check_only: return
    stamp=time.strftime('%Y%m%d-%H%M%S')+'-'+str(os.getpid()); backup=stage/'backups'/f'pmos05-initramfs-{stamp}.cpio.gz'; backup.parent.mkdir(parents=True,exist_ok=True)
    shutil.copy2(ram,backup); st=ram.stat()
    fd,tmp=tempfile.mkstemp(dir=ram.parent,prefix='.pmos05-'); os.close(fd)
    try:
        with gzip.open(tmp,'wb',compresslevel=9) as f: f.write(new)
        assert gzip.decompress(Path(tmp).read_bytes())==new
        os.chmod(tmp,stat.S_IMODE(st.st_mode)); os.chown(tmp,st.st_uid,st.st_gid) if os.geteuid()==0 else None
        os.replace(tmp,ram)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)
    print('Backup:',backup); print('Updated:',ram); print('Compressed bytes:',ram.stat().st_size); print('SHA256:',hashlib.sha256(ram.read_bytes()).hexdigest())

if __name__=='__main__': main()
