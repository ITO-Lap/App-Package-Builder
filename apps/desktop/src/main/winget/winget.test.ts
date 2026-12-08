import { test } from 'node:test';
import * as assert from 'node:assert';
import * as path from 'node:path';
import { parseWinGetCommand, tokenize } from './parser';
import { buildPackagePlan, sanitizeFolderName } from './packager';

test('parses a full winget install command', () => {
  const p = parseWinGetCommand('winget install -e --id Microsoft.VisualStudio.Professional --version 17.9 -a arm64 --scope user --locale en-US --installer-type wix --override "--quiet --wait"');
  assert.deepStrictEqual(
    { id: p.packageId, v: p.version, a: p.architecture, s: p.scope, l: p.locale, t: p.installerType, o: p.installerArguments },
    { id: 'Microsoft.VisualStudio.Professional', v: '17.9', a: 'arm64', s: 'User', l: 'en-US', t: 'Msi', o: '--quiet --wait' });
});

test('supports --flag=value, positional ids and ignored flags', () => {
  const p = parseWinGetCommand('winget upgrade 7zip.7zip --version=24.08 --accept-package-agreements --source winget');
  assert.strictEqual(p.packageId, '7zip.7zip');
  assert.strictEqual(p.version, '24.08');
  assert.deepStrictEqual(p.ignoredFlags, ['--accept-package-agreements', '--source']);
});

test('rejects bad input with readable messages', () => {
  assert.throws(() => parseWinGetCommand(''), /Enter a winget command/);
  assert.throws(() => parseWinGetCommand('winget search foo'), /Only "winget install"/);
  assert.throws(() => parseWinGetCommand('winget install --id foo'), /not a valid WinGet package ID/);
  assert.throws(() => parseWinGetCommand('winget install --id A.B --version'), /--version requires a value/);
  assert.throws(() => parseWinGetCommand('winget install --id A.B -a mips'), /not a supported value/);
  assert.throws(() => parseWinGetCommand('winget install --id "A.B'), /unterminated quote/);
  assert.throws(() => parseWinGetCommand('winget install'), /No package ID/);
});

test('package ids cannot carry shell metacharacters', () => {
  assert.throws(() => parseWinGetCommand('winget install --id "A.B;calc"'), /not a valid WinGet package ID/);
  assert.throws(() => parseWinGetCommand('winget install --id "A.B$(x)"'), /not a valid WinGet package ID/);
});

test('tokenizer keeps backslashes literal', () => {
  assert.deepStrictEqual(tokenize('a "b c" C:\\x\\y'), ['a', 'b c', 'C:\\x\\y']);
});

test('plan builds the bridge environment and a safe output folder', () => {
  const base = path.resolve('/tmp/out');
  const plan = buildPackagePlan({ command: 'winget install --id Git.Git --version 2.45.0 --scope machine', scriptMode: false, outputDir: base }, base);
  assert.strictEqual(plan.outputDir, base);
  assert.strictEqual(plan.resultDir, path.join(base, 'Git.Git'));
  assert.strictEqual(plan.env.BPB_OUTPUT_DIR, base);
  assert.strictEqual(plan.env.BPB_PACKAGE_ID, 'Git.Git');
  assert.strictEqual(plan.env.BPB_CONTEXT, 'System');
  assert.strictEqual(plan.env.BPB_ARCHITECTURE, 'x64');
  assert.strictEqual(plan.env.BPB_PACKAGE_SCRIPT, '0');
});

test('Visual Studio gets workload arguments unless script mode or an override is given', () => {
  const base = path.resolve('/tmp/out');
  const vs = 'winget install --id Microsoft.VisualStudio.Professional';
  assert.match(buildPackagePlan({ command: vs, scriptMode: false }, base).env.BPB_INSTALLER_ARGUMENTS, /--add Microsoft\.VisualStudio\.Workload\.ManagedDesktop/);
  assert.strictEqual(buildPackagePlan({ command: vs, scriptMode: true }, base).env.BPB_INSTALLER_ARGUMENTS, '');
  assert.strictEqual(buildPackagePlan({ command: `${vs} --override "--quiet"`, scriptMode: false }, base).env.BPB_INSTALLER_ARGUMENTS, '--quiet');
});

test('relative output directories are rejected; folder names are sanitized', () => {
  assert.throws(() => buildPackagePlan({ command: 'winget install --id A.B', scriptMode: false, outputDir: 'relative/dir' }), /absolute/);
  assert.strictEqual(sanitizeFolderName('../Evil Name:*', 'x'), 'Evil-Name');
  assert.strictEqual(sanitizeFolderName('???', 'fallback'), 'fallback');
});
