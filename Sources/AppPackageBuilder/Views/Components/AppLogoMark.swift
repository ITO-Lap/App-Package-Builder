import SwiftUI

/// The app icon, drawn in SwiftUI so in-app branding always matches
/// `scripts/make-icon.swift`: blue gradient tile, white box, bold "A".
struct AppLogoMark: View {
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.36, green: 0.30, blue: 0.95), Color(red: 0.13, green: 0.55, blue: 0.98)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: size * 0.10, style: .continuous)
                .fill(.white)
                .frame(width: size * 0.54, height: size * 0.54)
            Text("A")
                .font(.system(size: size * 0.42, weight: .heavy))
                .foregroundStyle(Color(red: 0.25, green: 0.40, blue: 0.97))
        }
        .frame(width: size, height: size)
        .shadow(color: Color(red: 0.25, green: 0.40, blue: 0.97).opacity(0.35), radius: size * 0.16, y: size * 0.05)
        .accessibilityHidden(true)
    }
}
