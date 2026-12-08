import { ChildProcess, spawn } from 'node:child_process';
import { JobEvent, StartJobRequest } from '../shared/ipc';

interface RunningJob { name: string; child: ChildProcess; cancelled: boolean }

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

  start(req: StartJobRequest): void {
    if (this.jobs.has(req.jobId)) {
      this.emit({ jobId: req.jobId, kind: 'error', message: `Job ${req.jobId} is already running.` });
      return;
    }
    let child: ChildProcess;
    try {
      child = spawn(req.command, req.args, { cwd: req.cwd, windowsHide: true });
    } catch (err) {
      this.emit({ jobId: req.jobId, kind: 'error', message: errText(err) });
      return;
    }
    const job: RunningJob = { name: req.name, child, cancelled: false };
    this.jobs.set(req.jobId, job);

    const pump = (buf: Buffer) => {
      for (const line of buf.toString('utf8').split(/\r?\n/)) {
        if (line) this.emit({ jobId: req.jobId, kind: 'log', line });
      }
    };
    child.stdout?.on('data', pump);
    child.stderr?.on('data', pump);
    // e.g. ENOENT when the tool is not installed: always surface it.
    child.on('error', err => {
      this.jobs.delete(req.jobId);
      this.emit({ jobId: req.jobId, kind: 'error', message: `Could not start "${req.command}": ${errText(err)}` });
    });
    child.on('close', code => {
      if (!this.jobs.delete(req.jobId)) return; // already reported via 'error'
      if (job.cancelled) {
        this.emit({ jobId: req.jobId, kind: 'error', message: `${req.name} was cancelled.` });
      } else if (code === 0) {
        this.emit({ jobId: req.jobId, kind: 'done', exitCode: 0 });
      } else {
        this.emit({ jobId: req.jobId, kind: 'error', exitCode: code ?? -1, message: `${req.name} failed (exit code ${code}). See the log for details.` });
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
