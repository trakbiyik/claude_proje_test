import Photos
import SwiftUI

struct ContentView: View {
    @StateObject private var scanner = DuplicateScanner()
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(scanner.status)
                        .font(.subheadline)

                    if scanner.isScanning {
                        ProgressView(value: scanner.progress)
                        Text("%\(Int(scanner.progress * 100))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Ne aransın?", selection: $scanner.mode) {
                        ForEach(ScanMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(scanner.isScanning)

                    Stepper(value: $scanner.threshold, in: 0...15) {
                        VStack(alignment: .leading) {
                            Text("Aynı kare toleransı: \(scanner.threshold)")
                            Text("0 = piksel olarak aynı, 5 = önerilen, 10+ = gevşek")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(scanner.isScanning)

                    Button {
                        Task { await scanner.scan() }
                    } label: {
                        Label("Fotoğrafları Tara", systemImage: "magnifyingglass")
                    }
                    .disabled(scanner.isScanning)
                }

                ForEach(scanner.groups) { group in
                    Section(group.items.first?.filename ?? "\(group.items.count) kopya") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(group.items) { item in
                                    VStack(spacing: 4) {
                                        AssetThumbnail(
                                            asset: item.asset,
                                            isSelected: scanner.selectedForDeletion.contains(item.id)
                                        )
                                        Text(item.filename)
                                            .font(.caption2)
                                            .lineLimit(1)
                                            .frame(width: 110)
                                    }
                                    .onTapGesture { scanner.toggle(item) }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Kopya Fotoğraflar")
            .toolbar {
                if !scanner.groups.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Otomatik Seç") { scanner.autoSelectExtras() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Text("Sil (\(scanner.selectedForDeletion.count))")
                        }
                        .disabled(scanner.selectedForDeletion.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                "\(scanner.selectedForDeletion.count) fotoğraf silinsin mi?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Sil", role: .destructive) {
                    Task { await scanner.deleteSelected() }
                }
            } message: {
                Text("Fotoğraflar 30 gün boyunca \"Son Silinenler\" albümünde kalır.")
            }
        }
    }
}

/// Bir PHAsset'in küçük resmini gösterir; silinmek üzere seçildiyse kırmızı işaret koyar.
struct AssetThumbnail: View {
    let asset: PHAsset
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.2)
                }
            }
            .frame(width: 110, height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.red : Color.clear, lineWidth: 3)
            )

            if isSelected {
                Image(systemName: "trash.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white, .red)
                    .padding(4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Text("\(asset.pixelWidth)×\(asset.pixelHeight)")
                .font(.caption2)
                .padding(3)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 4))
                .padding(4)
        }
        .task(id: asset.localIdentifier) {
            image = await loadThumbnail()
        }
    }

    private func loadThumbnail() async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat   // tamamlayıcı tek bir kez çağrılır
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 220, height: 220),
                contentMode: .aspectFill,
                options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}

#Preview {
    ContentView()
}
