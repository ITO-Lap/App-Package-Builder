import { contextBridge, ipcRenderer } from 'electron';
import { DesktopApi, IPC, JobEvent } from '../shared/ipc';

const api: DesktopApi = {
  appInfo: () => ipcRenderer.invoke(IPC.appInfo),
  checkRequirements: () => ipcRenderer.invoke(IPC.checkRequirements),
  wingetCheck: () => ipcRenderer.invoke(IPC.wingetCheck),
  wingetInstall: id => ipcRenderer.invoke(IPC.wingetInstall, id),
  wingetPackage: (id, req) => ipcRenderer.invoke(IPC.wingetPackage, id, req),
  chooseDirectory: () => ipcRenderer.invoke(IPC.chooseDirectory),
  showInFolder: p => ipcRenderer.invoke(IPC.showInFolder, p),
  cancelJob: id => ipcRenderer.invoke(IPC.cancelJob, id),
  onJobEvent: cb => {
    const handler = (_: unknown, e: JobEvent) => cb(e);
    ipcRenderer.on(IPC.jobEvent, handler);
    return () => ipcRenderer.removeListener(IPC.jobEvent, handler);
  }
};
contextBridge.exposeInMainWorld('desktop', api);
