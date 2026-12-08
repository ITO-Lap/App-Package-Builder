import { app, BrowserWindow, dialog, ipcMain, shell } from 'electron';
import * as path from 'node:path';
import { AppInfo, IPC, JobEvent, Platform, WinGetPackageRequest } from '../shared/ipc';
import { JobManager } from './jobs';
import { checkRequirements } from './requirements';
import { DEFAULT_OUTPUT_DIR, bridgeArgs, buildPackagePlan, checkDependencies, discoverArtifacts } from './winget/packager';
import { PWSH_MISSING_MESSAGE, findPwsh, runtimeEnv } from './winget/runtime';

let win: BrowserWindow | null = null;
// Only files the app itself reported as job output may be revealed in the file manager.
const knownOutputs = new Set<string>();
const jobs = new JobManager((e: JobEvent) => {
  e.artifacts?.forEach(a => knownOutputs.add(a));
  win?.webContents.send(IPC.jobEvent, e);
});

function createWindow(): void {
  win = new BrowserWindow({
    width: 1280, height: 820, minWidth: 900, minHeight: 600,
    title: 'App Package Builder',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });
  // Never navigate the app window to remote content; open links externally.
  win.webContents.setWindowOpenHandler(({ url }) => { shell.openExternal(url); return { action: 'deny' }; });
  const dev = process.env.VITE_DEV_SERVER_URL;
  if (dev) void win.loadURL(dev);
  else void win.loadFile(path.join(__dirname, '../renderer/index.html'));
  win.on('closed', () => { win = null; });
}

ipcMain.handle(IPC.appInfo, (): AppInfo => ({
  platform: process.platform as Platform,
  arch: process.arch,
  version: app.getVersion(),
  defaultOutputDir: DEFAULT_OUTPUT_DIR
}));
ipcMain.handle(IPC.checkRequirements, () => checkRequirements(process.platform));
ipcMain.handle(IPC.wingetCheck, () => checkDependencies());
ipcMain.handle(IPC.wingetInstall, (_e, jobId: string) => {
  const pwsh = findPwsh();
  if (!pwsh) throw new Error(PWSH_MISSING_MESSAGE);
  jobs.start({ jobId, name: 'Install WinTuner', command: pwsh, args: bridgeArgs('install'), env: runtimeEnv({}) });
});
ipcMain.handle(IPC.wingetPackage, (_e, jobId: string, req: WinGetPackageRequest) => {
  const pwsh = findPwsh();
  if (!pwsh) throw new Error(PWSH_MISSING_MESSAGE);
  // Throws a readable Error for a bad command, which reaches the UI as an alert.
  const plan = buildPackagePlan(req);
  jobs.start({
    jobId, name: plan.jobName, command: pwsh, args: bridgeArgs('package'), env: runtimeEnv(plan.env),
    preamble: [`$ ${req.command.trim()}`, ...plan.notes, `Output folder: ${plan.resultDir}`],
    onSuccess: () => ({ artifacts: discoverArtifacts(plan.resultDir) }),
    explainFailure: friendlyFailure
  });
});
ipcMain.handle(IPC.chooseDirectory, async () => {
  const r = await dialog.showOpenDialog({ properties: ['openDirectory', 'createDirectory'], defaultPath: DEFAULT_OUTPUT_DIR });
  return r.canceled ? null : r.filePaths[0] ?? null;
});
ipcMain.handle(IPC.showInFolder, (_e, p: string) => { if (knownOutputs.has(p)) shell.showItemInFolder(p); });
ipcMain.handle(IPC.cancelJob, (_e, jobId: string) => jobs.cancel(jobId));

// Quitting (including closing the window) while a job runs would silently kill
// it, so ask first.
let quitConfirmed = false;
app.on('before-quit', e => {
  const running = jobs.runningNames;
  if (quitConfirmed || running.length === 0) return;
  e.preventDefault();
  const choice = dialog.showMessageBoxSync({
    type: 'warning',
    message: 'A packaging job is still running',
    detail: `Quitting now will stop: ${running.join(', ')}. The partially built package will be incomplete.`,
    buttons: ['Keep Running', 'Quit and Stop'],
    defaultId: 0, cancelId: 0
  });
  if (choice === 1) { quitConfirmed = true; jobs.cancelAll(); app.quit(); }
});

function friendlyFailure(tail: string): string | undefined {
  if (/404/.test(tail) && /not found/i.test(tail)) {
    return 'WinGet no longer lists this package or version (404 Not Found). It may have been removed or replaced by a newer release. Search again and pick the current version.';
  }
  if (/copying content to a stream|task was canceled/i.test(tail)) {
    return 'The installer download was interrupted (network dropped or timed out). Check your connection or VPN and try again.';
  }
  return undefined;
}

app.setAboutPanelOptions({
  applicationName: 'App Package Builder',
  credits: 'Developed by Avinash Kumar Verma',
  copyright: 'Developed by Avinash Kumar Verma'
});

app.whenReady().then(() => {
  createWindow();
  app.on('activate', () => { if (BrowserWindow.getAllWindows().length === 0) createWindow(); });
});
app.on('window-all-closed', () => app.quit());
