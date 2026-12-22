import SwiftUI
import AppKit

@MainActor
private final class SegaProgress: ObservableObject {
    @Published var message = ""
    func update(_ text: String) { message = text }
}

struct GenesisSetupView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var progress = SegaProgress()
    @State private var ready = false
    @State private var busy = false
    @State private var error = false
    @State private var results = [URL]()
    @State private var selection: GenesisBackup.Selection = .data
    @State private var region: GenesisRegion = .usa
    @State var usb: Bool

    private var games: [Game] { GenesisUSBMenu.selected(app.gameManager.games) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Genesis / Mega Drive Mini", systemImage: "gamecontroller").font(.title2.bold())
            Picker("Task", selection: $usb) {
                Text("Set Up & Back Up").tag(false)
                Text("Sync to USB Drive").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(busy)
            .onChange(of: usb) { _, _ in clear() }
            Group {
                if usb { sync } else { backup }
            }.disabled(busy)
            Divider()
            if busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress.message).bold()
                }
                Text("Keep the app open and leave USB connected until this finishes.").foregroundStyle(.secondary)
            } else if !progress.message.isEmpty {
                Label(progress.message, systemImage: error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(error ? Color.red : Color.green).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !results.isEmpty {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(results) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
        }
        .padding(24).frame(width: 570).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(busy)
    }

    private var backup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What would you like to save on your Mac?").font(.headline)
            Picker("Back up", selection: $selection) {
                Text("Console data").tag(GenesisBackup.Selection.data)
                Text("Startup software").tag(GenesisBackup.Selection.startup)
                Text("Both").tag(GenesisBackup.Selection.both)
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: selection) { _, _ in clear() }
            Text("First-generation Mini only. Choose Console data for the part where the Mini keeps saves and settings. Startup software copies the part that starts your Mini. Choose Both for two separate copies.")
            Text("This copies files to your Mac without changing your Sega. It does not make a full factory backup.").foregroundStyle(.secondary)
            Text("1. Disconnect other consoles. Turn the Sega off and unplug its USB cable for 10 seconds.")
            Text("2. Slide power ON while unplugged. Hold RESET and reconnect it to the Mac with a USB data cable.")
            Text("3. Wait five seconds, then release RESET. The TV should stay blank. The red light may stay on.")
            Toggle("Only my first-generation Sega Mini is connected and the TV is blank.", isOn: $ready)
            HStack {
                Button("Check & Back Up") { startBackup() }.buttonStyle(.borderedProminent).disabled(!ready)
                Button("Check a Saved Backup…") { verifyBackup() }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var sync: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(games.count) added games selected").font(.headline)
            Text("This preview makes a separate game menu for a Sega Mini that already has Hakchi and USB support. A new, unmodified Mini cannot use this menu yet.")
            Picker("Console region", selection: $region) {
                ForEach(GenesisRegion.allCases, id: \.self) { Text($0.name).tag($0) }
            }.onChange(of: region) { _, _ in clear() }
            if games.isEmpty {
                Text("Close this window and select the games you want to add in your Mac library.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(games) { game in Text(game.name) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 100)
                if GenesisLauncherReadiness.optionalEmulatorCount(games) > 0 {
                    Text("Some games need RetroArch and Genesis Plus GX on your Sega.").foregroundStyle(.orange)
                }
            }
            Text("Select the USB drive itself or an empty folder on your Mac. Only these games will appear on this region’s USB menu. A previous Hub menu moves to a separate folder. Existing console games and saves stay in place.")
            Button("Choose Drive or Folder…") { export() }.buttonStyle(.borderedProminent).disabled(games.isEmpty)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func choose(_ title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = usb
        panel.message = title
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func clear() {
        results = []
        error = false
        ready = false
        progress.update("")
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> ([URL], String)) {
        guard !busy else { return }
        clear()
        busy = true
        progress.update("Getting ready…")
        Task { @MainActor in
            defer { busy = false }
            do {
                let (folders, message) = try await operation()
                results = folders
                progress.update(message)
            } catch let failure {
                error = true
                progress.update("Stopped. " + failure.localizedDescription)
            }
        }
    }

    private func startBackup() {
        guard ready else { return }
        let reporter = progress, choice = selection
        perform {
            let restart = " Turn the Sega off, unplug USB for 10 seconds and reconnect with RESET released. Turn it on normally."
            do {
                let folders = try await app.backUpGenesis(selection: choice) { message in await reporter.update(message) }
                return (folders, (folders.count == 2 ? "Both backups verified." : "Backup verified.") + restart)
            } catch let partial as GenesisBackup.PartialBackup {
                results = [partial.dataFolder]
                throw RecoveryProbeError.refused(partial.localizedDescription + restart)
            } catch {
                let reason = (error as? RecoveryProbeError)?.errorDescription ?? "Check your USB data cable and the free space in your backup folder."
                throw RecoveryProbeError.refused(reason + restart)
            }
        }
    }

    private func verifyBackup() {
        guard let folder = choose("Choose a Genesis Mini Data or Genesis Mini Startup folder.", prompt: "Check Backup") else { return }
        perform {
            let receipt = try await Task.detached(priority: .utility) { try GenesisBackup.verify(folder) }.value
            let title = receipt.format == GenesisBackup.Part.startup.rawValue ? "Startup software" : "Console data"
            return ([folder], title + " verified. This file matches its backup record. No console was needed.")
        }
    }

    private func export() {
        guard let folder = choose("Select the drive or folder for the \(region.name) game menu.", prompt: "Copy Games") else { return }
        let selected = games, destination = region, reporter = progress
        perform {
            let copy = try await GenesisUSBMenu.sync(games: selected, root: folder, region: destination) { number, total in
                await reporter.update(number == 0 ? "Checking your game files…" : "Copying game \(number) of \(total)")
            }
            let status = copy.unchanged ? "This menu is already up to date." : "Copied and verified \(selected.count) games."
            let old = copy.previous == nil ? "" : " Your previous menu is saved at the top of the drive or folder."
            return ([copy.folder], status + old + " Eject a USB drive in Finder before unplugging it.")
        }
    }
}
