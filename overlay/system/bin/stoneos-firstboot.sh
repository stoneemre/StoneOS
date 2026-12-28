#!/system/bin/sh
# ==============================================================================
# StoneOS — Sıfır Dokunuşlu (Zero-Touch) İlk Açılış Yapılandırma Servisi
# ==============================================================================
# Kullanıcı hiçbir kurulum sihirbazı, izin penceresi veya ayar ekranıyla
# uğraşmadan sistemi doğrudan saf Android TV Box (Projectivy Launcher) haline
# getirir. İlk başarılı kurulumdan sonra kendini işaretleme dosyasıyla kilitler.

LOG_DIR="/data/local/stoneos/logs"
LOG_FILE="${LOG_DIR}/firstboot.log"
STAMP_FILE="/data/local/stoneos/.provisioned_v1"
APK_DIR="/system/etc/stoneos/apks"

PROJECTIVY_PKG="com.spocky.projengmenu"
PROJECTIVY_HOME="com.spocky.projengmenu/.ui.home.MainActivity"
PROJECTIVY_A11Y="com.spocky.projengmenu/.services.ProjectivyAccessibilityService"

mkdir -p "$LOG_DIR"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [FIRSTBOOT] $*" >> "$LOG_FILE"
}

wait_for_pm() {
    i=0
    while [ "$i" -lt 60 ]; do
        if pm path android >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
        i=$((i + 1))
    done
    return 1
}

apply_tv_system_settings() {
    log "StoneOS TV Box sistem, güç, dil ve kilit ayarları uygulanıyor..."

    # 1. Kurulum sihirbazını (Setup Wizard) tamamen atla
    settings put global device_provisioned 1
    settings put secure user_setup_complete 1
    settings put secure tv_user_setup_complete 1

    # 2. Dil ve Saat Dilimi (Türkiye)
    setprop persist.sys.locale tr-TR
    setprop persist.sys.timezone Europe/Istanbul
    settings put global auto_time 1
    settings put global auto_time_zone 0

    # 3. Kilit ekranını devre dışı bırak (açılınca direkt TV menüsü gelsin)
    locksettings set-disabled true >/dev/null 2>&1 || true
    settings put secure lockscreen.disabled 1

    # 4. Uyku, ekran kapanması ve laptop kapağı kapatma davranışlarını TV moduna al
    settings put global stay_on_while_plugged_in 7
    settings put system screen_off_timeout 2147483647
    settings put secure sleep_timeout -1
    settings put global lid_behavior 0
    settings put system dim_screen 0

    # 5. Saf TV arayüzü: koyu tema, masaüstü görev çubuğu ve serbest pencere KAPALI
    # Not: policy_control Android 11+ sürümlerinde kaldırıldığı için kullanılmıyor.
    settings put secure ui_night_mode 2
    settings put global enable_freeform_support 0
    settings put global force_resizable_activities 0
    settings put secure immersive_mode_confirmations confirmed

    # 6. Akıcı TV animasyon hızı (0.5x hızlı ve profesyonel geçiş)
    settings put global window_animation_scale 0.5
    settings put global transition_animation_scale 0.5
    settings put global animator_duration_scale 0.5

    # 7. HDMI-CEC ayarlarını etkinleştir (USB-CEC adaptörleri ve TV uyumu)
    settings put global hdmi_control_enabled 1
    settings put global hdmi_control_auto_wakeup_enabled 1
    settings put global hdmi_control_auto_device_off_enabled 1

    # 8. Klavye/Kumanda dostu giriş ayarları (fiziksel/USB kumanda varken sanal klavyeyi gizle)
    settings put secure show_ime_with_hard_keyboard 0
}

install_bundled_apks() {
    if [ ! -d "$APK_DIR" ]; then
        log "Paketli APK klasörü bulunamadı: ${APK_DIR}"
        return 0
    fi

    for apk in "${APK_DIR}"/*.apk; do
        [ -f "$apk" ] || continue
        apk_name="$(basename "$apk")"
        log "Sessiz APK kurulumu başlatılıyor: ${apk_name}"
        if pm install -r -g "$apk" >> "$LOG_FILE" 2>&1; then
            log "BAŞARILI: ${apk_name} kuruldu ve çalışma zamanı izinleri verildi."
        else
            log "UYARI: ${apk_name} kurulumunda hata oluştu (zaten kurulu veya uyumsuz olabilir)."
        fi
    done

    grant_bundled_app_permissions
}

grant_bundled_app_permissions() {
    log "Ön yüklü TV uygulamalarına sıfır onaylı depolama/sistem izinleri tanımlanıyor..."
    for pkg in \
        org.xbmc.kodi \
        ar.tvplayer.tv \
        me.zhanghai.android.files \
        org.smarttube.stable \
        org.smarttube.beta \
        com.teamsmart.videomanager.tv \
        com.liskovsoft.smarttubetv.beta \
        com.spocky.projengmenu
    do
        if pm list packages 2>/dev/null | grep -q "package:${pkg}$"; then
            appops set "$pkg" MANAGE_EXTERNAL_STORAGE allow >/dev/null 2>&1 || true
            appops set "$pkg" LEGACY_STORAGE allow >/dev/null 2>&1 || true
            appops set "$pkg" REQUEST_INSTALL_PACKAGES allow >/dev/null 2>&1 || true
            pm grant "$pkg" android.permission.READ_EXTERNAL_STORAGE >/dev/null 2>&1 || true
            pm grant "$pkg" android.permission.WRITE_EXTERNAL_STORAGE >/dev/null 2>&1 || true
            log "  -> ${pkg} izinleri tanımlandı."
        fi
    done
}

configure_projectivy_launcher() {
    if ! pm list packages 2>/dev/null | grep -q "package:${PROJECTIVY_PKG}$"; then
        log "UYARI: Projectivy Launcher (${PROJECTIVY_PKG}) yüklü değil!"
        return 1
    fi

    log "Projectivy Launcher varsayılan TV ana ekranı olarak ayarlanıyor..."

    appops set "$PROJECTIVY_PKG" SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1 || true
    appops set "$PROJECTIVY_PKG" GET_USAGE_STATS allow >/dev/null 2>&1 || true
    appops set "$PROJECTIVY_PKG" WRITE_SETTINGS allow >/dev/null 2>&1 || true

    # Home tuşunu her zaman yakalaması için Erişilebilirlik Servisini etkinleştir
    CURRENT_A11Y="$(settings get secure enabled_accessibility_services 2>/dev/null)"
    case "$CURRENT_A11Y" in
        *"${PROJECTIVY_A11Y}"*)
            ;;
        ""|"null")
            settings put secure enabled_accessibility_services "$PROJECTIVY_A11Y"
            ;;
        *)
            settings put secure enabled_accessibility_services "${CURRENT_A11Y}:${PROJECTIVY_A11Y}"
            ;;
    esac
    settings put secure accessibility_enabled 1

    # Varsayılan HOME aktivitesi olarak ata
    cmd package set-home-activity "$PROJECTIVY_HOME" >> "$LOG_FILE" 2>&1 || true

    # Varsayılan masaüstü/tablet başlatıcılarını devre dışı bırak
    for stock_launcher in \
        com.android.launcher3 \
        com.farmerbb.taskbar \
        com.farmerbb.taskbar.androidx86 \
        com.blissos.smartdock \
        cu.axel.smartdock \
        com.google.android.apps.nexuslauncher \
        com.google.android.setupwizard \
        com.android.provision
    do
        if pm list packages 2>/dev/null | grep -q "package:${stock_launcher}$"; then
            log "Stok masaüstü/kurulum paketi devre dışı bırakılıyor: ${stock_launcher}"
            pm disable-user --user 0 "$stock_launcher" >/dev/null 2>&1 || true
        fi
    done

    am start -n "$PROJECTIVY_HOME" -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
    log "Projectivy Launcher aktif edildi."
}

main() {
    if [ -f "$STAMP_FILE" ]; then
        log "Sistem daha önce yapılandırılmış; hızlı başlatma kontrolü yapılıyor."
        if wait_for_pm; then
            cmd package set-home-activity "$PROJECTIVY_HOME" >/dev/null 2>&1 || true
        fi
        exit 0
    fi

    log "=== StoneOS Sıfır Dokunuşlu İlk Kurulum Başladı ==="

    if ! wait_for_pm; then
        log "HATA: PackageManager hazır olmadı, bir sonraki açılışta tekrar denenecek."
        exit 1
    fi

    sleep 3

    apply_tv_system_settings
    install_bundled_apks
    configure_projectivy_launcher

    # Ekran, ses ve kumanda ayarlarını ilk kurulum sonrasında kesinleştir
    /system/bin/sh /system/bin/stoneos-display-autoconfig.sh >/dev/null 2>&1 || true
    /system/bin/sh /system/bin/stoneos-audio-autoconfig.sh >/dev/null 2>&1 || true
    /system/bin/sh /system/bin/stoneos-remote-autoconfig.sh >/dev/null 2>&1 || true

    date '+%Y-%m-%d %H:%M:%S' > "$STAMP_FILE"
    sync
    log "=== StoneOS İlk Kurulum Başarıyla Tamamlandı ==="
}

main "$@"
