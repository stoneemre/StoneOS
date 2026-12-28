# LG TV Kumandası ve Kontrol Rehberi (StoneOS v1.0.0)

Standart x86_64 laptopların HDMI portunda yerleşik **HDMI-CEC (Simplink)** donanımı ve kızılötesi (IR) alıcı bulunmaz. Ayrıca LG Magic Remote'un Bluetooth bağlantısı kapalı webOS protokolü kullandığı için doğrudan laptopa eşleşmez.

Bu yüzden **StoneOS**, LG TV kumandanızı ve telefonunuzu kullanmanız için **3 hazır yöntemi** sistem içinde doğrudan destekler:

---

## 1. Hemen Bugün (Ekstra Donanım Olmadan): Dahili Wi-Fi Telefon Kumandası

StoneOS her açılışta yerel ağda hafif bir kumanda sunucusu başlatır; telefonunuza ekstra uygulama kurmanıza gerek yoktur.

1. Laptop ve telefonunuz aynı Wi-Fi/LAN ağında olmalıdır.
2. Laptopun IP adresini `stoneos-diag` çıktısındaki **Web Kumanda URL** satırından veya *Ayarlar → Ağ ve İnternet → Wi-Fi* ekranından öğrenin.
3. Telefon tarayıcısında şu adresi açın:
   ```text
   http://<LAPTOP-IP>:8787
   ```
4. Ana ekrana eklerseniz tam ekran kumanda gibi çalışır:
   * Yön tuşları (`▲ ▼ ◀ ▶`) + **OK**, **Geri**, **Ana Ekran**, **Menü**
   * **Ses +/-**, **Sessiz**, **Kanal +/-**, **Güç**, **Medya** tuşları
   * Tek dokunuşla **SmartTube**, **TiviMate**, **Kodi**, **Dosyalar**, **Play Store**, **Ayarlar**
   * TV arama kutusuna telefon klavyesinden metin gönderme

> Güvenlik notu: Sunucu yalnızca yerel ağınız için tasarlanmıştır ve katı beyaz liste (yalnızca tanımlı tuş kodları ve uygulama kısayolları) ile çalışır. İsterseniz `config/stoneos.conf` içinden `STONEOS_WEBREMOTE_ENABLE="0"` yaparak kapatabilirsiniz.

---

## 2. LG TV Kumandası ile Kablolu HDMI-CEC (Simplink)

Gerçek bir TV kutusu gibi doğrudan **LG TV'nizin kendi kumandasını** HDMI üzerinden kullanmak için araya küçük bir USB-CEC adaptörü takılır:

* **Seçenek A — RP2040 `pico-cec` (Ekonomik Kendin-Yap):** Raspberry Pi Pico tabanlı `pico-cec` adaptörü LG Simplink komutlarını USB HID tuşlarına çevirir (`StoneOS_TV_Remote.kl` referans haritası hazırdır).
* **Seçenek B — Pulse-Eight USB-CEC Adaptörü:** Tak-çalıştır profesyonel adaptör. StoneOS `Vendor_2548_Product_1002.kl` tuş haritası ve `stoneos-remote-autoconfig.sh` ile cihazı (`2548:*`) otomatik tanır; özellikle Kodi ve Projectivy içinde sorunsuz çalışır.

**LG TV tarafında açılması gereken ayar:**
* *LG Ayarlar → Genel → Cihazlar → HDMI Ayarları → **SIMPLINK (HDMI-CEC): Açık***

---

## 3. LG Kumandası ile Tak-Çalıştır IR (FLIRC veya USB IR Alıcı)

* **FLIRC USB (Gen1 / Gen2 — En Sorunsuz):**
  * Bir bilgisayarda FLIRC yazılımıyla LG TV IR kumandanızın yön/OK/Geri/Ana Ekran/Ses/Medya tuşlarını bir kez eşleştirin.
  * FLIRC USB'yi StoneOS laptopa takın. `Vendor_20a0_Product_0001.kl` ve `Vendor_20a0_Product_0004.kl` haritaları sayesinde hiçbir sürücü kurmadan tüm Android TV uygulamalarında çalışır.
* **Standart Linux `rc-core` USB IR Alıcı:**
  * `/sys/class/rc/rc*` algılandığında `stoneos-remote-autoconfig.sh` otomatik olarak `nec` protokolünü etkinleştirir ve `ir-keytable` mevcutsa `/system/etc/stoneos/lg_nec_keymap.toml` dosyasındaki standart LG AKB NEC tuş kodlarını yükler.

---

## Durum Kontrolü

Konsolda (`Alt + F1` veya ADB) şu komutu çalıştırarak algılanan kumandayı ve Web Kumanda adresini görebilirsiniz:

```sh
stoneos-diag
```

Ayrıntılı log dosyası: `/data/local/stoneos/logs/remote.log` ve `/data/local/stoneos/logs/webremote.log`.
