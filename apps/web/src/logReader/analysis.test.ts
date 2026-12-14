import test from "node:test";
import assert from "node:assert/strict";
import { zipSync } from "fflate";
import { MAX_FILE_BYTES, analyzeDocuments, detectEncoding, detectSource, readBlobInChunks, readLogFiles, redactSensitiveValues, validateAnalysisResponse } from "./analysis.ts";

test("detects common management sources and platforms", () => {
  assert.equal(detectSource("IntuneManagementExtension.log\nApp install failed"), "Intune");
  assert.equal(detectSource("[Win32App] Detection failed with 0x87D1041C"), "Intune");
  assert.equal(detectSource("Company Portal Microsoft.Intune.CompanyPortal sync failed"), "Company Portal");
  assert.equal(detectSource("ManageEngine Endpoint Central deployment failed"), "Endpoint Central");
  assert.equal(detectSource("Kandji Agent reported an error"), "Kandji");
  assert.equal(detectSource("Workspace ONE AirWatch command failed"), "Workspace ONE");
  assert.equal(detectSource("NinjaOne Agent task failed"), "NinjaOne");
  assert.equal(analyzeDocuments([{ name: "ime.log", text: "Windows IntuneManagementExtension error 0x87D1041C: detection rule not detected", encoding: "UTF-8" }]).platform, "Windows");
});

test("extracts indexed issues and explains the Intune detection code", () => {
  const result = analyzeDocuments([{ name: "intune.log", text: "2026-01-02T03:04:05Z Information install started\n2026-01-02T03:05:05Z Error 0x87D1041C: App installation failed because detection rule was not detected", encoding: "UTF-8" }]);
  assert.equal(result.issues.length, 1);
  assert.equal(result.issues[0].category, "Detection");
  assert.equal(result.issues[0].evidenceLines[0].lineNumber, 2);
  assert.match(result.issues[0].simplifiedExplanation, /detection rule/i);
  assert.equal(result.timeline[0].timestamp, "2026-01-02T03:04:05Z");
});

test("keeps evidence line numbers local to each file", () => {
  const result = analyzeDocuments([
    { name: "first.log", text: "header\nERROR first", encoding: "UTF-8" },
    { name: "second.log", text: "header\nERROR second", encoding: "UTF-8" },
  ]);
  assert.equal(result.lineCount, 4);
  assert.deepEqual(result.issues.map((issue) => issue.evidenceLines[0].lineNumber), [2, 2]);
});

test("classifies common update, sync, MDM command, and pending scenarios", () => {
  const scenarios = [
    ["ERROR app update failed because supersedence could not be applied", "Update / supersedence"],
    ["ERROR Windows Update installation failed", "OS update"],
    ["WARNING Company Portal sync failed", "Company Portal sync"],
    ["ERROR MDM command timed out", "MDM command"],
    ["App deployment pending", "Deployment pending"],
  ];
  for (const [message, category] of scenarios) {
    const result = analyzeDocuments([{ name: "events.log", text: message, encoding: "UTF-8" }]);
    assert.equal(result.issues[0]?.category, category);
  }
});

test("redacts credentials, email, IP, and labeled device identifiers", () => {
  const redacted = redactSensitiveValues("Bearer eyJhbGciOi.test\napi_key=abc123 user=alex@example.com ip=10.1.2.3 serial_number=SN123 tenant_id=abc");
  for (const secret of ["eyJhbGciOi.test", "abc123", "alex@example.com", "10.1.2.3", "SN123"]) assert.equal(redacted.includes(secret), false);
  assert.match(redacted, /\[EMAIL\]/);
  assert.match(redacted, /\[IP\]/);
});

test("reads text in bounded slices and detects UTF-16 BOM", async () => {
  const bytes = new Uint8Array([0xff, 0xfe, 0x41, 0x00, 0x42, 0x00]);
  assert.equal(detectEncoding(bytes).decoder, "utf-16le");
  const progress: number[] = [];
  const result = await readBlobInChunks(new Blob(["line one\nline two"]), (value) => progress.push(value), 4);
  assert.equal(result.text, "line one\nline two");
  assert.equal(progress.length, 5);
  assert.equal(progress.at(-1), 1);
  await assert.rejects(() => readBlobInChunks(new Blob(["x"]), undefined, 0), /Chunk size/);
});

test("extracts supported ZIP entries and rejects ETL", async () => {
  const archive = zipSync({ "ime.log": new TextEncoder().encode("Intune install failed") });
  const zipFile = new File([archive], "logs.zip");
  const documents = await readLogFiles([zipFile]);
  assert.equal(documents[0].name, "ime.log");
  assert.match(documents[0].text, /Intune install failed/);
  await assert.rejects(() => readLogFiles([new File(["binary"], "trace.etl")]), /Convert it to text or CSV/);
});

test("rejects oversized files and ZIP entry floods", async () => {
  await assert.rejects(() => readLogFiles([new File([new Uint8Array(MAX_FILE_BYTES + 1)], "large.log")]), /20 MiB limit/);
  const entries: Record<string, Uint8Array> = {};
  for (let index = 0; index < 51; index += 1) entries[`log-${index}.txt`] = new Uint8Array([0x61]);
  await assert.rejects(() => readLogFiles([new File([zipSync(entries)], "many.zip")]), /more than 50 entries/);
});

test("validates normalized model output and rejects incomplete responses", () => {
  const analysis = analyzeDocuments([{ name: "error.log", text: "ERROR 0x80070005 access denied", encoding: "UTF-8" }]);
  assert.equal(validateAnalysisResponse(analysis.issues), true);
  assert.equal(validateAnalysisResponse([{ severity: "Critical" }]), false);
});