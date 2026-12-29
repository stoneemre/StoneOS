#!/usr/bin/env bash
# ==============================================================================
# StoneOS — Proje Doğrulama ve Statik Test Paketi
# ==============================================================================
# Tüm kabuk betiklerini, XML izin dosyalarını, tuş haritalarını, Web Kumanda
# arayüzünü, yapılandırma şablonlarını ve init servis tanımlarını derleme
# öncesinde otomatik doğrular.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

PASS=0
FAIL=0

ok() {
    echo "  [OK] $*"
    PASS=$((PASS + 1))
}

err() {
    echo "  [HATA] $*" >&2
    FAIL=$((FAIL + 1))
}

echo "============================================================"
echo "  StoneOS Proje Doğrulama Testleri"
echo "============================================================"

# 1. POSIX /bin/sh uyumluluğu (Android mksh & BusyBox initrd betikleri)
echo "[1/6] Android & initrd POSIX sh sözdizimi kontrolü..."
for sh_file in \
    "${PROJECT_ROOT}/overlay/system/bin/"*.sh \
    "${PROJECT_ROOT}/installer/stoneos-unattended-install.sh"
do
    if sh -n "$sh_file" 2>/dev/null; then
        ok "$(basename "$sh_file") (POSIX sh)"
    else
        err "$(basename "$sh_file") sözdizimi hatası!"
    fi
done

# 2. Bash derleme betikleri sözdizimi kontrolü
echo "[2/6] Bash derleme betikleri sözdizimi kontrolü..."
for bash_file in "${PROJECT_ROOT}/scripts/"*.sh; do
    if bash -n "$bash_file" 2>/dev/null; then
        ok "$(basename "$bash_file") (bash)"
    else
        err "$(basename "$bash_file") sözdizimi hatası!"
    fi
done

# 3. Yapılandırma ve XML bütünlüğü
echo "[3/6] XML ve yapılandırma dosyaları kontrolü..."
XML_FILE="${PROJECT_ROOT}/overlay/system/etc/permissions/com.stoneos.television.xml"
PY_BIN=""
for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import sys" >/dev/null 2>&1; then
        PY_BIN="$cand"
        break
    fi
done

if [[ -n "$PY_BIN" ]]; then
    if "$PY_BIN" -c "import sys, xml.etree.ElementTree as ET; ET.fromstring(sys.stdin.read())" < "$XML_FILE" 2>/dev/null; then
        ok "com.stoneos.television.xml geçerli XML (${PY_BIN})"
    else
        err "com.stoneos.television.xml geçersiz XML!"
    fi
else
    if grep -q '<permissions>' "$XML_FILE" && grep -q '</permissions>' "$XML_FILE"; then
        ok "com.stoneos.television.xml temel yapı doğrulandı"
    else
        err "com.stoneos.television.xml eksik!"
    fi
fi

# shellcheck source=../config/stoneos.conf
if bash -c "source '${PROJECT_ROOT}/config/stoneos.conf' && [[ -n \"\$STONEOS_VERSION\" && -n \"\$PROJECTIVY_PACKAGE\" && \"\$KODI_X86_INDEX_URL\" == *'/android/x86/' ]]"; then
    ok "config/stoneos.conf değişkenleri ve Kodi x86 URL geçerli"
else
    err "config/stoneos.conf eksik veya hatalı!"
fi

if [[ -f "${PROJECT_ROOT}/overlay/system/etc/stoneos/stoneos.prop" ]] && \
   grep -q '^ro.stoneos.version=' "${PROJECT_ROOT}/overlay/system/etc/stoneos/stoneos.prop" && \
   grep -q '^persist.sys.taskbar.enable=0$' "${PROJECT_ROOT}/overlay/system/etc/stoneos/stoneos.prop" && \
   ! grep -q '^ro.build.characteristics=tv$' "${PROJECT_ROOT}/overlay/system/etc/stoneos/stoneos.prop"; then
    ok "stoneos.prop güvenli yapılandırma doğrulandı"
else
    err "stoneos.prop eksik veya çökme yapan TV özelliği içeriyor!"
fi

if ! grep -qE 'android\.software\.leanback|android\.software\.live_tv' "$XML_FILE"; then
    ok "com.stoneos.television.xml güvenli (leanback/live_tv yok)"
else
    err "com.stoneos.television.xml içinde çökme yapan leanback/live_tv var!"
fi

# 4. init.rc içindeki tüm betik referansları mevcut mu?
echo "[4/6] Android init.rc servis referans kontrolü..."
RC_FILE="${PROJECT_ROOT}/overlay/system/etc/init/stoneos.rc"
for svc_script in \
    stoneos-display-autoconfig.sh \
    stoneos-audio-autoconfig.sh \
    stoneos-remote-autoconfig.sh \
    stoneos-firstboot.sh \
    stoneos-hdmi-watcher.sh \
    stoneos-webremote.sh
do
    if grep -q "/system/bin/${svc_script}" "$RC_FILE" && [[ -f "${PROJECT_ROOT}/overlay/system/bin/${svc_script}" ]]; then
        ok "stoneos.rc -> ${svc_script} eşleşti"
    else
        err "stoneos.rc -> ${svc_script} eksik!"
    fi
done

if grep -q 'setprop ro\.build\.characteristics' "$RC_FILE"; then
    err "stoneos.rc salt-okunur ro.build.characteristics ayarlamaya çalışıyor!"
else
    ok "stoneos.rc içinde geçersiz ro.* setprop yok"
fi

# 5. LG kumanda (.kl, IR TOML) ve Wi-Fi Web Kumanda kontrolü
echo "[5/6] LG TV kumanda & Wi-Fi Web Kumanda dosyaları kontrolü..."
for kl_file in \
    Vendor_20a0_Product_0001.kl \
    Vendor_20a0_Product_0004.kl \
    Vendor_2548_Product_1002.kl \
    StoneOS_TV_Remote.kl
do
    kl_path="${PROJECT_ROOT}/overlay/system/usr/keylayout/${kl_file}"
    if [[ -f "$kl_path" ]] && grep -q 'DPAD_CENTER' "$kl_path" && grep -q 'HOME' "$kl_path"; then
        ok "${kl_file} doğrulandı"
    else
        err "${kl_file} eksik veya hatalı!"
    fi
done

TOML_FILE="${PROJECT_ROOT}/overlay/system/etc/stoneos/lg_nec_keymap.toml"
if [[ -f "$TOML_FILE" ]] && grep -q 'protocol = "nec"' "$TOML_FILE" && grep -q 'KEY_ENTER' "$TOML_FILE"; then
    ok "lg_nec_keymap.toml doğrulandı"
else
    err "lg_nec_keymap.toml eksik veya hatalı!"
fi

WEB_HTML="${PROJECT_ROOT}/overlay/system/etc/stoneos/webremote/index.html"
if [[ -f "$WEB_HTML" ]] && grep -q '/api/key/' "$WEB_HTML" && grep -q '/api/app/' "$WEB_HTML"; then
    ok "webremote/index.html doğrulandı"
else
    err "webremote/index.html eksik veya hatalı!"
fi

# 6. GRUB şablon yer tutucuları ve GitHub Actions iş akışı kontrolü
echo "[6/6] GRUB şablonları ve CI/CD iş akışı kontrolü..."
if grep -q '__STONEOS_GRUB_DEFAULT__' "${PROJECT_ROOT}/overlay/grub/grub.cfg.template" && \
   grep -q 'STONEOS_UNATTENDED=1' "${PROJECT_ROOT}/overlay/grub/grub.cfg.template" && \
   grep -q '/stoneos.marker' "${PROJECT_ROOT}/overlay/grub/grub.cfg.template"; then
    ok "grub.cfg.template doğrulandı"
else
    err "grub.cfg.template eksik parametre!"
fi

if grep -q '__STONEOS_INSTALL_DIR__' "${PROJECT_ROOT}/overlay/grub/installed_grub.cfg.template" && \
   grep -q 'STONEOS_ROOT' "${PROJECT_ROOT}/overlay/grub/installed_grub.cfg.template" && \
   grep -q 'SRC=/__STONEOS_INSTALL_DIR__ DATA=' "${PROJECT_ROOT}/overlay/grub/installed_grub.cfg.template" && \
   ! grep -q 'DATA=/__STONEOS_INSTALL_DIR__/data' "${PROJECT_ROOT}/overlay/grub/installed_grub.cfg.template"; then
    ok "installed_grub.cfg.template doğrulandı (DATA= düzeltildi)"
else
    err "installed_grub.cfg.template eksik veya çift DATA yolu!"
fi

if grep -q '/sbin/stoneos-unattended-install.sh' "${PROJECT_ROOT}/scripts/build-iso.sh" && \
   ! grep -q '/scripts/stoneos-unattended-install.sh' "${PROJECT_ROOT}/scripts/build-iso.sh"; then
    ok "build-iso.sh kurulum betiğini /sbin/ altına yerleştiriyor"
else
    err "build-iso.sh kurulum betiği hâlâ /scripts/ altında!"
fi

WF_FILE="${PROJECT_ROOT}/.github/workflows/build-stoneos-iso.yml"
if [[ -f "$WF_FILE" ]] && grep -q 'erofs-utils' "$WF_FILE" && grep -q 'GITHUB_TOKEN' "$WF_FILE"; then
    ok "GitHub Actions build-stoneos-iso.yml doğrulandı"
else
    err "GitHub Actions build-stoneos-iso.yml eksik veya hatalı!"
fi

echo "============================================================"
echo "  Sonuç: ${PASS} geçti, ${FAIL} başarısız"
echo "============================================================"
[[ "$FAIL" -eq 0 ]]
