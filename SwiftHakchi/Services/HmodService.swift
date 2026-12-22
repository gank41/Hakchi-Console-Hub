import Foundation

/// Manages hmod installation/uninstallation on the console
actor HmodService {
    private let ssh: any ConsoleShell

    init(ssh: SSHService) {
        self.ssh = ssh
    }
    init(shell: any ConsoleShell) {
        self.ssh = shell
    }

    /// Get list of installed hmods
    func installedHmods() async throws -> [String] {
        let result = try await ssh.executeChecked("hakchi pack_list")
        return result.output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Transfer an hmod file to the console
    func transferHmod(data: Data, name: String) async throws {
        _ = try await ssh.execute("mkdir -p /hakchi/transfer", timeout: 30000)
        try await ssh.upload(data: data, to: "/hakchi/transfer/\(name)", timeout: 60000)
    }

    /// Transfer a tar of hmods to the console
    func transferHmods(tarData: Data) async throws {
        _ = try await ssh.execute("mkdir -p /hakchi/transfer", timeout: 30000)
        try await ssh.uploadTar(data: tarData, to: "/hakchi/transfer", extraArgs: "", timeout: 120000)
    }

    /// Install transferred hmods
    func installTransferred() async throws {
        let result = try await ssh.execute("hakchi pack_install", timeout: 30000)
        guard result.succeeded else {
            throw SSHError.commandFailed(command: "hakchi pack_install",
                                         exitCode: result.exitCode,
                                         stderr: result.stderr)
        }
    }

    /// Uninstall specific hmods
    func uninstallHmods(_ names: [String]) async throws {
        for name in names {
            _ = try await ssh.execute("hakchi pack_uninstall \(name)", timeout: 30000)
        }
    }
}
