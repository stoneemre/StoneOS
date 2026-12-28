#!/usr/bin/env bash
# ==============================================================================
# StoneOS — Resmi Taban ISO ve Ön Yüklü TV Uygulama Paketi İndiricisi
# ==============================================================================
# Resmi kaynaklardan doğrulanmış APK'ları indirir:
#   - Projectivy Launcher (spocky/miproja1 — Zorunlu TV Ana Ekranı)
#   - SmartTube           (yuliskov/SmartTube — Reklamsız 4K YouTube TV)
#   - TiviMate            (tivimate.com/apk — Android TV IPTV Oynatıcı)
#   - Kodi x86            (mirrors.kodi.tv/releases/android/x86/ — Medya Merkezi)
#   - Material Files      (zhanghai/MaterialFiles — TV Dosya Yöneticisi)
#   - apks/*.apk          (Kullanıcının isteğe bağlı eklediği tüm APK'lar)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=../config/stoneos.conf
source "${PROJECT_ROOT}/config/stoneos.conf"

CACHE_DIR="${PROJECT_ROOT}/build/cache"
APK_CACHE_DIR="${CACHE_DIR}/apks"
BASE_ISO_ARG=""
SKIP_BASE_ISO=0

usage() {
    cat <<EOF
Kullanım: $(basename "$0") [SEÇENEKLER]

Seçenekler:
  --base-iso <yol>   İndirmek yerine mevcut yerel Bliss OS ISO dosyasını kullan
  --skip-base-iso    Sadece ön yüklü TV APK paketini indir
  -h, --help         Bu yardımı göster
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --base-iso)
            BASE_ISO_ARG="${2:-}"
            shift 2
            ;;
        --skip-base-iso)
            SKIP_BASE_ISO=1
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

mkdir -p "$CACHE_DIR" "$APK_CACHE_DIR"

verify_apk() {
    local apk_file="$1"
    if [[ ! -s "$apk_file" ]]; then
        echo "HATA: APK dosyası boş veya yok: ${apk_file}" >&2
        return 1
    fi
    # APK dosyaları ZIP başlığı (50 4b 03 04 -> PK..) ile başlar
    local magic
    magic="$(od -An -tx1 -N4 "$apk_file" 2>/dev/null | tr -d ' \n')"
    if [[ "$magic" != "504b0304" ]]; then
        echo "HATA: Geçersiz APK imzası (${magic}): ${apk_file}" >&2
        return 1
    fi
    return 0
}

verify_iso_not_html() {
    local iso_file="$1"
    local size_mb
    size_mb="$(du -m "$iso_file" | awk '{print $1}')"
    if [[ "$size_mb" -lt 500 ]]; then
        echo "HATA: İndirilen ISO çok küçük (${size_mb} MB). SourceForge yönlendirmesi veya bağlantı hatası olabilir." >&2
        return 1
    fi
    local head_txt
    head_txt="$(head -c 256 "$iso_file" 2>/dev/null | tr -d '\000' | tr '[:upper:]' '[:lower:]' || true)"
    if [[ "$head_txt" == *"<!doctype"* || "$head_txt" == *"<html"* ]]; then
        echo "HATA: İndirilen dosya ISO değil, HTML sayfası! SourceForge doğrudan indirme başarısız oldu." >&2
        return 1
    fi
    return 0
}

# GitHub Releases API'den mimari önceliğine göre en uygun APK URL'sini seç
resolve_github_apk_url() {
    local repo="$1"
    local prefer_pattern="${2:-}"
    local api_url="https://api.github.com/repos/${repo}/releases/latest"

    local curl_headers=(-H "Accept: application/vnd.github+json" -H "User-Agent: StoneOS-Builder")
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
        curl_headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi

    local release_json
    release_json="$(curl -fsSL "${curl_headers[@]}" "$api_url")"

    local urls
    if command -v jq >/dev/null 2>&1; then
        urls="$(printf '%s' "$release_json" | jq -r '.assets[] | select(.name | endswith(".apk")) | .browser_download_url')"
    elif command -v python3 >/dev/null 2>&1; then
        urls="$(printf '%s' "$release_json" | python3 -c '
import json, sys
data = json.load(sys.stdin)
for a in data.get("assets", []):
    if a.get("name", "").endswith(".apk"):
        print(a.get("browser_download_url", ""))
')"
    else
        urls="$(printf '%s' "$release_json" | grep -oE 'https://[^"]+\.apk')"
    fi

    if [[ -z "$urls" ]]; then
        return 1
    fi

    if [[ -n "$prefer_pattern" ]]; then
        for pat in $prefer_pattern; do
            local match
            match="$(printf '%s\n' "$urls" | grep -i "$pat" | head -n 1 || true)"
            if [[ -n "$match" ]]; then
                echo "$match"
                return 0
            fi
        done
    fi

    printf '%s\n' "$urls" | head -n 1
}

download_verified_apk() {
    local label="$1"
    local url="$2"
    local target_apk="$3"
    local required="${4:-0}"

    if [[ -f "$target_apk" ]] && verify_apk "$target_apk" 2>/dev/null; then
        echo "[✓] ${label} önbellekte hazır: $(basename "$target_apk")"
        return 0
    fi

    echo "[*] ${label} indiriliyor: ${url}"
    if curl -fSL --retry 3 -L -o "${target_apk}.tmp" "$url" && verify_apk "${target_apk}.tmp"; then
        mv "${target_apk}.tmp" "$target_apk"
        echo "[✓] ${label} indirildi ve doğrulandı: $(basename "$target_apk")"
        return 0
    fi

    rm -f "${target_apk}.tmp"
    if [[ "$required" == "1" ]]; then
        echo "HATA: Zorunlu paket indirilemedi: ${label}" >&2
        exit 1
    else
        echo "UYARI: Opsiyonel paket (${label}) indirilemedi, derleme devam ediyor." >&2
        return 0
    fi
}

fetch_projectivy() {
    local target_apk="${APK_CACHE_DIR}/01-ProjectivyLauncher.apk"
    if [[ -f "$target_apk" ]] && verify_apk "$target_apk" 2>/dev/null; then
        echo "[✓] Projectivy Launcher önbellekte hazır."
        return 0
    fi
    local apk_url
    apk_url="$(resolve_github_apk_url "$PROJECTIVY_GITHUB_REPO" "")" || {
        echo "HATA: Projectivy Launcher GitHub release bulunamadı!" >&2
        exit 1
    }
    download_verified_apk "Projectivy Launcher" "$apk_url" "$target_apk" 1
}

fetch_smarttube() {
    [[ "${BUNDLE_SMARTTUBE:-0}" == "1" ]] || return 0
    local target_apk="${APK_CACHE_DIR}/02-SmartTube.apk"
    if [[ -f "$target_apk" ]] && verify_apk "$target_apk" 2>/dev/null; then
        echo "[✓] SmartTube önbellekte hazır."
        return 0
    fi
    local apk_url
    apk_url="$(resolve_github_apk_url "$SMARTTUBE_GITHUB_REPO" "x86 universal arm64-v8a")" || {
        echo "UYARI: SmartTube GitHub release bulunamadı, atlanıyor." >&2
        return 0
    }
    download_verified_apk "SmartTube (Reklamsız 4K YouTube)" "$apk_url" "$target_apk" 0
}

fetch_tivimate() {
    [[ "${BUNDLE_TIVIMATE:-0}" == "1" ]] || return 0
    local target_apk="${APK_CACHE_DIR}/03-TiviMate.apk"
    download_verified_apk "TiviMate (IPTV Oynatıcı)" "$TIVIMATE_APK_URL" "$target_apk" 0
}

fetch_kodi_x86() {
    [[ "${BUNDLE_KODI:-0}" == "1" ]] || return 0
    local target_apk="${APK_CACHE_DIR}/04-Kodi-x86.apk"
    if [[ -f "$target_apk" ]] && verify_apk "$target_apk" 2>/dev/null; then
        echo "[✓] Kodi x86 önbellekte hazır."
        return 0
    fi

    echo "[*] Resmi Kodi sunucusundan en güncel x86 APK aranıyor (${KODI_X86_INDEX_URL})..."
    local index_html
    if ! index_html="$(curl -fsSL "$KODI_X86_INDEX_URL" 2>/dev/null)"; then
        echo "UYARI: mirrors.kodi.tv/releases/android/x86/ erişilemedi, Kodi atlanıyor." >&2
        return 0
    fi

    local latest_file
    latest_file="$(printf '%s' "$index_html" | grep -oE 'kodi-[0-9]+\.[0-9]+[^"]*x86\.apk' | sort -Vu | tail -n 1 || true)"
    if [[ -z "$latest_file" ]]; then
        echo "UYARI: Kodi x86 APK dosya adı çözülemedi, atlanıyor." >&2
        return 0
    fi

    download_verified_apk "Kodi x86" "${KODI_X86_INDEX_URL}${latest_file}" "$target_apk" 0
}

fetch_materialfiles() {
    [[ "${BUNDLE_MATERIALFILES:-0}" == "1" ]] || return 0
    local target_apk="${APK_CACHE_DIR}/05-MaterialFiles.apk"
    if [[ -f "$target_apk" ]] && verify_apk "$target_apk" 2>/dev/null; then
        echo "[✓] Material Files önbellekte hazır."
        return 0
    fi
    local apk_url
    apk_url="$(resolve_github_apk_url "$MATERIALFILES_GITHUB_REPO" "universal release")" || {
        echo "UYARI: Material Files GitHub release bulunamadı, atlanıyor." >&2
        return 0
    }
    download_verified_apk "Material Files (TV Dosya Yöneticisi)" "$apk_url" "$target_apk" 0
}

fetch_base_iso() {
    if [[ "$SKIP_BASE_ISO" == "1" ]]; then
        return 0
    fi

    local target_iso="${CACHE_DIR}/${BLISS_DEFAULT_ISO_NAME}"

    if [[ -n "$BASE_ISO_ARG" ]]; then
        if [[ ! -f "$BASE_ISO_ARG" ]]; then
            echo "HATA: Belirtilen yerel ISO bulunamadı: ${BASE_ISO_ARG}" >&2
            exit 1
        fi
        ln -sf "$(cd "$(dirname "$BASE_ISO_ARG")" && pwd)/$(basename "$BASE_ISO_ARG")" "$target_iso"
        echo "[✓] Yerel taban ISO bağlandı: ${BASE_ISO_ARG}"
        return 0
    fi

    if [[ -f "$target_iso" ]] && verify_iso_not_html "$target_iso" 2>/dev/null; then
        local size_mb
        size_mb="$(du -m "$target_iso" | awk '{print $1}')"
        echo "[✓] Taban Bliss OS 16 ISO önbellekte hazır (${size_mb} MB): ${target_iso}"
        return 0
    fi
    rm -f "$target_iso"

    echo "[*] Resmi Bliss OS 16 x86_64 taban ISO indiriliyor..."
    echo "    URL: ${BLISS_ISO_URL}"
    curl -fSL --retry 3 -A "Wget/1.21.4" -L -o "${target_iso}.tmp" "$BLISS_ISO_URL"

    if ! verify_iso_not_html "${target_iso}.tmp"; then
        echo "      Çözüm: Bliss OS 16 ISO dosyasını manuel indirip '--base-iso /yol/Bliss.iso' ile verin." >&2
        rm -f "${target_iso}.tmp"
        exit 1
    fi

    mv "${target_iso}.tmp" "$target_iso"
    local size_mb
    size_mb="$(du -m "$target_iso" | awk '{print $1}')"
    echo "[✓] Taban Bliss OS 16 ISO indirildi (${size_mb} MB): ${target_iso}"
}

stage_user_apks() {
    local count=0
    for apk in "${PROJECT_ROOT}/apks/"*.apk; do
        [[ -f "$apk" ]] || continue
        verify_apk "$apk"
        cp -f "$apk" "${APK_CACHE_DIR}/99-$(basename "$apk")"
        count=$((count + 1))
    done
    if [[ "$count" -gt 0 ]]; then
        echo "[✓] Kullanıcının apks/ klasöründen ${count} ek APK derlemeye eklendi."
    fi
}

fetch_projectivy
fetch_smarttube
fetch_tivimate
fetch_kodi_x86
fetch_materialfiles
stage_user_apks
fetch_base_iso

echo "[✓] Tüm ön yüklü TV uygulamaları ve taban ISO derleme için hazır."
