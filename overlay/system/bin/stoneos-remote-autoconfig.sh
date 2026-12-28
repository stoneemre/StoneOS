#!/system/bin/sh
# ==============================================================================
# StoneOS — Otomatik LG TV / USB HDMI-CEC / FLIRC / IR Kumanda Algılama Servisi
# ==============================================================================
# Bağlı olan USB HDMI-CEC (Pulse-Eight / RP2040 pico-cec), FLIRC USB IR,
# Linux rc-core IR alıcıları ve Bluetooth/HID kumandaları otomatik algılar,
# LG NEC tuş tablosunu (varsa ir-keytable ile) yükler ve Android CEC/BT
# ayarlarını etkinleştirir.

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/remote.log"
KEYMAP_FILE="/system/etc/stoneos/lg_nec_keymap.toml"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [REMOTE] $*" >> "$LOG_FILE"
}

detect_usb_id() {
    vid="$1"
    pid_pat="$2"
    for dev in /sys/bus/usb/devices/*; do
        [ -f "${dev}/idVendor" ] || continue
        v="$(cat "${dev}/idVendor" 2>/dev/null)"
        p="$(cat "${dev}/idProduct" 2>/dev/null)"
        if [ "$v" = "$vid" ]; then
            case "$pid_pat" in
                "*"|"") return 0 ;;
                "$p") return 0 ;;
            esac
        fi
    done
    return 1
}

main() {
    log "LG TV / USB / IR / CEC kumanda algılama başlatıldı."

    # Android HDMI-CEC ayarlarını aktif tut
    settings put global hdmi_control_enabled 1 >/dev/null 2>&1 || true
    settings put global hdmi_control_auto_wakeup_enabled 1 >/dev/null 2>&1 || true
    settings put global hdmi_control_auto_device_off_enabled 1 >/dev/null 2>&1 || true

    # Bluetooth kumanda keşfi/hazırlığı için bilgi kaydet
    bt_enabled="$(settings get global bluetooth_on 2>/dev/null || echo '0')"
    if [ "$bt_enabled" = "1" ]; then
        log "Bluetooth açık (kablosuz kumanda/air mouse eşleştirmesi hazır)."
    else
        log "Bluetooth kapalı; gerekirse Ayarlar -> Bluetooth üzerinden kumanda eşleştirilebilir."
    fi

    FOUND=""

    # 1. Çekirdek CEC aygıtları (/dev/cec*)
    for cec in /dev/cec*; do
        if [ -e "$cec" ]; then
            log "CEC aygıtı bulundu: ${cec}"
            FOUND="${FOUND} cec:$(basename "$cec")"
        fi
    done

    # 2. Pulse-Eight USB-CEC (2548:*)
    if detect_usb_id "2548" "*"; then
        log "Pulse-Eight USB-CEC adaptörü tespit edildi (LG Simplink hazır)."
        FOUND="${FOUND} pulse-eight-cec"
    fi

    # 3. Raspberry Pi Pico / RP2040 pico-cec (2e8a:*)
    if detect_usb_id "2e8a" "*"; then
        log "RP2040/pico-cec uyumlu USB adaptör tespit edildi (LG Simplink HID modu)."
        FOUND="${FOUND} pico-cec"
    fi

    # 4. FLIRC USB IR Alıcı (20a0:*)
    if detect_usb_id "20a0" "*"; then
        log "FLIRC USB IR alıcısı tespit edildi (LG IR tuş haritası aktif)."
        FOUND="${FOUND} flirc-ir"
    fi

    # 5. Linux rc-core USB IR alıcıları (/sys/class/rc/rc*)
    for rc in /sys/class/rc/rc*; do
        [ -d "$rc" ] || continue
        rc_name="$(basename "$rc")"
        log "Linux rc-core IR alıcısı bulundu: ${rc_name}"
        FOUND="${FOUND} ir:${rc_name}"

        if [ -w "${rc}/protocols" ]; then
            echo "+nec" > "${rc}/protocols" 2>/dev/null || echo "nec" > "${rc}/protocols" 2>/dev/null || true
            log "  -> ${rc_name} için NEC protokolü etkinleştirildi."
        fi

        if command -v ir-keytable >/dev/null 2>&1 && [ -f "$KEYMAP_FILE" ]; then
            ir-keytable -s "$rc_name" -c -w "$KEYMAP_FILE" >> "$LOG_FILE" 2>&1 || true
            log "  -> ${rc_name} üzerine LG NEC tuş haritası yüklendi."
        fi
    done

    # 6. Bluetooth / USB HID kumanda giriş aygıtları özeti
    if [ -f /proc/bus/input/devices ]; then
        hid_match="$(grep -E '^N: Name=' /proc/bus/input/devices | grep -iE 'flirc|cec|pico|remote|lg|air.?mouse' | head -n 5)"
        if [ -n "$hid_match" ]; then
            log "HID kumanda aygıtları:"
            printf '%s\n' "$hid_match" | while IFS= read -r line; do
                log "  ${line}"
            done
        fi
    fi

    if [ -z "$FOUND" ]; then
        STATUS="webremote-only (harici CEC/IR adaptor yok)"
    else
        STATUS="$(echo "$FOUND" | sed 's/^ *//')"
    fi

    setprop persist.sys.stoneos.remote_status "$STATUS"
    log "Kumanda durumu güncellendi: ${STATUS}"
}

main "$@"
