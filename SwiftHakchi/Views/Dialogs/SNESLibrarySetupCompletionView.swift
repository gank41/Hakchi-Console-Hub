import SwiftUI
import AppKit

struct SNESLibrarySetupCompletionView: View {
    @StateObject private var flow: SNESLibrarySetupCompletionFlow
    @Binding private var busy: Bool
    @State private var ready = false
    @State private var showPlayerSetup = false
    private let app: AppState
    private let record: SNESReviewedInstallationRecord
    private let stage: SNESMenuSetupStageContext
    private let upgrade: SNESFirmwareJournal.Prepared
    private let onNormalBootProblem: () -> Void

    init?(app: AppState, record: SNESReviewedInstallationRecord, stage: SNESMenuSetupStageContext,
          upgrade: SNESFirmwareJournal.Prepared, busy: Binding<Bool>, onNormalBootProblem: @escaping () -> Void) {
        guard let parent = stage.parent, let flow = try? SNESLibrarySetupCompletionFlow(stage: stage, upgrade: upgrade, capture: { update in
            try await app.captureSNESReviewedOriginalGames(update, after: record.check, menu: parent, ready: true)
        }) else { return nil }
        _flow = StateObject(wrappedValue: flow); _busy = busy
        self.app = app; self.record = record; self.stage = stage; self.upgrade = upgrade
        self.onNormalBootProblem = onNormalBootProblem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch flow.phase {
            case .ready:
                Text("The app needs to read the included game list before it can review your library. This does not change games or saves.")
                Toggle("The SNES is on its game-selection menu, with no game running", isOn: $ready).disabled(busy)
                Button("Check Included Games") {
                    guard !busy, ready else { return }; busy = true
                    Task { defer { busy = false }; await flow.capture(ready: true) }
                }.disabled(busy || !ready)
            case .checking:
                HStack { ProgressView().controlSize(.small); Text("Checking included games…") }
                Text("Keep power and USB connected.").foregroundStyle(.secondary)
            case .complete:
                Label("Included games checked", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text(stage.stage == .compatibilityPlayer ? "Open Sync Games and choose the Hakchi player for games that need it. Save from inside the game, then return to the console menu with RESET." : "Open Sync Games to choose the games for your SNES.").foregroundStyle(.secondary)
                if let catalog = flow.catalog { Button("Show Saved Game List in Finder") { NSWorkspace.shared.activateFileViewerSelecting([catalog]) } }
            case .failed:
                Label("Included-game check stopped", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("The SNES was not changed. Keep its backups and check the details before continuing.")
                if let error = flow.error { DisclosureGroup("Details") { Text(error).textSelection(.enabled) } }
            }
            if stage.stage == .gameFolders || stage.playerUpdateAvailable, flow.phase == .complete || flow.phase == .ready {
                DisclosureGroup(stage.playerUpdateAvailable ? "Update the compatibility player" : "Optional compatibility player", isExpanded: $showPlayerSetup) {
                    Text(stage.playerUpdateAvailable ? "This update is designed to shorten the wait after RESET. It can also recover some interrupted saves when you reopen the game. Your games stay in place. The app will try the update temporarily before asking you to install it." : "Use this player for games that have trouble with the built-in player. It supports in-game saves. Games from other regions are experimental. The app will check a temporary startup before asking you to install the update.")
                        .fixedSize(horizontal: false, vertical: true)
                    if showPlayerSetup, let nextStage = try? SNESMenuSetupStageContext(stage: .compatibilityPlayer, parent: upgrade),
                       let next = SNESMenuPreparationView(app: app, record: record, busy: $busy, onNormalBootProblem: onNormalBootProblem, stage: nextStage) {
                        AnyView(next)
                    }
                }
            }
        }
    }
}
