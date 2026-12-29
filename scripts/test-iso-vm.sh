#!/usr/bin/env bash
# ==============================================================================
# StoneOS — Katı Uçtan Uca Otomatik QEMU UEFI Sanal Kurulum + Gerçek Açılış Testi
# ==============================================================================
# 1. Boş 10 GB sanal SATA SSD'ye UEFI ISO kurulumunu çalıştırır.
# 2. Bölümleri, GRUB'u, EROFS/system.img yapısını, betikleri ve APK'ları doğrular.
# 3. ISO'yu çıkarıp DOĞRUDAN SSD'den UEFI açılış yapar (180 sn):
#    - Sanal makine kapanır veya yeniden başlarsa (RC != 124) ANINDA BAŞARISIZ!
#    - Kurulum döngüsü olursa BAŞARISIZ!
#    - Android boot tamamlanıp /stoneos/data/local/stoneos/.provisioned_v1
#      oluşmazsa seri konsol ve loglarla birlikte BAŞARISIZ!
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

emit_oneline() {
    local level="$1"
    local title="$2"
    local text="$3"
    local clean
    clean="$(printf '%s' "$text" | tr '\r\n' '  ' | sed 's/  */ /g' | cut -c1-1200)"
    echo "::${level} title=${title}::${clean}"
}

dump_logs_for_api() {
    local level="${1:-error}"
    if [[ -f "$BOOT_LOG" && -s "$BOOT_LOG" ]]; then
        emit_oneline "$level" "vm_boot.log tail" "$(tail -n 30 "$BOOT_LOG" 2>/dev/null || true)"
    fi
    if [[ -f "$INSTALL_LOG" && -s "$INSTALL_LOG" ]]; then
        emit_oneline "$level" "vm_install.log tail" "$(tail -n 15 "$INSTALL_LOG" 2>/dev/null || true)"
    fi
}

fail() {
    echo "" >&2
    echo "HATA [StoneOS-VM-TEST]: $*" >&2
    emit_oneline "error" "StoneOS VM Test Failed" "$*"
    dump_logs_for_api "error"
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
cat "$INSTALL_LOG" || true

if [[ "$RC" -eq 124 ]]; then
    fail "Sanal kurulum 300 sn zaman aşımına uğradı!"
fi
if grep -q "\[StoneOS-INSTALL\] HATA:" "$INSTALL_LOG"; then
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
[[ "$EFI_LABEL" == "STONEOS_EFI" ]] || fail "Beklenen EFI etiketi STONEOS_EFI, bulunan: ${EFI_LABEL}"
[[ "$ROOT_LABEL" == "STONEOS_ROOT" ]] || fail "Beklenen ROOT etiketi STONEOS_ROOT, bulunan: ${ROOT_LABEL}"

mkdir -p "$EFI_MNT" "$ROOT_MNT" "$EFS_MNT" "$SYS_MNT"
mount -o rw "${LOOP_DEV}p1" "$EFI_MNT"
mount -o ro "${LOOP_DEV}p2" "$ROOT_MNT"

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
grep -q "^ro.stoneos.version=${STONEOS_VERSION}$" "${SYS_PREFIX}/build.prop" || fail "build.prop içinde ro.stoneos.version=${STONEOS_VERSION} yok!"
grep -q "^persist.sys.taskbar.enable=0$" "${SYS_PREFIX}/build.prop" || fail "build.prop içinde persist.sys.taskbar.enable=0 yok!"
if grep -q "^ro.build.characteristics=tv$" "${SYS_PREFIX}/build.prop"; then
    fail "build.prop içinde çökme yapan ro.build.characteristics=tv kalmış!"
fi
if grep -qE "android\.software\.leanback|android\.software\.live_tv" "${SYS_PREFIX}/etc/permissions/com.stoneos.television.xml"; then
    fail "com.stoneos.television.xml içinde çökme yapan leanback/live_tv kalmış!"
fi
SELINUX_CHECK=""
if command -v getfattr >/dev/null 2>&1; then
    SELINUX_CHECK="$(getfattr -d -m security.selinux "${SYS_PREFIX}/bin/sh" "${SYS_PREFIX}/bin/stoneos-firstboot.sh" 2>&1 || true)"
else
    SELINUX_CHECK="getfattr yok"
fi
INIT_GPU_CHECK="$(grep -n -A 12 'virtio_gpu' "${SYS_PREFIX}/etc/init.sh" 2>/dev/null | head -n 20 || true)"
emit_oneline "notice" "EROFS SELinux Check" "SELINUX=[${SELINUX_CHECK}] | INIT_GPU=[${INIT_GPU_CHECK}]"

log "[OK] FAZ 2 doğrulandı (${APK_COUNT} APK, güvenli prop/XML, EROFS)."

# Yalnızca TEST sanal diskindeki GRUB'a seri konsol logu ve tam kmsg çıktısı ekle (gerçek ISO değişmez!)
for gcfg in "${EFI_MNT}/EFI/BOOT/grub.cfg" "${EFI_MNT}/boot/grub/grub.cfg"; do
    sed -i 's|^set tv_kernel_args="quiet |set tv_kernel_args="console=ttyS0,115200 androidboot.console=ttyS0 ignore_loglevel printk.devkmsg=on androidboot.loglevel=7 |' "$gcfg"
done
sync

if mountpoint -q "$SYS_MNT" 2>/dev/null; then umount "$SYS_MNT"; fi
umount "$EFS_MNT"
umount "$EFI_MNT"
umount "$ROOT_MNT"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

# ==============================================================================
# FAZ 3: ISO Olmadan DOĞRUDAN SSD'den Katı UEFI Açılış & Firstboot Testi
# ==============================================================================
log "FAZ 3: ISO çıkarıldı — DOĞRUDAN sanal SSD'den UEFI açılış (240 sn, VM grafik + seri konsol açık)..."
touch "$BOOT_LOG"

BOOT_START="$(date +%s)"
set +e
timeout 240s qemu-system-x86_64 \
    -machine q35 \
    -m 2048 \
    -smp 2 \
    -device virtio-vga,edid=on \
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
BOOT_END="$(date +%s)"
BOOT_ELAPSED="$((BOOT_END - BOOT_START))"

log "FAZ 3 QEMU çıkış kodu: ${BOOT_RC}, geçen süre: ${BOOT_ELAPSED}s (124 = 240 sn boyunca kapanmadan çalıştı)"
echo "--- vm_boot.log (son 60 satır) ---"
tail -n 60 "$BOOT_LOG" || true
echo "----------------------------------"

SHUTDOWN_LINES="$(grep -iE 'powerctl|power down|restarting|shutdown|panic|fatal|critical|exited 4 times|oom|killed|avc: denied|sys\.boot_completed|init: starting|surfaceflinger|zygote|system_server' "$BOOT_LOG" 2>/dev/null | tail -n 35 | tr '\r\n' ' ' || true)"
emit_oneline "notice" "VM Boot Kmsg Key Lines" "ELAPSED=${BOOT_ELAPSED}s | RC=${BOOT_RC} | ${SHUTDOWN_LINES}"
emit_oneline "notice" "VM Boot Log Final Tail" "$(tail -n 40 "$BOOT_LOG" 2>/dev/null || true)"

LOOP_DEV="$(losetup -Pf --show "$VM_DISK")"
sleep 1
echo "--- e2fsck -n ---"
e2fsck -n "${LOOP_DEV}p2" 2>&1 || true
mount -o ro "${LOOP_DEV}p2" "$ROOT_MNT"

DATA_DIR="${ROOT_MNT}/${STONEOS_INSTALL_DIR}/data"
echo "--- /${STONEOS_INSTALL_DIR}/data ---"
ls -la "$DATA_DIR" || true
DATA_LIST="$(ls -1 "$DATA_DIR" 2>/dev/null | tr '\n' ' ' || true)"
DATA_APPS="$(find "${DATA_DIR}/app" -maxdepth 2 2>/dev/null | head -n 30 | tr '\n' ' ' || echo 'yok')"
DROPBOX_LIST="$(ls -1 "${DATA_DIR}/system/dropbox" 2>/dev/null | head -n 20 | tr '\n' ' ' || echo 'yok')"

SHUTDOWN_CP="yok"
if [[ -d "${DATA_DIR}/system/shutdown-checkpoints" ]]; then
    CP_LIST="$(ls -1t "${DATA_DIR}/system/shutdown-checkpoints" 2>/dev/null | tr '\n' ' ' || true)"
    NEWEST_CP="$(ls -1t "${DATA_DIR}/system/shutdown-checkpoints" 2>/dev/null | head -n 1 || true)"
    if [[ -n "$NEWEST_CP" && -f "${DATA_DIR}/system/shutdown-checkpoints/${NEWEST_CP}" ]]; then
        SHUTDOWN_CP="files=[${CP_LIST}] newest=${NEWEST_CP}: $(head -n 25 "${DATA_DIR}/system/shutdown-checkpoints/${NEWEST_CP}" 2>/dev/null | tr '\r\n' ' ' || true)"
    else
        SHUTDOWN_CP="files=[${CP_LIST}]"
    fi
fi

DROPBOX_DETAIL="yok"
if [[ -d "${DATA_DIR}/system/dropbox" ]]; then
    DB_FILES="$(ls -1t "${DATA_DIR}/system/dropbox" 2>/dev/null | grep -iE 'crash|wtf|boot|shutdown|panic|anr|system_server' | head -n 2 || true)"
    if [[ -n "$DB_FILES" ]]; then
        DROPBOX_DETAIL=""
        while IFS= read -r dbf; do
            [[ -n "$dbf" ]] || continue
            dfp="${DATA_DIR}/system/dropbox/${dbf}"
            if [[ "$dbf" == *.gz ]]; then
                dtxt="$(zcat "$dfp" 2>/dev/null | head -n 20 | tr '\r\n' ' ' || true)"
            else
                dtxt="$(head -n 20 "$dfp" 2>/dev/null | tr '\r\n' ' ' || true)"
            fi
            DROPBOX_DETAIL="${DROPBOX_DETAIL} || ${dbf}: ${dtxt}"
        done <<< "$DB_FILES"
    fi
fi

TOMB_LIST="$(ls -1 "${DATA_DIR}/tombstones" 2>/dev/null | head -n 20 | tr '\n' ' ' || echo 'yok')"
TOMB_DETAIL="yok"
for tb in "${DATA_DIR}/tombstones/tombstone_00" "${DATA_DIR}/tombstones/tombstone_01"; do
    if [[ -f "$tb" ]]; then
        TOMB_DETAIL="${TOMB_DETAIL} || $(basename "$tb"): $(head -n 18 "$tb" 2>/dev/null | tr '\r\n' ' ' || true)"
    fi
done

STONEOS_LOG_DIR="${DATA_DIR}/local/stoneos/logs"
FIRSTBOOT_SUMMARY="yok"
DISPLAY_SUMMARY="yok"
AUDIO_SUMMARY="yok"
REMOTE_SUMMARY="yok"
WEBREMOTE_SUMMARY="yok"
if [[ -f "${STONEOS_LOG_DIR}/firstboot.log" ]]; then
    FIRSTBOOT_SUMMARY="$(cat "${STONEOS_LOG_DIR}/firstboot.log" 2>/dev/null | tr '\r\n' ' ' || true)"
    echo "--- firstboot.log ---"
    cat "${STONEOS_LOG_DIR}/firstboot.log" || true
fi
[[ -f "${STONEOS_LOG_DIR}/display.log" ]] && DISPLAY_SUMMARY="$(tail -n 10 "${STONEOS_LOG_DIR}/display.log" 2>/dev/null | tr '\r\n' ' ' || true)"
[[ -f "${STONEOS_LOG_DIR}/audio.log" ]] && AUDIO_SUMMARY="$(tail -n 10 "${STONEOS_LOG_DIR}/audio.log" 2>/dev/null | tr '\r\n' ' ' || true)"
[[ -f "${STONEOS_LOG_DIR}/remote.log" ]] && REMOTE_SUMMARY="$(tail -n 10 "${STONEOS_LOG_DIR}/remote.log" 2>/dev/null | tr '\r\n' ' ' || true)"
[[ -f "${STONEOS_LOG_DIR}/webremote.log" ]] && WEBREMOTE_SUMMARY="$(tail -n 10 "${STONEOS_LOG_DIR}/webremote.log" 2>/dev/null | tr '\r\n' ' ' || true)"

STAMP_OK=0
if [[ -f "${DATA_DIR}/local/stoneos/.provisioned_v1" ]] && grep -q "Projectivy Launcher aktif edildi" "${STONEOS_LOG_DIR}/firstboot.log" 2>/dev/null; then
    STAMP_OK=1
fi

read_dropbox_entry() {
    local fp="$1"
    local lines="$2"
    if [[ "$fp" == *.gz ]]; then
        zcat "$fp" 2>/dev/null | head -n "$lines" | tr '\r\n' ' ' || true
    else
        head -n "$lines" "$fp" 2>/dev/null | tr '\r\n' ' ' || true
    fi
}

SHUTDOWN_CP_SHORT="$(printf '%s' "$SHUTDOWN_CP" | cut -c1-300)"
emit_oneline "notice" "VM Boot Summary" "ELAPSED=${BOOT_ELAPSED}s | BOOT_RC=${BOOT_RC} | STAMP=${STAMP_OK} | SHUTDOWN_CP=[${SHUTDOWN_CP_SHORT}] | TOMB_LIST=[${TOMB_LIST}] | DROPBOX=[${DROPBOX_LIST}]"
emit_oneline "notice" "VM Apps & Logs" "APPS=[${DATA_APPS}] | FIRSTBOOT=[${FIRSTBOOT_SUMMARY}] | DISPLAY=[${DISPLAY_SUMMARY}] | AUDIO=[${AUDIO_SUMMARY}] | REMOTE=[${REMOTE_SUMMARY}] | WEB=[${WEBREMOTE_SUMMARY}]"

if [[ "$BOOT_RC" -ne 124 || "$STAMP_OK" -ne 1 ]]; then
    if [[ -d "${DATA_DIR}/system/dropbox" ]]; then
        CRASH_NEWEST="$(ls -1t "${DATA_DIR}/system/dropbox" 2>/dev/null | grep -E '^(system_app_crash|system_server_crash)' | head -n 1 || true)"
        CRASH_OLDEST="$(ls -1tr "${DATA_DIR}/system/dropbox" 2>/dev/null | grep -E '^system_app_crash' | head -n 1 || true)"
        WTF_NEWEST="$(ls -1t "${DATA_DIR}/system/dropbox" 2>/dev/null | grep -E '^system_server_wtf' | head -n 1 || true)"
        if [[ -n "$CRASH_NEWEST" && -f "${DATA_DIR}/system/dropbox/${CRASH_NEWEST}" ]]; then
            emit_oneline "error" "Dropbox Crash 1" "${CRASH_NEWEST}: $(read_dropbox_entry "${DATA_DIR}/system/dropbox/${CRASH_NEWEST}" 35)"
        fi
        if [[ -n "$CRASH_OLDEST" && "$CRASH_OLDEST" != "$CRASH_NEWEST" && -f "${DATA_DIR}/system/dropbox/${CRASH_OLDEST}" ]]; then
            emit_oneline "error" "Dropbox Crash 2" "${CRASH_OLDEST}: $(read_dropbox_entry "${DATA_DIR}/system/dropbox/${CRASH_OLDEST}" 35)"
        fi
        if [[ -n "$WTF_NEWEST" && -f "${DATA_DIR}/system/dropbox/${WTF_NEWEST}" ]]; then
            emit_oneline "error" "Dropbox WTF 1" "${WTF_NEWEST}: $(read_dropbox_entry "${DATA_DIR}/system/dropbox/${WTF_NEWEST}" 30)"
        fi
    fi
    if [[ -f "${DATA_DIR}/tombstones/tombstone_00" ]]; then
        emit_oneline "error" "Tombstone 00" "$(head -n 25 "${DATA_DIR}/tombstones/tombstone_00" 2>/dev/null | tr '\r\n' ' ' || true)"
    fi
    emit_oneline "error" "Firstboot/Data Detail" "DATA=[${DATA_LIST}] | APPS=[${DATA_APPS}] | DROPBOX_LIST=[${DROPBOX_LIST}] | FIRSTBOOT=[${FIRSTBOOT_SUMMARY}] | DISPLAY=[${DISPLAY_SUMMARY}]"
fi

umount "$ROOT_MNT"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

if [[ "$BOOT_RC" -ne 124 ]]; then
    fail "KRİTİK HATA: Sanal makine açılış sırasında kapandı veya yeniden başladı (exit=${BOOT_RC}, elapsed=${BOOT_ELAPSED}s)!"
fi
if grep -qE "Tam Otomatik \(Sifir Soru\) Kurulum" "$BOOT_LOG"; then
    fail "KRİTİK HATA: SSD'den açılışta kurulum betiği tekrar çalıştı!"
fi
if [[ "$STAMP_OK" -ne 1 ]]; then
    fail "Android açıldı ancak .provisioned_v1 veya Projectivy aktivasyonu tamamlanmadı!"
fi

log "============================================================"
log "TÜM KATI SANAL KURULUM VE GERÇEK ANDROID AÇILIŞ TESTLERİ GEÇTİ!"
log "============================================================"
