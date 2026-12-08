import { useCallback, useEffect, useState } from 'react';
import { AppInfo, DependencyStatus } from '../shared/ipc';
import { store, useStore } from './store';

const PACKAGE_JOB = 'winget-package';
const INSTALL_JOB = 'winget-install';
const EXAMPLE = 'winget install -e --id Microsoft.VisualStudio.Professional';

export function WinGetPackager({ info }: { info: AppInfo }) {
  const { jobs } = useStore();
  const [deps, setDeps] = useState<DependencyStatus | null>(null);
  const [command, setCommand] = useState('');
  const [scriptMode, setScriptMode] = useState(false);
  const [outputDir, setOutputDir] = useState('');

  const recheck = useCallback(() => {
    setDeps(null);
    window.desktop.wingetCheck().then(setDeps).catch(e => store.showError('Dependency check failed', String(e)));
  }, []);
  useEffect(recheck, [recheck]);

  const job = jobs[PACKAGE_JOB];
  const install = jobs[INSTALL_JOB];
  const running = job?.status === 'running';
  // Re-check automatically once an install finishes.
  useEffect(() => { if (install?.status === 'done') recheck(); }, [install?.status, recheck]);

  if (!deps) return <section><h2>WinGet Packager</h2><p>Checking dependencies…</p></section>;

  if (!deps.ready) {
    return (
      <section>
        <h2>WinGet Packager</h2>
        <p>{deps.message ?? 'Dependencies are not ready.'}</p>
        <p className="muted">PowerShell 7: {deps.powershell ? `found (${deps.powershellVersion})` : 'not found'} · WinTuner: {deps.winTuner ? `found (${deps.winTunerVersion})` : 'not found'}</p>
        <div className="row">
          {deps.powershell && !deps.winTuner && (
            <button disabled={install?.status === 'running'}
              onClick={() => store.startJob(INSTALL_JOB, 'Install WinTuner', () => window.desktop.wingetInstall(INSTALL_JOB))}>
              {install?.status === 'running' ? 'Installing…' : 'Install WinTuner'}
            </button>
          )}
          <button onClick={recheck}>Check Again</button>
        </div>
        {install && <LogView lines={install.log} />}
      </section>
    );
  }

  const start = () => store.startJob(
    PACKAGE_JOB, 'WinGet package',
    () => window.desktop.wingetPackage(PACKAGE_JOB, { command, scriptMode, outputDir: outputDir || undefined })
  );

  return (
    <section>
      <h2>WinGet Packager</h2>
      <p className="muted">Paste a <code>winget install</code> command to build an Intune package (.intunewin) with WinTuner. Running on {info.platform === 'darwin' ? 'macOS' : 'Windows'} · WinTuner {deps.winTunerVersion}.</p>

      <label className="field">winget command
        <input type="text" value={command} placeholder={EXAMPLE} spellCheck={false} disabled={running}
          onChange={e => setCommand(e.target.value)} />
      </label>
      <label className="check">
        <input type="checkbox" checked={scriptMode} disabled={running} onChange={e => setScriptMode(e.target.checked)} />
        WinGet script mode (the PC runs winget at install time; for installers WinTuner cannot wrap)
      </label>
      <div className="row">
        <span className="muted">Output: {outputDir || info.defaultOutputDir}</span>
        <button disabled={running} onClick={async () => { const d = await window.desktop.chooseDirectory(); if (d) setOutputDir(d); }}>Change…</button>
      </div>
      <div className="row">
        <button className="primary" disabled={running || !command.trim()} onClick={start}>{running ? 'Packaging…' : 'Package'}</button>
        {running && <button onClick={() => window.desktop.cancelJob(PACKAGE_JOB)}>Cancel</button>}
      </div>

      {job && <LogView lines={job.log} />}
      {job?.status === 'failed' && <p className="bad">{job.error}</p>}
      {job?.status === 'done' && (
        <div className="results">
          <h3>Done</h3>
          {job.artifacts?.length ? (
            <ul>{job.artifacts.map(a => (
              <li key={a}><button className="link" onClick={() => window.desktop.showInFolder(a)}>{a}</button></li>
            ))}</ul>
          ) : <p className="muted">No .intunewin or .msi file was found in the output folder.</p>}
          <p className="muted">The package was created on this PC. Test install, uninstall and detection on Windows before production deployment.</p>
        </div>
      )}
    </section>
  );
}

function LogView({ lines }: { lines: string[] }) {
  return <pre className="log">{lines.join('\n')}</pre>;
}
