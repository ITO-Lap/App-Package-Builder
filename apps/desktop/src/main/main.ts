import { app, BrowserWindow, dialog, ipcMain, shell } from 'electron';
import * as path from 'node:path';
import { AppInfo, IPC, JobEvent, Platform, StartJobRequest } from '../shared/ipc';
import { JobManager } from './jobs';
import { checkRequirements } from './requirements';

let win: BrowserWindow | null = null;
const jobs = new JobManager((e: JobEvent) => win?.webContents.send(IPC.jobEvent, e));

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
  version: app.getVersion()
}));
ipcMain.handle(IPC.checkRequirements, () => checkRequirements(process.platform));
ipcMain.handle(IPC.startJob, (_e, req: StartJobRequest) => jobs.start(req));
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
