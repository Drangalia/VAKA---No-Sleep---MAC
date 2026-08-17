import SwiftUI
import AppKit

struct MenuContent: View {
    @ObservedObject var keeper: SleepKeeper

    private static let visudoCommand = "sudo visudo -f /etc/sudoers.d/vaka"
    private static let manualDisarm = "sudo pmset -a disablesleep 0"

    var body: some View {
        Button(check(.off) + SleepKeeper.Mode.off.title) { keeper.set(.off) }
        Button(check(.idleOnly) + SleepKeeper.Mode.idleOnly.title) { keeper.set(.idleOnly) }
        Button(check(.clamshell) + SleepKeeper.Mode.clamshell.title) { keeper.set(.clamshell) }

        Divider()

        Toggle("Auto-arm while Claude Code runs", isOn: $keeper.autoEnabled)
        if keeper.autoEnabled {
            Text("Watcher: \(keeper.watchStatus)")
        }

        Divider()

        Text("Mode: \(keeper.mode.rawValue)")
        Text("Power: \(keeper.battery.summary)")
        Text("Kernel SleepDisabled: \(kernelStateText)")
        if keeper.stateMismatch {
            Text("⚠︎ Kernel disagrees with Vaka — check Diagnostics")
        }
        if let event = keeper.lastEvent {
            Divider()
            Text(event)
        }

        Divider()

        Menu("Diagnostics") {
            Button("Test sudo access") { keeper.testSudoAccess() }
            Button("Refresh kernel state") { keeper.refreshKernelState() }
            Divider()
            Button("Copy sudoers setup command") { copy(Self.visudoCommand) }
            Button("Copy manual disarm command") { copy(Self.manualDisarm) }
            Button("Copy sudoers rule line") { copy(sudoersRule) }
        }

        Divider()

        Button("Quit Vaka") { NSApplication.shared.terminate(nil) }
    }

    private var kernelStateText: String {
        switch keeper.kernelSleepDisabled {
        case .some(true): return "1"
        case .some(false): return "0"
        case .none: return "unknown"
        }
    }

    /// Built from the running user rather than hardcoded, so the rule always
    /// names the right account.
    private var sudoersRule: String {
        "\(NSUserName()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep *"
    }

    private func check(_ mode: SleepKeeper.Mode) -> String {
        keeper.mode == mode ? "● " : "○ "
    }

    private func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
