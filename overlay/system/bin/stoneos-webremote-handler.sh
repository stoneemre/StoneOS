#!/system/bin/sh
# ==============================================================================
# StoneOS — Wi-Fi Telefon Kumandası HTTP İstek İşleyicisi (Strict Allowlist)
# ==============================================================================
# Güvenlik: Yalnızca sayısal keyevent (1..300), tanımlı uygulama kısayolları ve
# filtrelenmiş ASCII metin kabul edilir; kabuk enjeksiyonuna karşı kapalıdır.

HTML_FILE="/system/etc/stoneos/webremote/index.html"

send_response() {
    status="$1"
    ctype="$2"
    body="$3"
    len="$(printf '%s' "$body" | wc -c | tr -d ' ')"
    printf 'HTTP/1.1 %s\r\n' "$status"
    printf 'Content-Type: %s\r\n' "$ctype"
    printf 'Content-Length: %s\r\n' "$len"
    printf 'Cache-Control: no-store\r\n'
    printf 'Connection: close\r\n'
    printf '\r\n'
    printf '%s' "$body"
}

send_file() {
    fpath="$1"
    ctype="$2"
    if [ ! -f "$fpath" ]; then
        send_response "404 Not Found" "application/json; charset=utf-8" '{"ok":false,"error":"not_found"}'
        return
    fi
    len="$(wc -c < "$fpath" | tr -d ' ')"
    printf 'HTTP/1.1 200 OK\r\n'
    printf 'Content-Type: %s\r\n' "$ctype"
    printf 'Content-Length: %s\r\n' "$len"
    printf 'Cache-Control: no-store\r\n'
    printf 'Connection: close\r\n'
    printf '\r\n'
    cat "$fpath"
}

json_escape() {
    printf '%s' "$1" | tr -d '\r\n' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

launch_app() {
    alias_name="$1"
    case "$alias_name" in
        home)
            input keyevent 3 >/dev/null 2>&1 || true
            return 0
            ;;
        youtube)
            for pkg in org.smarttube.stable org.smarttube.beta com.teamsmart.videomanager.tv com.liskovsoft.smarttubetv.beta com.google.android.youtube.tv; do
                if pm list packages 2>/dev/null | grep -q "package:${pkg}$"; then
                    monkey -p "$pkg" -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1 || \
                    monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
                    return 0
                fi
            done
            return 1
            ;;
        iptv)
            if pm list packages 2>/dev/null | grep -q "package:ar.tvplayer.tv$"; then
                monkey -p ar.tvplayer.tv -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1 || \
                monkey -p ar.tvplayer.tv -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
                return 0
            fi
            return 1
            ;;
        kodi)
            if pm list packages 2>/dev/null | grep -q "package:org.xbmc.kodi$"; then
                monkey -p org.xbmc.kodi -c android.intent.category.LEANBACK_LAUNCHER 1 >/dev/null 2>&1 || \
                monkey -p org.xbmc.kodi -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
                return 0
            fi
            return 1
            ;;
        files)
            if pm list packages 2>/dev/null | grep -q "package:me.zhanghai.android.files$"; then
                monkey -p me.zhanghai.android.files -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
                return 0
            fi
            return 1
            ;;
        play)
            if pm list packages 2>/dev/null | grep -q "package:com.android.vending$"; then
                monkey -p com.android.vending -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
                return 0
            fi
            return 1
            ;;
        settings)
            am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
            return 0
            ;;
        *)
            return 2
            ;;
    esac
}

# İlk HTTP istek satırını oku
IFS= read -r REQ_LINE || exit 0
REQ_LINE="$(printf '%s' "$REQ_LINE" | tr -d '\r')"

# Kalan başlık satırlarını tüket
while IFS= read -r hdr; do
    hdr="$(printf '%s' "$hdr" | tr -d '\r')"
    [ -z "$hdr" ] && break
done

METHOD="$(printf '%s' "$REQ_LINE" | awk '{print $1}')"
RAW_PATH="$(printf '%s' "$REQ_LINE" | awk '{print $2}')"
CLEAN_PATH="${RAW_PATH%%\?*}"

if [ -z "$METHOD" ] || [ -z "$CLEAN_PATH" ]; then
    send_response "400 Bad Request" "application/json; charset=utf-8" '{"ok":false,"error":"bad_request"}'
    exit 0
fi

case "$METHOD" in
    GET|POST) ;;
    *)
        send_response "405 Method Not Allowed" "application/json; charset=utf-8" '{"ok":false,"error":"method_not_allowed"}'
        exit 0
        ;;
esac

case "$CLEAN_PATH" in
    "/"|"/index.html")
        if [ "$METHOD" != "GET" ]; then
            send_response "405 Method Not Allowed" "application/json; charset=utf-8" '{"ok":false,"error":"method_not_allowed"}'
            exit 0
        fi
        send_file "$HTML_FILE" "text/html; charset=utf-8"
        ;;
    "/api/status")
        ver="$(json_escape "$(getprop ro.stoneos.version 2>/dev/null || echo '1.0.0')")"
        code="$(json_escape "$(getprop ro.stoneos.codename 2>/dev/null || echo 'Obsidian')")"
        url="$(json_escape "$(getprop persist.sys.stoneos.webremote_url 2>/dev/null || echo '')")"
        rem="$(json_escape "$(getprop persist.sys.stoneos.remote_status 2>/dev/null || echo '')")"
        tv="$(json_escape "$(getprop persist.sys.stoneos.hdmi_tv_name 2>/dev/null || echo '')")"
        disp="$(json_escape "$(getprop persist.sys.stoneos.ui_profile 2>/dev/null || echo '')")"
        send_response "200 OK" "application/json; charset=utf-8" \
            "{\"ok\":true,\"name\":\"StoneOS\",\"version\":\"${ver}\",\"codename\":\"${code}\",\"url\":\"${url}\",\"remote\":\"${rem}\",\"tv\":\"${tv}\",\"display\":\"${disp}\"}"
        ;;
    /api/key/*)
        key_code="${CLEAN_PATH#/api/key/}"
        case "$key_code" in
            ""|*[!0-9]*)
                send_response "400 Bad Request" "application/json; charset=utf-8" '{"ok":false,"error":"invalid_key"}'
                exit 0
                ;;
        esac
        if [ "$key_code" -lt 1 ] || [ "$key_code" -gt 300 ]; then
            send_response "400 Bad Request" "application/json; charset=utf-8" '{"ok":false,"error":"key_out_of_range"}'
            exit 0
        fi
        input keyevent "$key_code" >/dev/null 2>&1 || true
        send_response "200 OK" "application/json; charset=utf-8" "{\"ok\":true,\"key\":${key_code}}"
        ;;
    /api/app/*)
        app_alias="${CLEAN_PATH#/api/app/}"
        if launch_app "$app_alias"; then
            send_response "200 OK" "application/json; charset=utf-8" "{\"ok\":true,\"app\":\"${app_alias}\"}"
        else
            send_response "404 Not Found" "application/json; charset=utf-8" '{"ok":false,"error":"app_not_available"}'
        fi
        ;;
    /api/text/*)
        raw_txt="${CLEAN_PATH#/api/text/}"
        # Yalnızca güvenli ASCII karakterler ([A-Za-z0-9._+-]); '+' boşluk olur
        case "$raw_txt" in
            ""|*[!A-Za-z0-9._+-]*)
                send_response "400 Bad Request" "application/json; charset=utf-8" '{"ok":false,"error":"invalid_text"}'
                exit 0
                ;;
        esac
        txt_len="$(printf '%s' "$raw_txt" | wc -c | tr -d ' ')"
        if [ "$txt_len" -gt 120 ]; then
            send_response "400 Bad Request" "application/json; charset=utf-8" '{"ok":false,"error":"text_too_long"}'
            exit 0
        fi
        android_txt="$(printf '%s' "$raw_txt" | sed 's/+/%s/g')"
        input text "$android_txt" >/dev/null 2>&1 || true
        send_response "200 OK" "application/json; charset=utf-8" '{"ok":true,"sent":true}'
        ;;
    *)
        send_response "404 Not Found" "application/json; charset=utf-8" '{"ok":false,"error":"not_found"}'
        ;;
esac
