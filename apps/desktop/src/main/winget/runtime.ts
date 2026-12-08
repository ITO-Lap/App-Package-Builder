import { app } from 'electron';
import { execFileSync } from 'node:child_process';
import * as fs from 'node:fs';
import * as path from 'node:path';

/** `<resources>/runtime`, present only in builds that bundle PowerShell + WinTuner. */
export function bundledRuntimeDir(): string | null {
  const dir = path.join(process.resourcesPath ?? '', 'runtime');
  return fs.existsSync(path.join(dir, 'Modules')) ? dir : null;
}

function bundledPwsh(runtime: string): string | null {
  const osName = process.platform === 'win32' ? 'win' : 'osx';
  const arch = process.arch === 'arm64' ? 'arm64' : 'x64';
  const exe = process.platform === 'win32' ? 'pwsh.exe' : 'pwsh';
  const candidate = path.join(runtime, `pwsh-${osName}-${arch}`, exe);
  return fs.existsSync(candidate) ? candidate : null;
}

function onPath(name: string): string | null {
  try {
    const finder = process.platform === 'win32' ? 'where' : 'which';
    const out = execFileSync(finder, [name], { encoding: 'utf8', timeout: 5000, windowsHide: true });
    return out.split(/\r?\n/)[0] || null;
  } catch { return null; }
}

/** Bundled PowerShell first, then the system's. `null` = PowerShell 7 is not available. */
export function findPwsh(): string | null {
  const runtime = bundledRuntimeDir();
  const bundled = runtime ? bundledPwsh(runtime) : null;
  if (bundled) return bundled;
  const fromPath = onPath('pwsh');
  if (fromPath) return fromPath;
  const known = process.platform === 'win32'
    ? [path.join(process.env.ProgramFiles ?? 'C:\\Program Files', 'PowerShell', '7', 'pwsh.exe')]
    : ['/opt/homebrew/bin/pwsh', '/usr/local/bin/pwsh'];
  return known.find(p => fs.existsSync(p)) ?? null;
}

/** The packager script ships next to the app (extraResources) or in resources/ in dev. */
export function packagerScriptPath(): string {
  const packaged = path.join(process.resourcesPath ?? '', 'winget-packager.ps1');
  if (app.isPackaged && fs.existsSync(packaged)) return packaged;
  return path.join(app.getAppPath(), 'resources', 'winget-packager.ps1');
}

export function runtimeEnv(extra: Record<string, string>): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env, NO_COLOR: '1', TERM: 'dumb', ...extra };
  const runtime = bundledRuntimeDir();
  if (runtime) env.BPB_RUNTIME_DIR = runtime;
  env.BPB_USER_MODULES_DIR = path.join(app.getPath('userData'), 'Modules');
  return env;
}

export const PWSH_MISSING_MESSAGE = process.platform === 'win32'
  ? 'PowerShell 7 (pwsh) was not found. Install it with "winget install Microsoft.PowerShell" or use a build that bundles it, then press Check Again.'
  : 'PowerShell 7 (pwsh) was not found. Install it with "brew install powershell" or use a build that bundles it, then press Check Again.';
