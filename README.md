# StoneOS v1.0.0 (Obsidian) — Saf Android TV x86_64 İşletim Sistemi

**StoneOS**, eski Intel/AMD x86_64 laptopları (özellikle Intel HD 620 / i3 7. nesil ve üzeri) **tek bir bootable `.iso` dosyası** ile sıfırdan, tam otomatik, profesyonel bir **Android TV Box** cihazına dönüştüren özelleştirme ve doğrulanmış/imzalı ISO üretim sistemidir.

---

## Temel Özellikler

| Özellik | Nasıl Çalışır? |
| :--- | :--- |
| **Saf Android TV (Leanback) Kimliği** | `com.stoneos.television.xml` ve `stoneos.prop` ile sisteme `android.software.leanback`, `android.hardware.type.television`, `ro.build.characteristics=tv` ve **StoneOS** kimliği kazandırılır; görev çubuğu ve serbest pencereler kapatılır. |
| **Tek Parça Hibrit ISO (UEFI + BIOS)** | `scripts/build-iso.sh` resmi Bliss OS 16 x86_64 taban ISO'sunu (SquashFS, EROFS veya ext4) işler, tüm StoneOS servislerini ve ön yüklü uygulamaları gömer, `.iso`, `.sha256`, `.sha512`, `.manifest.json` (ve opsiyonel GPG `.asc`) çıktıları üretir. |
| **Sıfır Soru Otomatik Kurulum** | USB'den açıldığında varsayılan olarak 5 saniye içinde depolama sürücülerini yükler, dahili SSD'yi otomatik tanır (kurulum USB belleğini asla silmez!), GPT + FAT32 EFI (`STONEOS_EFI`) + ext4 (`STONEOS_ROOT`) kurulumunu yapar ve yeniden başlatır. |
| **Bağlı TV'ye Otomatik Görüntü & DPI Uyumu** | `stoneos-display-autoconfig.sh` çekirdeğin DRM/EDID tablosundan bağlı LG/Samsung/Sony TV'nin gerçek çözünürlüğünü okur; 720p/1080p/4K TV'ye en stabil UI profilini (4K TV'de akıcı 1080p@320dpi arayüz + 4K donanım video) uygular. |
| **Otomatik HDMI Ses Yönlendirme (ALSA ELD)** | `stoneos-audio-autoconfig.sh`, `/proc/asound/card*/eld#*` üzerinden aktif TV'nin HDMI pinini (`monitor_present=1`) tespit eder, IEC958 sessizini açar ve Android ses çıkışını (`hal.audio.out`, `alsa.card`, `alsa.device`) TV'ye yönlendirir. |
| **LG TV Kumandası & Wi-Fi Telefon Kumandası** | FLIRC USB (Gen1/Gen2), Pulse-Eight USB-CEC, RP2040 `pico-cec`, LG NEC IR tuş tablosu ve ekstra donanımsız **dahili Wi-Fi Web Kumanda (`http://<laptop-ip>:8787`)** yerleşiktir. Ayrıntılar: [LG_KUMANDA_REHBERI.md](docs/LG_KUMANDA_REHBERI.md). |
| **Hazır TV Uygulama Paketi** | **Projectivy Launcher** (varsayılan TV ana ekranı), **SmartTube** (reklamsız 4K YouTube), **TiviMate** (IPTV), **Kodi x86** ve **Material Files** sessizce kurulur; **Google Play Store** yerleşiktir. |

---

## Proje Mimarisi

```text
.
├── config/
│   └── stoneos.conf                               # Merkezi derleme, TV, kumanda ve dil ayarları
├── overlay/
│   ├── grub/
│   │   ├── grub.cfg.template                      # USB Boot menüsü (Otomatik Kurulum + Live TV + Bakım)
│   │   └── installed_grub.cfg.template            # SSD Boot menüsü (2 sn hızlı HDMI TV açılışı)
│   └── system/
│       ├── bin/
│       │   ├── stoneos-display-autoconfig.sh      # EDID/DRM tabanlı dinamik TV çözünürlük & DPI
│       │   ├── stoneos-audio-autoconfig.sh        # ALSA ELD tabanlı aktif HDMI ses yönlendirici
│       │   ├── stoneos-remote-autoconfig.sh       # LG/FLIRC/CEC/IR kumanda otomatik algılama
│       │   ├── stoneos-webremote.sh               # Dahili Wi-Fi telefon kumandası sunucusu (:8787)
│       │   ├── stoneos-webremote-handler.sh       # Güvenli allowlist HTTP istek işleyicisi
│       │   ├── stoneos-firstboot.sh               # Zero-touch ilk kurulum + Projectivy kilitleme
│       │   ├── stoneos-hdmi-watcher.sh            # HDMI tak/çıkar & TV aç/kapa izleyicisi
│       │   └── stoneos-diag.sh                    # `stoneos-diag` sistem tanı aracı
│       ├── etc/
│       │   ├── init/stoneos.rc                    # Android init servis tanımları
│       │   ├── permissions/com.stoneos.television.xml
│       │   └── stoneos/
│       │       ├── stoneos.prop                   # build.prop TV & StoneOS özellikleri
│       │       ├── tv_profiles.conf               # TV çözünürlük -> DPI profil tablosu
│       │       ├── lg_nec_keymap.toml             # LG TV NEC IR scancode tablosu
│       │       └── webremote/index.html           # Mobil uyumlu Wi-Fi kumanda arayüzü
│       └── usr/keylayout/                         # FLIRC Gen1/Gen2, Pulse-Eight & pico-cec .kl
├── installer/
│   └── stoneos-unattended-install.sh              # initrd içine gömülen sıfır soru SSD kurulum motoru
├── scripts/
│   ├── fetch-assets.sh                            # Resmi Bliss OS 16 ISO + APK paketi indirici
│   ├── build-iso.sh                               # Tek komutla EROFS/SquashFS/ext4 ISO üretici & imzalayıcı
│   └── validate-project.sh                        # Sözdizimi, XML, keylayout, init.rc, GRUB doğrulama
├── apks/                                          # İsteğe bağlı ekstra APK klasörü (otomatik gömülür)
├── docs/
│   ├── LG_KUMANDA_REHBERI.md                      # LG TV kumandası & Wi-Fi kumanda rehberi
│   └── PC_DEVAM_REHBERI.md                        # Hızlı devam ve GitHub Actions rehberi
└── .github/workflows/build-stoneos-iso.yml        # Bulutta tek tıkla imzalı ISO üretimi
```

---

## Tek Parça İmzalı ISO Nasıl Üretilir?

### Yöntem 1: GitHub Actions ile Bulutta (Önerilen — Disk Doldurmaz)
1. Bu klasörü yeni bir GitHub deposuna yükleyin:
   ```bash
   git init
   git add .
   git commit -m "StoneOS v1.0.0"
   git branch -M main
   git remote add origin https://github.com/<KULLANICI>/<DEPO>.git
   git push -u origin main
   ```
2. *(İsteğe bağlı GPG imza)* Deponun **Settings → Secrets and variables → Actions** bölümüne `STONEOS_GPG_PRIVATE_KEY` (ve varsa `STONEOS_GPG_PASSPHRASE`) eklerseniz `.iso.asc` ayrık imza dosyası da otomatik üretilir.
3. GitHub'da **Actions → Build StoneOS Bootable ISO → Run workflow** butonuna basın.
4. ~5–8 dakika sonra **Releases** sekmesinden `StoneOS-v1.0.0-x86_64.iso` ile birlikte `.sha256`, `.sha512`, `.manifest.json` (ve varsa `.asc`) dosyalarını indirin.

### Yöntem 2: Yerel Linux / WSL2 Üzerinde
```bash
sudo apt-get update && sudo apt-get install -y \
  squashfs-tools erofs-utils xorriso isolinux syslinux-common cpio gzip zstd lz4 xz-utils e2fsprogs dosfstools curl jq file gnupg python3

bash scripts/validate-project.sh
sudo -E bash scripts/build-iso.sh
```

---

## USB'ye Yazdırma ve Kurulum

1. **Rufus** (DD İmajı modu) veya **BalenaEtcher** ile `StoneOS-v1.0.0-x86_64.iso` dosyasını en az 8 GB'lık bir USB belleğe yazdırın.
2. Laptopu HDMI ile LG TV'ye bağlayın.
3. BIOS/UEFI'de **Secure Boot: Disabled** yapıp USB'den başlatın.
4. İlk denemede **Canlı Test (USB Live - LG / Harici HDMI TV Modu)** ile diske dokunmadan deneyin; hazırsanız **Tam Otomatik Kurulum** (varsayılan, 5 sn geri sayım) dahili SSD'ye kurup yeniden başlatır.
5. USB'yi çıkarın. İlk açılışta görüntü, HDMI ses, kumanda ve **Projectivy Launcher** otomatik yapılandırılır.

---

## Önemli Teknik Not (Widevine L1 / Netflix & Disney+)

Standart x86_64 PC/laptop anakartlarında Google/Netflix'in fabrika çıkışlı donanımsal güvenlik çipi (**Widevine L1 / TEE**) bulunmaz. Bu nedenle Android işletim sistemleri (Bliss OS / StoneOS) yalnızca **Widevine L3** düzeyinde çalışır:
* **YouTube (SmartTube), IPTV (TiviMate / Kodi), yerel medya:** Tam **1080p / 4K** donanım hızlandırmalı çalışır.
* **Netflix ve Disney+ (Android uygulaması):** Widevine L3 nedeniyle **480p (SD)** ile sınırlıdır.

---

## Sorun Giderme

* `Alt + F1` ile konsola geçip `stoneos-diag` yazarak ekran EDID, aktif HDMI ses, algılanan LG/USB kumanda ve Wi-Fi Web Kumanda adresini görüntüleyebilirsiniz (`Alt + F7` ile TV ekranına dönülür).
* Log dosyaları: `/data/local/stoneos/logs/` (`display.log`, `audio.log`, `remote.log`, `webremote.log`, `firstboot.log`, `watcher.log`).
