import { contextBridge, ipcRenderer } from 'electron';
import { DesktopApi, IPC, JobEvent } from '../shared/ipc';

const api: DesktopApi = {
  appInfo: () => ipcRenderer.invoke(IPC.appInfo),
  checkRequirements: () => ipcRenderer.invoke(IPC.checkRequirements),
  startJob: req => ipcRenderer.invoke(IPC.startJob, req),
  cancelJob: id => ipcRenderer.invoke(IPC.cancelJob, id),
  onJobEvent: cb => {
    const handler = (_: unknown, e: JobEvent) => cb(e);
    ipcRenderer.on(IPC.jobEvent, handler);
    return () => ipcRenderer.removeListener(IPC.jobEvent, handler);
  }
};
contextBridge.exposeInMainWorld('desktop', api);
