# iPhone Kopya Fotoğraf Bulucu

Fotoğraf arşivindeki aynı fotoğrafın birden fazla kopyasını bulur. İki seçenek var:

| | Nerede çalışır | Ne gerekir |
|---|---|---|
| `ios/` | Doğrudan iPhone'da, tüm Fotoğraflar kütüphanesini (iCloud dahil) tarar | Mac + Xcode 15+, iOS 16+ |
| `python/` | Bilgisayarda, iPhone'dan aktarılmış bir fotoğraf klasörünü tarar | Python 3.9+, Pillow |

## Nasıl çalışır?

Her fotoğraf 9×8 piksellik gri bir görüntüye küçültülür ve komşu pikseller
karşılaştırılarak 64 bitlik bir **dHash** (algısal hash) üretilir. Hash'leri
arasında en fazla `threshold` bit fark olan (ve en-boy oranı aynı olan)
fotoğraflar aynı gruba konur. Böylece yalnızca birebir aynı dosyalar değil,
WhatsApp'tan geri kaydedilmiş, sıkıştırılmış veya küçültülmüş kopyalar da bulunur.

Her grupta **en yüksek çözünürlüklü** fotoğraf "saklanacak" olarak kabul edilir,
diğerleri silinmek üzere işaretlenir.

## 1) iOS uygulaması

1. Xcode'da **File > New > Project > iOS > App** seçin (Interface: SwiftUI).
2. Oluşan `ContentView.swift` ve `...App.swift` dosyalarını silin, `ios/DuplicateFinder/`
   içindeki üç `.swift` dosyasını projeye sürükleyin.
3. Hedefin **Info** sekmesine şu anahtarı ekleyin:
   - `Privacy - Photo Library Usage Description` (`NSPhotoLibraryUsageDescription`)
     → "Kopya fotoğrafları bulmak için fotoğraflarınıza erişim gerekiyor."
4. iPhone'u bağlayın, **Signing & Capabilities** altında Apple ID'nizi (ücretsiz hesap
   yeterli) seçin ve ▶︎ ile çalıştırın.

Uygulamada **Fotoğrafları Tara**'ya dokunun. Gruplar listelenir; fotoğrafa dokunarak
silme seçimini değiştirebilirsiniz. **Sil** butonu iOS'un onay penceresini açar;
silinen fotoğraflar 30 gün boyunca *Son Silinenler* albümünde kalır.

## 2) Python betiği

iPhone fotoğraflarını bilgisayara aktarın (Windows: Fotoğraflar uygulaması / Gezgin,
Mac: Görüntü Yakalama), sonra:

```bash
pip install pillow pillow-heif          # pillow-heif: HEIC desteği
python3 python/find_duplicates.py ~/Pictures/iPhone
```

Seçenekler:

- `--threshold 0` — yalnızca görsel olarak birebir aynı olanlar (varsayılan `5`)
- `--exact-only` — yalnızca bayt bayt aynı dosyalar (SHA-256, en hızlı)
- `--move-to KLASÖR` — fazla kopyaları silmek yerine bu klasöre taşır
