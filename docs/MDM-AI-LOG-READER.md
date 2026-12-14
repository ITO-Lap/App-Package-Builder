# MDM AI Log Reader

The App Guardian portal includes a local, browser-based endpoint-log reader for Windows and macOS troubleshooting. It extracts error and warning lines, recognizes a small set of common endpoint-management signatures, maps selected Windows error codes, redacts common sensitive values in report exports, and presents line-numbered evidence with cautious explanations.

The native App Package Builder now includes the same **MDM AI Log Reader** as a sidebar module. It uses the same local parser categories and security posture, accepts supported files through the macOS file picker or drag-and-drop, and can optionally use the app's configured Anthropic service only after the user reviews and confirms a redacted prompt. That native cloud response is schema-validated and its cited evidence line numbers must exist in the extracted findings.

The native screen offers six built-in sanitized examples so engineers can explore the workflow without uploading real device data. Finding counts link to filtered results, fix suggestions can be checked off while troubleshooting, and a redacted ticket summary can be copied to the clipboard.

The native reader includes a persistent **Text** menu in its header with Comfortable, Large, and Extra Large reading sizes. Larger choices use macOS Dynamic Type and the upload/paste and results layouts reflow to avoid squeezing text.

## Current capability and limits

- The portal UI performs analysis locally in a Web Worker. It does not upload log contents, contact an AI provider, or retain them after the browser session/page is closed.
- The native UI performs local analysis on this Mac and retains imported text only in the open screen's memory. It uses the existing Keychain-backed AI configuration only for the separate, explicitly confirmed redacted cloud explanation.
- The current implementation is deterministic pattern analysis, not a connected generative-AI service. The “AI Chat” tab is an evidence-bound local response helper, not a cloud model. Do not treat generated explanation text as proof of a root cause.
- In the native client, optional cloud explanation is enabled only when the existing AI setting and Keychain key are present; the redacted prompt is shown before transmission. The local parser and follow-up answers work without a key.
- Source detection recognizes Intune / IME, Company Portal, ManageEngine Endpoint Central, Kandji, Workspace ONE / AirWatch, NinjaOne, Windows MDM/Event Viewer, and macOS Unified/installer log hints. Generic text remains supported.
- File input accepts `.log`, `.txt`, `.json`, `.xml`, and `.csv`. The web UI additionally reads bounded `.zip` archives. The native UI intentionally asks users to extract ZIPs first. `.etl` is rejected by both: convert it to text or CSV with a trusted Windows diagnostic tool first.
- UTF-8 and UTF-16 BOMs are detected. Other legacy encodings are not reliably identified; invalid UTF-8 bytes are replaced rather than interpreted as executable content.
- Limits are 20 MiB per file, 30 MiB total browser selection, 10 selected files, 50 archive entries, 10 MiB per supported archive entry, and 30 MiB expanded content. Nested archives are not unpacked. Archive members are read as inert bytes only; no file is executed.
- The local parser uses heuristics and a small documented code map. It does not validate every vendor-specific XML/JSON schema, prove event causality, or replace the management vendor's diagnostic tooling.
- Browser PDF export uses the system print dialog; choose “Save as PDF”. TXT and JSON export are direct downloads. Recognized sensitive values are redacted in exported findings. This cannot guarantee detection of every secret or identifier format.
- The optional incident-context fields are local-only in this UI and are not currently included in inference or stored.

## Privacy and security

Treat every supplied log as untrusted. The client never invokes a shell, PowerShell, installer, binary, script, browser navigation from the log, or embedded content. XML, JSON and ZIP inputs are handled as data. ZIP paths are not extracted to the filesystem. File size and archive-entry/expanded-size limits are enforced.

Redaction patterns cover bearer/authorization values, common token/secret/password/API-key labels, email addresses, IPv4 addresses, and labeled serial/device/tenant/user/hostname fields. Redaction is best-effort, not a guarantee. Never upload secrets or highly sensitive logs to a service without organizational approval.

No cloud AI service is configured in this portal. If a cloud provider is integrated later, the service must display that state, require an explicit user choice, redact before transmission, provide local/redacted analysis as an option, and never store original logs by default. AI output must be validated against the normalized schema, cite evidence line numbers, label assumptions, and say when evidence is insufficient.

Analysis history is not persisted by the current UI. Migration `002_log_analysis_history.sql` is an opt-in storage boundary for tenant-scoped normalized/redacted findings only; it deliberately has no raw-log column. Apply it only when the server implements explicit save consent and tenant authorization.

## API contract

`api/openapi.yaml` defines authenticated routes for creating an analysis job, checking status/results, exporting, evidence-bound follow-up questions, and explicitly saving redacted history. The repository currently has no API server runtime, authentication middleware implementation, upload handler, AI provider adapter, or database repository for these routes. The OpenAPI entries are contracts, not deployed endpoints. The web module therefore remains fully usable in local mode and does not silently attempt cloud requests.

## Parser architecture

Core detection, decoding, redaction, known-code mapping, normalized issue extraction, and response validation live in `apps/web/src/logReader/analysis.ts`. Keep UI rendering in `MdmAILogReader.tsx`, asynchronous analysis isolated in `analysis.worker.ts`, and API/provider work in a separate server adapter when the API runtime is introduced.

To add a parser, add a source signature to `detectSource`, add scoped extraction rules to `scenarioRules` or a vendor-specific parser function, return `AnalysisIssue` values with source, severity, explanation, confidence, suggested actions, and evidence line numbers, then add a sanitized sample and a focused test. Prefer documented vendor codes; unknown codes should retain the original message and low/medium confidence rather than inventing a cause.

## Sanitized samples

See `docs/samples/mdm-ai-log-reader/`. The fixtures are synthetic and contain no real host, account, tenant, device, or customer data.

## Tests

Run the focused checks from the repository root (the analyzer test script uses Node.js built-in TypeScript stripping, available in Node.js 22.6+):

```bash
npm run test:log-reader
npm --workspace @app-guardian/web run typecheck
npm run build:web
```