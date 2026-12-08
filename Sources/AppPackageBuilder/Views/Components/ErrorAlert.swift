import SwiftUI

/// Shows a simple modal alert whenever `message` becomes non-nil.
/// Works with read-only state: dismissal is tracked locally and reset once
/// the message clears, so a later identical failure alerts again.
struct ErrorAlertModifier: ViewModifier {
    let title: String
    let message: String?
    @State private var dismissed: String?

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(
                get: { message != nil && message != dismissed },
                set: { if !$0 { dismissed = message } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
            .onChange(of: message) { _, new in if new == nil { dismissed = nil } }
    }
}

extension View {
    func errorAlert(_ title: String = "Something went wrong", message: String?) -> some View {
        modifier(ErrorAlertModifier(title: title, message: message))
    }
}
