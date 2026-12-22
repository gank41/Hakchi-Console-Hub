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
    @State private var result: URL?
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
                if let result {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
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
            Text("Save a copy of your console data").font(.headline)
            Text("First-generation Mini only. This preview starts a temporary reader and copies your data to the Mac. It leaves the startup software alone. Console setup is still in testing. Installing Hakchi and restoring this copy require further work.")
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
        result = nil
        error = false
        ready = false
        progress.update("")
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> (URL, String)) {
        guard !busy else { return }
        clear()
        busy = true
        progress.update("Getting ready…")
        Task { @MainActor in
            defer { busy = false }
            do {
                let (folder, message) = try await operation()
                result = folder
                progress.update(message)
            } catch let failure {
                error = true
                progress.update("Stopped. " + failure.localizedDescription)
            }
        }
    }

    private func startBackup() {
        guard ready else { return }
        let reporter = progress
        perform {
            let folder: URL
            do {
                folder = try await app.backUpGenesis { message in await reporter.update(message) }
            } catch {
                let reason = (error as? RecoveryProbeError)?.errorDescription ?? "Check your USB data cable and the free space in your backup folder."
                throw RecoveryProbeError.refused(reason + " Turn the Sega off. Unplug USB for 10 seconds and reconnect with RESET released to start normally.")
            }
            return (folder, "Backup verified. Turn the Sega off, unplug USB for 10 seconds and reconnect with RESET released. Turn it on normally.")
        }
    }

    private func verifyBackup() {
        guard let folder = choose("Choose a Genesis Mini Data folder containing your backup.", prompt: "Check Backup") else { return }
        perform {
            _ = try await Task.detached(priority: .utility) { try GenesisBackup.verify(folder) }.value
            return (folder, "The saved file matches its backup record. No console was needed.")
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
            return (copy.folder, status + old + " Eject a USB drive in Finder before unplugging it.")
        }
    }
}
