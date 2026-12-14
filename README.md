# App Package Builder

A native macOS SwiftUI app (SwiftPM executable, macOS 14+) that turns a
Homebrew cask or formula into a signed, notarizable `.pkg` installer for
enterprise deployment via Endpoint Central, plus the detection/uninstall
scripts and audit artifacts that deployment requires.


![App Package Builder – Create macOS Package](docs/images/app-package-builder.png)

## Run

```bash
swift run AppPackageBuilder
```

Or open `Package.swift` in Xcode and run. Launch it from your own interactive
terminal/Xcode session — a backgrounded launch (e.g. `&` from a script) can
come up without proper window-server focus.

## Build A Distributable App

The release script creates a macOS `.app` bundle containing the compiled
SwiftPM executable and resources. The `Yams` dependency is compiled into the
app; users do not need Swift, SwiftPM, or Xcode installed to launch it.

```bash
scripts/build-release.sh
scripts/build-release.sh --arch universal
```

For distribution, sign the app with a Developer ID certificate. To notarize
it, configure a `notarytool` Keychain profile first and pass both options:

```bash
scripts/build-release.sh \
	--sign "Developer ID Application: Your Company (TEAMID)" \
	--notary-profile release
```

To ship the WinGet Packager with its own runtime (portable PowerShell 7 + the
WinTuner module, so users need no Homebrew, `pwsh` or first-launch download),
build with `BUNDLE_RUNTIME=1`:

```bash
BUNDLE_RUNTIME=1 VERSION=1.3.0 scripts/package-distribution.sh
```

`scripts/fetch-runtime.sh` downloads pinned, SHA-256-verified versions (cached
in `.runtime-cache/`). This adds roughly 360 MB to the app (about 250 MB in the
`.dmg`). Without the flag the build is unchanged and uses the system `pwsh`.
When distributing a Developer-ID-signed build, the bundled `pwsh` binaries must
be signed and notarized with the app (.NET needs the JIT and
unsigned-executable-memory entitlements).

The app still requires macOS 14 or newer. Homebrew remains an optional
external runtime requirement for the package search and installation workflow;
the app's Requirements checks report when it is missing.

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the service breakdown,
[docs/SECURITY.md](docs/SECURITY.md) for the security model, and
[docs/KNOWN-LIMITATIONS.md](docs/KNOWN-LIMITATIONS.md) for what's stubbed,
partial, or intentionally unimplemented. [CHECKLIST.md](CHECKLIST.md) tracks
feature completion against the full 10-phase enterprise roadmap.

## App Guardian Platform (Initial Slice)

This repository also contains the separate App Guardian enterprise update platform foundation. The existing Swift package-builder remains unchanged.

```bash
npm install
npm run dev:web
npm run build:web
npm run typecheck
```

The portal has no demo mode or seeded inventory. It requests `/api/v1/apps` and `/api/v1/dashboard/summary` on startup and refreshes live data periodically; failed requests show an explicit error and never fall back to local examples. Configure the API URL in Settings or use `VITE_API_BASE_URL` as the initial value. The macOS package includes a launchable SwiftUI inventory agent, API client, and read-only scanner. The API server runtime, device enrollment flow, XPC helper, and update/install workflow are not implemented yet.

The portal's **MDM AI Log Reader** runs local pattern-based log analysis in a Web Worker, without uploading or retaining logs. It accepts supported text formats and bounded ZIPs; ETL must first be converted to text/CSV. The local assistant is not connected to a generative AI provider. Authenticated upload/status/result/export/chat routes are specified in `api/openapi.yaml` but need an API server implementation. See [docs/MDM-AI-LOG-READER.md](docs/MDM-AI-LOG-READER.md) for privacy, limits, samples, and parser extension guidance.

Launch the macOS agent during development with `swift run --package-path apps/mac-agent AppGuardianAgent`. For browser-to-agent launching, install the URL-registered app bundle with `bash apps/mac-agent/scripts/build-app.sh --install`; the AKV Studio workspace card opens it through `appguardian://open`. Configure the endpoint under agent Settings; its health check and inventory routes are defined in [api/openapi.yaml](api/openapi.yaml). Run `swift test --package-path apps/mac-agent` for scanner and API client tests. It scans `/Applications` and the current user's `~/Applications` only and never performs install or update actions.

See [docs/APP-GUARDIAN-ARCHITECTURE.md](docs/APP-GUARDIAN-ARCHITECTURE.md), [docs/ENDPOINT-CENTRAL.md](docs/ENDPOINT-CENTRAL.md), [database/migrations/001_initial_schema.sql](database/migrations/001_initial_schema.sql), and [api/openapi.yaml](api/openapi.yaml). Signing and notarization values are placeholders; no production identity, update source, or credential is included.

## Test

```bash
swift test
```

Requires a full Xcode install (`XCTest`/`Testing` ship with Xcode, not with
Command Line Tools alone — `xcode-select -p` must point at `Xcode.app`).

## WinGet Packager: script mode, offline kit, Intune

- **WinGet script mode** (checkbox on the quick-package card / Configure screen) packages WinTuner's `-PackageScript` output, so the PC runs `winget` at install time. Use it for installers WinTuner cannot wrap.
- **Offline kit** (Visual Studio): includes `Build-OfflineIntunePackage.ps1`, which wraps a layout folder into a `.intunewin` (mind Intune's Win32 size limit). Not validated on a live Windows PC.
- **Intune screen** (sidebar → Intune): sign in (interactive or app registration), list WinTuner-managed apps, update one from the latest WinGet package (supersedes the old app, keeps assignments) or upload a package already built. Every upload is confirmed first. Tenant/client IDs are remembered on the Mac and can be set later; the client secret is never stored. Not yet verified against a live tenant.

## Managed Settings (macOS profiles)

The Managed Settings screen builds PPPC, notification, app-update, extension, login-item and custom-preference profiles from a real app's signature. Nothing is deployed automatically; profiles are written to disk for review. These tabs and tools were added after the original module and have not yet been run against a live MDM tenant:

- **Privacy (PPPC)**: per-service decisions limited to what a profile can actually do (Camera and Microphone are deny-only; Screen Recording and Input Monitoring can be denied or left for standard users to approve). Presets use evidence from the app's Info.plist usage keys and sandbox entitlements.
- **Compliance**: scores each grant by risk and maps it to CIS, NIST 800-53, SOC 2, GLBA and NAIC references (orientation only, review with compliance). Business justifications are written by you, never generated.
- **AI Assistant**: evidence-based recommendations, plain-English change requests, a troubleshooting copilot, `tccd` log telemetry, update-impact summaries and an audit log. Off until enabled with an API key in the Keychain. Prompts are redacted and previewable; every suggestion needs your Accept.
- **Drift & Updates**: save a baseline, then compare a newer app version to see what would break.
- **Review & Export**: profile linter, export for Jamf Pro, Kandji, Intune, Workspace ONE UEM and a GitOps bundle (with an `open-pr.sh` you run yourself), and signing of a `.mobileconfig` with a keychain identity.
- **Fleet Baseline** (header button): scan a folder of apps and export a CSV and Markdown baseline with suggested PPPC rules per app.

Run `swift build` and `swift test` before relying on any of it.

## MDM AI Log Reader

The native sidebar includes **MDM AI Log Reader** for local analysis of Windows and macOS management logs. It accepts LOG, TXT, JSON, XML, and CSV files (ZIP must be extracted; ETL must be converted), enforces per-file and aggregate limits, and never executes imported content. Findings include evidence line numbers, local explanations, and recommended checks. Optional Anthropic explanation uses the existing Keychain AI configuration only after showing a redacted prompt for confirmation. See [docs/MDM-AI-LOG-READER.md](docs/MDM-AI-LOG-READER.md) for privacy, source coverage, and parser extension details.
