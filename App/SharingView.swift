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

    func addGallery(title: String, photoIDs: [String], days: Int, settings: GallerySettings, siteID: String? = nil) {
        let share = Share(token: Secret.token(), pin: Secret.pin(besides: [settings.guestPIN]), title: title, photoIDs: photoIDs, expiresAt: .now.addingTimeInterval(Double(days) * 86400), settings: settings, siteID: siteID)
        attempt("Die Galerie konnte nicht erstellt werden.") { try engine?.store.add(share) }
        refresh()
        if siteID != nil { return publish(share) }
        if !sharing.isOn { self.share(isOn: true, allowsNetwork: false) }
    }

    func update(_ share: Share) {
        var share = share
        // Until the web server has the change.
        share.publishedAt = nil
        attempt("Die Galerie konnte nicht geändert werden.") { try engine?.store.update(share) }
        refresh()
        publish(share)
    }

    func link(_ share: Share) -> String { site(of: share)?.link(token: share.token) ?? (publicHost.map { "https://\($0)" } ?? "http://localhost:\(GalleryServer.Configuration().port)") + "/g/\(share.token)" }

    func copyInvitation(_ share: Share, for role: GalleryRole = .client) {
        let isEnglish = share.settings.language == .english
        var lines = [share.title, link(share), "PIN: \(role == .guest ? share.settings.guestPIN ?? "" : share.pin)"]
        if share.mayDownload(role), let pin = share.settings.downloadPIN { lines.append("\(isEnglish ? "Download PIN" : "PIN für Downloads"): \(pin)") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    func removeGallery(_ share: Share) {
        let site = site(of: share)
        alert = Alert(title: "Galerie „\(share.title)“ löschen?", text: share.isOffline ? "Die Auswahl des Kunden wird ebenfalls gelöscht." : "Der Link funktioniert dann nicht mehr. Die Auswahl des Kunden wird ebenfalls gelöscht.",
                      action: .init(label: "Galerie löschen", role: .destructive) {
            if let site { return self.removeFromSite(share, site) }
            self.attempt("Die Galerie konnte nicht gelöscht werden.") { try self.engine?.store.removeShare(share.id) }
            self.refresh()
        })
    }

    func writeOfflineGallery(title: String, photoIDs: [String], settings: GallerySettings) {
        guard let parent = chooseTarget("Hier sichern") else { return }
        let name = "Galerie " + title.replacing("/", with: "-").replacing(":", with: "-")
        var folder = parent.appending(path: name), number = 2
        while FileManager.default.fileExists(atPath: folder.path) { folder = parent.appending(path: "\(name) \(number)"); number += 1 }
        run("Galerie wird gesichert", total: photoIDs.count) { [folder] engine in
            let report = self.report()
            _ = try await engine.writeOfflineGallery(title: title, photoIDs: photoIDs, settings: settings, to: folder) { report($0, photoIDs.count) }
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
    @Environment(AppModel.self) private var model
    @State private var isCreating = false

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
            Section {
                ForEach(model.data.shares) { GalleryRow(share: $0) }
                HStack {
                    if model.data.shares.contains(where: \.isOffline) { Button("Auswahl einlesen …") { model.importPicks() } }
                    if !model.clientChoice.isEmpty { Button("Gewählte Fotos zeigen") { model.showClientChoice() } }
                    if model.collection != nil {
                        Button("Gemeinsamen Link kopieren") { model.copyCollectionLink() }
                            .help("Führt zu einer Seite mit allen Galerien dieses Projekts auf dem Webserver. Jede Galerie behält ihre PIN. Klicke nach einer neuen Galerie noch einmal darauf.")
                    }
                    Spacer()
                    Button("Neue Kundengalerie …") { isCreating = true }.buttonStyle(.borderedProminent)
                        .disabled(model.kept.isEmpty && model.selection?.isEmpty ?? true)
                        .help(model.kept.isEmpty ? "Behalte zuerst Fotos in der Auswahl." : "")
                }
            } header: { Text("Kundengalerien") }
            SiteSection()
        }
        .formStyle(.grouped)
        .task {
            await model.receiveFromSites(checks: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await model.receiveFromSites()
            }
        }
        .sheet(isPresented: $isCreating) { GallerySheet() }
    }

    private static func qrCode(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

private struct GalleryRow: View {
    @Environment(AppModel.self) private var model
    @State private var isEditing = false
    let share: Share

    var body: some View {
        let picks = model.data.picks.filter { $0.shareID == share.id && $0.isLiked }.count, activity = model.data.activity[share.id]
        // On a web server that is not connected any more, only the entry here can go.
        let isLost = share.siteID != nil && model.site(of: share) == nil, isUnfinished = share.siteID != nil && share.publishedAt == nil
        LabeledContent {
            if !share.isOffline, !isLost {
                if share.settings.guestPIN == nil { Button("Link und PIN kopieren") { model.copyInvitation(share) }.disabled(share.isExpired || isUnfinished) } else {
                    Menu("Link und PIN kopieren") {
                        Button("Für den Kunden") { model.copyInvitation(share) }
                        Button("Für Gäste") { model.copyInvitation(share, for: .guest) }
                    }
                    .fixedSize().disabled(share.isExpired || isUnfinished)
                }
                if share.siteID != nil {
                    Button(isUnfinished ? "Hochladen" : "Aktualisieren") { model.publish(share) }.disabled(model.isBlocked)
                        .help(isUnfinished ? "Setzt das Hochladen fort." : "Lädt Fotos noch einmal hoch, die du seitdem bearbeitet hast.")
                }
                Button("Ändern …") { isEditing = true }.disabled(share.siteID != nil && model.isBlocked)
            }
            Button("Galerie löschen …", systemImage: "trash") { model.removeGallery(share) }.labelStyle(.iconOnly).help("Galerie löschen").disabled(share.siteID != nil && model.isBlocked)
        } label: {
            Text(share.title)
            VStack(alignment: .leading, spacing: 2) {
                let downloads = activity?.downloaded.count ?? 0
                Text("\(picks) von \(share.photoIDs.count) Fotos gewählt" + (downloads > 0 ? ", \(downloads) heruntergeladen" : ""))
                if let activity, let last = activity.lastVisit {
                    Text("\(activity.visits == 1 ? "1 Besuch" : "\(activity.visits) Besuche"), zuletzt \(last.formatted(date: .abbreviated, time: .shortened))")
                }
                if !share.isOffline, !share.isExpired, share.siteID != nil || model.sharing.isOn { Text("Gültig bis \(share.expiresAt.formatted(date: .abbreviated, time: .omitted))") }
            }
            .font(.callout).foregroundStyle(.secondary)
            if !share.isOffline {
                if isLost { Label("Der Webserver ist nicht mehr verbunden", systemImage: "exclamationmark.triangle") }
                else if share.isExpired { Label("Abgelaufen", systemImage: "exclamationmark.triangle") }
                else if share.siteID != nil { if isUnfinished, !model.isWorking { Label("Noch nicht vollständig hochgeladen", systemImage: "exclamationmark.triangle") } }
                else if !model.sharing.isOn { Label("Nicht erreichbar, weil „Projekt im Browser zeigen“ aus ist", systemImage: "exclamationmark.triangle") }
            }
        }
        .sheet(isPresented: $isEditing) { GallerySheet(existing: share) }
    }
}
