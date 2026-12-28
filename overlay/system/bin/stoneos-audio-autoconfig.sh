#!/system/bin/sh
# ==============================================================================
# StoneOS — Otomatik HDMI Ses Algılama ve Yönlendirme Servisi
# ==============================================================================
# Intel HDA / ALSA çekirdek arayüzündeki ELD (/proc/asound/card*/eld#*)
# dosyalarını tarayarak TV'nin (LG, Samsung, Sony vb.) bağlı olduğu AKTİF
# HDMI ses portunu tespit eder, sessiz (mute) durumunu açar ve Android ses
# sunucusunu (AudioFlinger / ALSA HAL) bu porta yönlendirir.

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/audio.log"
STATE_FILE="/data/local/stoneos/active_hdmi_pcm"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [AUDIO] $*" >> "$LOG_FILE"
}

# 1. Aktif HDMI ELD (monitor_present = 1) dosyasını bul
detect_hdmi_from_eld() {
    for eld in /proc/asound/card*/eld#*; do
        [ -f "$eld" ] || continue
        if grep -q '^monitor_present[[:space:]]*1' "$eld" 2>/dev/null; then
            card_dir="$(dirname "$eld")"
            card_num="$(basename "$card_dir" | sed 's/^card//')"
            monitor_name="$(grep '^monitor_name' "$eld" 2>/dev/null | sed 's/^monitor_name[[:space:]]*//')"
            eld_idx="$(basename "$eld" | sed 's/^eld#[0-9]*\.//')"

            # /proc/asound/pcm formatı: 00-03: HDMI 0 : HDMI 0 : playback 1
            card_pad="$(printf '%02d' "$card_num" 2>/dev/null || echo "0${card_num}")"
            hdmi_devs="$(grep "^${card_pad}-" /proc/asound/pcm 2>/dev/null | grep -i 'HDMI' | grep 'playback' | cut -d':' -f1 | cut -d'-' -f2 | sed 's/^0*//')"

            target_dev=""
            idx=0
            for dev in $hdmi_devs; do
                [ -z "$dev" ] && dev="0"
                if [ "$idx" = "$eld_idx" ]; then
                    target_dev="$dev"
                    break
                fi
                idx=$((idx + 1))
            done

            if [ -z "$target_dev" ]; then
                for dev in $hdmi_devs; do
                    [ -z "$dev" ] && dev="0"
                    target_dev="$dev"
                    break
                done
            fi

            if [ -n "$target_dev" ]; then
                echo "${card_num}|${target_dev}|${monitor_name:-HDMI TV}"
                return 0
            fi
        fi
    done
    return 1
}

# 2. ELD desteklemeyen yongalarda /proc/asound/pcm üzerinden ilk HDMI cihazını bul
detect_hdmi_fallback() {
    line="$(grep -i 'HDMI' /proc/asound/pcm 2>/dev/null | grep 'playback' | head -n 1)"
    if [ -n "$line" ]; then
        pair="$(echo "$line" | cut -d':' -f1)"
        card_num="$(echo "$pair" | cut -d'-' -f1 | sed 's/^0*//')"
        dev_num="$(echo "$pair" | cut -d'-' -f2 | sed 's/^0*//')"
        [ -z "$card_num" ] && card_num="0"
        [ -z "$dev_num" ] && dev_num="3"
        echo "${card_num}|${dev_num}|HDMI Fallback"
        return 0
    fi
    return 1
}

# 3. ALSA IEC958 (HDMI) çıkış kanallarının sesini aç (unmute)
unmute_hdmi_controls() {
    card="$1"
    AMIXER=""
    if command -v alsa_amixer >/dev/null 2>&1; then
        AMIXER="alsa_amixer"
    elif command -v amixer >/dev/null 2>&1; then
        AMIXER="amixer"
    fi

    if [ -n "$AMIXER" ]; then
        for ctrl in "IEC958" "IEC958,0" "IEC958,1" "IEC958,2" "IEC958,3" "IEC958,4" "HDMI" "Master"; do
            "$AMIXER" -c "$card" sset "$ctrl" unmute >/dev/null 2>&1
            "$AMIXER" -c "$card" sset "$ctrl" 100% >/dev/null 2>&1
        done
    fi

    if command -v alsa_ctl >/dev/null 2>&1; then
        mkdir -p /data/vendor
        alsa_ctl -f /data/vendor/asound.state store >/dev/null 2>&1
    fi
}

main() {
    log "HDMI ses otomatik yapılandırması başlatıldı."

    RESULT="$(detect_hdmi_from_eld)"
    if [ -z "$RESULT" ]; then
        hdmi_connected=0
        for s in /sys/class/drm/card*-HDMI-A-*/status /sys/class/drm/card*-DP-*/status; do
            if [ -f "$s" ] && [ "$(cat "$s" 2>/dev/null)" = "connected" ]; then
                hdmi_connected=1
                break
            fi
        done

        if [ "$hdmi_connected" = "1" ]; then
            RESULT="$(detect_hdmi_fallback)"
        fi
    fi

    if [ -z "$RESULT" ]; then
        log "Aktif HDMI ses çıkışı bulunamadı; varsayılan sistem sesi korunuyor."
        exit 0
    fi

    CARD="$(echo "$RESULT" | cut -d'|' -f1)"
    DEV="$(echo "$RESULT" | cut -d'|' -f2)"
    TV_NAME="$(echo "$RESULT" | cut -d'|' -f3)"
    PCM_NODE="pcmC${CARD}D${DEV}p"

    log "Aktif TV sesi tespit edildi: '${TV_NAME}' -> kart=${CARD}, aygıt=${DEV} (${PCM_NODE})"

    unmute_hdmi_controls "$CARD"

    PREV_PCM=""
    if [ -f "$STATE_FILE" ]; then
        PREV_PCM="$(cat "$STATE_FILE" 2>/dev/null)"
    fi

    # Android Audio HAL (Bliss OS / Android-x86 ALSA HAL) yazılabilir özellikleri
    setprop hal.audio.out "$PCM_NODE"
    setprop alsa.card "$CARD"
    setprop alsa.device "$DEV"
    setprop persist.sys.stoneos.hdmi_pcm "$PCM_NODE"
    setprop persist.sys.stoneos.hdmi_card "$CARD"
    setprop persist.sys.stoneos.hdmi_device "$DEV"
    setprop persist.sys.stoneos.hdmi_tv_name "$TV_NAME"

    # Medya ses düzeyini makul başlangıç seviyesine getir (%85)
    media volume --stream 3 --set 13 >/dev/null 2>&1 || true

    echo "$PCM_NODE" > "$STATE_FILE"

    if [ "$PREV_PCM" != "$PCM_NODE" ]; then
        log "Ses yönlendirmesi güncellendi (${PREV_PCM:-yok} -> ${PCM_NODE}), audioserver yenileniyor."
        pkill -x audioserver >/dev/null 2>&1 || true
    fi

    log "HDMI ses yapılandırması tamamlandı."
}

main "$@"
