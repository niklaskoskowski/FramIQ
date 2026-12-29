import Engine
import SwiftUI

/// Chooses a connected camera and the folder for its photos.
struct CameraSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var browser = CameraBrowser()
    @State private var chosen: String?
    @State private var folder: URL?

    private var camera: (any Camera)? { browser.cameras.first { $0.id == chosen } ?? browser.cameras.first }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if browser.cameras.isEmpty {
                    LabeledContent("Kamera") { ProgressView().controlSize(.small) }
                    Text("Schalte die Kamera ein und verbinde sie per USB. Bei manchen Kameras muss im Menü „PC-Fernbedienung“ oder „PTP“ eingestellt sein.").foregroundStyle(.secondary)
                } else {
                    Picker("Kamera", selection: Binding { camera?.id } set: { chosen = $0 }) {
                        ForEach(browser.cameras, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                LabeledContent("Fotos sichern in") {
                    Text(folder?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).help(folder?.path ?? "")
                    Button("Ordner wählen …") { if let url = model.chooseTarget("Ordner wählen") { folder = url } }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Kamera verbinden") {
                    if let camera, let folder { model.connect(camera, folder: folder) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(camera == nil || folder == nil)
            }
            .padding(20)
        }
        .frame(width: 480)
        .onAppear {
            browser.start()
            folder = model.data.sources.values.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }.min { $0.path < $1.path }
        }
        .onDisappear { browser.stop() }
    }
}

/// The connected camera, below the list of photos.
struct TetherBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let tether = model.tether {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(tether.name).lineLimit(1).truncationMode(.middle).help(tether.battery.map { "Akku \($0) %" } ?? tether.name)
                    Spacer()
                    if tether.isLoading { ProgressView().controlSize(.small) }
                    Button("Kamera trennen", systemImage: "xmark.circle.fill") { model.disconnectCamera() }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Kamera trennen")
                }
                switch tether.state {
                case .connecting: Text("Die Speicherkarte wird gelesen …").foregroundStyle(.secondary)
                case .locked: Label("Entsperre das Gerät.", systemImage: "exclamationmark.triangle")
                case .ready, .closed:
                    if tether.canTrigger { Button("Auslösen") { model.triggerCamera() } }
                    else { Text("Löse an der Kamera aus.").foregroundStyle(.secondary) }
                }
                if !tether.failures.isEmpty {
                    Label(tether.failures.count == 1 ? "Ein Foto kam nicht an." : "\(tether.failures.count) Fotos kamen nicht an.", systemImage: "exclamationmark.triangle")
                        .help("Sie liegen noch auf der Kamera: " + tether.failures.prefix(10).joined(separator: ", "))
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.bar)
        }
    }
}
