# StoneOS — Ön Yüklü Uygulamalar ve Ek APK Klasörü

### ISO İçine Otomatik Gömülen Resmi TV Uygulamaları
`scripts/build-iso.sh` çalıştırıldığında aşağıdaki uygulamalar resmi kaynaklarından otomatik indirilir, ZIP/APK imzası (`504b0304`) doğrulanır ve ilk açılışta izinleriyle birlikte sessizce kurulur:

1. **Projectivy Launcher** (`spocky/miproja1`) — Reklamsız profesyonel TV ana ekranı
2. **SmartTube** (`yuliskov/SmartTube`) — Reklamsız 4K Android TV YouTube
3. **TiviMate** (`tivimate.com/apk`) — Android TV IPTV Oynatıcı
4. **Kodi x86** (`mirrors.kodi.tv/releases/android/x86/`) — Medya merkezi & IPTV PVR
5. **Material Files** (`zhanghai/MaterialFiles`) — Kumanda/D-Pad uyumlu dosya yöneticisi
6. **Google Play Store & Ayarlar** — Bliss OS GApps tabanında yerleşik

### Netflix, Disney+ ve Diğer Özel Uygulamalar
Netflix ve Disney+ kapalı kaynaklı ticari servislerdir ve resmi açık APK indirme sunucuları yoktur. İki şekilde ekleyebilirsiniz:
1. **Kurulumdan sonra (Önerilen):** Ana ekrandaki **Google Play Store** üzerinden tek tıkla doğrudan yükleyin.
2. **ISO'ya gömmek isterseniz:** Güvenilir kaynaktan aldığınız `Netflix.apk` / `DisneyPlus.apk` (veya Stremio, IPTV Smarters vb.) dosyalarını bu `apks/` klasörüne bırakıp `build-iso.sh` çalıştırın; ilk açılışta otomatik ve sessizce kurulurlar.

> **DRM Hatırlatması:** Standart x86_64 laptoplarda Widevine L1 donanım sertifikası bulunmadığından Netflix ve Disney+ Android uygulamaları Widevine L3 (SD / 480p) ile sınırlıdır.
