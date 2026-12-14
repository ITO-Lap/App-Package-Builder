import Foundation

/// The in-app user manual. Plain data so it is easy to keep in step with the UI.
struct GuideSection: Identifiable, Hashable {
    let id: String
    let icon: String
    let title: String
    let blocks: [GuideBlock]
}

enum GuideBlock: Hashable {
    case paragraph(String)
    case steps([String])
    case bullets([String])
    case note(String)
}

enum UserGuide {
    static let sections: [GuideSection] = [
        GuideSection(id: "start", icon: "sparkles", title: "Getting started", blocks: [
            .paragraph("App Package Builder turns Homebrew casks and WinGet packages into deployable packages — macOS .pkg files and Windows .intunewin files — and can upload them to Microsoft Intune. It also generates macOS configuration profiles (PPPC, notifications and more) from an app's real code signature."),
            .bullets([
                "Mac packaging: Overview, New Package, Build History, Templates, Signing & Notarization.",
                "Deployment: Managed Settings (configuration profiles).",
                "Windows packaging: Win APP, WinGet Packager (Local), Intune.",
                "Preferences: Settings (defaults, theme, About, this guide).",
            ]),
            .note("Typical first run: open Settings and set your default output folder and organization identifier, then go to New Package."),
        ]),
        GuideSection(id: "overview", icon: "house", title: "Overview", blocks: [
            .paragraph("The dashboard shows the state of the tool and your recent builds. Use it as the starting point; every action is also available from the sidebar."),
        ]),
        GuideSection(id: "newpackage", icon: "plus.circle", title: "New Package (macOS)", blocks: [
            .steps([
                "Open New Package and search for an application (Homebrew cask).",
                "Choose a packaging mode (see below), version and architecture.",
                "Review the package identifier, package version, output folder and minimum macOS version.",
                "Press Build. The build console streams each step; the finished .pkg appears in your output folder.",
            ]),
            .bullets([
                "Enterprise Payload (recommended): the application is downloaded and included inside the .pkg, so it installs with no internet access on the Mac.",
                "Online Installer: a small .pkg that installs Homebrew if needed and downloads the app during installation. The Mac must be online.",
            ]),
            .note("Builds keep running if you switch to another screen. If you quit while a job is running, the app warns you first."),
        ]),
        GuideSection(id: "history", icon: "clock", title: "Build History", blocks: [
            .paragraph("Lists past builds with their status and logs. Use it to find a package you built earlier or to see why a build failed. Old logs are removed after the retention period set in Settings ▸ Maintenance."),
        ]),
        GuideSection(id: "templates", icon: "doc.on.doc", title: "Templates", blocks: [
            .paragraph("Save a package configuration (mode, identifiers, output folder, minimum OS) as a reusable template, then apply it when creating similar packages so every package follows the same standard."),
        ]),
        GuideSection(id: "signing", icon: "checkmark.shield", title: "Signing & Notarization", blocks: [
            .paragraph("Choose the Developer ID certificates used to sign the package and, optionally, notarize it with Apple. Notarization uses a keychain profile you create once with xcrun notarytool store-credentials; the app never stores secrets itself."),
            .note("Unsigned or self-signed packages install, but Gatekeeper may warn on other Macs. Use a Developer ID certificate and notarization for wide distribution."),
        ]),
        GuideSection(id: "managed", icon: "lock.shield", title: "Managed Settings (profiles)", blocks: [
            .paragraph("Generates configuration profiles from a real application's signature so the Mac does not prompt users."),
            .steps([
                "Choose an installed application. Bundle ID, Team ID and code requirement are read from its signature.",
                "Pick a preset (Recommended, Security Focused, Minimal Prompts or Custom) as a starting point.",
                "Work through the tabs: Privacy (PPPC), Notifications, App Updates, System Extensions, Network Extensions, Background Items, Custom Preferences.",
                "Open Review & Export, check the summary, and export the .mobileconfig profile(s).",
            ]),
            .bullets([
                "Allow / Deny / Not configured: only decisions you set are exported.",
                "“Requires MDM” means the setting only takes effect when delivered by an MDM profile.",
                "Nothing is exported until you use Review & Export.",
            ]),
            .note("Some privacy permissions (for example Camera and Microphone) cannot be silently allowed by Apple’s design; they can only be denied or left for the user to approve."),
        ]),
        GuideSection(id: "winapp", icon: "shippingbox", title: "Win APP (.msi / .exe → .intunewin)", blocks: [
            .steps([
                "Open Win APP and browse to a .msi or .exe installer.",
                "Confirm the install and uninstall commands (silent switches for .exe installers).",
                "Choose a detection rule (see Detection rules below).",
                "Build to produce a .intunewin and a report in your output folder.",
            ]),
        ]),
        GuideSection(id: "winget", icon: "terminal", title: "WinGet Packager (Local)", blocks: [
            .paragraph("Packages applications from the official WinGet catalog using PowerShell and the WinTuner module, entirely on this Mac."),
            .steps([
                "Search by name or publisher, or paste a WinGet package ID or command.",
                "Pick the package and version.",
                "Choose an output folder and press Package.",
                "The .intunewin, installer and detection script are written to the output folder.",
            ]),
            .note("Installer URLs and SHA-256 hashes always come from the official microsoft/winget-pkgs manifests. Free-text search uses winget.run; you can switch that off in Settings."),
        ]),
        GuideSection(id: "intune", icon: "icloud.and.arrow.up", title: "Intune upload & update", blocks: [
            .steps([
                "Open Intune and press Connect. Your default browser opens for Microsoft sign-in.",
                "Approve the requested permissions. The first sign-in may show a consent screen.",
                "Once connected, upload a packaged app or update an existing Intune app to a newer version.",
            ]),
            .bullets([
                "Press Cancel to abandon a sign-in that is waiting; it also times out on its own.",
                "If your organization blocks the default app, enter your own app (client) ID in the optional field and try again.",
                "“Approval required” means a tenant administrator must grant consent to the app.",
            ]),
            .note("Sign-in uses your own account; the app does not store your password. You need rights to manage Intune apps in your tenant."),
        ]),
        GuideSection(id: "detection", icon: "magnifyingglass", title: "Detection rules (Windows)", blocks: [
            .paragraph("Intune uses a detection rule to decide whether an app is already installed. Choose the most reliable rule available:"),
            .bullets([
                "MSI product code — best for MSI installers; an optional display-name/version fallback is available.",
                "Uninstall DisplayName/DisplayVersion — checks the registry Uninstall keys and compares versions.",
                "Registry value or file exists — with a choice of 32-bit, 64-bit or both registry views.",
                "Per-user checks — for apps installed in a user profile (loaded profiles only).",
            ]),
            .note("Intune runs detection as SYSTEM, usually in 32-bit PowerShell. See docs/DETECTION-TESTING.md in the project for how to test a script as SYSTEM before uploading."),
        ]),
        GuideSection(id: "settings", icon: "gearshape", title: "Settings", blocks: [
            .bullets([
                "Appearance: choose a theme (changes apply immediately).",
                "Output: default folder, organization identifier, packaging mode and minimum macOS version used for new packages.",
                "Signing & Notarization: the notarytool keychain profile name.",
                "Maintenance: log retention and update checks.",
                "WinGet Packager: turn winget.run keyword search on or off.",
            ]),
        ]),
        GuideSection(id: "troubleshoot", icon: "wrench.and.screwdriver", title: "Troubleshooting", blocks: [
            .bullets([
                "A build fails: open Build History, read the log for that build, fix the cause (network, disk space, signing) and rebuild.",
                "Intune sign-in does not complete: press Cancel, press Connect again, and check the Session log. Send the exact error text to support.",
                "Gatekeeper blocks the app or a package: it is not notarized. Right-click ▸ Open, or sign and notarize it.",
                "Detection says “not installed” in Intune but works for you: test it as SYSTEM and in both 32-bit and 64-bit PowerShell.",
                "The log file is at ~/Library/Logs/AppPackageBuilder/app.log — attach it when asking for help.",
            ]),
        ]),
        GuideSection(id: "compliance", icon: "checkmark.seal", title: "Compliance notes", blocks: [
            .bullets([
                "Test every package on a non-production device or ring before broad deployment.",
                "Keep signing certificates and notarization credentials in the keychain; never share them.",
                "Do not put customer data or policyholder information in package names, logs or support emails.",
                "Follow your change-management and software-approval process before publishing to Intune.",
            ]),
        ]),
    ]
}
