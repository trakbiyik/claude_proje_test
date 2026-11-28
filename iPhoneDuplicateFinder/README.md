# iPhone Kopya Fotoğraf Bulucu

Fotoğraf arşivindeki aynı karenin birden fazla kopyasını bulur. Varsayılan olarak
`IMG_1234.JPG`, `IMG_1234 (1).JPG`, `IMG_1234 (2).JPG`, `IMG_1234 copy.JPG` gibi
**aynı adı taşıyan numaralı kopyaları** arar ve bunların gerçekten aynı fotoğraf
olup olmadığını içerikten doğrular. iPhone sayacı 9999'dan sonra başa döndüğü için
farklı yıllardaki iki fotoğraf aynı adı taşıyabilir; bunlar kopya sayılmaz.

İki seçenek var:

| | Nerede çalışır | Ne gerekir |
|---|---|---|
| `ios/` | Doğrudan iPhone'da, tüm Fotoğraflar kütüphanesini (iCloud dahil) tarar | Mac + Xcode 15+, iOS 16+ |
| `python/` | Bilgisayarda, iPhone'dan aktarılmış bir fotoğraf klasörünü tarar | Python 3.9+, Pillow |

## Nasıl çalışır?

1. **İsim:** Dosya adının sonundaki ` (1)`, `(2)`, ` copy`, ` copy 2`, ` kopya`, ` 2`
   gibi ekler atılır, aynı temel ada sahip dosyalar aday grup olur.
2. **İçerik:** Aday gruptaki dosyaların aynı kare olup olmadığına bakılır.

İçerik kontrolünde her fotoğraf 9×8 piksellik gri bir görüntüye küçültülür ve komşu pikseller
karşılaştırılarak 64 bitlik bir **dHash** (algısal hash) üretilir. Hash'leri
arasında en fazla `threshold` bit fark olanlar aynı kare sayılır. Böylece birebir
aynı dosyaların yanında sıkıştırılmış veya küçültülmüş kopyalar da yakalanır.

Her grupta **numarasız orijinal** (`IMG_1234.JPG`), o yoksa en yüksek çözünürlüklü
fotoğraf saklanır; diğerleri silinmek üzere işaretlenir.

İsme bakmadan tüm arşivde görsel olarak aynı fotoğrafları aramak için uygulamada
**Görsel benzerlik** modunu, betikte `--mode benzer` seçeneğini kullanın.

## 1) iOS uygulaması

1. Xcode'da **File > New > Project > iOS > App** seçin (Interface: SwiftUI).
2. Oluşan `ContentView.swift` ve `...App.swift` dosyalarını silin, `ios/DuplicateFinder/`
   içindeki üç `.swift` dosyasını projeye sürükleyin.
3. Hedefin **Info** sekmesine şu anahtarı ekleyin:
   - `Privacy - Photo Library Usage Description` (`NSPhotoLibraryUsageDescription`)
     → "Kopya fotoğrafları bulmak için fotoğraflarınıza erişim gerekiyor."
4. iPhone'u bağlayın, **Signing & Capabilities** altında Apple ID'nizi (ücretsiz hesap
   yeterli) seçin ve ▶︎ ile çalıştırın.

Uygulamada **Aynı ad (1), (2)…** modu seçiliyken **Fotoğrafları Tara**'ya dokunun. Gruplar listelenir; fotoğrafa dokunarak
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

- `--mode isim` (varsayılan) — `IMG_1234 (1)` gibi numaralı kopyalar; adı eşleşip
  içeriği farklı olanlar `[FARKLI]` olarak ayrıca listelenir ve dokunulmaz
- `--mode benzer` — isme bakmadan görsel olarak aynı olan tüm fotoğraflar
- `--mode birebir` — isme bakmadan bayt bayt aynı dosyalar (SHA-256, en hızlı)
- `--threshold 0` — yalnızca piksel olarak aynı olanlar (varsayılan `5`)
- `--move-to KLASÖR` — fazla kopyaları silmek yerine bu klasöre taşır
