import { useEffect, useState } from 'react';
import { AppInfo, Platform, RequirementCheck } from '../shared/ipc';
import { store, useStore } from './store';
import { WinGetPackager } from './WinGetPackager';

type Section = { id: string; label: string; platforms: Platform[] };
// Mac-only modules are hidden on Windows (they need pkgbuild/codesign/brew).
const SECTIONS: Section[] = [
  { id: 'overview', label: 'Overview', platforms: ['darwin', 'win32'] },
  { id: 'winget', label: 'WinGet Packager', platforms: ['darwin', 'win32'] },
  { id: 'local', label: 'Local Installer', platforms: ['darwin', 'win32'] },
  { id: 'intune', label: 'Intune', platforms: ['darwin', 'win32'] },
  { id: 'macos', label: 'macOS Package (Homebrew)', platforms: ['darwin'] },
  { id: 'signing', label: 'Signing & Notarization', platforms: ['darwin'] },
  { id: 'about', label: 'About', platforms: ['darwin', 'win32'] }
];

export function App() {
  const [info, setInfo] = useState<AppInfo | null>(null);
  const [section, setSection] = useState('overview');
  const { jobs, error } = useStore();

  useEffect(() => { window.desktop.appInfo().then(setInfo).catch(e => store.showError('Startup problem', String(e))); }, []);
  if (!info) return <div className="loading">Loading…</div>;

  const running = Object.values(jobs).filter(j => j.status === 'running');
  return (
    <div className="shell">
      <nav className="sidebar">
        <h1>App Package Builder</h1>
        {SECTIONS.filter(s => s.platforms.includes(info.platform)).map(s => (
          <button key={s.id} className={s.id === section ? 'active' : ''} onClick={() => setSection(s.id)}>{s.label}</button>
        ))}
        {running.length > 0 && <div className="badge">{running.length} job(s) running</div>}
      </nav>
      <main>
        {section === 'overview' && <Overview info={info} />}
        {section === 'about' && <About info={info} />}
        {section === 'winget' && <WinGetPackager info={info} />}
        {!['overview', 'about', 'winget'].includes(section) && <ComingSoon label={SECTIONS.find(s => s.id === section)!.label} />}
      </main>
      {error && (
        <div className="overlay" role="alertdialog" aria-modal="true">
          <div className="dialog">
            <h2>{error.title}</h2>
            <p>{error.message}</p>
            <button onClick={() => store.dismissError()}>OK</button>
          </div>
        </div>
      )}
    </div>
  );
}

function Overview({ info }: { info: AppInfo }) {
  const [checks, setChecks] = useState<RequirementCheck[] | null>(null);
  useEffect(() => { window.desktop.checkRequirements().then(setChecks).catch(e => store.showError('Requirement check failed', String(e))); }, []);
  return (
    <section>
      <h2>Overview</h2>
      <p>Running on {info.platform === 'darwin' ? 'macOS' : 'Windows'} ({info.arch}).</p>
      <h3>Requirements</h3>
      {!checks ? <p>Checking…</p> : (
        <ul className="checks">
          {checks.map(c => <li key={c.id} className={c.ok ? 'ok' : 'bad'}>{c.ok ? '✓' : '✗'} {c.label} — {c.detail}</li>)}
        </ul>
      )}
    </section>
  );
}

function ComingSoon({ label }: { label: string }) {
  return <section><h2>{label}</h2><p>This module is being ported from the Swift app and is not available in this build yet.</p></section>;
}

function About({ info }: { info: AppInfo }) {
  return (
    <section>
      <h2>About</h2>
      <dl className="about">
        <dt>Tool</dt><dd>App Package Builder</dd>
        <dt>Version</dt><dd>{info.version}</dd>
        <dt>Developer</dt><dd>Avinash Kumar Verma</dd>
        <dt>Platform</dt><dd>{info.platform} / {info.arch}</dd>
      </dl>
    </section>
  );
}
