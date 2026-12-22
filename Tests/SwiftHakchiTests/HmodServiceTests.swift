import Foundation
import Testing
@testable import SwiftHakchi

private actor HmodInventoryShell: ConsoleShell {
    let exit: Int, output: String
    private(set) var commands: [String] = []
    init(exit: Int = 0, output: String = "") { self.exit = exit; self.output = output }
    func execute(_ command: String, timeout: Int) async throws -> SSHResult {
        commands.append(command)
        return .init(stdout: output, stderr: exit == 0 ? "" : "error", stdoutData: Data(output.utf8), exitCode: exit)
    }
    func upload(data: Data, to remotePath: String, timeout: Int) async throws { Issue.record("Inventory must not upload files") }
    func uploadTar(data: Data, to directory: String, extraArgs: String, timeout: Int) async throws { Issue.record("Inventory must not upload files") }
}

struct HmodServiceTests {
    @Test func installedModulesUseHakchiInventoryWithoutWriting() async throws {
        let shell = HmodInventoryShell(output: "retroarch\r\nsnes9x2010\n\n")
        let service = HmodService(shell: shell)
        #expect(try await service.installedHmods() == ["retroarch", "snes9x2010"])
        #expect(await shell.commands == ["hakchi pack_list"])
    }
    @Test func inventoryFailureIsNotReportedAsAnEmptyModuleList() async {
        let shell = HmodInventoryShell(exit: 1)
        let service = HmodService(shell: shell)
        await #expect(throws: SSHError.self) { try await service.installedHmods() }
    }
}
