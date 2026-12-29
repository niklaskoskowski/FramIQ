import Engine
import SwiftUI

struct ExportView: View {
    private enum Target: String, CaseIterable { case files = "Dateien", galleries = "Galerien" }
    @AppStorage("exportTarget") private var target = Target.files

    var body: some View {
        Group { if target == .files { FileExportView() } else { SharingView() } }
            .toolbar {
                ToolbarItem {
                    Picker("Ausgabe", selection: $target) { ForEach(Target.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                }
            }
    }
}

private struct FileExportView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("exportSettings") private var stored = Data()
    @State private var settings = ExportSettings()

    private static let sizes: [Int?] = [nil, 4096, 2560, 2048, 1080]

    var body: some View {
        let kept = model.kept
        Form {
            Section {
                if kept.isEmpty {
                    Text("Behalte zuerst Fotos in der Auswahl.").foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(kept, id: \.self) { Thumbnail(photoID: $0).frame(width: 90, height: 60) }
                        }
                    }
                    .frame(height: 60)
                }
            }
            Section("Datei") {
                Picker("Format", selection: $settings.format) {
                    Text("JPEG").tag(ExportSettings.Format.jpeg)
                    Text("HEIF").tag(ExportSettings.Format.heif)
                    Text("TIFF, 16 Bit").tag(ExportSettings.Format.tiff)
                }
                Picker("Farbraum", selection: $settings.space) {
                    Text("sRGB").tag(ExportSettings.Space.sRGB)
                    Text("Display P3").tag(ExportSettings.Space.displayP3)
                }
                if settings.format != .tiff {
                    LabeledContent("Qualität") {
                        Slider(value: $settings.quality, in: 0.5...1).labelsHidden().frame(width: 180)
                        Text(settings.quality.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                Picker("Lange Kante", selection: $settings.longEdge) {
                    ForEach(Self.sizes, id: \.self) { size in Text(size.map { "\($0) Pixel" } ?? "Volle Größe").tag(size) }
                }
                Picker("Schärfen", selection: $settings.sharpening) {
                    Text("Aus").tag(0.0)
                    Text("Leicht").tag(30.0)
                    Text("Stark").tag(70.0)
                }
                TextField("Dateiname", text: $settings.fileName)
                    .help("{name} ist der bisherige Name, {nr} eine laufende Nummer, {datum} der Aufnahmetag.")
                Picker("Metadaten", selection: $settings.metadata) {
                    Text("Ohne Aufnahmeort").tag(ExportSettings.Metadata.withoutLocation)
                    Text("Alle").tag(ExportSettings.Metadata.all)
                    Text("Keine").tag(ExportSettings.Metadata.none)
                }
                Toggle("Bildtexte und Stichwörter", isOn: Binding { settings.writesCaptions ?? false } set: { settings.writesCaptions = $0 })
                    .help("Schreibt sie in die Dateien. Vorschläge können Namen erkannter Personen enthalten.")
                TextField("Wasserzeichen", text: $settings.watermark, prompt: Text("Keines"))
            }
            Section("Zusätzliche Zuschnitte") {
                ForEach(SocialCrop.allCases) { crop in
                    Toggle(crop.rawValue, isOn: Binding { settings.socialCrops.contains(crop) } set: {
                        if $0 { settings.socialCrops.insert(crop) } else { settings.socialCrops.remove(crop) }
                    })
                }
            }
            Section {
                HStack {
                    Button("Originale kopieren …") { model.copyOriginals(kept) }.help("Kopiert die unveränderten Dateien")
                    Spacer()
                    Button(kept.count == 1 ? "1 Foto exportieren …" : "\(kept.count) Fotos exportieren …") { model.export(kept, settings: settings) }
                        .buttonStyle(.borderedProminent)
                }
                .disabled(kept.isEmpty || model.isWorking)
            }
        }
        .formStyle(.grouped)
        .onAppear { settings = (try? JSONDecoder().decode(ExportSettings.self, from: stored)) ?? .init() }
        .onChange(of: settings) { stored = (try? JSONEncoder().encode(settings)) ?? Data() }
    }
}
