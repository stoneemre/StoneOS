#!/system/bin/sh
# ==============================================================================
# StoneOS — Arka Plan HDMI Hotplug İzleyici (Watcher)
# ==============================================================================
# TV kumandadan kapatılıp açıldığında veya HDMI kablosu sökülüp takıldığında
# sesin kesilmesini / çözünürlüğün bozulmasını önler. Çok düşük CPU kullanımıyla
# sadece durum değişikliği olduğunda display & audio autoconfig'i tetikler.

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/watcher.log"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [WATCHER] $*" >> "$LOG_FILE"
}

snapshot_hdmi_state() {
    state=""
    for conn in /sys/class/drm/card*-HDMI-A-* /sys/class/drm/card*-DP-*; do
        if [ -f "${conn}/status" ]; then
            s="$(cat "${conn}/status" 2>/dev/null)"
            m=""
            if [ "$s" = "connected" ] && [ -f "${conn}/modes" ]; then
                m="$(head -n 1 "${conn}/modes" 2>/dev/null)"
            fi
            state="${state}|$(basename "$conn"):${s}:${m}"
        fi
    done

    for eld in /proc/asound/card*/eld#*; do
        if [ -f "$eld" ]; then
            p="$(grep '^monitor_present' "$eld" 2>/dev/null | awk '{print $2}')"
            state="${state}|$(basename "$(dirname "$eld")")/$(basename "$eld"):${p}"
        fi
    done

    echo "$state"
}

log "HDMI Hotplug izleyici başlatıldı."
LAST_STATE="$(snapshot_hdmi_state)"

while true; do
    sleep 4
    CUR_STATE="$(snapshot_hdmi_state)"
    if [ "$CUR_STATE" != "$LAST_STATE" ]; then
        log "HDMI/TV durum değişikliği algılandı! Yeniden yapılandırılıyor..."
        log "Eski: ${LAST_STATE}"
        log "Yeni: ${CUR_STATE}"
        sleep 2
        /system/bin/sh /system/bin/stoneos-display-autoconfig.sh >/dev/null 2>&1 || true
        /system/bin/sh /system/bin/stoneos-audio-autoconfig.sh >/dev/null 2>&1 || true
        LAST_STATE="$(snapshot_hdmi_state)"
    fi
done
