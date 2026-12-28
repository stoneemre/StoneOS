#!/bin/sh
# ==============================================================================
# StoneOS — Sıfır Soru (Unattended) Dahili Disk Kurulum Motoru
# ==============================================================================
# initrd.img içine enjekte edilir. Çekirdek satırında `STONEOS_UNATTENDED=1`
# bulunduğunda otomatik çalışır:
#   1. Depolama çekirdek modüllerini yükler ve aygıtların oluşmasını bekler.
#   2. Kurulum USB belleğini tespit eder ve hedef disk listesinden HARİÇ tutar.
#   3. Dahili SSD/HDD'yi (NVMe -> SATA non-removable -> eMMC) bulur.
#   4. Eksik bölümleme/biçimlendirme araçları varsa install.img üzerinden bağlar.
#   5. 5 sn güvenlik geri sayımı sonrası GPT (256MB FAT32 EFI + ext4 ROOT) kurar,
#      sistem dosyalarını + UEFI GRUB2 önyükleyiciyi kopyalar ve yeniden başlatır.

INSTALL_DIR="stoneos"
SRC_MNT="/mnt"
EFI_MNT="/tmp/stoneos_efi"
ROOT_MNT="/tmp/stoneos_root"

msg() {
    echo "[StoneOS-INSTALL] $*" >&2
    if [ -n "${SERIAL_LOG:-}" ] && [ -w "$SERIAL_LOG" ]; then
        echo "[StoneOS-INSTALL] $*" > "$SERIAL_LOG" 2>/dev/null || true
    fi
}

die() {
    echo ""
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
    echo "[StoneOS-INSTALL] HATA: $*"
    echo "Acil durum kabugu (shell) aciliyor..."
    echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
    if [ -n "${SERIAL_LOG:-}" ] && [ -w "$SERIAL_LOG" ]; then
        echo "[StoneOS-INSTALL] HATA: $*" > "$SERIAL_LOG" 2>/dev/null || true
    fi
    exec /bin/sh
}

# 0. Depolama ve dosya sistemi çekirdek modüllerini yükle
load_storage_modules() {
    if command -v modprobe >/dev/null 2>&1; then
        for mod in nvme nvme_core ahci libahci sd_mod usb_storage uas vfat fat ext4 iso9660 squashfs erofs loop; do
            modprobe "$mod" >/dev/null 2>&1 || true
        done
    fi
    if command -v mdev >/dev/null 2>&1; then
        mdev -s >/dev/null 2>&1 || true
    fi
}

# 1. Boot USB kaynağını /mnt altına bağla (en fazla 15 sn bekle)
mount_source_media() {
    if [ -f "${SRC_MNT}/stoneos.marker" ] || [ -f "${SRC_MNT}/system.sfs" ] || [ -f "${SRC_MNT}/system.efs" ] || [ -f "${SRC_MNT}/system.img" ]; then
        return 0
    fi

    mkdir -p "$SRC_MNT"
    tries=0
    while [ "$tries" -lt 15 ]; do
        command -v mdev >/dev/null 2>&1 && mdev -s >/dev/null 2>&1 || true
        for dev in /dev/sd* /dev/nvme*p* /dev/mmcblk*p* /dev/sr*; do
            [ -b "$dev" ] || continue
            if mount -o ro "$dev" "$SRC_MNT" 2>/dev/null; then
                if [ -f "${SRC_MNT}/stoneos.marker" ] || [ -f "${SRC_MNT}/system.sfs" ] || [ -f "${SRC_MNT}/system.efs" ] || [ -f "${SRC_MNT}/system.img" ]; then
                    echo "$dev" > /tmp/stoneos_boot_part
                    msg "Kurulum medyasi bulundu: ${dev}"
                    return 0
                fi
                umount "$SRC_MNT" 2>/dev/null || true
            fi
        done
        sleep 1
        tries=$((tries + 1))
    done

    die "StoneOS kurulum medyasi (/mnt/stoneos.marker) bulunamadi!"
}

# 1b. Eksik disk araçları varsa install.img içinden ekle
ensure_disk_tools() {
    need_part=0
    need_vfat=0
    need_ext4=0

    command -v sgdisk >/dev/null 2>&1 || command -v parted >/dev/null 2>&1 || command -v sfdisk >/dev/null 2>&1 || need_part=1
    command -v mkfs.vfat >/dev/null 2>&1 || command -v mkdosfs >/dev/null 2>&1 || need_vfat=1
    command -v mkfs.ext4 >/dev/null 2>&1 || need_ext4=1

    if [ "$need_part" = "0" ] && [ "$need_vfat" = "0" ] && [ "$need_ext4" = "0" ]; then
        return 0
    fi

    if [ -f "${SRC_MNT}/install.img" ]; then
        msg "Ek disk araclari icin install.img (gzip+cpio) cikariliyor..."
        zcat "${SRC_MNT}/install.img" | ( cd /; cpio -iud >/dev/null 2>&1 ) || \
            msg "UYARI: install.img cikarilamadi."
    fi

    command -v sgdisk >/dev/null 2>&1 || command -v parted >/dev/null 2>&1 || command -v sfdisk >/dev/null 2>&1 || \
        die "Bolumleme araci bulunamadi (sgdisk / parted / sfdisk)!"
    command -v mkfs.vfat >/dev/null 2>&1 || command -v mkdosfs >/dev/null 2>&1 || \
        die "FAT32 bicimlendirme araci bulunamadi (mkfs.vfat / mkdosfs)!"
    command -v mkfs.ext4 >/dev/null 2>&1 || \
        die "ext4 bicimlendirme araci bulunamadi (mkfs.ext4)!"
}

# 2. Boot USB'nin ana disk adını bul (ör. /dev/sdb1 -> sdb)
get_boot_disk_name() {
    boot_part=""
    if [ -f /tmp/stoneos_boot_part ]; then
        boot_part="$(cat /tmp/stoneos_boot_part)"
    else
        boot_part="$(awk '$2 == "/mnt" {print $1; exit}' /proc/mounts 2>/dev/null)"
    fi
    base="$(basename "$boot_part" 2>/dev/null)"
    case "$base" in
        nvme*p[0-9]*) echo "${base%p*}" ;;
        mmcblk*p[0-9]*) echo "${base%p*}" ;;
        sd[a-z][0-9]*) echo "$base" | sed 's/[0-9]*$//' ;;
        *) echo "$base" ;;
    esac
}

# 3. Hedef dahili SSD/HDD'yi güvenli biçimde seç (15 sn'ye kadar bekle)
detect_target_disk_once() {
    boot_disk="$1"

    # Öncelik 1: Dahili NVMe SSD
    for blk in /sys/block/nvme*n*; do
        [ -d "$blk" ] || continue
        name="$(basename "$blk")"
        [ "$name" = "$boot_disk" ] && continue
        size="$(cat "${blk}/size" 2>/dev/null || echo 0)"
        if [ "$size" -ge 16777216 ]; then
            echo "/dev/${name}"
            return 0
        fi
    done

    # Öncelik 2: Dahili (removable=0) SATA/AHCI SSD veya HDD
    for blk in /sys/block/sd*; do
        [ -d "$blk" ] || continue
        name="$(basename "$blk")"
        [ "$name" = "$boot_disk" ] && continue
        rem="$(cat "${blk}/removable" 2>/dev/null || echo 1)"
        size="$(cat "${blk}/size" 2>/dev/null || echo 0)"
        if [ "$rem" = "0" ] && [ "$size" -ge 16777216 ]; then
            echo "/dev/${name}"
            return 0
        fi
    done

    # Öncelik 3: Dahili eMMC
    for blk in /sys/block/mmcblk*; do
        [ -d "$blk" ] || continue
        name="$(basename "$blk")"
        case "$name" in *boot*|*rpmb*) continue ;; esac
        [ "$name" = "$boot_disk" ] && continue
        size="$(cat "${blk}/size" 2>/dev/null || echo 0)"
        if [ "$size" -ge 16777216 ]; then
            echo "/dev/${name}"
            return 0
        fi
    done

    return 1
}

detect_target_disk() {
    boot_disk="$(get_boot_disk_name)"
    msg "Kurulum USB diski koruma altinda: ${boot_disk:-bilinmiyor}"

    tries=0
    while [ "$tries" -lt 15 ]; do
        command -v mdev >/dev/null 2>&1 && mdev -s >/dev/null 2>&1 || true
        found="$(detect_target_disk_once "$boot_disk")"
        if [ -n "$found" ]; then
            echo "$found"
            return 0
        fi
        sleep 1
        tries=$((tries + 1))
    done

    return 1
}

# Bölüm adını hesapla (/dev/sda + 1 -> /dev/sda1, /dev/nvme0n1 + 1 -> /dev/nvme0n1p1)
part_path() {
    disk="$1"
    num="$2"
    case "$disk" in
        *nvme*|*mmcblk*) echo "${disk}p${num}" ;;
        *) echo "${disk}${num}" ;;
    esac
}

# 4. Hedef diski GPT (EFI 256MB + ext4 ROOT) olarak bölümle
partition_disk() {
    disk="$1"
    msg "Disk bolumleniyor (GPT): ${disk}"

    if command -v sgdisk >/dev/null 2>&1; then
        sgdisk --zap-all "$disk" >/dev/null 2>&1 || true
        sgdisk -o "$disk" || die "sgdisk gpt olusturulamadi"
        sgdisk -n 1:2048:+256M -t 1:ef00 -c 1:"STONEOS_EFI" "$disk" || die "EFI bolumu olusturulamadi"
        sgdisk -n 2:0:0 -t 2:8300 -c 2:"STONEOS_ROOT" "$disk" || die "ROOT bolumu olusturulamadi"
    elif command -v parted >/dev/null 2>&1; then
        parted -s "$disk" mklabel gpt || die "parted gpt basarisiz"
        parted -s "$disk" mkpart STONEOS_EFI fat32 1MiB 257MiB || die "EFI bolumu olusturulamadi"
        parted -s "$disk" set 1 esp on || true
        parted -s "$disk" mkpart STONEOS_ROOT ext4 257MiB 100% || die "ROOT bolumu olusturulamadi"
    elif command -v sfdisk >/dev/null 2>&1; then
        printf "label: gpt\n,256M,U\n,,L\n" | sfdisk "$disk" || die "sfdisk basarisiz"
    else
        die "Bolumleme araci bulunamadi (sgdisk / parted / sfdisk)!"
    fi

    EFI_PART="$(part_path "$disk" 1)"
    ROOT_PART="$(part_path "$disk" 2)"

    command -v partprobe >/dev/null 2>&1 && partprobe "$disk" 2>/dev/null || true
    command -v blockdev >/dev/null 2>&1 && blockdev --rereadpt "$disk" 2>/dev/null || true

    wait_p=0
    while [ "$wait_p" -lt 10 ]; do
        command -v mdev >/dev/null 2>&1 && mdev -s 2>/dev/null || true
        if [ -b "$EFI_PART" ] && [ -b "$ROOT_PART" ]; then
            break
        fi
        sleep 1
        wait_p=$((wait_p + 1))
    done

    [ -b "$EFI_PART" ] || die "EFI bolumu gorunmedi: ${EFI_PART}"
    [ -b "$ROOT_PART" ] || die "ROOT bolumu gorunmedi: ${ROOT_PART}"

    msg "EFI bolumu bicimlendiriliyor (FAT32): ${EFI_PART}"
    if command -v mkfs.vfat >/dev/null 2>&1; then
        mkfs.vfat -F 32 -n STONEOS_EFI "$EFI_PART" || die "mkfs.vfat basarisiz"
    elif command -v mkdosfs >/dev/null 2>&1; then
        mkdosfs -F 32 -n STONEOS_EFI "$EFI_PART" || die "mkdosfs basarisiz"
    else
        die "FAT32 bicimlendirme araci bulunamadi!"
    fi

    msg "Sistem bolumu bicimlendiriliyor (ext4): ${ROOT_PART}"
    mkfs.ext4 -F -L STONEOS_ROOT "$ROOT_PART" || die "mkfs.ext4 basarisiz"
}

# 5. Dosyaları ve UEFI GRUB2 önyükleyiciyi kur
deploy_system() {
    disk="$1"
    EFI_PART="$(part_path "$disk" 1)"
    ROOT_PART="$(part_path "$disk" 2)"

    mkdir -p "$EFI_MNT" "$ROOT_MNT"
    mount "$EFI_PART" "$EFI_MNT" || die "EFI bolumu baglanamadi"
    mount "$ROOT_PART" "$ROOT_MNT" || die "ROOT bolumu baglanamadi"

    TARGET_DIR="${ROOT_MNT}/${INSTALL_DIR}"
    mkdir -p "${TARGET_DIR}/data"

    msg "StoneOS sistem dosyalari dahili SSD'ye kopyalaniyor..."
    for f in kernel initrd.img ramdisk.img system.sfs system.efs system.img gearlock stoneos.marker; do
        if [ -f "${SRC_MNT}/${f}" ]; then
            msg "  -> ${f}"
            cp -a "${SRC_MNT}/${f}" "${TARGET_DIR}/${f}" || die "${f} kopyalanamadi"
        fi
    done

    msg "UEFI GRUB2 onyukleyici kuruluyor..."
    mkdir -p "${EFI_MNT}/EFI/BOOT" "${EFI_MNT}/boot/grub" "${ROOT_MNT}/boot/grub"

    if [ -d "${SRC_MNT}/efi/boot" ]; then
        cp -rf "${SRC_MNT}/efi/boot/"* "${EFI_MNT}/EFI/BOOT/" 2>/dev/null || true
    elif [ -d "${SRC_MNT}/EFI/BOOT" ]; then
        cp -rf "${SRC_MNT}/EFI/BOOT/"* "${EFI_MNT}/EFI/BOOT/" 2>/dev/null || true
    fi
    rm -f "${EFI_MNT}/EFI/BOOT/android.cfg"

    if [ -f "${SRC_MNT}/boot/grub/installed_grub.cfg" ]; then
        cp "${SRC_MNT}/boot/grub/installed_grub.cfg" "${EFI_MNT}/EFI/BOOT/grub.cfg"
        cp "${SRC_MNT}/boot/grub/installed_grub.cfg" "${EFI_MNT}/boot/grub/grub.cfg"
        cp "${SRC_MNT}/boot/grub/installed_grub.cfg" "${ROOT_MNT}/boot/grub/grub.cfg"
    else
        die "installed_grub.cfg ISO icinde bulunamadi!"
    fi

    if command -v efibootmgr >/dev/null 2>&1; then
        efibootmgr -c -d "$disk" -p 1 -L "StoneOS" -l '\EFI\BOOT\BOOTX64.EFI' >/dev/null 2>&1 || true
    fi

    sync
    umount "$EFI_MNT" 2>/dev/null || true
    umount "$ROOT_MNT" 2>/dev/null || true
}

main() {
    # QEMU ortamında CI VM test logları için seri konsola da yaz (gerçek laptobu etkilemez)
    SERIAL_LOG=""
    if [ -f /sys/class/dmi/id/sys_vendor ] && grep -qiE 'QEMU|Bochs' /sys/class/dmi/id/sys_vendor 2>/dev/null; then
        [ -w /dev/ttyS0 ] && SERIAL_LOG="/dev/ttyS0"
    fi

    clear 2>/dev/null || true
    echo "============================================================"
    echo "   StoneOS v1.0.3 — Tam Otomatik (Sifir Soru) Kurulum"
    echo "============================================================"
    [ -n "$SERIAL_LOG" ] && echo "[StoneOS-INSTALL] START v1.0.3" > "$SERIAL_LOG" 2>/dev/null || true

    load_storage_modules
    mount_source_media
    ensure_disk_tools

    TARGET_DISK="$(detect_target_disk)" || die "Uygun dahili SSD/HDD bulunamadi!"
    exec 2>&1
    [ -b "$TARGET_DISK" ] || die "Gecersiz hedef disk: ${TARGET_DISK}"
    DISK_NAME="$(basename "$TARGET_DISK")"
    DISK_MODEL="$(cat "/sys/block/${DISK_NAME}/device/model" 2>/dev/null || echo 'Dahili Disk')"
    DISK_SECTORS="$(cat "/sys/block/${DISK_NAME}/size" 2>/dev/null || echo 0)"
    DISK_GB=$((DISK_SECTORS / 2097152))

    echo ""
    echo "  Hedef Disk : ${TARGET_DISK} (${DISK_MODEL} ~ ${DISK_GB} GB)"
    echo "  Islem      : Tamamen temizleyip StoneOS v1.0.3 kuracak."
    echo ""
    echo "  5 saniye icinde basliyor... (Iptal icin Ctrl+C)"
    [ -n "$SERIAL_LOG" ] && echo "[StoneOS-INSTALL] TARGET_DISK=${TARGET_DISK} (~${DISK_GB}GB)" > "$SERIAL_LOG" 2>/dev/null || true
    i=5
    while [ "$i" -gt 0 ]; do
        printf "  %d...\n" "$i"
        sleep 1
        i=$((i - 1))
    done

    partition_disk "$TARGET_DISK"
    deploy_system "$TARGET_DISK"

    echo ""
    echo "============================================================"
    echo "  KURULUM TAMAMLANDI! USB bellegi cikarabilirsiniz."
    echo "  Sistem 5 saniye icinde StoneOS olarak yeniden basliyor..."
    echo "============================================================"
    [ -n "$SERIAL_LOG" ] && echo "[StoneOS-INSTALL] COMPLETE" > "$SERIAL_LOG" 2>/dev/null || true
    sync
    sleep 2
    reboot -f || echo b > /proc/sysrq-trigger
}

# Ek güvenlik kilidi: STONEOS_UNATTENDED=1 yoksa ASLA çalışma
if ! grep -q 'STONEOS_UNATTENDED=1' /proc/cmdline 2>/dev/null; then
    exit 0
fi

main "$@"
