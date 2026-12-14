import SwiftUI

/// Shows `content` only after the access code is entered. Until then a pop-up
/// asks for it; Cancel returns to another screen via `onCancel`.
struct AccessGateView<Content: View>: View {
    let title: String
    let onCancel: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var unlocked = AccessGate.unlocked
    @State private var prompting = true

    var body: some View {
        Group {
            if unlocked {
                content()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text("\(title) is locked").font(.headline)
                    Button("Enter access code…") { prompting = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $prompting) {
                    AccessCodePrompt(title: title, onUnlock: {
                        AccessGate.unlocked = true
                        unlocked = true
                        prompting = false
                    }, onCancel: {
                        prompting = false
                        onCancel()
                    })
                }
            }
        }
    }
}

private struct AccessCodePrompt: View {
    let title: String
    let onUnlock: () -> Void
    let onCancel: () -> Void

    @State private var code = ""
    @State private var failures = 0
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.shield.fill").font(.system(size: 34)).foregroundStyle(AppTheme.accent)
            Text("Access code required").font(.title3.bold())
            Text("Enter the access code to open \(title).")
                .font(.callout).foregroundStyle(.secondary)
            SecureField("Access code", text: $code)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
                .disabled(checking)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Unlock", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(code.isEmpty || checking)
            }
            Divider()
            Text("Reach out to Developer on LinkedIn")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Link(destination: DeveloperLinks.linkedIn) {
                HStack(spacing: 8) { LinkedInLogo(size: 18); Text("Open LinkedIn") }
            }
                .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(width: 400)
        .interactiveDismissDisabled()
    }

    private func submit() {
        guard !code.isEmpty, !checking else { return }
        checking = true
        let attempt = code
        let delay = Double(min(failures, 5))  // back off after repeated misses
        Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            let ok = await Task.detached { AccessGate.verify(attempt) }.value
            checking = false
            if ok { onUnlock() } else {
                failures += 1; code = ""; error = "Incorrect access code."
            }
        }
    }
}
