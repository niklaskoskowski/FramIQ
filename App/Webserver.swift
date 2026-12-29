import Engine
import Security
import SwiftUI
import UniformTypeIdentifiers

/// Web servers with `framiq.php`. They belong to this Mac, not to a project.
struct Sites {
    var list: [Site] = UserDefaults.standard.data(forKey: "sites").flatMap { try? JSONDecoder().decode([Site].self, from: $0) } ?? []
    var problems: [Site.ID: String] = [:]
    /// Servers with an older file than the one in this app.
    var outdated: Set<Site.ID> = []
    var clients: [Site.ID: SiteClient] = [:]
}

/// Keys and passwords of the web servers.
enum Keychain {
    private static let service = "io.github.niklaskoskowski.framiq.webserver"
    private static func query(_ id: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id] }

    static func keys(_ id: String) throws -> SiteKeys {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query(id).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        guard status == errSecSuccess, let data = found as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return try JSONDecoder().decode(SiteKeys.self, from: data)
    }
    static func save(_ keys: SiteKeys, _ id: String, name: String) throws {
        let data = try JSONEncoder().encode(keys)
        var status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(id).merging([kSecValueData: data, kSecAttrLabel: "\(AppInfo.name) \(name)"]) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

extension AppModel {
    func site(of share: Share) -> Site? { sites.list.first { $0.id == share.siteID } }

    /// Reads the keychain only when it is needed, because macOS may ask the user.
    func client(_ site: Site) throws -> SiteClient {
        if let known = sites.clients[site.id], known.site == site { return known }
        let client = SiteClient(site: site, keys: try Keychain.keys(site.id))
        sites.clients[site.id] = client
        return client
    }

    func save(_ site: Site, _ keys: SiteKeys) throws {
        try Keychain.save(keys, site.id, name: site.name)
        if let index = sites.list.firstIndex(where: { $0.id == site.id }) { sites.list[index] = site } else { sites.list.append(site) }
        sites.clients[site.id] = SiteClient(site: site, keys: keys)
        sites.problems[site.id] = nil
        sites.outdated.remove(site.id)
        UserDefaults.standard.set(try JSONEncoder().encode(sites.list), forKey: "sites")
    }

    func remove(_ site: Site) {
        let count = data.shares.filter { $0.siteID == site.id }.count
        alert = Alert(title: "Verbindung zu „\(site.name)“ trennen?",
                      text: (count > 0 ? "Die Galerien bleiben auf dem Webserver, du kannst sie von hier aber nicht mehr ändern oder löschen. " : "") + "Die Datei \(SiteFile.name) bleibt auf dem Server liegen.",
                      action: .init(label: "Verbindung trennen", role: .destructive) {
            Keychain.remove(site.id)
            self.sites.list.removeAll { $0.id == site.id }
            self.sites.clients[site.id] = nil
            UserDefaults.standard.set(try? JSONEncoder().encode(self.sites.list), forKey: "sites")
        })
    }

    /// Fetches what clients did. Quiet, problems only show up next to the server.
    func receiveFromSites(checks: Bool = false) async {
        guard let engine else { return }
        for site in sites.list where checks || data.shares.contains(where: { $0.siteID == site.id && $0.publishedAt != nil }) {
            do {
                let client = try client(site)
                if checks { if try await client.check() { sites.outdated.insert(site.id) } else { sites.outdated.remove(site.id) } }
                if try await engine.receive(from: client), self.engine === engine { refresh() }
                sites.problems[site.id] = nil
            } catch is CancellationError { return } catch { sites.problems[site.id] = error.localizedDescription }
        }
    }

    // MARK: Galleries

    func publish(_ share: Share) {
        guard let site = site(of: share) else { return }
        run("Galerie wird hochgeladen", total: share.photoIDs.count) { engine in
            let report = self.report(), client = try self.client(site)
            let missing = try await engine.publish(share, to: client) { report($0, share.photoIDs.count) }
            self.refresh()
            if missing > 0 { self.alert = Alert(title: missing == 1 ? "Ein Foto fehlt in der Galerie" : "\(missing) Fotos fehlen in der Galerie", text: "Ihre Originale sind gerade nicht erreichbar. Schließe die Festplatte an und klicke dann auf „Aktualisieren“.") }
        }
    }

    func removeFromSite(_ share: Share, _ site: Site) {
        Task {
            do {
                try await client(site).delete(token: share.token)
                attempt("Die Galerie konnte nicht gelöscht werden.") { try engine?.store.removeShare(share.id) }
                refresh()
            } catch {
                alert = Alert(title: "Die Galerie konnte auf dem Webserver nicht gelöscht werden.", text: error.localizedDescription + " Löschst du sie nur hier, bleiben die Fotos auf dem Server.",
                              action: .init(label: "Nur hier löschen", role: .destructive) {
                    self.attempt("Die Galerie konnte nicht gelöscht werden.") { try self.engine?.store.removeShare(share.id) }
                    self.refresh()
                })
            }
        }
    }

    /// Galleries of this project that one page could show together.
    var collection: (site: Site, shares: [Share])? {
        for site in sites.list {
            let shares = data.shares.filter { $0.siteID == site.id && $0.publishedAt != nil && !$0.isExpired }
            if shares.count > 1 { return (site, shares.reversed()) }
        }
        return nil
    }

    func copyCollectionLink() {
        guard let (site, shares) = collection, let engine else { return }
        let title = engine.store.url.deletingPathExtension().lastPathComponent, project = data.info.id
        Task {
            do {
                let token = try Keychain.keys(site.id).collectionToken(project)
                try await client(site).collect(token: token, title: title, galleries: shares.map(\.token))
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(site.collectionLink(token: token), forType: .string)
            } catch { show("Der gemeinsame Link konnte nicht erstellt werden.", error) }
        }
    }

    // MARK: Projects

    func storeProject(on site: Site) {
        run("Projektdatei wird hochgeladen") { engine in try await engine.store(on: self.client(site)) }
    }

    /// Always a new project, so nothing on this Mac is overwritten.
    func restore(_ stored: SiteClient.StoredProject) {
        attempt("Das Projekt konnte nicht geöffnet werden.") {
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(AppInfo.fileExtension)")
            defer { try? FileManager.default.removeItem(at: file) }
            try stored.contents.write(to: file)
            try restoreProject(from: file, name: "\(stored.name) \(stored.savedAt.formatted(.iso8601.year().month().day()))")
        }
    }
}

// MARK: - Interface

struct SiteSection: View {
    private enum Sheet: Identifiable {
        case connect(Site?), projects(Site), transfer(Site)
        var id: String { switch self { case .connect(let site): "connect \(site?.id ?? "")"; case .projects(let site): "projects \(site.id)"; case .transfer(let site): "transfer \(site.id)" } }
    }
    @Environment(AppModel.self) private var model
    @State private var sheet: Sheet?

    var body: some View {
        Section {
            ForEach(model.sites.list) { site in
                LabeledContent {
                    Menu("Anderer Mac") {
                        Button("Projekt auf dem Server sichern") { model.storeProject(on: site) }.disabled(model.isBlocked)
                        Button("Projekt vom Server öffnen …") { sheet = .projects(site) }
                        Divider()
                        Button("Verbindung sichern …") { sheet = .transfer(site) }
                    }
                    .fixedSize().help("Auf einem anderen Mac weiterarbeiten. Auswahl und Bearbeitung liegen verschlüsselt auf dem Webserver, Fotos und Gesichtsdaten bleiben hier.")
                    Button(model.sites.outdated.contains(site.id) ? "Ersetzen …" : "Ändern …") { sheet = .connect(site) }
                    Button("Verbindung trennen …", systemImage: "trash") { model.remove(site) }.labelStyle(.iconOnly).help("Verbindung trennen")
                } label: {
                    Text(site.name)
                    if let problem = model.sites.problems[site.id] { Label(problem, systemImage: "exclamationmark.triangle") }
                    else if model.sites.outdated.contains(site.id) { Label("Auf dem Server liegt eine ältere \(SiteFile.name)", systemImage: "exclamationmark.triangle") }
                }
            }
            HStack {
                Spacer()
                Button("Webserver verbinden …") { sheet = .connect(nil) }
            }
        } header: { Text("Webserver") }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .connect(let site): SiteSheet(existing: site)
            case .projects(let site): StoredProjectsSheet(site: site)
            case .transfer(let site): TransferSheet(site: site)
            }
        }
    }
}

/// Puts `framiq.php` onto a server and checks it.
struct SiteSheet: View {
    private enum Way: Hashable { case ftps, sftp, own }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let existing: Site?
    @State private var address: String
    @State private var way: Way
    @State private var host: String
    @State private var user: String
    @State private var folder: String
    @State private var password = ""
    @State private var problem: String?
    /// Someone else's file is there already, with galleries that would no longer open.
    @State private var isForeign = false
    @State private var work: Task<Void, Never>?
    /// The same for a file that is saved first and checked later.
    @State private var draft: (site: Site, keys: SiteKeys)?
    @State private var opened: Data?

    init(existing: Site? = nil) {
        self.existing = existing
        let access = existing?.access
        _address = State(initialValue: existing?.name ?? "")
        _way = State(initialValue: access.map { $0.kind == .sftp ? .sftp : .ftps } ?? (existing == nil ? .ftps : .own))
        _host = State(initialValue: access?.host ?? "")
        _user = State(initialValue: access?.user ?? "")
        _folder = State(initialValue: access?.folder ?? "")
    }

    private var url: URL? { Site.address(from: address) }
    private var suggestedFolder: String { url.map { $0.deletingLastPathComponent().path().split(separator: "/").joined(separator: "/") } ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if opened != nil {
                    Section { SecureField("Passwort der Datei", text: $password) }
                } else {
                    Section {
                        TextField("Adresse", text: $address, prompt: Text("www.example.com/fotos"))
                            .help("Unter dieser Adresse finden Kunden später ihre Galerien. Der Ordner wird angelegt, wenn es ihn noch nicht gibt.")
                        Picker("Hochladen", selection: $way) {
                            Text("Per FTPS").tag(Way.ftps)
                            Text("Per SFTP").tag(Way.sftp)
                            Text("Selbst").tag(Way.own)
                        }
                        .pickerStyle(.segmented)
                        .help("\(AppInfo.name) legt eine einzelne Datei auf deinen Webserver. Er braucht PHP 8.1 oder neuer, aber keine Datenbank.")
                    }
                    Section {
                        if way == .own {
                            LabeledContent(SiteFile.name) { Button("Datei sichern …") { saveFile() }.disabled(url == nil) }
                                .help("Lege die Datei in den Ordner, der zu der Adresse gehört, und klicke dann auf „Verbinden“.")
                        } else {
                            TextField("Server", text: $host, prompt: Text(url?.host() ?? "ftp.example.com")).help("Den Namen findest du bei deinem Anbieter unter FTP oder SSH.")
                            TextField("Benutzername", text: $user)
                            SecureField("Passwort", text: $password, prompt: Text(existing?.access == nil ? "" : "Unverändert")).help("Liegt im Schlüsselbund dieses Macs.")
                            TextField("Ordner auf dem Server", text: $folder, prompt: Text(suggestedFolder))
                                .help("Der Ordner, den die Adresse zeigt. Bei manchen Anbietern liegt davor noch einer, zum Beispiel „httpdocs“ oder „html“.")
                        }
                    }
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true) }
            }
            .formStyle(.grouped).disabled(work != nil)
            HStack {
                if existing == nil, opened == nil { Button("Verbindung öffnen …") { openFile() }.disabled(work != nil).help("Übernimmt eine Verbindung, die du auf einem anderen Mac gesichert hast.") }
                Spacer()
                if work != nil { ProgressView().controlSize(.small) }
                Button("Abbrechen", role: .cancel) { work?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(isForeign ? "Trotzdem ersetzen" : "Verbinden") { start() }.keyboardShortcut(.defaultAction).disabled(work != nil || !isComplete)
            }
            .padding(20)
        }
        .frame(width: 500, height: 440)
        .onChange(of: address) { (isForeign, problem) = (false, nil) }
    }

    private var isComplete: Bool {
        if opened != nil { return !password.isEmpty }
        return url != nil && (way == .own ? existing != nil || draft != nil : !user.isEmpty && (!password.isEmpty || existing?.access != nil))
    }

    /// The keys stay the same for a server that is already connected.
    private func prepared() throws -> (site: Site, keys: SiteKeys) {
        guard let url else { throw SiteError.missing }
        var result: (site: Site, keys: SiteKeys)
        if let existing { result = (existing, try Keychain.keys(existing.id)) } else if let draft { result = draft } else { result = (Site(address: url), SiteKeys()) }
        result.site.address = url
        if way == .own { (result.site.access, result.keys.password) = (nil, "") } else {
            let host = host.trimmingCharacters(in: .whitespaces), folder = folder.trimmingCharacters(in: .whitespaces)
            result.site.access = Site.Access(kind: way == .sftp ? .sftp : .ftps, host: host.isEmpty ? url.host() ?? "" : host, user: user.trimmingCharacters(in: .whitespaces), folder: folder.isEmpty ? suggestedFolder : folder)
            if !password.isEmpty { result.keys.password = password }
        }
        return result
    }

    private func start() {
        problem = nil
        work = Task {
            defer { work = nil }
            do {
                var connection: (site: Site, keys: SiteKeys)
                if let opened {
                    connection = try await Task.detached { [password] in try SiteTransfer.unpack(opened, password: password) }.value
                } else {
                    connection = try prepared()
                    if let access = connection.site.access {
                        if !isForeign, case .foreign = await finding(of: connection) {
                            isForeign = true
                            problem = "Dort liegt schon eine \(SiteFile.name) von einer anderen Verbindung. Ersetzt du sie, öffnen sich deren Galerien nicht mehr."
                            return
                        }
                        try await SiteInstaller.upload(SiteFile.contents(for: connection.site, keys: connection.keys), access: access, password: connection.keys.password)
                    }
                }
                let isOutdated = try await SiteClient(site: connection.site, keys: connection.keys).check()
                try Task.checkCancellation()
                try model.save(connection.site, connection.keys)
                if isOutdated { model.sites.outdated.insert(connection.site.id) }
                dismiss()
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    private enum Finding { case empty, own, foreign }
    private func finding(of connection: (site: Site, keys: SiteKeys)) async -> Finding {
        do { _ = try await SiteClient(site: connection.site, keys: connection.keys).check(); return .own } catch SiteError.foreignKey { return .foreign } catch { return .empty }
    }

    private func saveFile() {
        do {
            let connection = try prepared()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = SiteFile.name
            panel.prompt = "Datei sichern"
            guard panel.runModal() == .OK, let target = panel.url else { return }
            try SiteFile.contents(for: connection.site, keys: connection.keys).write(to: target)
            draft = connection
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { problem = error.localizedDescription }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: SiteTransfer.fileExtension) ?? .data]
        panel.prompt = "Verbindung öffnen"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do { opened = try Data(contentsOf: file); (problem, password) = (nil, "") } catch { problem = error.localizedDescription }
    }
}

private struct TransferSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let site: Site
    @State private var password = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                SecureField("Passwort für die Datei", text: $password, prompt: Text("Mindestens 10 Zeichen"))
                    .help("Die Datei enthält alles, um Galerien auf \(site.name) zu ändern. Öffne sie auf dem anderen Mac mit „Webserver verbinden …“ und „Verbindung öffnen …“.")
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Verbindung sichern …") { save() }.keyboardShortcut(.defaultAction).disabled(password.count < 10)
            }
            .padding(20)
        }
        .frame(width: 460, height: 150)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(site.name.replacing("/", with: "-")).\(SiteTransfer.fileExtension)"
        panel.prompt = "Verbindung sichern"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        dismiss()
        model.attempt("Die Verbindung konnte nicht gesichert werden.") { try SiteTransfer.pack(site, Keychain.keys(site.id), password: password).write(to: target) }
    }
}

private struct StoredProjectsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let site: Site
    @State private var projects: [SiteClient.StoredProject]?
    @State private var problem: String?
    @State private var choice: String?

    var body: some View {
        VStack(spacing: 0) {
            List(projects ?? [], selection: $choice) { project in
                LabeledContent(project.name) { Text(project.savedAt.formatted(date: .abbreviated, time: .shortened)) }
                    .contextMenu { Button("Vom Server löschen", role: .destructive) { delete(project) } }
            }
            .overlay {
                if let problem { ContentUnavailableView("Die Projekte konnten nicht geladen werden", systemImage: "exclamationmark.triangle", description: Text(problem)) }
                else if projects == nil { ProgressView() }
                else if projects?.isEmpty == true { Text("Noch kein Projekt gesichert").foregroundStyle(.secondary) }
            }
            HStack {
                if let project = projects?.first(where: { $0.id == choice }) { Button("Vom Server löschen", role: .destructive) { delete(project) } }
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Projekt öffnen …") { if let project = projects?.first(where: { $0.id == choice }) { dismiss(); model.restore(project) } }.keyboardShortcut(.defaultAction).disabled(choice == nil)
            }
            .padding(20)
        }
        .frame(width: 460, height: 340)
        .task { await load() }
    }

    private func load() async {
        do { projects = try await model.client(site).projects(); choice = projects?.first?.id } catch { problem = error.localizedDescription }
    }
    private func delete(_ project: SiteClient.StoredProject) {
        Task { do { try await model.client(site).deleteProject(project.id); await load() } catch { problem = error.localizedDescription } }
    }
}
