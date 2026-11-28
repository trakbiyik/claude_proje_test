import Photos
import UIKit

/// Fotoğraf kütüphanesindeki tek bir fotoğraf ve onun algısal (perceptual) hash değeri.
struct PhotoItem: Identifiable, Hashable {
    let id: String          // PHAsset.localIdentifier
    let asset: PHAsset
    let hash: UInt64        // 64 bit dHash

    var pixelCount: Int { asset.pixelWidth * asset.pixelHeight }
    var aspectRatio: Double {
        asset.pixelHeight == 0 ? 0 : Double(asset.pixelWidth) / Double(asset.pixelHeight)
    }
}

/// Birbirinin kopyası olduğu düşünülen fotoğraflardan oluşan grup.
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

    /// İki hash arasında izin verilen en fazla farklı bit sayısı.
    /// 0 = birebir aynı görüntü, 5 = çok benzer (önerilen), 10+ = gevşek.
    @Published var threshold: Int = 5

    // MARK: - Tarama

    func scan() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            self.status = "Fotoğraflara erişim izni verilmedi. Ayarlar > Gizlilik > Fotoğraflar'dan izin verin."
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
        self.status = "\(total) fotoğraf taranıyor…"
        let threshold = self.threshold

        // Ağır işi ana thread dışında yap.
        let found: [[PhotoItem]] = await Task.detached(priority: .userInitiated) { [weak self] in
            var items: [PhotoItem] = []
            items.reserveCapacity(total)

            for (index, asset) in assets.enumerated() {
                if let hash = Self.perceptualHash(for: asset) {
                    items.append(PhotoItem(id: asset.localIdentifier, asset: asset, hash: hash))
                }
                if index % 25 == 0 || index == total - 1 {
                    let p = Double(index + 1) / Double(max(total, 1))
                    await MainActor.run { self?.progress = p }
                }
            }
            return Self.groupDuplicates(items, threshold: threshold)
        }.value

        groups = found.map { DuplicateGroup(items: $0) }
        autoSelectExtras()
        isScanning = false

        let extraCount = groups.reduce(0) { $0 + $1.items.count - 1 }
        self.status = groups.isEmpty
            ? "Kopya fotoğraf bulunamadı. (\(total) fotoğraf tarandı)"
            : "\(groups.count) grup, toplam \(extraCount) fazla kopya bulundu."
    }

    // MARK: - Hash hesaplama (dHash)

    /// Fotoğrafın küçük bir sürümünü alıp 64 bitlik "difference hash" üretir.
    /// Aynı fotoğrafın yeniden kaydedilmiş, sıkıştırılmış veya yeniden boyutlandırılmış
    /// kopyaları da çok yakın hash değerleri verir.
    nonisolated static func perceptualHash(for asset: PHAsset) -> UInt64? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true   // iCloud'daki fotoğrafların küçük sürümünü indirir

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

    /// Hash'leri birbirine yeterince yakın olan fotoğrafları union-find ile gruplar.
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
        let ratios = items.map(\.aspectRatio)

        for i in 0..<(n - 1) {
            for j in (i + 1)..<n {
                guard (hashes[i] ^ hashes[j]).nonzeroBitCount <= threshold else { continue }
                // Farklı en-boy oranına sahip (ör. kırpılmış) fotoğrafları eşleştirme.
                guard abs(ratios[i] - ratios[j]) < 0.02 else { continue }
                let a = find(i), b = find(j)
                if a != b { parent[b] = a }
            }
        }

        var buckets: [Int: [PhotoItem]] = [:]
        for i in 0..<n { buckets[find(i), default: []].append(items[i]) }

        return buckets.values
            .filter { $0.count > 1 }
            .sorted { ($0.first?.asset.creationDate ?? .distantPast) > ($1.first?.asset.creationDate ?? .distantPast) }
    }

    // MARK: - Seçim ve silme

    /// Her grupta en yüksek çözünürlüklü fotoğrafı tutar, diğerlerini silinmek üzere işaretler.
    func autoSelectExtras() {
        selectedForDeletion = []
        for group in groups {
            let keep = group.items.max { a, b in
                if a.pixelCount != b.pixelCount { return a.pixelCount < b.pixelCount }
                // Çözünürlük eşitse en eski olanı tut.
                return (a.asset.creationDate ?? .distantPast) > (b.asset.creationDate ?? .distantPast)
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
