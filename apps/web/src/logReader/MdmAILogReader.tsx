import { useMemo, useRef, useState } from "react";
import { AlertTriangle, ArrowDownToLine, Bot, Check, ChevronDown, CircleHelp, FileJson2, FileText, LockKeyhole, MessageSquareText, Paperclip, Play, ShieldCheck, Upload, X } from "lucide-react";
import { MAX_FILE_BYTES, MAX_ARCHIVE_EXPANDED_BYTES, readLogFiles, redactSensitiveValues, type AnalysisIssue, type LogAnalysis, type LogDocument } from "./analysis";

const sourceOptions = ["Auto Detect", "Intune", "Company Portal", "Endpoint Central", "Kandji", "Workspace ONE", "NinjaOne", "Windows", "macOS", "Generic"];
const platformOptions = ["Auto Detect", "Windows", "macOS"];
const tabs = ["Executive Summary", "Errors and Warnings", "Timeline", "Root Cause", "Recommended Fix", "Raw Logs", "AI Chat / Ask Follow-up"] as const;
type ResultTab = typeof tabs[number];
type ProgressStage = "Validating file" | "Detecting source and platform" | "Redacting sensitive data" | "Parsing logs" | "Correlating events" | "Generating explanation";
const stages: ProgressStage[] = ["Validating file", "Detecting source and platform", "Redacting sensitive data", "Parsing logs", "Correlating events", "Generating explanation"];
const exampleQuestions = ["Why did this app fail?", "Is this an application packaging issue?", "Create a ticket update from this evidence."];

function analyzeInWorker(documents: LogDocument[], source: string, platform: string): Promise<LogAnalysis> {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL("./analysis.worker.ts", import.meta.url), { type: "module" });
    worker.onmessage = (event: MessageEvent<{ ok: boolean; analysis?: LogAnalysis; error?: string }>) => {
      worker.terminate();
      if (event.data.ok && event.data.analysis) resolve(event.data.analysis);
      else reject(new Error(event.data.error ?? "Local analysis did not complete."));
    };
    worker.onerror = () => { worker.terminate(); reject(new Error("The local analysis worker could not start.")); };
    worker.postMessage({ documents, source, platform });
  });
}

function downloadFile(name: string, contents: string, type: string) {
  const url = URL.createObjectURL(new Blob([contents], { type }));
  const anchor = document.createElement("a");
  anchor.href = url;
  anchor.download = name;
  anchor.click();
  URL.revokeObjectURL(url);
}

function pdfPrint(analysis: LogAnalysis) {
  const popup = window.open("", "_blank");
  if (!popup) return false;
  const issues = analysis.issues.map((issue) => `<article><h2>${escapeHTML(issue.severity)} · ${escapeHTML(issue.errorCode ?? issue.category)}</h2><p>${escapeHTML(issue.simplifiedExplanation)}</p><p><b>Cause:</b> ${escapeHTML(issue.probableCause)}</p><p><b>Evidence:</b> line ${issue.evidenceLines[0]?.lineNumber ?? "—"}: ${escapeHTML(issue.rawMessage)}</p></article>`).join("");
  popup.document.write(`<!doctype html><html><head><title>MDM Log Analysis</title><style>body{font:14px system-ui;max-width:900px;margin:40px auto;color:#172131}h1{font-size:24px}article{border-top:1px solid #ccd3da;padding:12px 0}p{line-height:1.55}small{color:#667}</style></head><body><h1>MDM AI Log Reader</h1><p>${escapeHTML(analysis.source)} · ${escapeHTML(analysis.platform)} · ${analysis.issues.length} important findings</p>${issues || "<p>No errors or warnings were extracted.</p>"}<script>window.onload=()=>window.print()</script></body></html>`);
  popup.document.close();
  return true;
}

function escapeHTML(value: string) {
  return value.replace(/[&<>"']/g, (character) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", "\"": "&quot;", "'": "&#39;" })[character] ?? character);
}

export function MdmAILogReader() {
  const fileInput = useRef<HTMLInputElement>(null);
  const [files, setFiles] = useState<File[]>([]);
  const [pasteText, setPasteText] = useState("");
  const [source, setSource] = useState("Auto Detect");
  const [platform, setPlatform] = useState("Auto Detect");
  const [hostname, setHostname] = useState("");
  const [userName, setUserName] = useState("");
  const [applicationName, setApplicationName] = useState("");
  const [ticketNumber, setTicketNumber] = useState("");
  const [analysis, setAnalysis] = useState<LogAnalysis | null>(null);
  const [selectedTab, setSelectedTab] = useState<ResultTab>("Executive Summary");
  const [stage, setStage] = useState<ProgressStage | "Idle">("Idle");
  const [progress, setProgress] = useState(0);
  const [busy, setBusy] = useState(false);
  const [dragging, setDragging] = useState(false);
  const [error, setError] = useState("");
  const [question, setQuestion] = useState("");
  const [chat, setChat] = useState<{ question: string; answer: string }[]>([]);
  const [criticalOnly, setCriticalOnly] = useState(false);
  const [notice, setNotice] = useState("");
  const issues = useMemo(() => analysis?.issues.filter((issue) => !criticalOnly || issue.severity === "Critical") ?? [], [analysis, criticalOnly]);

  const addFiles = (selected: FileList | File[]) => {
    const incoming = Array.from(selected);
    const combined = [...files, ...incoming];
    if (combined.length > 10) { setError("Choose no more than 10 files at a time."); return; }
    if (combined.reduce((total, file) => total + file.size, 0) > 30 * 1024 * 1024) { setError("Combined uploads must be 30 MiB or smaller."); return; }
    setFiles(combined);
    setError("");
    setAnalysis(null);
  };

  const runAnalysis = async () => {
    if (busy) return;
    if (files.length === 0 && !pasteText.trim()) { setError("Add a log file or paste log text to continue."); return; }
    setBusy(true); setError(""); setAnalysis(null); setChat([]); setProgress(0);
    try {
      setStage(stages[0]);
      const pastedSize = new Blob([pasteText]).size;
      if (pastedSize > MAX_FILE_BYTES) throw new Error("Pasted log text exceeds the 20 MiB per-log limit.");
      if (files.reduce((total, file) => total + file.size, pastedSize) > MAX_ARCHIVE_EXPANDED_BYTES) throw new Error("Combined files and pasted text must be 30 MiB or smaller.");
      const documents = files.length ? await readLogFiles(files, (_file, fraction) => setProgress(Math.round(fraction * 12))) : [];
      if (pasteText.trim()) documents.push({ name: "Pasted log", text: pasteText, encoding: "Unicode text" });
      setProgress(16); setStage(stages[1]);
      setProgress(30); setStage(stages[2]);
      setProgress(43); setStage(stages[3]);
      setProgress(58); setStage(stages[4]);
      const result = await analyzeInWorker(documents, source, platform);
      if (hostname || applicationName) {
        result.issues = result.issues.map((issue) => ({ ...issue, device: hostname || issue.device, application: applicationName || issue.application }));
      }
      setProgress(86); setStage(stages[5]);
      setAnalysis(result);
      setSelectedTab("Executive Summary");
      setProgress(100);
      setNotice("Analysis completed locally. No logs or metadata were sent to a cloud AI service.");
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : "Unable to analyze the selected logs.");
      setStage("Idle");
    } finally {
      setBusy(false);
    }
  };

  const ask = (value = question) => {
    const prompt = value.trim();
    if (!prompt || !analysis) return;
    setChat((previous) => [...previous, { question: prompt, answer: answerFromEvidence(prompt, analysis) }]);
    setQuestion("");
  };

  const exportJSON = () => analysis && downloadFile("mdm-log-analysis.json", JSON.stringify({ source: analysis.source, platform: analysis.platform, lineCount: analysis.lineCount, issues: analysis.issues.map((issue) => ({ ...issue, rawMessage: redactSensitiveValues(issue.rawMessage), evidenceLines: issue.evidenceLines.map((evidence) => ({ ...evidence, text: redactSensitiveValues(evidence.text) })) })), timeline: analysis.timeline.map((event) => ({ ...event, message: redactSensitiveValues(event.message) })), redactedLog: analysis.redactedText }, null, 2), "application/json");
  const exportText = () => analysis && downloadFile("mdm-log-analysis.txt", makeTextReport(analysis), "text/plain");

  return <div className="log-reader">
    <div className="page-heading workspace-page-heading log-reader-heading"><div><div className="eyebrow">ENDPOINT OPERATIONS <span className="heading-separator">/</span> TROUBLESHOOTING</div><h1>MDM AI Log Reader</h1><p>Upload endpoint-management logs and receive a clear explanation, root-cause analysis, and recommended next steps.</p></div><span className="local-mode-badge"><LockKeyhole size={13} /> LOCAL / REDACTED MODE</span></div>
    <div className="log-privacy-banner"><ShieldCheck size={16} /><span><strong>Private by default.</strong> Logs are analyzed in this browser session and are not saved or sent to cloud AI. Sensitive values are redacted in exported analysis; original logs stay local.</span></div>
    {notice && <div className="log-notice" role="status"><Check size={15} />{notice}<button className="icon-button" onClick={() => setNotice("")} aria-label="Dismiss message"><X size={15} /></button></div>}
    <section className="log-input-panel panel">
      <div className="log-section-title"><div><span className="section-eyebrow">01 / INPUT</span><h2>Add endpoint logs</h2></div><span className="log-size-note">10 files · 30 MiB total · 20 MiB per file</span></div>
      <div className={`log-dropzone ${dragging ? "is-dragging" : ""}`} onDragOver={(event) => { event.preventDefault(); setDragging(true); }} onDragLeave={() => setDragging(false)} onDrop={(event) => { event.preventDefault(); setDragging(false); addFiles(event.dataTransfer.files); }}>
        <div className="log-upload-icon"><Upload size={19} /></div><strong>Drop log files here</strong><span>LOG, TXT, JSON, XML, CSV, or a ZIP of supported text logs</span>
        <button className="secondary-button" onClick={() => fileInput.current?.click()}><Paperclip size={14} /> Browse files</button>
        <input ref={fileInput} type="file" multiple accept=".log,.txt,.json,.xml,.csv,.zip,.etl" onChange={(event) => { if (event.target.files) addFiles(event.target.files); event.target.value = ""; }} hidden />
      </div>
      {files.length > 0 && <div className="selected-log-files" aria-label="Selected log files">{files.map((file, index) => <span key={`${file.name}-${index}`}><FileText size={13} />{file.name}<small>{formatFileSize(file.size)}</small><button onClick={() => setFiles((current) => current.filter((_, fileIndex) => fileIndex !== index))} aria-label={`Remove ${file.name}`}><X size={13} /></button></span>)}</div>}
      <label className="log-paste-label">Or paste log text<textarea value={pasteText} onChange={(event) => setPasteText(event.target.value)} placeholder="Paste log lines here…" rows={3} /></label>
      <div className="log-select-grid"><label>Log source<select value={source} onChange={(event) => setSource(event.target.value)}>{sourceOptions.map((option) => <option key={option}>{option}</option>)}</select></label><label>Device platform<select value={platform} onChange={(event) => setPlatform(event.target.value)}>{platformOptions.map((option) => <option key={option}>{option}</option>)}</select></label></div>
      <details className="log-context-fields"><summary>Optional incident context <ChevronDown size={14} /></summary><div className="log-context-grid"><label>Device hostname<input value={hostname} onChange={(event) => setHostname(event.target.value)} placeholder="Device name" /></label><label>User name<input value={userName} onChange={(event) => setUserName(event.target.value)} placeholder="User (kept in this session)" /></label><label>Application name<input value={applicationName} onChange={(event) => setApplicationName(event.target.value)} placeholder="Application" /></label><label>Incident / ticket number<input value={ticketNumber} onChange={(event) => setTicketNumber(event.target.value)} placeholder="Ticket reference" /></label></div><span className="log-context-note">Context fields are used only in this browser session. They are not sent to any service.</span></details>
      {error && <div className="log-error-message" role="alert"><AlertTriangle size={15} />{error}</div>}
      <div className="log-analysis-actions"><span><CircleHelp size={13} /> ETL files must be converted to text or CSV first.</span><button className="primary-button" onClick={() => void runAnalysis()} disabled={busy || (!files.length && !pasteText.trim())}>{busy ? <span className="spinner" /> : <Play size={14} />}{busy ? "Analyzing…" : "Analyse Logs"}</button></div>
    </section>
    {busy && <section className="panel log-progress-panel" aria-live="polite"><div className="log-section-title"><div><span className="section-eyebrow">02 / ANALYSIS</span><h2>{stage}</h2></div><span className="log-progress-value">{progress}%</span></div><div className="log-progress-track"><i style={{ width: `${progress}%` }} /></div><div className="log-stage-list">{stages.map((item, index) => { const current = stages.indexOf(stage as ProgressStage); return <span key={item} className={index < current ? "complete" : index === current ? "current" : ""}><i>{index < current ? <Check size={11} /> : index + 1}</i>{item}</span>; })}</div></section>}
    {analysis && <AnalysisResults analysis={analysis} issues={issues} selectedTab={selectedTab} setSelectedTab={setSelectedTab} criticalOnly={criticalOnly} setCriticalOnly={setCriticalOnly} onExportJSON={exportJSON} onExportText={exportText} onExportPDF={() => { if (!pdfPrint(analysis)) setError("Allow pop-ups to print the PDF report."); }} question={question} setQuestion={setQuestion} chat={chat} onAsk={ask} hostname={hostname} userName={userName} ticketNumber={ticketNumber} />}
  </div>;
}

function AnalysisResults({ analysis, issues, selectedTab, setSelectedTab, criticalOnly, setCriticalOnly, onExportJSON, onExportText, onExportPDF, question, setQuestion, chat, onAsk, hostname, userName, ticketNumber }: { analysis: LogAnalysis; issues: AnalysisIssue[]; selectedTab: ResultTab; setSelectedTab: (tab: ResultTab) => void; criticalOnly: boolean; setCriticalOnly: (value: boolean) => void; onExportJSON: () => void; onExportText: () => void; onExportPDF: () => void; question: string; setQuestion: (value: string) => void; chat: { question: string; answer: string }[]; onAsk: (value?: string) => void; hostname: string; userName: string; ticketNumber: string }) {
  const high = analysis.issues.filter((issue) => issue.severity === "Critical" || issue.severity === "High").length;
  return <section className="log-results panel">
    <div className="log-section-title log-results-heading"><div><span className="section-eyebrow">03 / FINDINGS</span><h2>Analysis results</h2><p>{analysis.source} · {analysis.platform} · {analysis.lineCount.toLocaleString()} lines{hostname ? ` · ${hostname}` : ""}{ticketNumber ? ` · ${ticketNumber}` : ""}{userName ? ` · ${userName}` : ""}</p></div><div className="log-export-actions"><button className="icon-button" title="Download TXT" aria-label="Download TXT" onClick={onExportText}><FileText size={16} /></button><button className="icon-button" title="Download JSON" aria-label="Download JSON" onClick={onExportJSON}><FileJson2 size={16} /></button><button className="secondary-button" onClick={onExportPDF}><ArrowDownToLine size={14} /> PDF</button></div></div>
    <div className="log-result-stats"><div><strong>{analysis.issues.length}</strong><span>important findings</span></div><div className={high ? "risk" : ""}><strong>{high}</strong><span>high / critical</span></div><div><strong>{analysis.timeline.length}</strong><span>timeline events</span></div><div><strong>{analysis.documents.length}</strong><span>log files</span></div></div>
    <div className="log-tabs" role="tablist" aria-label="Analysis result sections">{tabs.map((tab) => <button key={tab} role="tab" aria-selected={selectedTab === tab} className={selectedTab === tab ? "selected" : ""} onClick={() => setSelectedTab(tab)}>{tab}</button>)}</div>
    <div className="log-tab-content">
      {selectedTab === "Executive Summary" && <><div className="log-summary-copy"><div className="section-eyebrow">PLAIN-ENGLISH SUMMARY</div><h3>{analysis.issues.length ? `${analysis.issues.length} issue${analysis.issues.length === 1 ? " needs" : "s need"} review` : "No errors or warnings were detected"}</h3><p>{analysis.issues.length ? summaryFor(analysis) : "The supplied logs did not contain lines matching the local warning and error patterns. This does not prove that the deployment succeeded."}</p><small>Local pattern-based explanation · Confidence depends on the available log evidence.</small></div><IssueList issues={analysis.issues.slice(0, 3)} empty="No important issues extracted from the provided log text." /></>}
      {selectedTab === "Errors and Warnings" && <><div className="log-filter-row"><span>{issues.length} matching findings</span><label><input type="checkbox" checked={criticalOnly} onChange={(event) => setCriticalOnly(event.target.checked)} /> Critical only</label></div><IssueList issues={issues} empty="No findings match this filter." /></>}
      {selectedTab === "Timeline" && <div className="log-timeline">{analysis.timeline.length ? analysis.timeline.map((item, index) => <div key={`${item.lineNumber}-${index}`}><time>{item.timestamp ?? "Timestamp unavailable"}</time><span className="log-timeline-dot" /><p><strong>Line {item.lineNumber}</strong> · {item.message}</p></div>) : <EmptyResult title="No timestamped or actionable events" />}</div>}
      {selectedTab === "Root Cause" && <div className="log-issue-grid">{analysis.issues.length ? analysis.issues.map((issue) => <article key={issue.id} className="log-cause-row"><SeverityTag severity={issue.severity} /><div><h3>{issue.category}: {issue.errorCode ?? "No error code"}</h3><p>{issue.probableCause}</p><small>Likely area: {issue.likelySide} · Confidence: {issue.confidence}</small><Evidence issue={issue} /></div></article>) : <EmptyResult title="No likely root cause identified" detail="No error evidence was extracted from these logs." />}</div>}
      {selectedTab === "Recommended Fix" && <div className="log-issue-grid">{analysis.issues.length ? analysis.issues.map((issue) => <article key={issue.id} className="log-fix-row"><SeverityTag severity={issue.severity} /><div><h3>{issue.category}</h3><ol>{issue.suggestedActions.map((action) => <li key={action}>{action}</li>)}</ol><small>Recommendations are general troubleshooting steps, not proof of cause.</small></div></article>) : <EmptyResult title="No actions suggested" detail="Add logs containing errors or warnings to get troubleshooting guidance." />}</div>}
      {selectedTab === "Raw Logs" && <div className="log-raw-list">{analysis.documents.map((document) => <details key={document.name} open><summary><FileText size={13} />{document.name}<small>{document.encoding} · {document.text.split(/\r?\n/).length.toLocaleString()} lines</small></summary><pre>{document.text.split(/\r?\n/).slice(0, 5000).map((line, index) => `${String(index + 1).padStart(5, " ")}  ${line}`).join("\n")}{document.text.split(/\r?\n/).length > 5000 ? "\n… display limited to first 5,000 lines" : ""}</pre></details>)}</div>}
      {selectedTab === "AI Chat / Ask Follow-up" && <div className="log-chat"><div className="local-ai-note"><Bot size={15} /><span><strong>Local evidence assistant.</strong> Answers use extracted findings only; unsupported conclusions are labeled as assumptions. No cloud model is connected.</span></div>{chat.length > 0 && <div className="log-chat-history">{chat.map((item, index) => <article key={`${item.question}-${index}`}><strong>You · {item.question}</strong><p>{item.answer}</p></article>)}</div>}<div className="log-question-suggestions">{exampleQuestions.map((example) => <button key={example} onClick={() => onAsk(example)}>{example}</button>)}</div><form onSubmit={(event) => { event.preventDefault(); onAsk(); }}><input value={question} onChange={(event) => setQuestion(event.target.value)} placeholder="Ask a question about the evidence…" aria-label="Ask a question about the evidence" /><button className="primary-button" disabled={!question.trim()}><MessageSquareText size={14} />Ask</button></form></div>}
    </div>
  </section>;
}

function IssueList({ issues, empty }: { issues: AnalysisIssue[]; empty: string }) {
  if (issues.length === 0) return <EmptyResult title={empty} />;
  return <div className="log-issue-grid">{issues.map((issue) => <article className="log-issue-card" key={issue.id}><div className="log-issue-card-head"><SeverityTag severity={issue.severity} /><span>{issue.source}</span><span>{issue.timestamp ?? "Time unavailable"}</span></div><h3>{issue.errorCode ?? issue.category} · {issue.category}</h3><p>{issue.simplifiedExplanation}</p><div className="log-issue-meta"><span>{issue.application}</span><span>{issue.device}</span><span>Confidence: {issue.confidence}</span></div><details><summary>Technical message and evidence</summary><code>{issue.rawMessage}</code><Evidence issue={issue} /></details></article>)}</div>;
}

function Evidence({ issue }: { issue: AnalysisIssue }) {
  return <div className="log-evidence"><strong>Evidence</strong>{issue.evidenceLines.map((line) => <code key={line.lineNumber}>Line {line.lineNumber}: {line.text}</code>)}</div>;
}

function SeverityTag({ severity }: { severity: AnalysisIssue["severity"] }) {
  return <span className={`log-severity ${severity.toLowerCase()}`}>{severity}</span>;
}

function EmptyResult({ title, detail }: { title: string; detail?: string }) {
  return <div className="log-empty-result"><CircleHelp size={18} /><strong>{title}</strong>{detail && <span>{detail}</span>}</div>;
}

function summaryFor(analysis: LogAnalysis) {
  const lead = analysis.issues[0];
  if (!lead) return "No important error was extracted.";
  return `${analysis.source} logs show ${lead.category.toLowerCase()} evidence${lead.errorCode ? ` (${lead.errorCode})` : ""}. ${lead.simplifiedExplanation} The likely area is ${lead.likelySide}; this is a pattern-based assessment, not a confirmed root cause.`;
}

function answerFromEvidence(question: string, analysis: LogAnalysis) {
  const normalized = question.toLowerCase();
  if (normalized.includes("critical")) {
    const critical = analysis.issues.filter((issue) => issue.severity === "Critical");
    return critical.length ? `Found ${critical.length} critical finding(s): ${critical.map((issue) => `line ${issue.evidenceLines[0]?.lineNumber}, ${issue.errorCode ?? issue.category}: ${issue.simplifiedExplanation}`).join(" ")}` : "No Critical-severity lines were extracted. The logs may still contain lower-severity or unrecognized issues.";
  }
  if (normalized.includes("ticket") || normalized.includes("update")) return makeTextReport(analysis);
  const issue = analysis.issues[0];
  if (!issue) return "I could not find a matching error in the supplied logs. That does not establish that the operation succeeded. Add the relevant time window or related log sources. Assumption: the provided files include the failing operation.";
  if (normalized.includes("packag")) return `Evidence category: ${issue.category}. Likely area: ${issue.likelySide}. ${issue.probableCause} Check line ${issue.evidenceLines[0]?.lineNumber ?? "—"}: ${issue.rawMessage}. Assumption: the supplied log lines cover the install attempt; they do not prove the package itself is faulty.`;
  if (normalized.includes("non-technical") || normalized.includes("simple")) return `${issue.simplifiedExplanation} This is based on line ${issue.evidenceLines[0]?.lineNumber ?? "—"}; the logs do not prove the exact cause.`;
  return `${issue.simplifiedExplanation} Likely cause: ${issue.probableCause} Evidence: line ${issue.evidenceLines[0]?.lineNumber ?? "—"}: ${issue.rawMessage}. Confidence: ${issue.confidence}. Assumption: this is the relevant failure event; the log evidence alone may not confirm the cause.`;
}

function makeTextReport(analysis: LogAnalysis) {
  const lines = [`MDM AI Log Reader analysis`, `Source: ${analysis.source}`, `Platform: ${analysis.platform}`, `Lines analyzed: ${analysis.lineCount}`, `Findings: ${analysis.issues.length}`, "", "Summary", summaryFor(analysis), "", "Issues"];
  for (const issue of analysis.issues) lines.push(`${issue.severity} | ${issue.source} | ${issue.errorCode ?? issue.category} | ${issue.timestamp ?? "time unavailable"}`, issue.simplifiedExplanation, `Likely cause: ${issue.probableCause}`, `Confidence: ${issue.confidence}; likely area: ${issue.likelySide}`, `Evidence line ${issue.evidenceLines[0]?.lineNumber ?? "—"}: ${redactForExport(issue.rawMessage)}`, `Recommended actions: ${issue.suggestedActions.join("; ")}`, "");
  lines.push("Privacy: local pattern-based analysis. Exported evidence is redacted where recognized. Root causes are not confirmed.");
  return lines.join("\n");
}

function redactForExport(text: string) {
  return redactSensitiveValues(text);
}

function formatFileSize(bytes: number) {
  return bytes >= 1024 * 1024 ? `${(bytes / (1024 * 1024)).toFixed(1)} MiB` : `${Math.max(1, Math.ceil(bytes / 1024))} KiB`;
}