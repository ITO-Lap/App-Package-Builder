import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class ProfileSigningViewModel: ObservableObject {
    @Published var identities: [ProfileSigningIdentity] = []
    @Published var selectedIdentityID: String?
    @Published var isWorking = false
    @Published var message: String?
    @Published var messageIsError = false

    private let service: ProfileSigningService

    init(service: ProfileSigningService = ProfileSigningService()) {
        self.service = service
    }

    var selectedIdentity: ProfileSigningIdentity? {
        identities.first { $0.id == selectedIdentityID }
    }

    func loadIdentities() {
        Task {
            let found = await service.identities()
            identities = found
            if selectedIdentity == nil { selectedIdentityID = found.first?.id }
            if found.isEmpty {
                message = "No valid signing identities were found in your keychain."
                messageIsError = false
            }
        }
    }

    func chooseProfileAndSign() {
        guard let identity = selectedIdentity else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: "mobileconfig") { panel.allowedContentTypes = [type] }
        panel.prompt = "Sign"
        panel.message = "Choose an unsigned .mobileconfig to sign."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sign(url, with: identity)
    }

    func sign(_ url: URL, with identity: ProfileSigningIdentity) {
        isWorking = true
        message = nil
        Task {
            do {
                let output = try await service.sign(profile: url, identity: identity)
                message = "Signed copy written to \(output.path)"
                messageIsError = false
            } catch {
                message = error.localizedDescription
                messageIsError = true
            }
            isWorking = false
        }
    }
}
