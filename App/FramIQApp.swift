import Engine
import SwiftUI

@main
enum Launch {
    static func main() {
        KeyStore.receiveIfAsked()
        FramIQApp.main()
    }
}

struct FramIQApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .onOpenURL { model.openAny($0) }
                // Releases the project, so another Mac can open it.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.close() }
        }
        .defaultSize(width: 1360, height: 840)
        // Also when the app is started by opening a project in the Finder.
        .defaultLaunchBehavior(.presented)
        .handlesExternalEvents(matching: ["*"])
        .commands { AppCommands(model: model) }

        Settings { SettingsView().environment(model) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            if model.engine == nil { WelcomeView() } else { ProjectView() }
        }
        .dropDestination(for: URL.self) { urls, _ in model.receive(urls) }
        .task {
            model.reopenProjectAfterUpdate()
            #if !DEBUG
            await model.watchForUpdates()
            #endif
        }
        .alert(model.alert?.title ?? "", isPresented: Binding { model.alert != nil } set: { if !$0 { model.alert = nil } }, presenting: model.alert) { alert in
            if let action = alert.action {
                Button(action.label, role: action.role) { action.run() }
                Button(alert.cancelLabel, role: .cancel) {}
            }
        } message: { alert in
            if let text = alert.text { Text(text) }
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 24) {
            ContentUnavailableView {
                Label(AppInfo.name, systemImage: "photo.stack")
            } description: {
                Text("Ordner mit Fotos hierher ziehen oder ein Projekt öffnen.")
            } actions: {
                Button("Neues Projekt …") { model.createProject() }
                    .buttonStyle(.borderedProminent)
                Button("Projekt öffnen …") { model.chooseProject() }
            }
            .fixedSize(horizontal: false, vertical: true)
            if model.isUpdating { ProgressView("Update wird geladen") }
            if !model.recentProjects.isEmpty {
                List(model.recentProjects.prefix(5), id: \.self) { url in
                    Button { model.openProject(url) } label: {
                        Label(url.deletingPathExtension().lastPathComponent, systemImage: "folder")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(url.path)
                }
                .frame(width: 360, height: 170)
                .clipShape(.rect(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("learns") private var learns = true
    @AppStorage("powerMode") private var powerMode = PowerMode.auto
    @AppStorage("checksForUpdates") private var checksForUpdates = true
    @State private var isMeasuring = false
    @State private var asksForReset = false
    @State private var plan = DevicePlan.stored

    var body: some View {
        Form {
            Picker("Leistung", selection: $powerMode) {
                Text("Automatisch").tag(PowerMode.auto)
                Text("Leise").tag(PowerMode.quiet)
                Text("Maximum").tag(PowerMode.maximum)
            }
            .help("Automatisch drosselt im Akkubetrieb. Bei Hitze oder wenig Speicher drosselt jede Stufe.")
            Toggle("Automatisch nach Updates suchen", isOn: $checksForUpdates)
                .help("Fragt GitHub nach der neuesten Version. Fotos und Projekte werden nie übertragen.")
            LabeledContent("Schnellster Prozessor für die Bewertung") {
                Text(plan.fastest(for: .featurePrint)?.title ?? "Noch nicht gemessen")
            }
            Button(isMeasuring ? "Messung läuft …" : "Neu messen") {
                isMeasuring = true
                Task {
                    plan = await DevicePlan.measure()
                    plan.save()
                    isMeasuring = false
                }
            }
            .disabled(isMeasuring)
            Section("Eigener Geschmack") {
                Toggle("Aus meiner Auswahl und meinen Bearbeitungen lernen", isOn: $learns).help("Bleibt auf diesem Mac")
                LabeledContent("Auswahl") { Text(model.learned.tasteStatus).multilineTextAlignment(.trailing) }
                    .help("Eigene Gewichte werden nur benutzt, wenn sie deine Entscheidungen nachweislich besser treffen.")
                LabeledContent("Stil") { Text(model.learned.styleStatus).multilineTextAlignment(.trailing) }
                    .help("Gelernt wird aus Fotos, die du als fertig markierst.")
                HStack {
                    Button("Stil exportieren …") { model.exportStyle() }.disabled(model.learned.style.examples.isEmpty)
                    Button("Stil importieren …") { model.importStyle() }
                    Spacer()
                    Button("Gelerntes löschen …", role: .destructive) { asksForReset = true }
                        .disabled(model.learned.style.examples.isEmpty && model.learned.taste.series.isEmpty)
                }
            }
        }
        .confirmationDialog("Gelernten Geschmack und Stil löschen?", isPresented: $asksForReset) {
            Button("Gelerntes löschen", role: .destructive) { model.resetLearning() }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
