import { execFile } from 'node:child_process';
import { RequirementCheck } from '../shared/ipc';

function probe(command: string, args: string[]): Promise<{ ok: boolean; detail: string }> {
  return new Promise(resolve => {
    execFile(command, args, { timeout: 15000, windowsHide: true }, (err, stdout) => {
      if (err) resolve({ ok: false, detail: `${command} not found or failed to run` });
      else resolve({ ok: true, detail: stdout.toString().trim().split(/\r?\n/)[0] });
    });
  });
}

/** Tools the app shells out to. Mac-only tools are not reported on Windows. */
export async function checkRequirements(platform: NodeJS.Platform): Promise<RequirementCheck[]> {
  const defs: { id: string; label: string; command: string; args: string[]; platforms: RequirementCheck['platforms'] }[] = [
    { id: 'pwsh', label: 'PowerShell 7 (pwsh)', command: 'pwsh', args: ['-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()'], platforms: ['darwin', 'win32'] },
    { id: 'brew', label: 'Homebrew', command: 'brew', args: ['--version'], platforms: ['darwin'] },
    { id: 'pkgbuild', label: 'pkgbuild', command: 'pkgbuild', args: ['--help'], platforms: ['darwin'] }
  ];
  const applicable = defs.filter(d => d.platforms.includes(platform as 'darwin' | 'win32'));
  return Promise.all(applicable.map(async d => {
    const r = await probe(d.command, d.args);
    return { id: d.id, label: d.label, ok: r.ok, detail: r.detail, platforms: d.platforms };
  }));
}
