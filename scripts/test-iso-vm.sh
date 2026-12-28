#!/usr/bin/env bash
# ==============================================================================
# StoneOS — Uçtan Uca Otomatik QEMU UEFI Sanal Kurulum + SSD Açılış Testi
# ==============================================================================
# Üretilen bootable ISO'yu gerçek bir boş 10 GB sanal SATA SSD'ye UEFI modunda
# tam otomatik kurar, disk bölümlerini + EROFS/ext4/APK/keylayout/initrd
# içeriğini doğrular, ardından ISO'yu çıkarıp DOĞRUDAN SSD'den yeniden
# başlatarak kurulum döngüsü olmadığını ve Android init'in açıldığını kanıtlar.
#
# Kullanım:
#   sudo bash scripts/test-iso-vm.sh [ISO_YOLU]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/stoneos.conf
source "${PROJECT_ROOT}/config/stoneos.conf"

ISO_PATH="${1:-${PROJECT_ROOT}/build/output/${STONEOS_OUTPUT_ISO}}"
VM_DIR="$(mktemp -d "${PROJECT_ROOT}/build/vm_test.XXXXXX" 2>/dev/null || mktemp -d)"
VM_DISK="${VM_DIR}/test-ssd.img"
INSTALL_LOG="${VM_DIR}/vm_install.log"
BOOT_LOG="${VM_DIR}/vm_boot.log"
EFI_MNT="${VM_DIR}/mnt_efi"
ROOT_MNT="${VM_DIR}/mnt_root"
EFS_MNT="${VM_DIR}/mnt_efs"
SYS_MNT="${VM_DIR}/mnt_sys"
LOOP_DEV=""

log() {
    echo ""
    echo "==> [StoneOS-VM-TEST] $*"
}

fail() {
    echo "" >&2
    echo "HATA [StoneOS-VM-TEST]: $*" >&2
    if [[ -f "$INSTALL_LOG" ]]; then
        echo "--- vm_install.log ---" >&2
        tail -n 40 "$INSTALL_LOG" >&2 || true
    fi
    if [[ -f "$BOOT_LOG" ]]; then
        echo "--- vm_boot.log ---" >&2
        tail -n 40 "$BOOT_LOG" >&2 || true
    fi
    exit 1
}

cleanup() {
    set +e
    for mp in "$SYS_MNT" "$EFS_MNT" "$EFI_MNT" "$ROOT_MNT"; do
        if mountpoint -q "$mp" 2>/dev/null; then
            umount "$mp" 2>/dev/null || umount -l "$mp" 2>/dev/null
        fi
    done
    if [[ -n "$LOOP_DEV" ]]; then
        losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
    rm -rf "$VM_DIR"
}
trap cleanup EXIT

if [[ "${EUID}" -ne 0 ]]; then
    echo "HATA: losetup ve mount için root (sudo) gerekir." >&2
    exit 1
fi
[[ -f "$ISO_PATH" ]] || fail "ISO bulunamadı: ${ISO_PATH}"
command -v qemu-system-x86_64 >/dev/null 2>&1 || fail "qemu-system-x86_64 kurulu değil!"

# OVMF UEFI firmware dosyalarını bul
OVMF_CODE=""
OVMF_VARS=""
for pair in \
    "/usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd" \
    "/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd" \
    "/usr/share/ovmf/OVMF.fd:"
do
    c="${pair%%:*}"
    v="${pair##*:}"
    if [[ -f "$c" ]]; then
        OVMF_CODE="$c"
        OVMF_VARS="$v"
        break
    fi
done
[[ -n "$OVMF_CODE" ]] || fail "OVMF UEFI firmware bulunamadı (ovmf paketini kurun)!"

OVMF_VARS_COPY="${VM_DIR}/OVMF_VARS.fd"
if [[ -n "$OVMF_VARS" && -f "$OVMF_VARS" ]]; then
    cp -f "$OVMF_VARS" "$OVMF_VARS_COPY"
fi

# KVM varsa hızlandır, yoksa TCG yazılım emülasyonu kullan
ACCEL_ARGS=(-accel tcg)
if [[ -e /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then
    ACCEL_ARGS=(-enable-kvm -cpu host)
    log "KVM donanım sanallaştırması aktif."
else
    log "KVM erişilemedi; TCG yazılım emülasyonu kullanılıyor."
fi

qemu_efi_args() {
    if [[ -f "$OVMF_VARS_COPY" ]]; then
        printf '%s\n' \
            -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}" \
            -drive "if=pflash,format=raw,file=${OVMF_VARS_COPY}"
    else
        printf '%s\n' -bios "$OVMF_CODE"
    fi
}

# ==============================================================================
# FAZ 1: Boş 10 GB Sanal SATA SSD'ye UEFI ISO ile Tam Otomatik Kurulum
# ==============================================================================
log "FAZ 1: 10 GB sanal SATA SSD oluşturuluyor ve UEFI ISO kurulumu başlatılıyor..."
truncate -s 10G "$VM_DISK"
touch "$INSTALL_LOG"

mapfile -t EFI_FLAGS < <(qemu_efi_args)
set +e
timeout 300s qemu-system-x86_64 \
    -machine q35 \
    -m 2048 \
    -smp 2 \
    "${ACCEL_ARGS[@]}" \
    "${EFI_FLAGS[@]}" \
    -device ich9-ahci,id=ahci \
    -drive "id=ssd,file=${VM_DISK},format=raw,if=none" \
    -device ide-hd,drive=ssd,bus=ahci.0 \
    -drive "id=cd,file=${ISO_PATH},media=cdrom,readonly=on,if=none" \
    -device ide-cd,drive=cd,bus=ahci.1 \
    -boot order=dc \
    -display none \
    -serial "file:${INSTALL_LOG}" \
    -no-reboot
RC=$?
set -e

log "FAZ 1 QEMU çıkış kodu: ${RC}"
echo "--- Sanal Kurulum Seri Logu ---"
cat "$INSTALL_LOG" || true
echo "-------------------------------"

if [[ "$RC" -eq 124 ]]; then
    fail "Sanal kurulum 300 sn zaman aşımına uğradı!"
fi
if grep -q "HATA:" "$INSTALL_LOG"; then
    fail "Kurulum sırasında hata raporlandı!"
fi
if ! grep -q "\[StoneOS-INSTALL\] COMPLETE" "$INSTALL_LOG"; then
    fail "Kurulum tamamlama işareti ([StoneOS-INSTALL] COMPLETE) görülmedi!"
fi

# ==============================================================================
# FAZ 2: Kurulmuş SSD Bölüm Tablosu, GRUB, EROFS ve StoneOS İçerik Doğrulaması
# ==============================================================================
log "FAZ 2: Kurulmuş SSD bölümleri ve sistem dosyaları derinlemesine doğrulanıyor..."
LOOP_DEV="$(losetup -Pf --show "$VM_DISK")"
for _ in 1 2 3 4 5; do
    [[ -b "${LOOP_DEV}p1" && -b "${LOOP_DEV}p2" ]] && break
    sleep 1
done
[[ -b "${LOOP_DEV}p1" ]] || fail "EFI bölümü (${LOOP_DEV}p1) oluşmadı!"
[[ -b "${LOOP_DEV}p2" ]] || fail "ROOT bölümü (${LOOP_DEV}p2) oluşmadı!"

EFI_LABEL="$(blkid -o value -s LABEL "${LOOP_DEV}p1" 2>/dev/null || true)"
ROOT_LABEL="$(blkid -o value -s LABEL "${LOOP_DEV}p2" 2>/dev/null || true)"
log "Bölüm etiketleri: p1=${EFI_LABEL} | p2=${ROOT_LABEL}"
[[ "$EFI_LABEL" == "STONEOS_EFI" ]] || fail "Beklenen EFI etiketi STONEOS_EFI, bulunan: ${EFI_LABEL}"
[[ "$ROOT_LABEL" == "STONEOS_ROOT" ]] || fail "Beklenen ROOT etiketi STONEOS_ROOT, bulunan: ${ROOT_LABEL}"

mkdir -p "$EFI_MNT" "$ROOT_MNT" "$EFS_MNT" "$SYS_MNT"
mount -o ro "${LOOP_DEV}p1" "$EFI_MNT"
mount -o ro "${LOOP_DEV}p2" "$ROOT_MNT"

# EFI kontrolleri
[[ -f "${EFI_MNT}/EFI/BOOT/grub.cfg" ]] || fail "EFI/BOOT/grub.cfg eksik!"
[[ -f "${EFI_MNT}/boot/grub/grub.cfg" ]] || fail "boot/grub/grub.cfg eksik!"
[[ ! -f "${EFI_MNT}/EFI/BOOT/android.cfg" ]] || fail "Eski android.cfg silinmemiş!"
if ! ( [[ -f "${EFI_MNT}/EFI/BOOT/BOOTx64.EFI" ]] || [[ -f "${EFI_MNT}/EFI/BOOT/BOOTX64.EFI" ]] || [[ -f "${EFI_MNT}/EFI/BOOT/bootx64.efi" ]] ); then
    fail "EFI/BOOT/BOOTx64.EFI eksik!"
fi
grep -q "SRC=/${STONEOS_INSTALL_DIR} DATA=" "${EFI_MNT}/EFI/BOOT/grub.cfg" || fail "installed grub.cfg içinde doğru SRC/DATA= parametresi yok!"
if grep -q "STONEOS_UNATTENDED=1" "${EFI_MNT}/EFI/BOOT/grub.cfg"; then
    fail "installed grub.cfg içinde STONEOS_UNATTENDED=1 olmamalı!"
fi
log "[OK] EFI bölümü ve installed grub.cfg doğrulandı."

# ROOT kontrolleri
SYS_DIR="${ROOT_MNT}/${STONEOS_INSTALL_DIR}"
for req in kernel initrd.img stoneos.marker; do
    [[ -f "${SYS_DIR}/${req}" ]] || fail "${req} SSD'de eksik!"
done
[[ -d "${SYS_DIR}/data" ]] || fail "${SYS_DIR}/data dizini eksik!"
[[ ! -f "${SYS_DIR}/install.img" ]] || fail "install.img gereksiz yere SSD'ye kopyalanmış!"

SYS_CONTAINER=""
for c in system.efs system.sfs system.img; do
    if [[ -f "${SYS_DIR}/${c}" ]]; then
        SYS_CONTAINER="${SYS_DIR}/${c}"
        break
    fi
done
[[ -n "$SYS_CONTAINER" ]] || fail "SSD'de system.efs / system.sfs / system.img bulunamadı!"

# Sistem imajını bağla ve StoneOS dosyalarını kontrol et
if [[ "$SYS_CONTAINER" == *.efs ]]; then
    mount -t erofs -o ro,loop "$SYS_CONTAINER" "$EFS_MNT"
elif [[ "$SYS_CONTAINER" == *.sfs ]]; then
    mount -t squashfs -o ro,loop "$SYS_CONTAINER" "$EFS_MNT"
else
    mount -o ro,loop "$SYS_CONTAINER" "$EFS_MNT"
fi

CHECK_ROOT="$EFS_MNT"
if [[ -f "${EFS_MNT}/system.img" ]]; then
    mount -o ro,loop "${EFS_MNT}/system.img" "$SYS_MNT"
    CHECK_ROOT="$SYS_MNT"
fi
SYS_PREFIX="$CHECK_ROOT"
[[ -d "${CHECK_ROOT}/system/etc" && -d "${CHECK_ROOT}/system/bin" ]] && SYS_PREFIX="${CHECK_ROOT}/system"

for f in \
    etc/init/stoneos.rc \
    etc/permissions/com.stoneos.television.xml \
    etc/stoneos/stoneos.conf \
    etc/stoneos/release.info \
    etc/stoneos/tv_profiles.conf \
    etc/stoneos/lg_nec_keymap.toml \
    etc/stoneos/webremote/index.html \
    usr/keylayout/Vendor_20a0_Product_0001.kl \
    usr/keylayout/Vendor_20a0_Product_0004.kl \
    usr/keylayout/Vendor_2548_Product_1002.kl \
    usr/keylayout/StoneOS_TV_Remote.kl \
    bin/stoneos-display-autoconfig.sh \
    bin/stoneos-audio-autoconfig.sh \
    bin/stoneos-remote-autoconfig.sh \
    bin/stoneos-webremote.sh \
    bin/stoneos-webremote-handler.sh \
    bin/stoneos-firstboot.sh \
    bin/stoneos-hdmi-watcher.sh \
    bin/stoneos-diag.sh
do
    [[ -f "${SYS_PREFIX}/${f}" ]] || fail "Sistem imajında eksik dosya: ${f}"
done

APK_COUNT="$(find "${SYS_PREFIX}/etc/stoneos/apks" -maxdepth 1 -name '*.apk' | wc -l | tr -d ' ')"
[[ "$APK_COUNT" -ge 5 ]] || fail "Gömülü APK sayısı beklenenden az: ${APK_COUNT}"
grep -q "^ro.build.characteristics=tv$" "${SYS_PREFIX}/build.prop" || fail "build.prop içinde ro.build.characteristics=tv yok!"
grep -q "^ro.stoneos.version=${STONEOS_VERSION}$" "${SYS_PREFIX}/build.prop" || fail "build.prop içinde ro.stoneos.version=${STONEOS_VERSION} yok!"
log "[OK] Sistem imajı doğrulandı (${APK_COUNT} APK, keylayout, webremote, rc, prop)."

if mountpoint -q "$SYS_MNT" 2>/dev/null; then umount "$SYS_MNT"; fi
umount "$EFS_MNT"
umount "$EFI_MNT"
umount "$ROOT_MNT"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

# ==============================================================================
# FAZ 3: ISO Olmadan DOĞRUDAN SSD'den UEFI Yeniden Başlatma Testi
# ==============================================================================
log "FAZ 3: Kurulum ISO'su çıkarıldı — DOĞRUDAN sanal SSD'den UEFI açılış testi (120 sn)..."
touch "$BOOT_LOG"

set +e
timeout 120s qemu-system-x86_64 \
    -machine q35 \
    -m 2048 \
    -smp 2 \
    "${ACCEL_ARGS[@]}" \
    "${EFI_FLAGS[@]}" \
    -device ich9-ahci,id=ahci \
    -drive "id=ssd,file=${VM_DISK},format=raw,if=none" \
    -device ide-hd,drive=ssd,bus=ahci.0 \
    -boot order=c \
    -display none \
    -serial "file:${BOOT_LOG}" \
    -no-reboot
BOOT_RC=$?
set -e

log "FAZ 3 QEMU çıkış kodu: ${BOOT_RC} (124 = sistem normal çalışmaya devam etti)"
if grep -qE "Tam Otomatik \(Sifir Soru\) Kurulum|STONEOS_UNATTENDED" "$BOOT_LOG"; then
    fail "KRİTİK HATA: SSD'den açılışta kurulum betiği tekrar çalıştı!"
fi

LOOP_DEV="$(losetup -Pf --show "$VM_DISK")"
sleep 1
mount -o ro "${LOOP_DEV}p2" "$ROOT_MNT"
echo "--- /${STONEOS_INSTALL_DIR}/data içeriği ---"
ls -la "${ROOT_MNT}/${STONEOS_INSTALL_DIR}/data" || true
DATA_ITEMS="$(find "${ROOT_MNT}/${STONEOS_INSTALL_DIR}/data" -mindepth 1 -maxdepth 2 | wc -l | tr -d ' ')"
log "SSD /${STONEOS_INSTALL_DIR}/data içinde oluşan öğe sayısı: ${DATA_ITEMS}"
umount "$ROOT_MNT"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

if [[ "$DATA_ITEMS" -lt 1 ]]; then
    fail "Android init SSD'den açılışta /${STONEOS_INSTALL_DIR}/data dizinini doldurmadı!"
fi

log "============================================================"
log "TÜM SANAL KURULUM VE SSD AÇILIŞ TESTLERİ BAŞARIYLA GEÇTİ!"
log "============================================================"
