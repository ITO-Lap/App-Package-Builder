import { Unzip, UnzipInflate, UnzipPassThrough } from "fflate";

export type LogSource = "Intune" | "Company Portal" | "Endpoint Central" | "Kandji" | "Workspace ONE" | "NinjaOne" | "Windows" | "macOS" | "Generic";
export type Platform = "Windows" | "macOS" | "Unknown";
export type Severity = "Critical" | "High" | "Medium" | "Low" | "Informational";
export type IssueCategory = "Installation" | "Detection" | "Requirements" | "Update / supersedence" | "OS update" | "Company Portal sync" | "MDM command" | "Deployment pending" | "Download / network" | "Authentication / certificate" | "Permissions / profile" | "Script execution" | "Enrollment / compliance" | "Restart / disk" | "Other";
export type AnalysisIssue = {
  id: string;
  severity: Severity;
  source: string;
  device: string;
  application: string;
  timestamp: string | null;
  errorCode: string | null;
  rawMessage: string;
  simplifiedExplanation: string;
  probableCause: string;
  confidence: "High" | "Medium" | "Low";
  category: IssueCategory;
  likelySide: string;
  suggestedActions: string[];
  evidenceLines: { lineNumber: number; text: string }[];
};
export type LogDocument = { name: string; text: string; encoding: string };
export type LogAnalysis = {
  source: LogSource;
  platform: Platform;
  documents: LogDocument[];
  issues: AnalysisIssue[];
  timeline: { timestamp: string | null; lineNumber: number; source: string; message: string }[];
  lineCount: number;
  redactedText: string;
};

export const MAX_FILE_BYTES = 20 * 1024 * 1024;
export const MAX_ARCHIVE_ENTRIES = 50;
export const MAX_ARCHIVE_FILE_BYTES = 10 * 1024 * 1024;
export const MAX_ARCHIVE_EXPANDED_BYTES = 30 * 1024 * 1024;
const SUPPORTED_EXTENSIONS = new Set(["log", "txt", "json", "xml", "csv"]);
const CHUNK_BYTES = 256 * 1024;

export function detectEncoding(bytes: Uint8Array): { label: string; decoder: string } {
  if (bytes[0] === 0xff && bytes[1] === 0xfe) return { label: "UTF-16 LE", decoder: "utf-16le" };
  if (bytes[0] === 0xfe && bytes[1] === 0xff) return { label: "UTF-16 BE", decoder: "utf-16be" };
  if (bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) return { label: "UTF-8 BOM", decoder: "utf-8" };
  return { label: "UTF-8 (replacement characters for invalid bytes)", decoder: "utf-8" };
}

export async function readBlobInChunks(blob: Blob, onProgress?: (fraction: number) => void, chunkBytes = CHUNK_BYTES): Promise<{ text: string; encoding: string }> {
  if (!Number.isInteger(chunkBytes) || chunkBytes < 1 || chunkBytes > MAX_FILE_BYTES) throw new Error("Chunk size is outside the supported range.");
  if (blob.size > MAX_FILE_BYTES) throw new Error(`File exceeds the ${formatBytes(MAX_FILE_BYTES)} limit.`);
  const firstChunk = new Uint8Array(await blob.slice(0, Math.min(chunkBytes, blob.size)).arrayBuffer());
  const detected = detectEncoding(firstChunk);
  const decoder = new TextDecoder(detected.decoder);
  let text = "";
  for (let offset = 0; offset < blob.size; offset += chunkBytes) {
    const bytes = new Uint8Array(await blob.slice(offset, Math.min(offset + chunkBytes, blob.size)).arrayBuffer());
    text += decoder.decode(bytes, { stream: offset + bytes.length < blob.size });
    onProgress?.(blob.size === 0 ? 1 : Math.min(1, (offset + bytes.length) / blob.size));
  }
  if (blob.size === 0) onProgress?.(1);
  text += decoder.decode();
  return { text: text.replace(/^\uFEFF/, ""), encoding: detected.label };
}

function isSupportedText(name: string): boolean {
  return SUPPORTED_EXTENSIONS.has(name.split(".").pop()?.toLowerCase() ?? "");
}

export async function readLogFiles(files: File[], onProgress?: (label: string, fraction: number) => void): Promise<LogDocument[]> {
  const documents: LogDocument[] = [];
  let totalContentBytes = 0;
  for (const file of files) {
    const extension = file.name.split(".").pop()?.toLowerCase();
    if (extension === "etl") throw new Error(`${file.name}: ETL is a binary trace format. Convert it to text or CSV before analysis.`);
    if (extension !== "zip") {
      if (!extension || !SUPPORTED_EXTENSIONS.has(extension)) throw new Error(`${file.name}: unsupported file type. Use .log, .txt, .json, .xml, .csv, or .zip.`);
      totalContentBytes += file.size;
      if (totalContentBytes > MAX_ARCHIVE_EXPANDED_BYTES) throw new Error(`Combined log content exceeds the ${formatBytes(MAX_ARCHIVE_EXPANDED_BYTES)} expanded-size limit.`);
      const { text, encoding } = await readBlobInChunks(file, (fraction) => onProgress?.(file.name, fraction));
      documents.push({ name: file.name, text, encoding });
      continue;
    }
    if (file.size > MAX_FILE_BYTES) throw new Error(`${file.name}: archive exceeds the ${formatBytes(MAX_FILE_BYTES)} compressed-size limit.`);
    const archiveBytes = new Uint8Array(await file.arrayBuffer());
    let expandedBytes = 0;
    let entryCount = 0;
    const extracted: Promise<LogDocument | null>[] = [];
    const unzip = new Unzip((entry) => {
      entryCount += 1;
      if (entryCount > MAX_ARCHIVE_ENTRIES) throw new Error(`Archive contains more than ${MAX_ARCHIVE_ENTRIES} entries.`);
      if (!isSupportedText(entry.name) || entry.name.endsWith("/")) return;
      if ((entry.originalSize ?? 0) > MAX_ARCHIVE_FILE_BYTES) throw new Error(`Archive entry ${entry.name} exceeds the ${formatBytes(MAX_ARCHIVE_FILE_BYTES)} limit.`);
      let entryBytes = 0;
      const chunks: Uint8Array[] = [];
      extracted.push(new Promise((resolve, reject) => {
        entry.ondata = (error, data, final) => {
          if (error) { reject(new Error(`Unable to extract ${entry.name}: ${error.message}`)); return; }
          entryBytes += data.length;
          expandedBytes += data.length;
          if (entryBytes > MAX_ARCHIVE_FILE_BYTES || expandedBytes + totalContentBytes > MAX_ARCHIVE_EXPANDED_BYTES) {
            entry.terminate();
            reject(new Error("Archive expansion exceeded the configured safety limit."));
            return;
          }
          chunks.push(data);
          if (final) {
            const bytes = new Uint8Array(entryBytes);
            let cursor = 0;
            for (const chunk of chunks) { bytes.set(chunk, cursor); cursor += chunk.length; }
            const detected = detectEncoding(bytes);
            resolve({ name: entry.name, text: new TextDecoder(detected.decoder).decode(bytes).replace(/^\uFEFF/, ""), encoding: detected.label });
          }
        };
      }));
      entry.start();
    });
    unzip.register(UnzipInflate);
    unzip.register(UnzipPassThrough);
    try {
      for (let offset = 0; offset < archiveBytes.length; offset += CHUNK_BYTES) {
        unzip.push(archiveBytes.subarray(offset, Math.min(offset + CHUNK_BYTES, archiveBytes.length)), offset + CHUNK_BYTES >= archiveBytes.length);
        onProgress?.(file.name, Math.min(1, (offset + CHUNK_BYTES) / archiveBytes.length));
      }
      documents.push(...(await Promise.all(extracted)).filter((document): document is LogDocument => document !== null));
      totalContentBytes += expandedBytes;
      if (totalContentBytes > MAX_ARCHIVE_EXPANDED_BYTES) throw new Error(`Combined log content exceeds the ${formatBytes(MAX_ARCHIVE_EXPANDED_BYTES)} expanded-size limit.`);
    } catch (error) {
      for (const entry of extracted) void entry.catch(() => undefined);
      throw error instanceof Error ? error : new Error("Unable to read ZIP archive.");
    }
    if (entryCount === 0) throw new Error(`${file.name}: no readable files were found in this ZIP archive.`);
  }
  if (documents.length === 0) throw new Error("No supported text logs were found in the selected files.");
  return documents;
}

export function redactSensitiveValues(text: string): string {
  return text
    .replace(/\bBearer\s+[A-Za-z0-9._~+\/-]+=*/gi, "Bearer [REDACTED]")
    .replace(/\b(authorization\s*[:=]\s*)(?:Basic\s+)?[^\s,;]+/gi, "$1[REDACTED]")
    .replace(/\b((?:access[_ -]?token|refresh[_ -]?token|client[_ -]?secret|api[_ -]?key|password|passwd|secret)\s*[:=]\s*)[^\s,;"']+/gi, "$1[REDACTED]")
    .replace(/\b([\w.+-]+)@([\w.-]+\.[A-Za-z]{2,})\b/g, "[EMAIL]")
    .replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g, "[IP]")
    .replace(/\b((?:serial[_ -]*(?:number|no)?|device[_ -]?id|tenant[_ -]?id|user(?:name)?|hostname)\s*[:=]\s*)(?!\[EMAIL\])[^\s,;"']+/gi, "$1[REDACTED]");
}

export function detectSource(text: string, name = ""): LogSource {
  const sample = `${name}\n${text.slice(0, 100_000)}`.toLowerCase();
  if (/company portal|microsoft\.intune\.companyportal/.test(sample)) return "Company Portal";
  if (/intunemanagementextension|intune management extension|\bime\b|\bintune\b|\bwin32app\b|appworkload|agentexecutor/.test(sample)) return "Intune";
  if (/manageengine|endpoint central|desktopcentral/.test(sample)) return "Endpoint Central";
  if (/\bkandji\b|kandji-agent/.test(sample)) return "Kandji";
  if (/workspace\s*one|airwatch|awcm/.test(sample)) return "Workspace ONE";
  if (/ninjaone|ninjarmm|ninja agent/.test(sample)) return "NinjaOne";
  if (/\bmdm\b|deviceenroller|event\s*id\s*[:=]?\s*\d+/i.test(sample)) return "Windows";
  if (/\b(installd|unified log|mdmclient|launchservicesd)\b/.test(sample)) return "macOS";
  return "Generic";
}

export function detectPlatform(text: string): Platform {
  const sample = text.slice(0, 100_000).toLowerCase();
  const windows = /windows|intunemanagementextension|deviceenroller|\bmsiexec\b|event\s*id\s*[:=]?\s*\d+/.test(sample);
  const macOS = /macos|\bmac os\b|installd|mdmclient|launchservicesd|\.pkg\b|\.mobileconfig\b/.test(sample);
  return windows === macOS ? "Unknown" : windows ? "Windows" : "macOS";
}

const scenarioRules: { pattern: RegExp; category: IssueCategory; cause: string; explanation: string; side: string; actions: string[] }[] = [
  { pattern: /0x87d1041c|detection rule|detection.*not detected/i, category: "Detection", cause: "The application detection rule may not match the installed app, path, version, or execution context.", explanation: "The installation may have run, but management did not find the app using its configured detection check.", side: "packaging-side or device-side", actions: ["Validate the detection rule and expected install path or registry location.", "Confirm the app version and install context match the rule.", "Review the install command and device-side install log."] },
  { pattern: /requirement rule|requirement.*not met|not applicable|requirements? .*failed/i, category: "Requirements", cause: "A device or application requirement evaluated as unmet.", explanation: "The deployment was skipped because a configured requirement did not match the device state.", side: "device-side or MDM-side", actions: ["Check the requirement rule and compare it with the device OS, architecture, and app state.", "Confirm the assignment includes this device and user."] },
  { pattern: /supersed|replacement app|update (?:failed|error|unsuccessful)|upgrade (?:failed|error)|rollback/i, category: "Update / supersedence", cause: "The update or supersedence relationship may not match the installed app state, assignment, or dependency order.", explanation: "The update or replacement deployment did not complete as expected. Check which app version and assignment were active at the time.", side: "MDM-side or packaging-side", actions: ["Verify the supersedence relationship, uninstall behavior, and assignment targeting.", "Confirm the old app and target version are detected consistently.", "Review install and uninstall exit codes for the same attempt."] },
  { pattern: /windows update|macos software update|os update|software update.*(fail|error|pending)/i, category: "OS update", cause: "The operating-system update may be blocked by compatibility, policy, content, or restart state.", explanation: "The OS update did not reach a completed state in the supplied events.", side: "device-side or MDM-side", actions: ["Check OS update eligibility, deferrals, available storage, and device check-in.", "Review update service events and pending restart state around this timestamp."] },
  { pattern: /company portal.*sync|sync.*company portal/i, category: "Company Portal sync", cause: "Company Portal may not have completed a fresh device or assignment sync.", explanation: "The portal's latest status may be stale because its sync did not complete.", side: "user-side, network-side, or MDM-side", actions: ["Trigger a Company Portal sync and check sign-in/enrollment state.", "Verify network access to the management service and review the next check-in events."] },
  { pattern: /mdm command|command.*(?:failed|rejected|timed out)/i, category: "MDM command", cause: "The management command may have failed delivery, been rejected, or timed out before acknowledgement.", explanation: "The management service sent or queued a command but did not receive a successful completion result.", side: "MDM-side or device-side", actions: ["Compare command creation, delivery, and acknowledgement timestamps.", "Confirm the device is enrolled, reachable, and checking in."] },
  { pattern: /\b(?:stuck|pending|queued)\b.*(?:install|deploy|command|update)|(?:install|deploy|command|update).*\b(?:stuck|pending|queued)\b/i, category: "Deployment pending", cause: "The deployment may be waiting on device check-in, content availability, an assignment, or a prior operation.", explanation: "The deployment appears to remain queued or pending rather than reaching a final success or failure state.", side: "device-side, network-side, or MDM-side", actions: ["Check device last-seen and management check-in times.", "Look for an earlier deployment or restart that is blocking this operation.", "Confirm the app assignment and content remain available."] },
  { pattern: /download|content.*(failed|unavailable)|0x87d300|0x80072|proxy|dns|name resolution|connection timed out/i, category: "Download / network", cause: "Content retrieval or network communication failed.", explanation: "The device could not reliably reach or download the deployment content.", side: "network-side or vendor-side", actions: ["Check DNS, proxy, firewall, and content/CDN reachability from the device.", "Retry the download and compare timestamps with network or service health logs."] },
  { pattern: /certificate|cert(ificate)? expired|unauthorized|authentication|access denied|401|403|token/i, category: "Authentication / certificate", cause: "The request may have been rejected because of identity, authorization, or certificate state.", explanation: "A sign-in, permission, token, or certificate check appears to have blocked the operation.", side: "user-side, MDM-side, or certificate/authentication-related", actions: ["Verify the account or device identity has the required assignment and permissions.", "Check certificate validity, trust chain, and renewal state.", "Review authentication logs around the event timestamp."] },
  { pattern: /permission denied|access is denied|pppc|tcc|profile.*(fail|reject)|not permitted/i, category: "Permissions / profile", cause: "The process may lack a required permission or the management profile may not have applied.", explanation: "The operation was blocked by an operating-system permission or profile setting.", side: "device-side or MDM-side", actions: ["Confirm the required privacy or configuration profile is installed and approved.", "Check execution context and file-system permissions."] },
  { pattern: /script.*(fail|error)|exit code|powershell|\bbash\b|shell script|non-zero/i, category: "Script execution", cause: "A script or installer command returned an error or non-zero exit status.", explanation: "The management tool ran a command that reported a failure; the exit code and surrounding lines indicate where to investigate.", side: "packaging-side or device-side", actions: ["Inspect the exact command, execution context, and adjacent output.", "Run the script in a controlled test device with the same permissions and environment."] },
  { pattern: /enroll|compliance|mdm command|command.*(failed|pending)|sync.*(fail|error)/i, category: "Enrollment / compliance", cause: "Enrollment, compliance evaluation, synchronization, or an MDM command may be delayed or unsuccessful.", explanation: "The device-management service did not complete or confirm the expected management action.", side: "MDM-side or device-side", actions: ["Check enrollment and compliance state in the management console.", "Trigger a sync and compare the device and service-side timestamps."] },
  { pattern: /disk space|no space left|not enough space|restart pending|reboot required/i, category: "Restart / disk", cause: "The device may not have enough free space or may be waiting for a restart.", explanation: "The operation may be blocked by low disk space or a restart that has not happened yet.", side: "device-side", actions: ["Check available disk space and cleanup policy.", "Complete any pending restart and retry the deployment."] },
  { pattern: /install|installer|msi|\.pkg|\.dmg|package/i, category: "Installation", cause: "The installer or package reported an installation problem.", explanation: "The package installation did not complete as expected. The installer-specific result and surrounding events are needed to narrow the cause.", side: "packaging-side or device-side", actions: ["Review installer exit code and the preceding installer output.", "Verify package integrity, prerequisites, and system/user install context."] },
];

const knownCodes: Record<string, { explanation: string; category: IssueCategory }> = {
  "0x87d1041c": { explanation: "Intune may have run the install, but its detection rule did not find the expected application state.", category: "Detection" },
  "0x80070005": { explanation: "Windows reported access denied; the process may not have permission to complete this operation.", category: "Permissions / profile" },
  "0x80072ee7": { explanation: "Windows could not resolve the server name; check DNS and network configuration.", category: "Download / network" },
  "0x80072efd": { explanation: "The device could not establish a connection to the server; check proxy, firewall, and service availability.", category: "Download / network" },
  "0x80070643": { explanation: "The installer reported a fatal error; review the installer log and prerequisites for the specific cause.", category: "Installation" },
};

function severityFor(line: string): Severity | null {
  if (/\b(fatal|critical|panic)\b/i.test(line)) return "Critical";
  if (/\b(error|failed|failure|exception)\b|0x[0-9a-f]{6,}/i.test(line)) return "High";
  if (/\b(warn(?:ing)?|retry|timeout|pending|stuck)\b/i.test(line)) return "Medium";
  if (/\b(info|succeeded|completed)\b/i.test(line)) return "Informational";
  return null;
}

function timestampIn(line: string): string | null {
  const match = line.match(/\b(20\d{2}-\d{2}-\d{2}[T ][0-2]\d:[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?|\d{4}-\d{2}-\d{2})\b/);
  return match?.[0] ?? null;
}

function codeIn(line: string): string | null {
  return line.match(/\b0x[0-9a-f]{6,}\b/i)?.[0] ?? line.match(/\b(?:HRESULT|error|exit code|code)\s*[:=]?\s*(-?\d{3,})\b/i)?.[1] ?? null;
}

function findScenario(line: string) {
  return scenarioRules.find((rule) => rule.pattern.test(line)) ?? scenarioRules[scenarioRules.length - 1];
}

export function analyzeDocuments(documents: LogDocument[], sourceOverride = "Auto Detect", platformOverride = "Auto Detect"): LogAnalysis {
  const combined = documents.map((document) => document.text).join("\n");
  const detectedSource = detectSource(combined, documents.map((document) => document.name).join(" "));
  const source = sourceOverride === "Auto Detect" ? detectedSource : sourceOverride as LogSource;
  const platform = platformOverride === "Auto Detect" ? detectPlatform(combined) : platformOverride as Platform;
  const issues: AnalysisIssue[] = [];
  const timeline: LogAnalysis["timeline"] = [];
  let lineCount = 0;
  documents.forEach((document) => {
    const sourceLines = document.text.split(/\r?\n/);
    sourceLines.forEach((line, index) => {
      lineCount += 1;
      const lineNumber = index + 1;
      const severity = severityFor(line);
      const timestamp = timestampIn(line);
      if (!severity) {
        if (timestamp) timeline.push({ timestamp, lineNumber, source: source === "Generic" ? detectSource(line, document.name) : source, message: line.trim().slice(0, 1200) });
        return;
      }
      const errorCode = codeIn(line);
      const scenario = findScenario(line);
      const known = errorCode ? knownCodes[errorCode.toLowerCase()] : undefined;
      const cleanMessage = line.trim().slice(0, 1200);
      const issueSource = source === "Generic" ? detectSource(cleanMessage, document.name) : source;
      const issue: AnalysisIssue = {
        id: `${document.name}:${lineNumber}`,
        severity,
        source: issueSource,
        device: "Not identified in log",
        application: cleanMessage.match(/(?:app(?:lication)?|package|product)[\s_-]*(?:name|id)?\s*[:=]\s*["']?([^,"'\s]+)/i)?.[1] ?? "Not identified in log",
        timestamp,
        errorCode,
        rawMessage: cleanMessage,
        simplifiedExplanation: known?.explanation ?? scenario.explanation,
        probableCause: scenario.cause,
        confidence: known ? "High" : errorCode ? "Medium" : "Low",
        category: known?.category ?? scenario.category,
        likelySide: scenario.side,
        suggestedActions: scenario.actions,
        evidenceLines: sourceLines.slice(Math.max(0, index - 2), Math.min(sourceLines.length, index + 3)).map((text, contextIndex) => ({ lineNumber: Math.max(0, index - 2) + contextIndex + 1, text: text.trim().slice(0, 1200) })).filter((evidence) => evidence.text.length > 0).sort((left, right) => Math.abs(left.lineNumber - lineNumber) - Math.abs(right.lineNumber - lineNumber) || left.lineNumber - right.lineNumber),
      };
      if (severity !== "Informational" || timestamp) timeline.push({ timestamp, lineNumber, source: issueSource, message: cleanMessage });
      if (severity !== "Informational") issues.push(issue);
    });
  });
  return { source, platform, documents, issues: issues.slice(0, 1000), timeline: timeline.slice(0, 2000), lineCount, redactedText: redactSensitiveValues(combined) };
}

export function validateAnalysisResponse(value: unknown): value is AnalysisIssue[] {
  if (!Array.isArray(value)) return false;
  return value.every((item) => {
    if (typeof item !== "object" || item === null) return false;
    const issue = item as Record<string, unknown>;
    return ["Critical", "High", "Medium", "Low", "Informational"].includes(String(issue.severity))
      && typeof issue.source === "string" && typeof issue.rawMessage === "string"
      && typeof issue.simplifiedExplanation === "string" && typeof issue.probableCause === "string"
      && ["High", "Medium", "Low"].includes(String(issue.confidence))
      && Array.isArray(issue.suggestedActions) && issue.suggestedActions.every((action) => typeof action === "string")
      && Array.isArray(issue.evidenceLines) && issue.evidenceLines.every((evidence) => typeof evidence === "object" && evidence !== null && Number.isInteger((evidence as Record<string, unknown>).lineNumber) && typeof (evidence as Record<string, unknown>).text === "string");
  });
}

export function formatBytes(bytes: number): string {
  return bytes >= 1024 * 1024 ? `${(bytes / (1024 * 1024)).toFixed(0)} MiB` : `${Math.ceil(bytes / 1024)} KiB`;
}