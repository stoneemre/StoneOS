# StoneOS v1.0.0 — Bilgisayarda Devam ve ISO Üretim Rehberi

Bu çalışma klasörü **StoneOS v1.0.0 (Obsidian)** projesinin tüm güncel kaynak dosyalarını, LG TV kumanda desteğini, dahili Wi-Fi telefon kumandasını ve geçmiş sohbet kayıtlarını içerir.

## 1. Tek Parça İmzalı ISO Üretme (GitHub Actions — Önerilen)

`C:` diskinizde yer kaplamadan bulutta derlemek için:

```bash
git init
git add .
git commit -m "StoneOS v1.0.0"
git branch -M main
git remote add origin https://github.com/<KULLANICI>/<DEPO>.git
git push -u origin main
```

1. GitHub'da **Actions → Build StoneOS Bootable ISO → Run workflow** butonuna basın.
2. ~5–8 dakika sonra **Releases** sekmesinden `StoneOS-v1.0.0-x86_64.iso`, `.sha256`, `.sha512` ve `.manifest.json` dosyalarını indirin.
3. İsterseniz GPG ayrık imza (`.asc`) için depo secret'larına `STONEOS_GPG_PRIVATE_KEY` (ve varsa `STONEOS_GPG_PASSPHRASE`) ekleyebilirsiniz.

## 2. Önemli Dosyalar
- `README.md` — Kapsamlı teknik kılavuz ve USB kurulum adımları
- `docs/LG_KUMANDA_REHBERI.md` — LG TV kumandası (FLIRC / USB-CEC / IR) ve Wi-Fi telefon kumandası (`:8787`)
- `config/stoneos.conf` — Taban Bliss OS 16, TV çözünürlük, web kumanda ve APK ayarları
- `scripts/build-iso.sh` — EROFS/SquashFS/ext4 destekli hibrit UEFI+BIOS ISO üreticisi
- `scripts/fetch-assets.sh` — Projectivy, SmartTube, TiviMate, Kodi x86, Material Files indiricisi
- `apks/` — İsteğe bağlı özel APK'ları ISO'ya gömmek için
- `docs/SOHBET_GECMISI.md` — İlk oturumun sohbet geçmişi
- `docs/PureTV-OS-Onizleme.jpg` — Projectivy Launcher TV ana ekran görsel önizlemesi
