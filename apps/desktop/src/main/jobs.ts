import { ChildProcess, spawn } from 'node:child_process';
import { JobEvent } from '../shared/ipc';

export interface JobSpec {
  jobId: string;
  name: string;
  command: string;
  args: string[];
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  /** Lines logged before the process starts (e.g. validation notes). */
  preamble?: string[];
  /** Extra fields for the success event, e.g. discovered output files. */
  onSuccess?: () => Partial<JobEvent>;
  /** Turns the tail of the output into a friendlier failure message. */
  explainFailure?: (tail: string) => string | undefined;
}

interface RunningJob { name: string; child: ChildProcess; cancelled: boolean }

const ANSI = /\u001B\[[0-9;?]*[ -/]*[@-~]/g;
const TAIL_LINES = 12;

/**
 * Runs external commands (pwsh, pkgbuild, ...) for the whole app. Lives in the
 * main process so a job is never tied to a screen: navigating in the UI cannot
 * stop it. The renderer only receives events.
 */
export class JobManager {
  private jobs = new Map<string, RunningJob>();

  constructor(private emit: (e: JobEvent) => void) {}

  get runningNames(): string[] {
    return [...this.jobs.values()].map(j => j.name);
  }

  isRunning(jobId: string): boolean { return this.jobs.has(jobId); }

  start(spec: JobSpec): void {
    const { jobId } = spec;
    if (this.jobs.has(jobId)) {
      this.emit({ jobId, kind: 'error', message: `${spec.name} is already running.` });
      return;
    }
    for (const line of spec.preamble ?? []) this.emit({ jobId, kind: 'log', line });

    let child: ChildProcess;
    try {
      child = spawn(spec.command, spec.args, { cwd: spec.cwd, env: spec.env, windowsHide: true });
    } catch (err) {
      this.emit({ jobId, kind: 'error', message: errText(err) });
      return;
    }
    const job: RunningJob = { name: spec.name, child, cancelled: false };
    this.jobs.set(jobId, job);

    const tail: string[] = [];
    const pump = (buf: Buffer) => {
      for (const raw of buf.toString('utf8').split(/\r?\n/)) {
        const line = raw.replace(ANSI, '');
        // WinTuner's module emits this harmless internal logging glitch.
        if (!line.trim() || line.includes('Write log to PowerShell failed')) continue;
        tail.push(line);
        if (tail.length > TAIL_LINES) tail.shift();
        this.emit({ jobId, kind: 'log', line });
      }
    };
    child.stdout?.on('data', pump);
    child.stderr?.on('data', pump);
    // e.g. ENOENT when the tool is not installed: always surface it.
    child.on('error', err => {
      this.jobs.delete(jobId);
      this.emit({ jobId, kind: 'error', message: `Could not start "${spec.command}": ${errText(err)}` });
    });
    child.on('close', code => {
      if (!this.jobs.delete(jobId)) return; // already reported via 'error'
      if (job.cancelled) {
        this.emit({ jobId, kind: 'error', message: `${spec.name} was cancelled.` });
      } else if (code === 0) {
        let extra: Partial<JobEvent> = {};
        try { extra = spec.onSuccess?.() ?? {}; } catch { /* output discovery is best effort */ }
        this.emit({ jobId, kind: 'done', exitCode: 0, ...extra });
      } else {
        const text = tail.join('\n');
        const detail = spec.explainFailure?.(text) ?? (tail.length ? tail.slice(-3).join(' | ') : '');
        this.emit({ jobId, kind: 'error', exitCode: code ?? -1, message: `${spec.name} failed (exit code ${code})${detail ? `: ${detail}` : '. See the log for details.'}` });
      }
    });
  }

  cancel(jobId: string): void {
    const job = this.jobs.get(jobId);
    if (!job) return;
    job.cancelled = true;
    job.child.kill();
  }

  cancelAll(): void {
    for (const id of [...this.jobs.keys()]) this.cancel(id);
  }
}

function errText(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}
