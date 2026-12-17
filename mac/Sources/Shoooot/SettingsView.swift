import AppKit
import ServiceManagement
import ShooootCore
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    let showEverything: HotKey
    let sendCopied: HotKey
    let pair: () -> Void

    @ViewState private var isConfirmingReset = false
    @ViewState private var problem: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Show everything") { ShortcutRecorder(hotKey: showEverything) }
                LabeledContent("Send to phone") { ShortcutRecorder(hotKey: sendCopied) }
                ForEach([showEverything, sendCopied].filter { !$0.isWorking }, id: \.shortcut.label) { hotKey in
                    Text("Something else is using \(hotKey.shortcut.label). Choose a different shortcut.")
                        .font(.callout).foregroundStyle(Color.signal)
                }
                LoginToggle()
            }
            Section("Phones") {
                if model.phones.isEmpty {
                    Text("No phones paired yet").foregroundStyle(.secondary)
                }
                ForEach(model.phones, id: \.self) { Label($0, systemImage: "smartphone") }
                HStack {
                    Button("Pair a Phone…", action: pair)
                    Spacer()
                    if model.isPaired { Button("Reset Pairing…", role: .destructive) { isConfirmingReset = true } }
                }
            }
            Section { LabeledContent("Away from your Wi-Fi") { Text(awayStatus).foregroundStyle(.secondary) } }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Color.signal)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Reset pairing?", isPresented: $isConfirmingReset) {
            Button("Reset Pairing", role: .destructive, action: reset)
        } message: {
            Text("Your phones will be disconnected, and everything they sent will be deleted from this Mac.")
        }
    }

    private var awayStatus: String {
        if model.engine?.isReachableFromAfar == true { return "Ready" }
        return switch model.engine?.status {
        case .online where model.engine?.hasRelay == true: "Ready"
        case .offline(let reason): reason
        default: "Connecting"
        }
    }

    private func reset() {
        do {
            try model.resetPairing()
            problem = nil
        } catch {
            problem = "Pairing wasn't reset: \(error.localizedDescription)"
        }
    }
}

private struct ShortcutRecorder: View {
    let hotKey: HotKey
    @ViewState private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? hotKey.shortcut.label : "Type a shortcut") { monitor == nil ? record() : stop() }
            .onDisappear(perform: stop)
    }

    private func record() {
        hotKey.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                if event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                    stop()
                } else if let shortcut = Shortcut(event) {
                    hotKey.change(to: shortcut)
                    stop()
                }
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hotKey.resume()
    }
}

struct LoginToggle: View {
    @ViewState private var isOn = SMAppService.mainApp.status == .enabled
    @ViewState private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Open at login", isOn: $isOn).onChange(of: isOn) { _, wanted in set(wanted) }
            if let problem { Text(problem).font(.callout).foregroundStyle(Color.signal) }
        }
    }

    private func set(_ wanted: Bool) {
        guard wanted != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            problem = nil
        } catch {
            isOn = !wanted
            problem = "macOS didn't allow that: \(error.localizedDescription)"
        }
    }
}
