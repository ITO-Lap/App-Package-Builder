import { execFile } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { DependencyStatus, WinGetPackageRequest } from '../../shared/ipc';
import { ParsedWinGetCommand, parseWinGetCommand } from './parser';
import { PWSH_MISSING_MESSAGE, findPwsh, packagerScriptPath, runtimeEnv } from './runtime';

export const DEFAULT_OUTPUT_DIR = path.join(os.homedir(), 'Desktop', 'Packages', 'Windows');

/** Visual Studio's own silent switch installs only the core editor; add workloads. */
const VS_EDITIONS = new Set(['microsoft.visualstudio.community', 'microsoft.visualstudio.professional', 'microsoft.visualstudio.enterprise', 'microsoft.visualstudio.buildtools']);
const VS_ARGS = '--quiet --wait --norestart --includeRecommended --add Microsoft.VisualStudio.Workload.ManagedDesktop --add Microsoft.VisualStudio.Workload.NetWeb';

export interface PackagePlan {
  parsed: ParsedWinGetCommand;
  jobName: string;
  /** Base folder handed to WinTuner, which creates <base>/<PackageId>/<version>. */
  outputDir: string;
  /** Where this package's files end up, for result discovery. */
  resultDir: string;
  env: Record<string, string>;
  notes: string[];
}

export function sanitizeFolderName(raw: string, fallback: string): string {
  const cleaned = raw.trim().replace(/ /g, '-').replace(/[^\p{L}\p{N}\-._]/gu, '')
    .replace(/-{2,}/g, '-').replace(/^[-.]+|[-.]+$/g, '');
  return cleaned || fallback;
}

/** Validates the request and builds the environment the PowerShell bridge reads. Throws a readable Error. */
export function buildPackagePlan(req: WinGetPackageRequest, defaultOutput = DEFAULT_OUTPUT_DIR): PackagePlan {
  const parsed = parseWinGetCommand(req.command);
  const base = (req.outputDir?.trim() || defaultOutput);
  if (!path.isAbsolute(base)) throw new Error(`"${base}" is not an absolute output directory.`);
  const outputDir = path.resolve(base);
  const resultDir = path.join(outputDir, parsed.packageId);

  const notes: string[] = [];
  if (parsed.ignoredFlags.length) notes.push(`[info] Ignoring flags with no effect on packaging: ${parsed.ignoredFlags.join(' ')}`);

  let installerArguments = '';
  if (req.scriptMode) {
    notes.push('[info] WinGet script mode: the package runs `winget install` on the PC at install time; the PC needs winget and internet access.');
    if (VS_EDITIONS.has(parsed.packageId.toLowerCase())) {
      notes.push('[warn] winget\'s own silent switch installs only the Visual Studio core editor (no workloads). Use normal mode for a workload-complete install.');
    }
  } else if (parsed.installerArguments) {
    installerArguments = parsed.installerArguments;
  } else if (VS_EDITIONS.has(parsed.packageId.toLowerCase())) {
    installerArguments = VS_ARGS;
    notes.push(`[warn] ${parsed.packageId} is a bootstrapper: its manifest's silent switch installs only the core editor. Using: ${VS_ARGS}`);
  }

  return {
    parsed, outputDir, resultDir, notes,
    jobName: `WinGet package ${parsed.packageId}`,
    env: {
      BPB_PACKAGE_ID: parsed.packageId,
      BPB_OUTPUT_DIR: outputDir,
      BPB_VERSION: parsed.version ?? '',
      BPB_ARCHITECTURE: parsed.architecture ?? 'x64',
      BPB_CONTEXT: parsed.scope ?? 'System',
      BPB_INSTALLER_TYPE: parsed.installerType ?? '',
      BPB_LOCALE: parsed.locale ?? '',
      BPB_INSTALLER_ARGUMENTS: installerArguments,
      BPB_PACKAGE_SCRIPT: req.scriptMode ? '1' : '0'
    }
  };
}

/** Deployment artifacts (.intunewin first, then .msi) found under `dir`. */
export function discoverArtifacts(dir: string): string[] {
  const found: string[] = [];
  const walk = (d: string) => {
    let entries: fs.Dirent[];
    try { entries = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      if (e.name.startsWith('.')) continue;
      const full = path.join(d, e.name);
      if (e.isDirectory()) walk(full);
      else if (/\.(intunewin|msi)$/i.test(e.name)) found.push(full);
    }
  };
  walk(dir);
  return found.sort((a, b) => {
    const ai = a.toLowerCase().endsWith('.intunewin'), bi = b.toLowerCase().endsWith('.intunewin');
    return ai !== bi ? (ai ? -1 : 1) : a.localeCompare(b);
  });
}

/** Runs the bridge's read-only `check` action. Never throws: failures become a not-ready status. */
export function checkDependencies(): Promise<DependencyStatus> {
  const pwsh = findPwsh();
  const base: DependencyStatus = { platform: process.platform, powershell: false, powershellVersion: '', winTuner: false, winTunerVersion: '', ready: false };
  if (!pwsh) return Promise.resolve({ ...base, message: PWSH_MISSING_MESSAGE });
  return new Promise(resolve => {
    execFile(pwsh, ['-NoLogo', '-NoProfile', '-NonInteractive', '-File', packagerScriptPath(), '-Action', 'check'],
      { env: runtimeEnv({}), timeout: 60000, windowsHide: true }, (err, stdout, stderr) => {
        if (err) return resolve({ ...base, powershell: true, message: `Dependency check failed: ${(stderr || err.message).toString().trim()}` });
        try {
          const line = stdout.toString().trim().split(/\r?\n/).filter(Boolean).pop() ?? '';
          const j = JSON.parse(line);
          resolve({ platform: process.platform, powershell: true, powershellVersion: j.powershellVersion ?? '', winTuner: !!j.winTuner, winTunerVersion: j.winTunerVersion ?? '', ready: !!j.ready,
            message: j.winTuner ? undefined : 'The WinTuner PowerShell module is not installed. Press Install.' });
        } catch {
          resolve({ ...base, powershell: true, message: `Could not read the dependency check output: ${stdout.toString().slice(0, 200)}` });
        }
      });
  });
}

export function bridgeArgs(action: 'install' | 'update' | 'package'): string[] {
  return ['-NoLogo', '-NoProfile', '-NonInteractive', '-File', packagerScriptPath(), '-Action', action];
}
