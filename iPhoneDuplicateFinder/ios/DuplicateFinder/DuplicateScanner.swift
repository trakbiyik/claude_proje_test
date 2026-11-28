import Photos
import UIKit

/// Tarama modu.
enum ScanMode: String, CaseIterable, Identifiable {
    /// IMG_1234.JPG, IMG_1234 (1).JPG, IMG_1234 (2).JPG … gibi aynı adı taşıyan
    /// ve gerçekten aynı kare olan fotoğraflar.
    case name = "Aynı ad (1), (2)…"
    /// İsme bakmadan, görsel olarak aynı olan tüm fotoğraflar.
    case visual = "Görsel benzerlik"

    var id: String { rawValue }
}

/// Fotoğraf kütüphanesindeki tek bir fotoğraf.
struct PhotoItem: Identifiable, Hashable {
    let id: String          // PHAsset.localIdentifier
    let asset: PHAsset
    let filename: String    // orijinal dosya adı, ör. "IMG_1234 (2).JPG"
    let hash: UInt64        // 64 bit dHash

    var pixelCount: Int { asset.pixelWidth * asset.pixelHeight }
    var hasCopySuffix: Bool { DuplicateScanner.baseName(of: filename) != DuplicateScanner.stem(of: filename).lowercased() }
}

/// Birbirinin kopyası olan fotoğraflardan oluşan grup.
struct DuplicateGroup: Identifiable {
    let id = UUID()
    var items: [PhotoItem]
}

@MainActor
final class DuplicateScanner: ObservableObject {
    @Published var groups: [DuplicateGroup] = []
    @Published var progress: Double = 0
    @Published var isScanning = false
    @Published var status = "Taramayı başlatmak için butona dokunun."
    @Published var selectedForDeletion: Set<String> = []
    @Published var mode: ScanMode = .name

    /// İki hash arasında izin verilen en fazla farklı bit sayısı.
    /// 0 = piksel olarak aynı, 5 = aynı kare (önerilen), 10+ = gevşek.
    @Published var threshold: Int = 5

    // MARK: - Tarama

    func scan() async {
        let auth = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            status = "Fotoğraflara erişim izni verilmedi. Ayarlar > Gizlilik > Fotoğraflar'dan izin verin."
            return
        }

        isScanning = true
        groups = []
        selectedForDeletion = []
        progress = 0

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }

        let total = assets.count
        status = "\(total) fotoğraf taranıyor…"
        let threshold = self.threshold
        let mode = self.mode

        let found: [[PhotoItem]] = await Task.detached(priority: .userInitiated) { [weak self] in
            let report: @Sendable (Double) async -> Void = { p in
                await MainActor.run { self?.progress = p }
            }

            // 1) Hangi fotoğrafların hash'ini hesaplayacağımızı belirle.
            let buckets: [[(PHAsset, String)]]
            switch mode {
            case .name:
                // Aynı temel ada sahip fotoğrafları grupla: "img_1234.jpg" → [IMG_1234, IMG_1234 (1), …]
                var byName: [String: [(PHAsset, String)]] = [:]
                for asset in assets {
                    let filename = Self.originalFilename(of: asset)
                    byName[Self.baseName(of: filename) + "." + Self.normalizedExtension(of: filename),
                           default: []].append((asset, filename))
                }
                buckets = byName.values.filter { $0.count > 1 }
            case .visual:
                buckets = [assets.map { ($0, Self.originalFilename(of: $0)) }]
            }

            // 2) Aday fotoğrafların dHash'ini hesapla.
            let candidateCount = buckets.reduce(0) { $0 + $1.count }
            var done = 0
            var result: [[PhotoItem]] = []
            for bucket in buckets {
                var items: [PhotoItem] = []
                for (asset, filename) in bucket {
                    if let hash = Self.perceptualHash(for: asset) {
                        items.append(PhotoItem(id: asset.localIdentifier, asset: asset,
                                               filename: filename, hash: hash))
                    }
                    done += 1
                    if done % 25 == 0 || done == candidateCount {
                        await report(Double(done) / Double(max(candidateCount, 1)))
                    }
                }
                // 3) Aynı isim grubunda olup gerçekten aynı kare olanları ayır.
                result += Self.groupDuplicates(items, threshold: threshold)
            }
            return result.sorted {
                ($0.first?.asset.creationDate ?? .distantPast) > ($1.first?.asset.creationDate ?? .distantPast)
            }
        }.value

        groups = found.map { DuplicateGroup(items: $0) }
        autoSelectExtras()
        isScanning = false

        let extraCount = groups.reduce(0) { $0 + $1.items.count - 1 }
        status = groups.isEmpty
            ? "Kopya fotoğraf bulunamadı. (\(total) fotoğraf tarandı)"
            : "\(groups.count) grup, toplam \(extraCount) fazla kopya bulundu."
    }

    // MARK: - Dosya adı

    nonisolated static func originalFilename(of asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        let photo = resources.first { $0.type == .photo } ?? resources.first
        return photo?.originalFilename ?? ""
    }

    nonisolated static func stem(of filename: String) -> String {
        (filename as NSString).deletingPathExtension
    }

    nonisolated static func normalizedExtension(of filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "jpeg": return "jpg"
        case "heif": return "heic"
        case let ext: return ext
        }
    }

    /// Kopya eklerini atar: "IMG_1234 (2)" → "img_1234", "IMG_1234 copy 2" → "img_1234",
    /// "IMG_1234 kopya" → "img_1234", "IMG_1234 2" → "img_1234".
    nonisolated static func baseName(of filename: String) -> String {
        var s = stem(of: filename)
        let copyWords = ["copy", "kopya", "kopyası"]
        while true {
            let before = s
            s = s.trimmingCharacters(in: .whitespaces)

            // "(12)" eki
            if s.hasSuffix(")"), let open = s.lastIndex(of: "(") {
                let inside = s[s.index(after: open)..<s.index(before: s.endIndex)]
                if !inside.isEmpty, inside.allSatisfy(\.isNumber) {
                    s = String(s[..<open])
                }
            }
            // " copy" / " kopya" eki ya da " 2" gibi 1–2 haneli sayı
            if let space = s.lastIndex(of: " ") {
                let last = s[s.index(after: space)...]
                let isSmallNumber = (1...2).contains(last.count) && last.allSatisfy(\.isNumber)
                if isSmallNumber || copyWords.contains(last.lowercased()) {
                    s = String(s[..<space])
                }
            }
            if s == before || s.isEmpty { break }
        }
        return (s.isEmpty ? stem(of: filename) : s).lowercased()
    }

    // MARK: - Hash hesaplama (dHash)

    /// Fotoğrafın küçük bir sürümünden 64 bitlik "difference hash" üretir.
    /// Aynı karenin yeniden kaydedilmiş/sıkıştırılmış kopyaları çok yakın hash verir.
    nonisolated static func perceptualHash(for asset: PHAsset) -> UInt64? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true   // iCloud'daki fotoğrafın küçük sürümünü indirir

        var cgImage: CGImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 64, height: 64),
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            cgImage = image?.cgImage
        }
        guard let cgImage else { return nil }
        return dHash(cgImage)
    }

    nonisolated static func dHash(_ image: CGImage) -> UInt64? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)

        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var hash: UInt64 = 0
        var bit: UInt64 = 0
        for y in 0..<height {
            for x in 0..<(width - 1) {
                if pixels[y * width + x] > pixels[y * width + x + 1] {
                    hash |= (1 << bit)
                }
                bit += 1
            }
        }
        return hash
    }

    // MARK: - Gruplama

    /// Hash'leri birbirine yeterince yakın (aynı kare) olan fotoğrafları gruplar.
    nonisolated static func groupDuplicates(_ items: [PhotoItem], threshold: Int) -> [[PhotoItem]] {
        let n = items.count
        guard n > 1 else { return [] }

        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }

        let hashes = items.map(\.hash)
        for i in 0..<(n - 1) {
            for j in (i + 1)..<n where (hashes[i] ^ hashes[j]).nonzeroBitCount <= threshold {
                let a = find(i), b = find(j)
                if a != b { parent[b] = a }
            }
        }

        var buckets: [Int: [PhotoItem]] = [:]
        for i in 0..<n { buckets[find(i), default: []].append(items[i]) }
        return buckets.values.filter { $0.count > 1 }
    }

    // MARK: - Seçim ve silme

    /// Her grupta numarasız orijinali (yoksa en yüksek çözünürlüklüyü) tutar,
    /// diğerlerini silinmek üzere işaretler.
    func autoSelectExtras() {
        selectedForDeletion = []
        for group in groups {
            let keep = group.items.min { a, b in
                if a.hasCopySuffix != b.hasCopySuffix { return !a.hasCopySuffix }
                if a.pixelCount != b.pixelCount { return a.pixelCount > b.pixelCount }
                return (a.asset.creationDate ?? .distantPast) < (b.asset.creationDate ?? .distantPast)
            }
            for item in group.items where item.id != keep?.id {
                selectedForDeletion.insert(item.id)
            }
        }
    }

    func toggle(_ item: PhotoItem) {
        if selectedForDeletion.contains(item.id) {
            selectedForDeletion.remove(item.id)
        } else {
            selectedForDeletion.insert(item.id)
        }
    }

    /// Seçili fotoğrafları siler. iOS onay penceresi gösterir; silinenler
    /// 30 gün boyunca "Son Silinenler" albümünde kalır.
    func deleteSelected() async {
        let ids = Array(selectedForDeletion)
        guard !ids.isEmpty else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                PHAssetChangeRequest.deleteAssets(assets)
            }
            let deleted = Set(ids)
            groups = groups
                .map { DuplicateGroup(items: $0.items.filter { !deleted.contains($0.id) }) }
                .filter { $0.items.count > 1 }
            selectedForDeletion = []
            status = "\(ids.count) fotoğraf silindi (Son Silinenler albümüne taşındı)."
        } catch {
            status = "Silme iptal edildi veya başarısız: \(error.localizedDescription)"
        }
    }
}
