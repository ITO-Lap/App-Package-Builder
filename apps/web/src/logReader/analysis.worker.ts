import { analyzeDocuments } from "./analysis";
import type { LogDocument } from "./analysis";

self.onmessage = (event: MessageEvent<{ documents: LogDocument[]; source: string; platform: string }>) => {
  try {
    self.postMessage({ ok: true, analysis: analyzeDocuments(event.data.documents, event.data.source, event.data.platform) });
  } catch (error) {
    self.postMessage({ ok: false, error: error instanceof Error ? error.message : "Unable to analyze these logs." });
  }
};