#!/system/bin/sh
# ==============================================================================
# StoneOS — Dahili Wi-Fi Telefon Kumandası Sunucusu
# ==============================================================================
# Aynı Wi-Fi/LAN ağındaki herhangi bir telefondan ekstra uygulama kurmadan
# http://<laptop-ip>:8787 adresinden TV kontrolü sağlar.

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/webremote.log"
CONFIG_FILE="/system/etc/stoneos/stoneos.conf"
HANDLER="/system/bin/stoneos-webremote-handler.sh"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [WEBREMOTE] $*" >> "$LOG_FILE"
}

PORT="8787"
ENABLED="1"
if [ -f "$CONFIG_FILE" ]; then
    CONF_EN="$(grep '^STONEOS_WEBREMOTE_ENABLE=' "$CONFIG_FILE" | head -n 1 | cut -d'=' -f2 | tr -d '"')"
    CONF_PORT="$(grep '^STONEOS_WEBREMOTE_PORT=' "$CONFIG_FILE" | head -n 1 | cut -d'=' -f2 | tr -d '"')"
    [ -n "$CONF_EN" ] && ENABLED="$CONF_EN"
    [ -n "$CONF_PORT" ] && PORT="$CONF_PORT"
fi

if [ "$ENABLED" != "1" ]; then
    log "Web kumanda yapılandırmadan devre dışı bırakılmış."
    setprop persist.sys.stoneos.webremote_url "disabled"
    exit 0
fi

detect_lan_ip() {
    ip=""
    if command -v ip >/dev/null 2>&1; then
        ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
        if [ -z "$ip" ]; then
            ip="$(ip -4 addr show scope global 2>/dev/null | awk '/inet /{print $2; exit}' | cut -d'/' -f1)"
        fi
    fi
    if [ -z "$ip" ] && command -v ifconfig >/dev/null 2>&1; then
        ip="$(ifconfig 2>/dev/null | awk '/inet / && $2 !~ /127\.0\.0\.1/{sub(/^addr:/,"",$2); print $2; exit}')"
    fi
    echo "$ip"
}

update_url_prop() {
    ip="$(detect_lan_ip)"
    if [ -n "$ip" ]; then
        setprop persist.sys.stoneos.webremote_url "http://${ip}:${PORT}"
        log "Web kumanda hazır: http://${ip}:${PORT}"
    else
        setprop persist.sys.stoneos.webremote_url "http://0.0.0.0:${PORT} (ag bekleniyor)"
    fi
}

log "StoneOS Web Kumanda başlatılıyor (port=${PORT})..."

# Ağ bağlantısı gecikmeli gelirse kısa süre bekle ve IP'yi güncelle
i=0
while [ "$i" -lt 10 ]; do
    LAN_IP="$(detect_lan_ip)"
    [ -n "$LAN_IP" ] && break
    sleep 2
    i=$((i + 1))
done
update_url_prop

# Arka planda IP değişimini 30 saniyede bir kontrol edip property güncelle
(
    while true; do
        ip_now="$(detect_lan_ip)"
        if [ -n "$ip_now" ]; then
            setprop persist.sys.stoneos.webremote_url "http://${ip_now}:${PORT}"
        fi
        sleep 30
    done
) &

while true; do
    if command -v toybox >/dev/null 2>&1 && toybox nc --help >/dev/null 2>&1; then
        # Android toybox nc -L kalıcı dinleyici modu
        toybox nc -s 0.0.0.0 -p "$PORT" -L /system/bin/sh "$HANDLER" >> "$LOG_FILE" 2>&1
    elif command -v nc >/dev/null 2>&1; then
        if nc -h 2>&1 | grep -q ' -e '; then
            nc -l -p "$PORT" -e /system/bin/sh "$HANDLER" >> "$LOG_FILE" 2>&1
        else
            nc -l -p "$PORT" -L /system/bin/sh "$HANDLER" >> "$LOG_FILE" 2>&1
        fi
    else
        log "HATA: toybox nc / nc bulunamadı!"
        setprop persist.sys.stoneos.webremote_url "error:no-netcat"
        exit 1
    fi
    sleep 1
done
