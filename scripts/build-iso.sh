#!/usr/bin/env bash
# ==============================================================================
# StoneOS — Tek Komutla İmzalı & Doğrulanmış Hibrit (UEFI + BIOS) ISO Üreticisi
# ==============================================================================
# Resmi Bliss OS 16 x86_64 taban ISO'sunu (SquashFS / EROFS / ext4) açar,
# saf Android TV (Leanback) katmanını, dinamik HDMI/EDID görüntü ve ELD ses
# yönlendiricisini, LG TV / USB-CEC / FLIRC / IR + dahili Wi-Fi kumanda
# sistemini, sıfır dokunuşlu Projectivy Launcher kurulumunu ve otomatik SSD
# kurulum motorunu enjekte ederek tek parça, doğrulanmış `.iso` üretir.
#
# Kullanım:
#   sudo -E bash scripts/build-iso.sh
#   sudo -E bash scripts/build-iso.sh --base-iso /yol/Bliss-v16.x.iso
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/stoneos.conf
source "${PROJECT_ROOT}/config/stoneos.conf"

WORK_DIR="${PROJECT_ROOT}/build/work"
OUT_DIR="${PROJECT_ROOT}/build/output"
CACHE_DIR="${PROJECT_ROOT}/build/cache"
BASE_ISO_ARG=""
KEEP_WORK=0

ISO_ROOT="${WORK_DIR}/iso_root"
SFS_ROOT="${WORK_DIR}/sfs_root"
EFS_MNT="${WORK_DIR}/efs_mnt"
SYS_MNT="${WORK_DIR}/sys_mnt"
EFI_IMG_MNT="${WORK_DIR}/efi_img_mnt"
INITRD_ROOT="${WORK_DIR}/initrd_root"

BUILD_TIMESTAMP="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
GIT_COMMIT="$(git -C "$PROJECT_ROOT" rev-parse --short HEAD 2>/dev/null || echo 'local')"

usage() {
    cat <<EOF
Kullanım: sudo -E bash scripts/$(basename "$0") [SEÇENEKLER]

Seçenekler:
  --base-iso <yol>   Yerel Bliss OS 16 x86_64 ISO dosyasını kullan
  --keep-work        Hata ayıklama için geçici derleme klasörünü silme
  -h, --help         Bu yardımı göster
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --base-iso)
            BASE_ISO_ARG="${2:-}"
            shift 2
            ;;
        --keep-work)
            KEEP_WORK=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "HATA: Bilinmeyen parametre: $1" >&2
            exit 1
            ;;
    esac
done

log() {
    echo ""
    echo "==> [StoneOS-BUILD] $*"
}

cleanup() {
    set +e
    for mp in "$SYS_MNT" "$EFS_MNT" "$EFI_IMG_MNT"; do
        if mountpoint -q "$mp" 2>/dev/null; then
            umount "$mp" 2>/dev/null || umount -l "$mp" 2>/dev/null
        fi
    done
    if [[ "$KEEP_WORK" != "1" ]] && [[ -d "$WORK_DIR" ]]; then
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "HATA: Sistem imajını bağlamak ve dosya izinlerini korumak için root (sudo) gerekir." >&2
        echo "      Çalıştırın: sudo -E bash scripts/build-iso.sh" >&2
        exit 1
    fi
}

require_tools() {
    local missing=()
    for bin in xorriso unsquashfs mksquashfs cpio gzip mount umount e2fsck resize2fs truncate sed awk curl od sha256sum sha512sum; do
        if ! command -v "$bin" >/dev/null 2>&1; then
            missing+=("$bin")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "HATA: Eksik sistem araçları: ${missing[*]}" >&2
        echo "      Ubuntu/Debian kurulum komutu:" >&2
        echo "      sudo apt-get update && sudo apt-get install -y squashfs-tools erofs-utils xorriso isolinux syslinux-common cpio gzip zstd lz4 xz-utils e2fsprogs dosfstools curl jq file gnupg python3" >&2
        exit 1
    fi
}

detect_fs_type() {
    local img="$1"
    # 1. Magic byte kontrolü (en güvenilir)
    local head4
    head4="$(od -An -tx1 -N4 "$img" 2>/dev/null | tr -d ' \n')"
    if [[ "$head4" == "68737173" || "$head4" == "73717368" ]]; then
        echo "squashfs"
        return 0
    fi
    local erofs_magic
    erofs_magic="$(od -An -tx1 -j1024 -N4 "$img" 2>/dev/null | tr -d ' \n')"
    if [[ "$erofs_magic" == "e2e1f5e0" ]]; then
        echo "erofs"
        return 0
    fi
    local ext_magic
    ext_magic="$(od -An -tx1 -j1080 -N2 "$img" 2>/dev/null | tr -d ' \n')"
    if [[ "$ext_magic" == "53ef" ]]; then
        echo "ext4"
        return 0
    fi
    # 2. blkid / file yedeği
    if command -v blkid >/dev/null 2>&1; then
        local t
        t="$(blkid -o value -s TYPE "$img" 2>/dev/null || true)"
        if [[ -n "$t" ]]; then
            echo "$t"
            return 0
        fi
    fi
    if command -v file >/dev/null 2>&1; then
        local desc
        desc="$(file -b "$img" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        case "$desc" in
            *squashfs*) echo "squashfs"; return 0 ;;
            *erofs*)    echo "erofs"; return 0 ;;
            *ext4*|*ext3*|*ext2*) echo "ext4"; return 0 ;;
        esac
    fi
    echo "unknown"
}

merge_build_prop() {
    local target_prop="$1"
    local overlay_prop="$2"

    if [[ ! -f "$target_prop" ]]; then
        echo "UYARI: ${target_prop} bulunamadı, atlanıyor."
        return 0
    fi

    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        local key="${line%%=*}"
        sed -i "\|^${key}=|d" "$target_prop"
    done < "$overlay_prop"

    {
        echo ""
        echo "# === StoneOS v${STONEOS_VERSION} (${STONEOS_CODENAME}) TV Özellikleri ==="
        cat "$overlay_prop"
    } >> "$target_prop"
}

inject_overlay_into_tree() {
    local root_dir="$1"
    local SYS_PREFIX="$root_dir"
    if [[ -d "${root_dir}/system/etc" && -d "${root_dir}/system/bin" ]]; then
        SYS_PREFIX="${root_dir}/system"
    fi

    log "StoneOS katmanı enjekte ediliyor -> ${SYS_PREFIX}"

    mkdir -p \
        "${SYS_PREFIX}/etc/permissions" \
        "${SYS_PREFIX}/etc/init" \
        "${SYS_PREFIX}/etc/stoneos/apks" \
        "${SYS_PREFIX}/etc/stoneos/webremote" \
        "${SYS_PREFIX}/usr/keylayout" \
        "${SYS_PREFIX}/bin"

    # 1. Android TV (Leanback) izin XML'i
    install -m 0644 \
        "${PROJECT_ROOT}/overlay/system/etc/permissions/com.stoneos.television.xml" \
        "${SYS_PREFIX}/etc/permissions/com.stoneos.television.xml"

    # 2. Init servis dosyası
    install -m 0644 \
        "${PROJECT_ROOT}/overlay/system/etc/init/stoneos.rc" \
        "${SYS_PREFIX}/etc/init/stoneos.rc"

    # 3. TV profilleri, merkezi yapılandırma ve LG NEC IR tuş tablosu
    install -m 0644 \
        "${PROJECT_ROOT}/overlay/system/etc/stoneos/tv_profiles.conf" \
        "${SYS_PREFIX}/etc/stoneos/tv_profiles.conf"
    install -m 0644 \
        "${PROJECT_ROOT}/config/stoneos.conf" \
        "${SYS_PREFIX}/etc/stoneos/stoneos.conf"
    install -m 0644 \
        "${PROJECT_ROOT}/overlay/system/etc/stoneos/lg_nec_keymap.toml" \
        "${SYS_PREFIX}/etc/stoneos/lg_nec_keymap.toml"

    # 4. Dahili Wi-Fi Web Kumanda arayüzü
    install -m 0644 \
        "${PROJECT_ROOT}/overlay/system/etc/stoneos/webremote/index.html" \
        "${SYS_PREFIX}/etc/stoneos/webremote/index.html"

    # 5. LG / FLIRC / Pulse-Eight / pico-cec Android KeyLayout (.kl) dosyaları
    for kl in "${PROJECT_ROOT}/overlay/system/usr/keylayout/"*.kl; do
        [[ -f "$kl" ]] || continue
        install -m 0644 "$kl" "${SYS_PREFIX}/usr/keylayout/$(basename "$kl")"
    done

    # 6. StoneOS çalışma zamanı servis betikleri
    for script in "${PROJECT_ROOT}/overlay/system/bin/"*.sh; do
        local name
        name="$(basename "$script")"
        install -m 0755 "$script" "${SYS_PREFIX}/bin/${name}"
    done
    ln -sf "/system/bin/stoneos-diag.sh" "${SYS_PREFIX}/bin/stoneos-diag"

    # 7. Ön yüklü TV APK'larını göm
    local apk_count=0
    for apk in "${CACHE_DIR}/apks/"*.apk; do
        [[ -f "$apk" ]] || continue
        install -m 0644 "$apk" "${SYS_PREFIX}/etc/stoneos/apks/$(basename "$apk")"
        apk_count=$((apk_count + 1))
    done
    log "${apk_count} APK dosyası sıfır dokunuşlu kurulum için sisteme gömüldü."

    # 8. Derleme / sürüm kimlik dosyası (release.info)
    cat > "${SYS_PREFIX}/etc/stoneos/release.info" <<EOF
NAME=${STONEOS_NAME}
VERSION=${STONEOS_VERSION}
CODENAME=${STONEOS_CODENAME}
ARCH=x86_64
BASE_ISO=${BLISS_DEFAULT_ISO_NAME}
BUILD_TIME=${BUILD_TIMESTAMP}
GIT_COMMIT=${GIT_COMMIT}
BUNDLED_APKS=${apk_count}
EOF
    chmod 0644 "${SYS_PREFIX}/etc/stoneos/release.info"

    # 9. build.prop özelliklerini birleştir
    merge_build_prop "${SYS_PREFIX}/build.prop" "${PROJECT_ROOT}/overlay/system/etc/stoneos/stoneos.prop"

    # 10. Orijinal Bliss OS SELinux etiketlerini (security.selinux) yeni dosyalara kopyala
    if command -v getfattr >/dev/null 2>&1 && command -v setfattr >/dev/null 2>&1; then
        local bin_ctx etc_ctx
        bin_ctx="$(getfattr --only-values -n security.selinux "${SYS_PREFIX}/bin/sh" 2>/dev/null || echo 'u:object_r:system_file:s0')"
        etc_ctx="$(getfattr --only-values -n security.selinux "${SYS_PREFIX}/build.prop" 2>/dev/null || echo 'u:object_r:system_file:s0')"
        for f in "${SYS_PREFIX}/bin/stoneos-"*.sh; do
            [[ -f "$f" ]] && setfattr -n security.selinux -v "$bin_ctx" "$f" 2>/dev/null || true
        done
        setfattr -n security.selinux -v "$etc_ctx" "${SYS_PREFIX}/etc/permissions/com.stoneos.television.xml" 2>/dev/null || true
        setfattr -n security.selinux -v "$etc_ctx" "${SYS_PREFIX}/etc/init/stoneos.rc" 2>/dev/null || true
        find "${SYS_PREFIX}/etc/stoneos" -exec setfattr -n security.selinux -v "$etc_ctx" {} + 2>/dev/null || true
        for kl in "${SYS_PREFIX}/usr/keylayout/"*.kl; do
            [[ -f "$kl" ]] && setfattr -n security.selinux -v "$etc_ctx" "$kl" 2>/dev/null || true
        done
        log "SELinux xattr kontrolü (sh): $(getfattr -d -m security.selinux "${SYS_PREFIX}/bin/sh" 2>/dev/null | tr '\n' ' ' || echo 'yok')"
        log "SELinux xattr kontrolü (firstboot): $(getfattr -d -m security.selinux "${SYS_PREFIX}/bin/stoneos-firstboot.sh" 2>/dev/null | tr '\n' ' ' || echo 'yok')"
    else
        log "UYARI: getfattr/setfattr bulunamadı; SELinux etiket kopyalama atlandı."
    fi
}

patch_ext4_image() {
    local sys_img="$1"
    log "ext4 system.img genişletiliyor (+512 MB) ve StoneOS katmanı enjekte ediliyor..."

    e2fsck -fy "$sys_img" >/dev/null 2>&1 || true
    truncate -s +512M "$sys_img"
    resize2fs "$sys_img" >/dev/null 2>&1

    mkdir -p "$SYS_MNT"
    mount -o loop,rw "$sys_img" "$SYS_MNT"
    inject_overlay_into_tree "$SYS_MNT"
    sync
    umount "$SYS_MNT"
    e2fsck -fy "$sys_img" >/dev/null 2>&1 || true
    log "ext4 system.img başarıyla yamalandı."
}

extract_erofs_to_dir() {
    local erofs_img="$1"
    local dest_dir="$2"
    mkdir -p "$dest_dir" "$EFS_MNT"

    # Tercih 1: Cekirdek mount -t erofs (SELinux xattr ve dosya izinlerini tam korur)
    if mount -t erofs -o ro,loop "$erofs_img" "$EFS_MNT" 2>/dev/null; then
        log "EROFS imajı çekirdek mount ile kopyalanıyor (xattr korunuyor)..."
        cp -a "${EFS_MNT}/." "$dest_dir/"
        umount "$EFS_MNT"
        return 0
    fi

    # Tercih 2: fsck.erofs yedeği
    if command -v fsck.erofs >/dev/null 2>&1; then
        log "EROFS imajı fsck.erofs ile çıkarılıyor..."
        fsck.erofs --extract="$dest_dir" "$erofs_img"
        return 0
    fi

    echo "HATA: EROFS imajı açılamadı (mount -t erofs ve fsck.erofs başarısız)!" >&2
    exit 1
}

patch_erofs_image() {
    local erofs_img="$1"
    if ! command -v mkfs.erofs >/dev/null 2>&1; then
        echo "HATA: EROFS imajını yeniden paketlemek için 'erofs-utils' (mkfs.erofs) gerekli!" >&2
        exit 1
    fi

    local erofs_work="${WORK_DIR}/erofs_tree"
    rm -rf "$erofs_work"
    extract_erofs_to_dir "$erofs_img" "$erofs_work"

    # EROFS içinde sarmalanmış system.img mi var, yoksa doğrudan rootfs mi?
    if [[ -f "${erofs_work}/system.img" ]]; then
        local inner_type
        inner_type="$(detect_fs_type "${erofs_work}/system.img")"
        log "EROFS içinde system.img bulundu (tür=${inner_type})"
        if [[ "$inner_type" == "ext4" ]]; then
            patch_ext4_image "${erofs_work}/system.img"
        elif [[ "$inner_type" == "erofs" ]]; then
            patch_erofs_image "${erofs_work}/system.img"
        else
            echo "HATA: Desteklenmeyen iç system.img formatı: ${inner_type}" >&2
            exit 1
        fi
    else
        inject_overlay_into_tree "$erofs_work"
    fi

    log "EROFS imajı yeniden paketleniyor (mkfs.erofs -zlz4hc -b 4096)..."
    local tmp_out="${erofs_img}.new"
    rm -f "$tmp_out"
    mkfs.erofs -zlz4hc -b 4096 "$tmp_out" "$erofs_work"
    mv -f "$tmp_out" "$erofs_img"
    rm -rf "$erofs_work"
    log "EROFS imajı başarıyla yamalandı."
}

patch_system_container() {
    local container="$1"
    local ctype
    ctype="$(detect_fs_type "$container")"
    log "Sistem imajı tespit edildi: $(basename "$container") (tür=${ctype})"

    case "$ctype" in
        squashfs)
            rm -rf "$SFS_ROOT"
            mkdir -p "$SFS_ROOT"
            log "SquashFS açılıyor (unsquashfs)..."
            unsquashfs -d "$SFS_ROOT" "$container"
            if [[ -f "${SFS_ROOT}/system.img" ]]; then
                local inner_type
                inner_type="$(detect_fs_type "${SFS_ROOT}/system.img")"
                log "SquashFS içinde system.img bulundu (tür=${inner_type})"
                if [[ "$inner_type" == "ext4" ]]; then
                    patch_ext4_image "${SFS_ROOT}/system.img"
                elif [[ "$inner_type" == "erofs" ]]; then
                    patch_erofs_image "${SFS_ROOT}/system.img"
                else
                    echo "HATA: Desteklenmeyen iç system.img formatı: ${inner_type}" >&2
                    exit 1
                fi
            else
                inject_overlay_into_tree "$SFS_ROOT"
            fi
            log "SquashFS yeniden sıkıştırılıyor (gzip — evrensel çekirdek uyumu)..."
            rm -f "$container"
            mksquashfs "$SFS_ROOT" "$container" -comp gzip -noappend
            ;;
        erofs)
            patch_erofs_image "$container"
            ;;
        ext4)
            patch_ext4_image "$container"
            ;;
        *)
            echo "HATA: Bilinmeyen sistem imajı formatı (${ctype}): ${container}" >&2
            exit 1
            ;;
    esac
}

patch_initrd() {
    local initrd_file="${ISO_ROOT}/initrd.img"
    if [[ ! -f "$initrd_file" ]]; then
        echo "UYARI: initrd.img bulunamadı, otomatik kurulum kancası eklenemedi." >&2
        return 0
    fi

    log "initrd.img açılıyor ve sıfır soru otomatik kurulum motoru enjekte ediliyor..."
    rm -rf "$INITRD_ROOT"
    mkdir -p "$INITRD_ROOT"

    local comp_type="gzip"
    local magic
    magic="$(od -An -tx1 -N4 "$initrd_file" | tr -d ' \n')"
    case "$magic" in
        1f8b*)    comp_type="gzip" ;;
        28b52ffd) comp_type="zstd" ;;
        04224d18) comp_type="lz4" ;;
        fd377a58) comp_type="xz" ;;
        *)        comp_type="gzip" ;;
    esac

    (
        cd "$INITRD_ROOT"
        case "$comp_type" in
            gzip) gzip -dc "$initrd_file" | cpio -idmu --quiet ;;
            zstd) zstd -dc "$initrd_file" | cpio -idmu --quiet ;;
            lz4)  lz4 -dc "$initrd_file"  | cpio -idmu --quiet ;;
            xz)   xz -dc "$initrd_file"   | cpio -idmu --quiet ;;
        esac
    )

    # ÖNEMLİ: Bliss OS /init her açılışta /scripts/* altındaki her dosyayı source eder!
    # Bu yüzden kurulum betiği KESİNLİKLE /sbin/ altına konmalıdır.
    mkdir -p "${INITRD_ROOT}/sbin"
    install -m 0755 \
        "${PROJECT_ROOT}/installer/stoneos-unattended-install.sh" \
        "${INITRD_ROOT}/sbin/stoneos-unattended-install.sh"

    if [[ -f "${INITRD_ROOT}/init" ]]; then
        if ! grep -q "STONEOS_UNATTENDED" "${INITRD_ROOT}/init"; then
            # Tercih 1: Bliss OS /init icinde /mnt, /src, /android, moduller ve install.img
            # cikarildiktan HEMEN SONRA ("[ -n \"$INSTALL\" ] && do_install") kancayi ekle
            if grep -q '\[ -n "\$INSTALL" \] && do_install' "${INITRD_ROOT}/init"; then
                awk '
                BEGIN { injected = 0 }
                !injected && /\[ -n "\$INSTALL" \] && do_install/ {
                    print "# StoneOS Sifir Soru Otomatik Kurulum Tetikleyicisi (install.img ve suruculer hazir)"
                    print "if grep -q STONEOS_UNATTENDED=1 /proc/cmdline 2>/dev/null; then"
                    print "    exec /bin/sh /sbin/stoneos-unattended-install.sh"
                    print "fi"
                    print ""
                    injected = 1
                }
                { print }
                ' "${INITRD_ROOT}/init" > "${INITRD_ROOT}/init.stoneos"
                if grep -q "STONEOS_UNATTENDED" "${INITRD_ROOT}/init.stoneos"; then
                    mv "${INITRD_ROOT}/init.stoneos" "${INITRD_ROOT}/init"
                    chmod 0755 "${INITRD_ROOT}/init"
                else
                    rm -f "${INITRD_ROOT}/init.stoneos"
                fi
            fi

            # Tercih 2 (Yedek): mount -t proc sonrası modül bekleme ile enjekte et
            if ! grep -q "STONEOS_UNATTENDED" "${INITRD_ROOT}/init"; then
                awk '
                BEGIN { injected = 0 }
                { print }
                !injected && /mount -t proc/ {
                    print ""
                    print "# StoneOS Sifir Soru Otomatik Kurulum Tetikleyicisi (yedek kanca)"
                    print "if grep -q STONEOS_UNATTENDED=1 /proc/cmdline 2>/dev/null; then"
                    print "    mount -t sysfs sys /sys 2>/dev/null || true"
                    print "    mount -t devtmpfs dev /dev 2>/dev/null || true"
                    print "    sleep 3"
                    print "    exec /bin/sh /sbin/stoneos-unattended-install.sh"
                    print "fi"
                    injected = 1
                }
                ' "${INITRD_ROOT}/init" > "${INITRD_ROOT}/init.stoneos"
                chmod 0755 "${INITRD_ROOT}/init.stoneos"
                mv "${INITRD_ROOT}/init.stoneos" "${INITRD_ROOT}/init"
            fi
        fi
    fi

    log "initrd.img yeniden paketleniyor (${comp_type})..."
    (
        cd "$INITRD_ROOT"
        case "$comp_type" in
            gzip) find . | cpio -H newc -o --quiet | gzip -9 > "$initrd_file" ;;
            zstd) find . | cpio -H newc -o --quiet | zstd -q -19 > "$initrd_file" ;;
            lz4)  find . | cpio -H newc -o --quiet | lz4 -l -9 > "$initrd_file" ;;
            xz)   find . | cpio -H newc -o --quiet | xz --check=crc32 > "$initrd_file" ;;
        esac
    )
}

render_grub_configs() {
    log "UEFI + BIOS GRUB2 önyükleyici yapılandırmaları oluşturuluyor..."
    mkdir -p "${ISO_ROOT}/boot/grub"

    local orig_cfg=""
    for cand in "${ISO_ROOT}/efi/boot/android.cfg" "${ISO_ROOT}/EFI/BOOT/android.cfg" "${ISO_ROOT}/boot/grub/grub.cfg" "${ISO_ROOT}/efi/boot/grub.cfg"; do
        if [[ -f "$cand" ]]; then
            orig_cfg="${orig_cfg} || $(basename "$cand"): $(grep -E 'add_entry|linux |kernel |set |SRC=|AUTO_LOAD|HWC=|GRALLOC=' "$cand" 2>/dev/null | head -n 20 | tr '\r\n' ' ' || true)"
        fi
    done
    echo "::notice title=Base BlissOS Boot Configs::$(printf '%s' "$orig_cfg" | sed 's/  */ /g' | cut -c1-1200)"

    local iso_grub="${ISO_ROOT}/boot/grub/grub.cfg"
    sed \
        -e "s|__STONEOS_GRUB_DEFAULT__|${STONEOS_GRUB_DEFAULT}|g" \
        -e "s|__STONEOS_GRUB_TIMEOUT__|${STONEOS_GRUB_TIMEOUT}|g" \
        "${PROJECT_ROOT}/overlay/grub/grub.cfg.template" > "$iso_grub"

    for target in "${ISO_ROOT}/efi/boot/grub.cfg" "${ISO_ROOT}/EFI/BOOT/grub.cfg"; do
        if [[ -d "$(dirname "$target")" ]]; then
            cp -f "$iso_grub" "$target"
            rm -f "$(dirname "$target")/android.cfg"
        fi
    done

    # USB UEFI boot/grub/efi.img içindeki menüyü de StoneOS ile güncelle
    local efi_img="${ISO_ROOT}/boot/grub/efi.img"
    if [[ -f "$efi_img" ]]; then
        log "boot/grub/efi.img içindeki UEFI menüsü StoneOS ile güncelleniyor..."
        mkdir -p "$EFI_IMG_MNT"
        if mount -o loop,rw "$efi_img" "$EFI_IMG_MNT" 2>/dev/null; then
            mkdir -p "${EFI_IMG_MNT}/EFI/BOOT" "${EFI_IMG_MNT}/boot/grub"
            cp -f "$iso_grub" "${EFI_IMG_MNT}/EFI/BOOT/grub.cfg"
            cp -f "$iso_grub" "${EFI_IMG_MNT}/boot/grub/grub.cfg"
            rm -f "${EFI_IMG_MNT}/EFI/BOOT/android.cfg"
            sync
            umount "$EFI_IMG_MNT"
        else
            log "UYARI: boot/grub/efi.img bağlanamadı, atlandı."
        fi
    fi

    # Legacy BIOS isolinux/isolinux.cfg menüsünü StoneOS ile güncelle
    if [[ -d "${ISO_ROOT}/isolinux" ]]; then
        cat > "${ISO_ROOT}/isolinux/isolinux.cfg" <<EOF
default vesamenu.c32
timeout $((STONEOS_GRUB_TIMEOUT * 10))

menu title StoneOS v${STONEOS_VERSION} (${STONEOS_CODENAME}) — Boot Menu
menu color border 0 #ffffffff #00000000
menu color sel 7 #ff000000 #ff38bdf8
menu color title 0 #ffffffff #00000000
menu color tabmsg 0 #ff94a3b8 #00000000
menu color unsel 0 #ffffffff #00000000
menu color hotsel 0 #ff000000 #ff38bdf8
menu color hotkey 7 #ff38bdf8 #00000000

label unattended
    menu label ^StoneOS v${STONEOS_VERSION} - Tam Otomatik Kurulum (SSD)
    menu default
    kernel /kernel
    append initrd=/initrd.img root=/dev/ram0 quiet androidboot.selinux=permissive SETUPWIZARD=0 button.lid_init_state=open consoleblank=0 SRC=/ STONEOS_UNATTENDED=1 INSTALL=1

label live_tv
    menu label StoneOS v${STONEOS_VERSION} - Canli Test (HDMI TV Modu)
    kernel /kernel
    append initrd=/initrd.img root=/dev/ram0 quiet androidboot.selinux=permissive SETUPWIZARD=0 button.lid_init_state=open consoleblank=0 SRC=/ video=eDP-1:d video=LVDS-1:d

label live_laptop
    menu label StoneOS v${STONEOS_VERSION} - Canli Test (Laptop Ekrani / Bakim)
    kernel /kernel
    append initrd=/initrd.img root=/dev/ram0 quiet androidboot.selinux=permissive SETUPWIZARD=0 button.lid_init_state=open consoleblank=0 SRC=/

label manual_install
    menu label StoneOS v${STONEOS_VERSION} - Manuel Disk Secimli Kurulum
    kernel /kernel
    append initrd=/initrd.img root=/dev/ram0 quiet androidboot.selinux=permissive SETUPWIZARD=0 SRC=/ INSTALL=1

label safe_gfx
    menu label StoneOS v${STONEOS_VERSION} - Guvenli Grafik Modu (Sorun Giderme)
    kernel /kernel
    append initrd=/initrd.img root=/dev/ram0 androidboot.selinux=permissive SETUPWIZARD=0 nomodeset HWACCEL=0 SRC=/
EOF
    fi

    sed \
        -e "s|__STONEOS_INSTALL_DIR__|${STONEOS_INSTALL_DIR}|g" \
        "${PROJECT_ROOT}/overlay/grub/installed_grub.cfg.template" \
        > "${ISO_ROOT}/boot/grub/installed_grub.cfg"

    printf 'StoneOS v%s (%s) — %s [%s]\n' \
        "$STONEOS_VERSION" "$STONEOS_CODENAME" "$BUILD_TIMESTAMP" "$GIT_COMMIT" \
        > "${ISO_ROOT}/stoneos.marker"
}

write_checksums_manifest_and_signature() {
    local base_iso="$1"
    local output_iso="$2"
    local iso_name
    iso_name="$(basename "$output_iso")"

    log "Doğrulama özetleri (SHA-256 / SHA-512), manifest ve imza oluşturuluyor..."

    (
        cd "$OUT_DIR"
        sha256sum "$iso_name" > "${iso_name}.sha256"
        sha512sum "$iso_name" > "${iso_name}.sha512"
    )

    local iso_sha256 iso_sha512 iso_bytes base_sha256
    iso_sha256="$(awk '{print $1}' "${output_iso}.sha256")"
    iso_sha512="$(awk '{print $1}' "${output_iso}.sha512")"
    iso_bytes="$(stat -c%s "$output_iso")"
    base_sha256="$(sha256sum "$base_iso" | awk '{print $1}')"

    # Manifest JSON'u Python3 ile güvenli biçimde oluştur
    python3 - "${OUT_DIR}/${iso_name}.manifest.json" \
        "$STONEOS_NAME" "$STONEOS_VERSION" "$STONEOS_CODENAME" \
        "$BUILD_TIMESTAMP" "$GIT_COMMIT" \
        "$BLISS_DEFAULT_ISO_NAME" "$base_sha256" \
        "$iso_name" "$iso_bytes" "$iso_sha256" "$iso_sha512" \
        "${CACHE_DIR}/apks" <<'PYEOF'
import hashlib, json, os, sys

(
    out_path, name, ver, code, btime, commit,
    base_name, base_sha256,
    iso_name, iso_bytes, iso_sha256, iso_sha512,
    apk_dir
) = sys.argv[1:14]

apks = []
if os.path.isdir(apk_dir):
    for fn in sorted(os.listdir(apk_dir)):
        if not fn.endswith(".apk"):
            continue
        fp = os.path.join(apk_dir, fn)
        h = hashlib.sha256()
        with open(fp, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
        apks.append({"file": fn, "size_bytes": os.path.getsize(fp), "sha256": h.hexdigest()})

manifest = {
    "name": name,
    "version": ver,
    "codename": code,
    "arch": "x86_64",
    "build_time_utc": btime,
    "git_commit": commit,
    "base_iso": {"name": base_name, "sha256": base_sha256},
    "bundled_apks": apks,
    "output_iso": {
        "name": iso_name,
        "size_bytes": int(iso_bytes),
        "sha256": iso_sha256,
        "sha512": iso_sha512,
    },
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2, ensure_ascii=False)
    f.write("\n")
PYEOF

    # Opsiyonel GPG imzalama (STONEOS_GPG_KEY_ID tanımlıysa)
    if [[ -n "${STONEOS_GPG_KEY_ID:-}" ]] && command -v gpg >/dev/null 2>&1; then
        log "GPG ayrık imza oluşturuluyor (key=${STONEOS_GPG_KEY_ID})..."
        local gpg_args=(--batch --yes --armor --detach-sign --local-user "$STONEOS_GPG_KEY_ID")
        if [[ -n "${STONEOS_GPG_PASSPHRASE:-}" ]]; then
            gpg_args+=(--pinentry-mode loopback --passphrase "$STONEOS_GPG_PASSPHRASE")
        fi
        gpg "${gpg_args[@]}" --output "${output_iso}.asc" "$output_iso"
        log "GPG imzası hazır: ${output_iso}.asc"
    else
        log "Bilgi: STONEOS_GPG_KEY_ID tanımlı değil; SHA-256 / SHA-512 / manifest.json üretildi (GPG .asc atlandı)."
    fi
}

build_hybrid_iso() {
    local base_iso="$1"
    local output_iso="${OUT_DIR}/${STONEOS_OUTPUT_ISO}"
    mkdir -p "$OUT_DIR"

    log "Hibrit (UEFI + Legacy BIOS) bootable ISO paketleniyor: ${output_iso}"

    local xorriso_args=(
        -as mkisofs
        -R -J -l
        -V "$STONEOS_ISO_LABEL"
        -iso-level 3
    )

    if [[ -f "${ISO_ROOT}/isolinux/isolinux.bin" ]]; then
        xorriso_args+=(
            -b isolinux/isolinux.bin
            -c isolinux/boot.cat
            -no-emul-boot
            -boot-load-size 4
            -boot-info-table
        )
    elif [[ -f "${ISO_ROOT}/boot/grub/i386-pc/eltorito.img" ]]; then
        xorriso_args+=(
            -b boot/grub/i386-pc/eltorito.img
            -no-emul-boot
            -boot-load-size 4
            -boot-info-table
        )
    fi

    local efi_img=""
    for cand in "boot/grub/efi.img" "efi.img" "boot/efi.img" "EFI/efiboot.img"; do
        if [[ -f "${ISO_ROOT}/${cand}" ]]; then
            efi_img="$cand"
            break
        fi
    done

    if [[ -n "$efi_img" ]]; then
        xorriso_args+=(
            -eltorito-alt-boot
            -e "$efi_img"
            -no-emul-boot
            -isohybrid-gpt-basdat
        )
    fi

    local isohdpfx=""
    for p in /usr/lib/ISOLINUX/isohdpfx.bin /usr/share/syslinux/isohdpfx.bin /usr/lib/syslinux/bios/isohdpfx.bin; do
        if [[ -f "$p" ]]; then
            isohdpfx="$p"
            break
        fi
    done
    if [[ -n "$isohdpfx" ]]; then
        xorriso_args+=(-isohybrid-mbr "$isohdpfx")
    fi

    xorriso "${xorriso_args[@]}" -o "$output_iso" "$ISO_ROOT"

    log "Üretilen ISO yapısı doğrulanıyor (xorriso -toc)..."
    xorriso -indev "$output_iso" -toc >/dev/null

    write_checksums_manifest_and_signature "$base_iso" "$output_iso"

    local final_size
    final_size="$(du -h "$output_iso" | awk '{print $1}')"
    log "============================================================"
    log "BAŞARILI! Tek parça bootable StoneOS ISO hazır:"
    log "  Dosya    : ${output_iso} (${final_size})"
    log "  SHA256   : ${output_iso}.sha256"
    log "  SHA512   : ${output_iso}.sha512"
    log "  Manifest : ${output_iso}.manifest.json"
    if [[ -f "${output_iso}.asc" ]]; then
        log "  GPG İmza : ${output_iso}.asc"
    fi
    log "============================================================"
}

main() {
    require_root
    require_tools

    local fetch_args=()
    [[ -n "$BASE_ISO_ARG" ]] && fetch_args+=(--base-iso "$BASE_ISO_ARG")
    bash "${SCRIPT_DIR}/fetch-assets.sh" "${fetch_args[@]}"

    local base_iso="${CACHE_DIR}/${BLISS_DEFAULT_ISO_NAME}"
    if [[ ! -f "$base_iso" ]]; then
        echo "HATA: Taban ISO bulunamadı: ${base_iso}" >&2
        exit 1
    fi

    rm -rf "$WORK_DIR"
    mkdir -p "$ISO_ROOT"

    log "Taban Bliss OS 16 ISO çıkarılıyor..."
    xorriso -osirrox on -indev "$base_iso" -extract / "$ISO_ROOT"
    chmod -R u+w "$ISO_ROOT"

    if [[ -f "${ISO_ROOT}/system.sfs" ]]; then
        patch_system_container "${ISO_ROOT}/system.sfs"
    elif [[ -f "${ISO_ROOT}/system.efs" ]]; then
        patch_system_container "${ISO_ROOT}/system.efs"
    elif [[ -f "${ISO_ROOT}/system.img" ]]; then
        patch_system_container "${ISO_ROOT}/system.img"
    else
        echo "HATA: ISO içinde system.sfs, system.efs veya system.img bulunamadı!" >&2
        exit 1
    fi

    patch_initrd
    render_grub_configs
    build_hybrid_iso "$base_iso"
}

main "$@"
