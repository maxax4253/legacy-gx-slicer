import GXSlicerCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct LegacyGXSlicerApp: App {
    @State private var state: AppState = {
        SettingsMigration.run()
        return AppState()
    }()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage("appearance") private var appearance: Appearance = .system

    var body: some Scene {
        Window("Legacy GX Slicer", id: "main") {
            ContentView()
                .environment(state)
                .frame(minWidth: 900, minHeight: 620)
                .preferredColorScheme(appearance.scheme)
                .onAppear {
                    guard !AppDelegate.isDuplicate else { return }
                    delegate.state = state
                    state.watchPrinter()
                }
                .onChange(of: appearance, initial: true) { _, a in a.applyToApp() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Legacy GX Slicer") { AboutPanel.show() }
            }
            CommandGroup(replacing: .help) {
                Link("CuraEngine Source Code", destination: AboutPanel.curaSource)
                Link("CuraEngine Licence (AGPL-3.0)", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
                Divider()
                Button("Third-Party Licences") { AboutPanel.showLicences() }
                Divider()
                Button("Show Printer Log") {
                    if let url = PrinterLog.file { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Model…") { state.showFileImporter = true }
                    .keyboardShortcut("o")
                Button("Clear Bed") { state.clearBed() }
                    .keyboardShortcut(.delete, modifiers: [.command, .option])
                    .disabled(state.models.isEmpty)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Slice") { state.startSlice() }
                    .keyboardShortcut("r")
                    .disabled(!state.canSlice)
                Button("Print…") { state.printCurrentSlice() }
                    .keyboardShortcut("p")
                    .disabled(state.currentSlice == nil)
                Button("Print History…") { state.showHistory = true }
                    .keyboardShortcut("y")
                Button("Print .gx File…") { state.choosePrintFile() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                Button("Save .gx…") { state.saveGX() }
                    .keyboardShortcut("s")
                    .disabled(state.currentSlice == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { state.undo() }
                    .keyboardShortcut("z")
                    .disabled(!state.canUndo)
                Button("Redo") { state.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!state.canRedo)
            }
            CommandGroup(after: .pasteboard) {
                Button("Remove Model") { state.removeModel() }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(state.model == nil)
            }
            CommandMenu("Model") {
                Button("Duplicate") { state.duplicateModel() }
                    .keyboardShortcut("d")
                    .disabled(state.model == nil)
                Button("Arrange All") { state.arrangeAll() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(state.models.isEmpty)
                Divider()
                Button("Lay Flat") { state.layFlatAutomatically() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(state.model == nil)
                Button("Pick Face to Lay Flat") {
                    state.tool = .rotate; state.panelOpen = true; state.pickingFlatFace = true
                }
                .disabled(state.model == nil)
                Divider()
                Button("Cut…") { state.select(.cut); state.panelOpen = true }
                    .disabled(state.model == nil)
                Button("Repair Mesh") { state.repairModel() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(state.model == nil)
                Divider()
                Button("Centre on Bed") { state.edit { $0.centreOnBed() } }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Drop to Bed") { state.edit { $0.dropToBed() } }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
                Button("Reset Rotation") { state.edit { $0.resetRotation() } }
                Button("Reset Scale") { state.edit { $0.setScale([1, 1, 1]) } }
            }
            // Added to the system View menu rather than a second "View" menu.
            CommandGroup(before: .sidebar) {
                Button(state.isPreviewing ? "Hide Layer Preview" : "Show Layer Preview") { state.togglePreview() }
                    .keyboardShortcut("l")
                    .disabled(state.currentSlice == nil)
                Divider()
                ForEach(CameraPreset.allCases) { preset in
                    Button(preset.title) { state.camera.apply(preset) }
                        .keyboardShortcut(KeyEquivalent(preset.shortcut), modifiers: .command)
                }
                Divider()
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Divider()
            }
        }

        // While connected: progress in the menu bar, so the window can be closed during a print.
        MenuBarExtra(isInserted: Binding(get: { state.printer.canShowStatus }, set: { _ in })) {
            PrinterMenuBarContent()
                .environment(state)
        } label: {
            PrinterMenuBarLabel(state: state)
        }
        .menuBarExtraStyle(.window)
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    /// Popovers and menus follow NSApp's appearance, not SwiftUI's preferred scheme.
    @MainActor func applyToApp() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Lets Finder's "Open With" and dropping on the Dock icon hand STL files to the app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    private var termSignal: DispatchSourceSignal?

    /// "kill" and logging out send SIGTERM, which would end the app mid-conversation with the
    /// printer. Turn it into a normal quit so the conversation finishes first.
    /// Set when another copy of the app was already running: this one hands over and quits
    /// without ever talking to the printer (two copies would fight over its one control slot).
    nonisolated(unsafe) static var isDuplicate = false
    /// The process id of a copy that's quitting, so a copy opened meanwhile waits for it.
    static let quittingKey = "quittingProcess"

    func applicationWillFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        let id = Bundle.main.bundleIdentifier ?? ""
        var others: [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0.processIdentifier != me && !$0.isTerminated }
        }
        // A copy that's quitting (handing the printer back, which can take a while) isn't open:
        // wait for it to finish, then take over. Handing over to it would leave nothing open.
        let quittingPID = UserDefaults.standard.integer(forKey: AppDelegate.quittingKey)
        var waited = false
        if quittingPID != 0, others.contains(where: { Int($0.processIdentifier) == quittingPID }) {
            waited = true
            // Asked of the system directly: the running-apps list only updates between events.
            let until = Date().addingTimeInterval(45)
            while Date() < until, kill(pid_t(quittingPID), 0) == 0 { Thread.sleep(forTimeInterval: 0.2) }
        }
        if let other = others.first(where: { kill($0.processIdentifier, 0) == 0 }) {
            AppDelegate.isDuplicate = true
            other.activate()
            DispatchQueue.main.async { exit(0) }
            return
        }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            PrinterLog.use(support.appendingPathComponent("Legacy GX Slicer/printer-log.txt"))
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        PrinterLog.write("App opened (version \(version), process \(me))")
        if waited { PrinterLog.write("  (waited for the copy that was quitting)") }
        if quittingPID != 0 { UserDefaults.standard.removeObject(forKey: AppDelegate.quittingKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Not straight from this handler: it runs on the main queue, which then stays blocked
        // while quitting waits, so the "you may quit now" reply below would never arrive.
        source.setEventHandler { RunLoop.main.perform(inModes: [.common, .modalPanel]) { NSApp.terminate(nil) } }
        source.resume()
        termSignal = source
    }

    /// Closing the window quits, also during a print: the app lets go of the printer properly,
    /// and reopening it shows the print again. (Staying hidden in the menu bar meant a second
    /// copy, opened later, found the printer taken by the hidden one.)
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private var quitting = false

    /// Quitting waits (in the background, up to 20 s) for any conversation with the printer to
    /// finish and give control back: a Voxel left mid-conversation stays locked until restarted.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let state, !quitting else { return .terminateNow }
            quitting = true
            PrinterLog.write("Quitting: letting go of the printer")
            UserDefaults.standard.set(Int(ProcessInfo.processInfo.processIdentifier), forKey: AppDelegate.quittingKey)
            state.stopCamera()
            let wait = state.printer.stopForQuit()
            DispatchQueue.global().async {
                let t = Date()
                wait()
                PrinterLog.write("Quit after \(String(format: "%.1f", Date().timeIntervalSince(t))) s waiting for the printer")
                // The run loop, not the main queue: while quitting waits, AppKit runs the loop in
                // its modal mode, and the main queue may be stuck behind the call that started it.
                RunLoop.main.perform(inModes: [.common, .modalPanel]) { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { state?.shutDown() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let models = urls.filter { ModelFiles.extensions.contains($0.pathExtension.lowercased()) }
        guard !models.isEmpty else { return }
        Task { @MainActor in await state?.load(models) }
    }
}

extension UTType {
    /// STL is declared by macOS as public.standard-tesselated-geometry-format.
    static let stl = UTType("public.standard-tesselated-geometry-format") ?? UTType(filenameExtension: "stl") ?? .data
    static let obj = UTType("public.geometry-definition-format") ?? UTType(filenameExtension: "obj") ?? .data
    static let threeMF = UTType(filenameExtension: "3mf") ?? .data
    /// Everything Legacy GX Slicer can open.
    static let models: [UTType] = [.stl, .obj, .threeMF]
}

/// The standard About panel, with the notices Legacy GX Slicer owes the open-source parts it ships.
enum AboutPanel {
    static let curaSource = URL(string: "https://github.com/Ultimaker/CuraEngine/tree/5.14.1")!

    /// Opens the folder of licence texts shipped inside the app.
    @MainActor static func showLicences() {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Licenses") else { return }
        let notices = dir.appendingPathComponent("THIRD-PARTY-NOTICES.txt")
        if FileManager.default.fileExists(atPath: notices.path) {
            NSWorkspace.shared.activateFileViewerSelecting([notices])
        }
    }

    @MainActor static func show() {
        let text = """
        Slicing and printing for the Monoprice Voxel.

        Legacy GX Slicer slices with CuraEngine 5.14.1 by UltiMaker, an unmodified copy that runs as a \
        separate program. CuraEngine is free software under the GNU Affero General Public License \
        v3.0; its source code is at github.com/Ultimaker/CuraEngine (tag 5.14.1). It comes with \
        libArcus (LGPL-3.0), Clipper (Boost Software License), oneTBB (Apache-2.0) and Cura's \
        setting definitions (LGPL-3.0).

        Legacy GX Slicer is not made by or affiliated with Monoprice, Flashforge or UltiMaker.
        """
        let credits = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        if let r = text.range(of: "github.com/Ultimaker/CuraEngine") {
            credits.addAttribute(.link, value: curaSource, range: NSRange(r, in: text))
        }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
    }
}

/// The app used to be called JustPrint (bundle id app.justprint.JustPrint). Brings its saved
/// settings (printer IP, print settings, appearance…) over once, so nothing has to be re-entered.
enum SettingsMigration {
    static func run() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedFromJustPrint") else { return }
        d.set(true, forKey: "migratedFromJustPrint")
        guard let old = UserDefaults(suiteName: "app.justprint.JustPrint")?.dictionaryRepresentation() else { return }
        for (key, value) in old where !key.hasPrefix("NS") && !key.hasPrefix("Apple") && d.object(forKey: key) == nil {
            d.set(value, forKey: key)
        }
    }
}
