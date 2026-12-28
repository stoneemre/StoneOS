#!/system/bin/sh
# ==============================================================================
# StoneOS — Sistem Tanı ve Durum Kontrol Aracı (`stoneos-diag`)
# ==============================================================================

echo "============================================================"
echo "  StoneOS Sistem Tanı Raporu"
echo "============================================================"
echo "Sürüm            : $(getprop ro.stoneos.version 2>/dev/null || echo 'bilinmiyor') ($(getprop ro.stoneos.codename 2>/dev/null || echo '-'))"
echo "Display ID       : $(getprop ro.build.display.id 2>/dev/null)"
echo "TV Karakteristik : $(getprop ro.build.characteristics 2>/dev/null)"
echo "Dil / Saat       : $(getprop persist.sys.locale 2>/dev/null) / $(getprop persist.sys.timezone 2>/dev/null)"
echo "Aktif Ekran      : $(getprop persist.sys.stoneos.active_display 2>/dev/null)"
echo "TV EDID Modu     : $(getprop persist.sys.stoneos.tv_edid_mode 2>/dev/null)"
echo "UI Profili       : $(getprop persist.sys.stoneos.ui_profile 2>/dev/null)"
echo "Aktif HDMI Ses   : $(getprop persist.sys.stoneos.hdmi_pcm 2>/dev/null) ($(getprop persist.sys.stoneos.hdmi_tv_name 2>/dev/null))"
echo "HAL Audio Out    : $(getprop hal.audio.out 2>/dev/null)"
echo "ALSA Kart/Aygıt  : card=$(getprop alsa.card 2>/dev/null) device=$(getprop alsa.device 2>/dev/null)"
echo "Kumanda Durumu   : $(getprop persist.sys.stoneos.remote_status 2>/dev/null || echo 'bekleniyor')"
echo "Web Kumanda URL  : $(getprop persist.sys.stoneos.webremote_url 2>/dev/null || echo 'kapali/ip bekleniyor')"
echo ""
echo "--- Derleme Bilgisi (release.info) ---"
if [ -f /system/etc/stoneos/release.info ]; then
    sed 's/^/  /' /system/etc/stoneos/release.info
else
    echo "  release.info bulunamadı."
fi
echo ""
echo "--- DRM Ekran Bağlantıları ---"
for conn in /sys/class/drm/card*-*; do
    if [ -f "${conn}/status" ]; then
        st="$(cat "${conn}/status" 2>/dev/null)"
        md="$(head -n 1 "${conn}/modes" 2>/dev/null)"
        echo "  $(basename "$conn"): ${st} ${md:+[${md}]}"
    fi
done
echo ""
echo "--- ALSA HDMI ELD Durumu ---"
found_eld=0
for eld in /proc/asound/card*/eld#*; do
    if [ -f "$eld" ]; then
        found_eld=1
        mp="$(grep '^monitor_present' "$eld" 2>/dev/null | awk '{print $2}')"
        mn="$(grep '^monitor_name' "$eld" 2>/dev/null | sed 's/^monitor_name[[:space:]]*//')"
        echo "  ${eld}: monitor_present=${mp:-0} name=${mn:-yok}"
    fi
done
[ "$found_eld" = "0" ] && echo "  ELD bilgisi bulunamadı."
echo ""
echo "--- LG / USB CEC / IR / Giriş Aygıtları ---"
found_cec=0
for cec in /dev/cec*; do
    if [ -e "$cec" ]; then
        found_cec=1
        echo "  CEC: ${cec}"
    fi
done
[ "$found_cec" = "0" ] && echo "  CEC aygıtı yok (/dev/cec*)"
for rc in /sys/class/rc/rc*; do
    [ -d "$rc" ] && echo "  IR : $(basename "$rc") ($(cat "${rc}/protocols" 2>/dev/null || echo 'bilinmiyor'))"
done
if [ -f /proc/bus/input/devices ]; then
    grep -E '^N: Name=' /proc/bus/input/devices | grep -iE 'flirc|cec|pico|remote|lg|ir|consumer|keyboard|mouse' | head -n 10 | sed 's/^/  /'
fi
echo ""
echo "--- WindowManager & Launcher ---"
wm size 2>/dev/null || true
wm density 2>/dev/null || true
echo "Varsayılan HOME: $(cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME 2>/dev/null | tail -n 1)"
echo "İlk Kurulum    : $([ -f /data/local/stoneos/.provisioned_v1 ] && echo 'TAMAMLANDI' || echo 'BEKLIYOR')"
echo "============================================================"
