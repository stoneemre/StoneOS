#!/system/bin/sh
# ==============================================================================
# StoneOS — Dinamik TV Ekran & EDID Otomatik Yapılandırma Servisi
# ==============================================================================
# Bağlı olan LG / Samsung / Sony vb. TV'nin DRM/EDID modlarını okur,
# çözünürlük ve DPI değerini TV'ye en stabil olacak şekilde otomatik ayarlar.
# Harici TV bağlı değilse laptop ekranını (eDP-1) korur (bakım güvenliği).

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/display.log"
PROFILE_FILE="/system/etc/stoneos/tv_profiles.conf"
CONFIG_FILE="/system/etc/stoneos/stoneos.conf"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [DISPLAY] $*" >> "$LOG_FILE"
}

# Varsayılan politika
STONEOS_DISPLAY_POLICY="auto"
STONEOS_DISABLE_INTERNAL_ON_HDMI="1"
if [ -f "$CONFIG_FILE" ]; then
    POLICY_VAL="$(grep '^STONEOS_DISPLAY_POLICY=' "$CONFIG_FILE" | head -n 1 | cut -d'=' -f2 | tr -d '"')"
    if [ -n "$POLICY_VAL" ]; then
        STONEOS_DISPLAY_POLICY="$POLICY_VAL"
    fi
    DISABLE_INT_VAL="$(grep '^STONEOS_DISABLE_INTERNAL_ON_HDMI=' "$CONFIG_FILE" | head -n 1 | cut -d'=' -f2 | tr -d '"')"
    if [ -n "$DISABLE_INT_VAL" ]; then
        STONEOS_DISABLE_INTERNAL_ON_HDMI="$DISABLE_INT_VAL"
    fi
fi

# WindowManager servisi hazır olana kadar bekle (maks 30 sn)
wait_for_wm() {
    i=0
    while [ "$i" -lt 30 ]; do
        if wm size >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

# Bağlı harici DRM çıkışını bul (HDMI-A-* veya DP-*)
find_external_connector() {
    for conn in /sys/class/drm/card*-HDMI-A-* /sys/class/drm/card*-DP-*; do
        if [ -f "${conn}/status" ]; then
            status="$(cat "${conn}/status" 2>/dev/null)"
            if [ "$status" = "connected" ]; then
                echo "$conn"
                return 0
            fi
        fi
    done
    return 1
}

# EDID / modes dosyasından en iyi tercihli modu oku (ilk satır preferred moddur)
read_preferred_mode() {
    conn="$1"
    if [ -f "${conn}/modes" ]; then
        mode="$(head -n 1 "${conn}/modes" 2>/dev/null | tr -d '\r\n')"
        if [ -n "$mode" ]; then
            echo "$mode"
            return 0
        fi
    fi
    return 1
}

# Profil tablosundan genişliğe göre optimum UI çözünürlüğü ve DPI bul
lookup_profile() {
    width="$1"
    if [ "$STONEOS_DISPLAY_POLICY" = "native" ] && [ "$width" -ge 3000 ]; then
        echo "3840|2160|480|60|4K UHD TV (Native 4K UI)"
        return 0
    fi

    if [ -f "$PROFILE_FILE" ]; then
        while IFS='|' read -r range ui_w ui_h ui_dpi hz desc; do
            case "$range" in
                ""|\#*) continue ;;
            esac
            w_min="${range%%:*}"
            w_max="${range##*:}"
            if [ "$width" -ge "$w_min" ] && [ "$width" -le "$w_max" ]; then
                echo "${ui_w}|${ui_h}|${ui_dpi}|${hz}|${desc}"
                return 0
            fi
        done < "$PROFILE_FILE"
    fi

    # Güvenli varsayılan: Full HD TV profili
    echo "1920|1080|320|60|Varsayilan 1080p TV"
}

main() {
    log "Ekran otomatik yapılandırması başlatıldı (politika=${STONEOS_DISPLAY_POLICY})"

    if ! wait_for_wm; then
        log "HATA: WindowManager zaman aşımına uğradı."
        exit 1
    fi

    EXT_CONN="$(find_external_connector)"
    if [ -z "$EXT_CONN" ]; then
        log "Harici HDMI/DP TV bulunamadı. Dahili ekran (bakım modu) korunuyor."
        wm size reset >/dev/null 2>&1
        wm density 240 >/dev/null 2>&1
        setprop persist.sys.stoneos.active_display "internal"
        exit 0
    fi

    CONN_NAME="$(basename "$EXT_CONN")"
    PREF_MODE="$(read_preferred_mode "$EXT_CONN")"
    log "Bağlı harici TV bulundu: ${CONN_NAME}, tercihli EDID modu: ${PREF_MODE:-bilinmiyor}"

    # Harici HDMI/DP TV bağlıysa ve ayarda açıksa dahili laptop panelini kapat
    if [ "$STONEOS_DISABLE_INTERNAL_ON_HDMI" = "1" ]; then
        for int_conn in /sys/class/drm/card*-eDP-*/status /sys/class/drm/card*-LVDS-*/status; do
            if [ -w "$int_conn" ]; then
                echo "off" > "$int_conn" 2>/dev/null || true
                log "Dahili panel kapatıldı: $(basename "$(dirname "$int_conn")")"
            fi
        done
    fi

    TV_W="1920"
    TV_H="1080"
    if [ -n "$PREF_MODE" ]; then
        CLEAN_MODE="$(echo "$PREF_MODE" | sed 's/[^0-9x].*$//')"
        PARSED_W="${CLEAN_MODE%%x*}"
        PARSED_H="${CLEAN_MODE##*x}"
        if [ -n "$PARSED_W" ] && [ -n "$PARSED_H" ] && [ "$PARSED_W" -gt 0 ] 2>/dev/null; then
            TV_W="$PARSED_W"
            TV_H="$PARSED_H"
        fi
    fi

    PROFILE="$(lookup_profile "$TV_W")"
    UI_W="$(echo "$PROFILE" | cut -d'|' -f1)"
    UI_H="$(echo "$PROFILE" | cut -d'|' -f2)"
    UI_DPI="$(echo "$PROFILE" | cut -d'|' -f3)"
    TARGET_HZ="$(echo "$PROFILE" | cut -d'|' -f4)"
    DESC="$(echo "$PROFILE" | cut -d'|' -f5)"

    log "Seçilen TV profili: ${DESC} | TV=${TV_W}x${TV_H} -> UI=${UI_W}x${UI_H} @ ${UI_DPI}dpi (${TARGET_HZ}Hz)"

    # Yatay (landscape) TV kilidi
    settings put system accelerometer_rotation 0 >/dev/null 2>&1
    settings put system user_rotation 0 >/dev/null 2>&1

    # Çözünürlük ve DPI uygula
    wm size "${UI_W}x${UI_H}" >/dev/null 2>&1
    wm density "${UI_DPI}" >/dev/null 2>&1

    # Akıcı yenileme hızı hedefi
    settings put system peak_refresh_rate "${TARGET_HZ}.0" >/dev/null 2>&1
    settings put system min_refresh_rate "${TARGET_HZ}.0" >/dev/null 2>&1

    # Sistem özelliklerine kaydet (tanı aracı ve watcher için)
    setprop persist.sys.stoneos.active_display "$CONN_NAME"
    setprop persist.sys.stoneos.tv_edid_mode "${TV_W}x${TV_H}"
    setprop persist.sys.stoneos.ui_profile "${UI_W}x${UI_H}@${UI_DPI}"

    log "TV ekran yapılandırması başarıyla tamamlandı."
}

main "$@"
