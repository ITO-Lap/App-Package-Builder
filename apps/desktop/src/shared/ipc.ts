export type Platform = 'darwin' | 'win32' | 'linux';

export interface AppInfo {
  platform: Platform;
  arch: string;
  version: string;
  defaultOutputDir: string;
}

export interface RequirementCheck {
  id: string;
  label: string;
  ok: boolean;
  detail: string;
  /** Only meaningful on these platforms. */
  platforms: Platform[];
}

export interface DependencyStatus {
  platform: string;
  powershell: boolean;
  powershellVersion: string;
  winTuner: boolean;
  winTunerVersion: string;
  ready: boolean;
  message?: string;
}

export interface WinGetPackageRequest {
  /** A pasted `winget install ...` command; parsed and validated in the main process. */
  command: string;
  /** Package WinTuner's winget script instead of the installer. */
  scriptMode: boolean;
  /** Absolute base directory; defaults to ~/Desktop/Packages/Windows. */
  outputDir?: string;
}

export interface JobEvent {
  jobId: string;
  kind: 'log' | 'done' | 'error';
  line?: string;
  exitCode?: number;
  message?: string;
  /** Output files (.intunewin / .msi) found when the job succeeded. */
  artifacts?: string[];
}

/** Channel names, shared by main and preload. */
export const IPC = {
  appInfo: 'app:info',
  checkRequirements: 'app:requirements',
  wingetCheck: 'winget:check',
  wingetInstall: 'winget:install',
  wingetPackage: 'winget:package',
  cancelJob: 'job:cancel',
  jobEvent: 'job:event',
  chooseDirectory: 'app:chooseDirectory',
  showInFolder: 'app:showInFolder'
} as const;

/**
 * Deliberately no generic "run this command" call: the renderer can only ask
 * for specific, validated operations, so a compromised page cannot spawn
 * arbitrary processes.
 */
export interface DesktopApi {
  appInfo(): Promise<AppInfo>;
  checkRequirements(): Promise<RequirementCheck[]>;
  wingetCheck(): Promise<DependencyStatus>;
  /** Starts the job; progress and the outcome arrive as job events. Rejects with a readable message on invalid input. */
  wingetInstall(jobId: string): Promise<void>;
  wingetPackage(jobId: string, req: WinGetPackageRequest): Promise<void>;
  cancelJob(jobId: string): Promise<void>;
  chooseDirectory(): Promise<string | null>;
  showInFolder(path: string): Promise<void>;
  onJobEvent(cb: (e: JobEvent) => void): () => void;
}
