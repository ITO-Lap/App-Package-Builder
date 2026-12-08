#!/usr/bin/env node
// Downloads the pinned PowerShell 7 (SHA-256 verified) and the WinTuner module
// into runtime/<os>-<arch>/ for electron-builder's extraResources.
//   node scripts/fetch-runtime.mjs [--platform mac|win] [--arch arm64|x64]
// Defaults to the current platform/arch. WinTuner is saved with the freshly
// downloaded pwsh, so it must be run on the target OS (CI matrix does this).
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';

const PWSH_VERSION = process.env.PWSH_VERSION ?? '7.6.6';
const WINTUNER_VERSION = process.env.WINTUNER_VERSION ?? '1.4.1';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const arg = (name, fallback) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : fallback; };
const platform = arg('platform', process.platform === 'win32' ? 'win' : 'mac');
const osTag = platform === 'win' ? 'win' : 'osx';
// macOS ships both CPU builds (universal app); Windows ships x64.
const requested = arg('arch', null);
const arches = requested ? [requested] : platform === 'mac' ? ['arm64', 'x64'] : ['x64'];
const base = `https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}`;
const dest = path.join(root, 'runtime', platform);

async function download(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Download failed (${res.status}) for ${url}`);
  return Buffer.from(await res.arrayBuffer());
}

let hashes;
async function fetchPwsh(arch) {
  const file = platform === 'win' ? `PowerShell-${PWSH_VERSION}-win-${arch}.zip` : `powershell-${PWSH_VERSION}-osx-${arch}.tar.gz`;
  const pwshDir = path.join(dest, `pwsh-${osTag}-${arch}`);
  const exe = path.join(pwshDir, platform === 'win' ? 'pwsh.exe' : 'pwsh');
  if (fs.existsSync(exe)) { console.log(`pwsh ${arch}: cached`); return exe; }
  if (!hashes) {
    // hashes.sha256 is published as UTF-16 on some releases; normalise.
    const raw = await download(`${base}/hashes.sha256`);
    hashes = (raw[0] === 0xff && raw[1] === 0xfe ? raw.toString('utf16le') : raw.toString('utf8')).replace(/\r/g, '');
  }
  const line = hashes.split('\n').find(l => l.trim().split(/\s+/).pop()?.replace(/^\*/, '') === file);
  if (!line) throw new Error(`No published SHA-256 for ${file}`);
  const expected = line.trim().split(/\s+/)[0].toLowerCase();
  const data = await download(`${base}/${file}`);
  if (createHash('sha256').update(data).digest('hex') !== expected) throw new Error(`SHA-256 mismatch for ${file}`);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'bpb-pwsh-'));
  const archive = path.join(tmp, file);
  fs.writeFileSync(archive, data);
  fs.mkdirSync(pwshDir, { recursive: true });
  // bsdtar (macOS, Windows 10+) and GNU tar both extract zip/tar.gz this way.
  execFileSync('tar', ['-xf', archive, '-C', pwshDir], { stdio: 'inherit' });
  if (platform !== 'win') fs.chmodSync(exe, 0o755);
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`pwsh ${PWSH_VERSION} (${platform}-${arch}) downloaded and verified`);
  return exe;
}

const exes = {};
for (const arch of arches) exes[arch] = await fetchPwsh(arch);
// WinTuner is a pure PowerShell module, so one copy serves every CPU. Save it
// with a pwsh that can run on this host.
const hostArch = process.arch === 'arm64' ? 'arm64' : 'x64';
const pwshExe = exes[hostArch] ?? Object.values(exes)[0];

const modules = path.join(dest, 'Modules');
if (!fs.existsSync(path.join(modules, 'WinTuner'))) {
  fs.mkdirSync(modules, { recursive: true });
  execFileSync(pwshExe, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command',
    `Save-Module -Name WinTuner -RequiredVersion ${WINTUNER_VERSION} -Path '${modules.replace(/'/g, "''")}' -Repository PSGallery -AcceptLicense -ErrorAction Stop`],
    { stdio: 'inherit' });
  console.log(`WinTuner ${WINTUNER_VERSION} saved`);
} else console.log('WinTuner: cached');
