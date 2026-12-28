import SwiftUI
import UniformTypeIdentifiers
import AVKit

@main struct LocalMediaApp: App {
    var body: some Scene { WindowGroup { HomeView() } }
}
struct HomeView: View {
    @StateObject private var model = Coordinator()
    @Environment(\.scenePhase) private var scenePhase
    @State private var importing = false
    @State private var exporting = false
    @State private var showPhotos = false
    @State private var confirmLocal = false
    @State private var previewSource = false
    @State private var selectedPhotos = Set<String>()
    var body: some View {
        NavigationStack {
            Form {
                Section("Local processing • save copies only") {
                    Text("No source deletion or replacement. Only confirmed local files; the system picker/provider may itself download or sync. Photos exports may sync through your OS settings.")
                    DisclosureGroup("Privacy and installation") {
                        Text("No app network, analytics or external encoder. Cloud-only Photos resources are declined. LiveContainer shares permissions and has no guest sandbox isolation: use trusted test media only. Independent SideStore installation is recommended for private data.")
                    }
                }
                DisclosureGroup("Local diagnostics") {
                    Text("Up to 50 technical job records; no filenames, asset IDs, paths, GPS or content. Never uploaded.")
                    Text("Records: \(Diagnostics.read().count)")
                    Button("Clear diagnostics") { Diagnostics.clear() }
                }
                Section("Input") {
                    Button("Choose local file") { confirmLocal = true }
                    Button("Browse authorized Photos (latest 100)") {
                        Task { model.photos = await PhotosAdapter.list(); showPhotos = true }
                    }
                    if model.source != nil { Text("One item staged; close it before choosing the next.") }
                }.disabled(model.busy || model.source != nil)
                if !model.pending.isEmpty {
                    Section("Pending selection: \(model.pending.count) / 20") {
                        Text("Only the active item is staged. Review/save or close it before loading the next.")
                        Button("Load next item") { model.next() }.disabled(model.busy || model.source != nil)
                        Button("Clear pending selection") { model.pending = [] }.disabled(model.busy)
                    }
                }
                Section("Compression plan") {
                    Picker("Preset", selection: $model.preset) { ForEach(Preset.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Content hint", selection: $model.hint) { ForEach(ContentHint.allCases) { Text($0.rawValue).tag($0) } }
                    if model.preset == .extreme { Text("Extreme is lossy and can visibly degrade text and motion.").foregroundStyle(.orange) }
                    Button("Inspect and show plan") { model.previewPlan() }.disabled(model.source == nil)
                    if !model.planText.isEmpty {
                        Text(model.planText)
                        Button("Encode this plan") { model.encode() }.disabled(model.result != nil)
                    }
                }.disabled(model.busy || model.result != nil)
                Section("Status") {
                    Text(model.stage).textSelection(.enabled)
                    if model.busy {
                        ProgressView()
                        if model.stage != "Finishing save…" { Button("Cancel safely") { model.cancel() } }
                    }
                }
                if let result = model.result {
                    Section("Review result") {
                        Text("Source: \(result.sourceBytes.formatted()) bytes • Output: \(result.outputBytes.formatted()) bytes")
                        if result.outputBytes >= result.sourceBytes { Text("Output is larger than source. Saving is optional and creates another copy.").foregroundStyle(.orange) }
                        Toggle("Preview source (A) / output (B)", isOn: $previewSource)
                        MediaPreview(url: previewSource ? result.source : result.output, video: result.isVideo)
                            .id(previewSource).frame(height: 240)
                        Text(result.warning).foregroundStyle(.orange)
                        DisclosureGroup("Embedded metadata comparison") {
                            if result.fields.isEmpty { Text("No AVFoundation/ImageIO-visible fields found; proprietary metadata remains unverified.") }
                            ForEach(result.fields) { field in
                                VStack(alignment: .leading) {
                                    Text("\(field.key): \(field.state.rawValue.uppercased())").font(.caption.bold())
                                    Text("Source: \(field.source)\nOutput: \(field.target)").font(.caption).textSelection(.enabled)
                                    Text(field.provenance + (field.unit.map { " • " + $0 } ?? "")).font(.caption2)
                                }
                            }
                            Text("Photos library properties are separate from embedded metadata. Dates/GPS not inferred. Full decode checks readability, not perceptual quality.").font(.caption)
                        }
                        Toggle("I reviewed the warnings and want a new copy", isOn: $model.warningAcknowledged)
                        Button("Save new copy to Photos") { model.savePhotos() }.disabled(!model.warningAcknowledged || model.busy || model.exportAttempted)
                        Button("Save new copy to confirmed local folder") { exporting = true }.disabled(!model.warningAcknowledged || model.busy || model.exportAttempted)
                    }
                }
                if model.source != nil || model.result != nil {
                    Button("Close item and release private staging") { model.release() }.disabled(model.busy)
                }
            }
            .navigationTitle("LocalMedia")
            .onChange(of: model.preset) { _ in model.planText = "" }
            .onChange(of: model.hint) { _ in model.planText = "" }
            .onChange(of: scenePhase) { phase in if phase != .active { model.background() } }
            .confirmationDialog("Choose a known-local file", isPresented: $confirmLocal, titleVisibility: .visible) {
                Button("I confirm local residency") { importing = true }
            } message: { Text("Use On My iPhone or independently downloaded files. Unknown provider residency cannot be guaranteed; do not select cloud-only media.") }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { value in
                switch value { case .success(let urls): model.enqueue(urls.map { .file($0) }); case .failure: model.stage = "Files selection unavailable or cancelled." }
            }
            .fileImporter(isPresented: $exporting, allowedContentTypes: [.folder]) { value in
                switch value { case .success(let folder): model.saveFiles(folder); case .failure: model.stage = "Destination selection unavailable or cancelled." }
            }
            .sheet(isPresented: $showPhotos) {
                NavigationStack {
                    List {
                        if model.photos.isEmpty { Text("No authorized assets. Limited access is supported; update selection in Settings or use local Files.") }
                        ForEach(model.photos) { item in
                            Button {
                                if selectedPhotos.contains(item.id) { selectedPhotos.remove(item.id) }
                                else if selectedPhotos.count < 20 { selectedPhotos.insert(item.id) }
                            } label: { Label(item.title, systemImage: selectedPhotos.contains(item.id) ? "checkmark.circle.fill" : "circle") }
                        }
                        Button("Queue selected (\(selectedPhotos.count))") {
                            let items = model.photos.filter { selectedPhotos.contains($0.id) }
                            selectedPhotos = []; showPhotos = false
                            model.enqueue(items.map { .photo($0) })
                        }.disabled(selectedPhotos.isEmpty)
                    }.navigationTitle("Local Photos").toolbar { Button("Close") { showPhotos = false } }
                }
            }
        }
    }
}
struct MediaPreview: View {
    let url: URL, video: Bool
    @State private var player: AVPlayer?
    @State private var zoom = 1.0
    var body: some View {
        Group {
            if video { VideoPlayer(player: player).onAppear { player = AVPlayer(url: url) }.onDisappear { player?.pause(); player = nil } }
            else if let image = UIImage(contentsOfFile: url.path) {
                ScrollView([.horizontal, .vertical]) {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: 300 * zoom, height: 220 * zoom)
                        .onTapGesture { zoom = zoom == 1 ? 2 : 1 }
                }
            }
        }
    }
}
