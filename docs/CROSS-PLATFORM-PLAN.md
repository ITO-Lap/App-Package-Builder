# Cross-platform plan: one app for macOS and Windows (Electron)

Status: proposal, no code written. The Swift app stays the shipping Mac app until the Electron app reaches parity.

## Decision

Electron + TypeScript + React (the org default stack; `apps/web` already uses React/Vite). Tauri is smaller, but needs Rust and cannot easily bundle PowerShell/Node helpers; Electron fits better here because most of the work is spawning processes (`pwsh`, `pkgbuild`, `brew`) and parsing files.

## Module matrix

| Module | macOS | Windows | Port effort |
|---|---|---|---|
| WinGet Packager (WinTuner via `pwsh`) | yes | yes (native, simpler) | Medium. Port manifest service, command runner, update generator |
| Local Installer (.intunewin writer, MSI reader) | yes | yes | Medium. Pure file/zip/crypto logic, Node has the libs |
| Intune screen (WinTuner session script) | yes | yes | Small. The `.ps1` is reused as is |
| Offline kit, WinGet command parser | yes | yes | Small |
| Homebrew cask/formula to .pkg | yes | no | Port, hide on Windows |
| Signing, notarization, Endpoint Central scripts, managed settings | yes | no | Port, hide on Windows |
| Windows build agent connection | yes | n/a | Small, keep |

Mac-only modules call `pkgbuild`/`codesign`/`hdiutil`/`brew`; they are gated by `process.platform === 'darwin'`.

## Architecture

- `apps/desktop/main`: Electron main process. Services (TypeScript) ported from `Sources/AppPackageBuilder/Services`, `WinTuner/Services`, `LocalInstaller`. All process spawning lives here, never in the renderer.
- `apps/desktop/renderer`: React UI, screens mirror the current sidebar. Job state in a store above routing, so navigation never orphans a running job (the bug fixed in 35cbf48), plus a quit-while-running confirmation.
- Typed IPC between them; streaming logs via events.
- Runtime bundling: portable PowerShell 7 + WinTuner module per OS/arch (existing `scripts/fetch-runtime.sh` logic, extended with a Windows branch). Node ships inside Electron.
- Secrets: OS keychain (Keychain on Mac, Credential Manager on Windows) via `keytar`/Electron `safeStorage`. Client secrets are never persisted (current behavior).
- Errors: one `showError` alert path for every failed job.

## Packaging

- macOS: `electron-builder` to `.dmg` + `.pkg`, universal, Developer ID signing + notarization (needs Developer ID cert, currently absent).
- Windows: `electron-builder` to NSIS `.exe` and/or `.msi`, code-signed (needs a code-signing certificate; unsigned triggers SmartScreen).
- CI: GitHub Actions matrix (`macos-latest`, `windows-latest`). Windows build and test cannot be done on this Mac.

## Phases

1. Scaffold `apps/desktop`, IPC, shell, job store, error alerts, quit guard. Packaged hello-world installers on both OSes in CI.
2. WinGet Packager end to end (search, manifest, configure, package, results) with bundled pwsh/WinTuner. First usable release on both OSes.
3. Intune screen and Local Installer.
4. Mac-only modules (Homebrew, signing, Endpoint Central, managed settings).
5. Parity test against the Swift app, then retire it.

## Risks and open items

- Windows behavior of WinTuner, the `.intunewin` writer and Intune auth is untested on a real Windows PC; needs a Windows test machine.
- Signing certificates for both platforms are required for a clean install experience.
- Existing Swift logic has 249 tests; port the test cases with the code, not just the code.
- Bundle size: portable pwsh + WinTuner adds roughly 360 MB on Mac today; per-OS builds only include their own runtime.

## Decisions needed from you

1. Confirm Electron over Tauri.
2. Windows installer format: `.exe` (NSIS), `.msi`, or both.
3. Availability of a Windows test machine / CI runner and the two code-signing certificates.
4. Should the Swift app keep receiving fixes during the port?
