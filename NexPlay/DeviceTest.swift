import SwiftUI

// 9.12.0: one tap on the iPhone runs everything Claude needs to know about JIT and Windows games, then hands
// over one ZIP: the self-test, a JIT attempt (pairing, LocalDevVPN, helper, debugger, test page), the Windows
// engine's state and every log. Settings › Diagnostics, first card.

@MainActor
final class DeviceTestModel: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var step = ""
    @Published private(set) var results: [SelfTestResult] = []
    @Published var zip: URL?

    func run() {
        guard !running else { return }
        running = true
        results = []
        zip = nil
        Task { @MainActor in
            AppLog.log("device test: started")
            step = "Running the self-test…"
            var all = await SelfTest.run()
            results = all

            step = "Turning on JIT (this can take up to two minutes)…"
            all.append(await jitStep())
            results = all

            step = "Checking the Windows engine…"
            all.append(windowsStep())
            results = all

            step = "Packing the logs…"
            let items = all
            do {
                zip = try await Task.detached(priority: .userInitiated) { try SelfTest.exportLogsZIP(selfTest: items) }.value
            } catch {
                all.append(SelfTestResult(title: "Logs ZIP", ok: false, detail: error.localizedDescription))
                results = all
            }
            AppLog.log("device test: finished, \(all.filter { $0.ok == false }.count) problem(s)")
            step = ""
            running = false
        }
    }

    private func jitStep() async -> SelfTestResult {
        let jit = JITManager.shared
        if jit.isActive {
            return SelfTestResult(title: "JIT", ok: true, detail: "Already on in this session.")
        }
        if let reason = JITHelperHost.unavailableReason {
            return SelfTestResult(title: "JIT", ok: false, detail: reason)
        }
        let once = AnswerOnce()
        let worked: Bool = await withCheckedContinuation { continuation in
            once.continuation = continuation
            jit.enable { ok in once.answer(ok) }
            // enable() answers within its own limits (90 s for the debugger); this only guards against silence.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000_000)
                once.answer(false)
            }
        }
        let detail = [jit.status, jit.error, jit.testDetail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return SelfTestResult(title: "JIT", ok: worked && jit.isActive,
                              detail: detail.isEmpty ? (worked ? "JIT is on." : "JIT did not turn on.") : detail)
    }

    private func windowsStep() -> SelfTestResult {
        guard WindowsEngine.isBuiltIn else {
            return SelfTestResult(title: "Windows engine", ok: false,
                                  detail: "Not in this build (run Build Windows runtime on GitHub, then build NexPlay).")
        }
        if let reason = WindowsEngine.unavailableReason {
            return SelfTestResult(title: "Windows engine", ok: false, detail: reason)
        }
        return SelfTestResult(title: "Windows engine", ok: true, detail: WindowsEngine.summary)
    }
}

/// Resumes a continuation once, whichever answer comes first.
@MainActor
private final class AnswerOnce {
    var continuation: CheckedContinuation<Bool, Never>?

    func answer(_ value: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }
}

struct DeviceTestSection: View {
    @StateObject private var model = DeviceTestModel()

    var body: some View {
        Section {
            Button {
                model.run()
            } label: {
                HStack {
                    Label(model.running ? "Testing…" : "Run Device Test", systemImage: "stethoscope")
                    Spacer()
                    if model.running { ProgressView() }
                }
            }
            .disabled(model.running)
            if !model.step.isEmpty {
                Text(model.step).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(model.results.filter { $0.title == "JIT" || $0.title == "Windows engine" || $0.ok == false }) { item in
                DiagnosticCheckRow(title: item.title, ok: item.ok, detail: item.detail)
            }
            if let zip = model.zip {
                ShareLink(item: zip) {
                    Label("Send the Results to Claude", systemImage: "square.and.arrow.up")
                }
            }
        } header: {
            SettingsHeader(title: "Device Test", symbol: "stethoscope", color: .indigo)
        } footer: {
            Text("Runs every check, tries to turn on JIT (have your pairing file imported and LocalDevVPN connected), checks the Windows engine and packs all logs into one ZIP. Send that ZIP when JIT or Windows games don't work.")
        }
    }
}
