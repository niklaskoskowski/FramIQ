import CoreImage.CIFilterBuiltins
import Engine
import SwiftUI
import UniformTypeIdentifiers

/// The built-in web server. Off until the user turns it on, and off again when the project closes.
struct Sharing {
    var server: GalleryServer?
    var isOn = false
    var allowsNetwork = false
    /// Settings may change faster than the server starts.
    var task: Task<Void, Never>?
}

extension AppModel {
    /// Photos clients marked in any gallery.
    var clientChoice: Set<String> { Set(data.picks.filter(\.isLiked).map(\.photoID)) }

    var publicHost: String? {
        let text = (UserDefaults.standard.string(forKey: "publicHost") ?? "").trimmingCharacters(in: .whitespaces)
        let host = text.replacing("https://", with: "").prefix { $0 != "/" }
        return host.isEmpty ? nil : String(host)
    }

    var browserAddress: String {
        let host = sharing.allowsNetwork ? GalleryServer.localAddresses().first ?? "localhost" : "localhost"
        return "http://\(host):\(GalleryServer.Configuration().port)"
    }

    func share(isOn: Bool, allowsNetwork: Bool) {
        guard let engine else { return }
        (sharing.isOn, sharing.allowsNetwork) = (isOn, isOn && allowsNetwork)
        let server = sharing.server ?? GalleryServer(backend: ProjectGallery(engine: engine) { [weak self] _ in Task { @MainActor in self?.refresh() } })
        sharing.server = isOn ? server : nil
        let configuration = GalleryServer.Configuration(allowsNetwork: isOn && allowsNetwork, publicHost: publicHost), previous = sharing.task
        sharing.task = Task {
            await previous?.value
            guard isOn else { return await server.stop() }
            do { try await server.start(configuration) } catch {
                if self.sharing.server === server { (self.sharing.isOn, self.sharing.server) = (false, nil) }
                self.show("Der Zugriff über den Browser konnte nicht eingeschaltet werden.", error)
            }
        }
    }

    func stopSharing() { if sharing.isOn { share(isOn: false, allowsNetwork: false) } }

    func addGallery(title: String, photoIDs: [String], days: Int) {
        let share = Share(token: Secret.token(), pin: Secret.pin(), title: title, photoIDs: photoIDs, expiresAt: .now.addingTimeInterval(Double(days) * 86400))
        attempt("Die Galerie konnte nicht erstellt werden.") { try engine?.store.add(share) }
        refresh()
        if !sharing.isOn { self.share(isOn: true, allowsNetwork: false) }
    }

    func link(_ share: Share) -> String { (publicHost.map { "https://\($0)" } ?? "http://localhost:\(GalleryServer.Configuration().port)") + "/g/\(share.token)" }

    func copyInvitation(_ share: Share) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(share.title)\n\(link(share))\nPIN: \(share.pin)", forType: .string)
    }

    func removeGallery(_ share: Share) {
        alert = Alert(title: "Galerie „\(share.title)“ löschen?", text: share.isOffline ? "Die Auswahl des Kunden wird ebenfalls gelöscht." : "Der Link funktioniert dann nicht mehr. Die Auswahl des Kunden wird ebenfalls gelöscht.",
                      action: .init(label: "Galerie löschen", role: .destructive) {
            self.attempt("Die Galerie konnte nicht gelöscht werden.") { try self.engine?.store.removeShare(share.id) }
            self.refresh()
        })
    }

    func writeOfflineGallery(title: String, photoIDs: [String]) {
        guard let parent = chooseTarget("Hier sichern") else { return }
        let name = "Galerie " + title.replacing("/", with: "-").replacing(":", with: "-")
        var folder = parent.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = parent.appending(path: "\(name) \(number)"); number += 1 }
        run("Galerie wird gesichert", total: photoIDs.count) { [folder] engine in
            let report = self.report()
            _ = try await engine.writeOfflineGallery(title: title, photoIDs: photoIDs, to: folder) { report($0, photoIDs.count) }
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    func importPicks() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Wähle die Datei „Auswahl.json“, die der Kunde geschickt hat."
        panel.prompt = "Auswahl einlesen"
        guard panel.runModal() == .OK, let file = panel.url, let engine else { return }
        attempt("Die Auswahl konnte nicht eingelesen werden.") { _ = try engine.importPicks(from: file) }
        refresh()
    }

    func showClientChoice() { search = ""; searchTokens = []; filter = .picked; mode = .gallery }
}

struct SharingView: View {
    private enum Source { case kept, selection }
    @Environment(AppModel.self) private var model
    @AppStorage("publicHost") private var publicHost = ""
    @State private var title = ""
    @State private var source = Source.kept
    @State private var days = 14

    var body: some View {
        Form {
            Section("Mit dem Handy auswählen") {
                Toggle("Projekt im Browser zeigen", isOn: Binding { model.sharing.isOn } set: { model.share(isOn: $0, allowsNetwork: model.sharing.allowsNetwork) })
                    .help("Läuft nur auf diesem Mac und nur, solange das Projekt offen ist.")
                if model.sharing.isOn, let server = model.sharing.server {
                    Toggle("Geräte im selben WLAN zulassen", isOn: Binding { model.sharing.allowsNetwork } set: { model.share(isOn: true, allowsNetwork: $0) })
                        .help("Die Verbindung im WLAN ist nicht verschlüsselt. Benutze sie nur in Netzen, denen du vertraust.")
                    LabeledContent("Adresse") { if let url = URL(string: model.browserAddress) { Link(model.browserAddress, destination: url) } }
                    LabeledContent("Zugangscode") { Text(server.code).font(.title2.monospaced()).textSelection(.enabled) }
                    if model.sharing.allowsNetwork, let code = Self.qrCode(model.browserAddress) {
                        LabeledContent("Mit der Kamera öffnen") {
                            Image(decorative: code, scale: 1).interpolation(.none).resizable().frame(width: 120, height: 120).accessibilityLabel("QR-Code mit der Adresse")
                        }
                    }
                }
            }
            Section("Neue Kundengalerie") {
                TextField("Titel", text: $title, prompt: Text("Sommerfest"))
                Picker("Fotos", selection: $source) {
                    Text("Behaltene (\(model.kept.count))").tag(Source.kept)
                    if let selection = model.selection, !selection.isEmpty { Text("In der Galerie ausgewählte (\(selection.count))").tag(Source.selection) }
                }
                Picker("Link gültig", selection: $days) { ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) Tage").tag($0) } }
                TextField("Öffentliche Adresse", text: $publicHost, prompt: Text("mein-mac.example.ts.net"))
                    .help("Damit Kunden den Link öffnen können, braucht dieser Mac eine HTTPS-Adresse, zum Beispiel über Tailscale Funnel auf Port 8787. Ohne Adresse funktioniert die Galerie als Ordner.")
                    .onSubmit { if model.sharing.isOn { model.share(isOn: true, allowsNetwork: model.sharing.allowsNetwork) } }
                HStack {
                    Spacer()
                    Button("Als Ordner sichern …") { model.writeOfflineGallery(title: name, photoIDs: photoIDs) }
                        .disabled(photoIDs.isEmpty || model.isBlocked)
                        .help("Eine Galerie zum Verschicken, die ohne Internet funktioniert")
                    Button("Link erstellen") { model.addGallery(title: name, photoIDs: photoIDs, days: days); title = "" }
                        .buttonStyle(.borderedProminent)
                        .disabled(photoIDs.isEmpty || model.publicHost == nil)
                        .help(model.publicHost == nil ? "Trage zuerst eine öffentliche Adresse ein." : "Der Kunde braucht den Link und die PIN.")
                }
            }
            if !model.data.shares.isEmpty {
                Section {
                    ForEach(model.data.shares) { GalleryRow(share: $0) }
                } header: {
                    HStack {
                        Text("Kundengalerien")
                        Spacer()
                        if model.data.shares.contains(where: \.isOffline) { Button("Auswahl einlesen …") { model.importPicks() } }
                        if !model.clientChoice.isEmpty { Button("Gewählte Fotos zeigen") { model.showClientChoice() } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.selection) { if model.selection?.isEmpty ?? true { source = .kept } }
    }

    private var name: String { title.trimmingCharacters(in: .whitespaces).isEmpty ? model.engine?.store.url.deletingPathExtension().lastPathComponent ?? "Fotos" : title }
    private var photoIDs: [String] {
        guard source == .selection, let selection = model.selection else { return model.kept }
        return model.data.photos.map(\.id).filter(selection.contains)
    }

    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

private struct GalleryRow: View {
    @Environment(AppModel.self) private var model
    let share: Share

    var body: some View {
        let picks = model.data.picks.filter { $0.shareID == share.id && $0.isLiked }.count
        LabeledContent {
            if !share.isOffline {
                Button("Link und PIN kopieren") { model.copyInvitation(share) }.disabled(share.isExpired)
            }
            Button("Galerie löschen …", systemImage: "trash") { model.removeGallery(share) }.labelStyle(.iconOnly).help("Galerie löschen")
        } label: {
            Text(share.title)
            Text("\(picks) von \(share.photoIDs.count) Fotos gewählt")
            if !share.isOffline {
                if share.isExpired { Label("Abgelaufen", systemImage: "exclamationmark.triangle") }
                else if !model.sharing.isOn { Label("Nicht erreichbar, solange der Zugriff über den Browser aus ist", systemImage: "exclamationmark.triangle") }
                else { Text("Gültig bis \(share.expiresAt.formatted(date: .abbreviated, time: .omitted))") }
            }
        }
    }
}
