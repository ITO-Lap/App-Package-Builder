export type Platform = 'darwin' | 'win32' | 'linux';

export interface AppInfo {
  platform: Platform;
  arch: string;
  version: string;
}

export interface RequirementCheck {
  id: string;
  label: string;
  ok: boolean;
  detail: string;
  /** Only meaningful on these platforms. */
  platforms: Platform[];
}

export interface JobEvent {
  jobId: string;
  kind: 'log' | 'done' | 'error';
  line?: string;
  exitCode?: number;
  message?: string;
}

export interface StartJobRequest {
  jobId: string;
  name: string;
  command: string;
  args: string[];
  cwd?: string;
}

/** Channel names, shared by main and preload. */
export const IPC = {
  appInfo: 'app:info',
  checkRequirements: 'app:requirements',
  startJob: 'job:start',
  cancelJob: 'job:cancel',
  jobEvent: 'job:event',
  runningJobs: 'job:running'
} as const;

export interface DesktopApi {
  appInfo(): Promise<AppInfo>;
  checkRequirements(): Promise<RequirementCheck[]>;
  startJob(req: StartJobRequest): Promise<void>;
  cancelJob(jobId: string): Promise<void>;
  onJobEvent(cb: (e: JobEvent) => void): () => void;
}
