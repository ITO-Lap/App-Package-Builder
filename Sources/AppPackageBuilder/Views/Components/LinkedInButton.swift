import SwiftUI

enum DeveloperLinks {
    static let linkedIn = URL(string: "https://www.linkedin.com/in/aksocl/")!
}

/// LinkedIn "in" mark drawn in SwiftUI (no bundled image needed).
struct LinkedInLogo: View {
    var size: CGFloat = 18
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
            .fill(Color(red: 0.04, green: 0.40, blue: 0.76))
            .frame(width: size, height: size)
            .overlay(
                Text("in")
                    .font(.system(size: size * 0.62, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .offset(y: -size * 0.02)
            )
            .accessibilityHidden(true)
    }
}

/// Toolbar button (top-right) that opens the developer's LinkedIn profile.
struct LinkedInToolbarButton: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button { openURL(DeveloperLinks.linkedIn) } label: { LinkedInLogo(size: 20) }
            .buttonStyle(.plain)
            .help("Developer on LinkedIn")
            .accessibilityLabel("Open developer's LinkedIn profile")
    }
}
