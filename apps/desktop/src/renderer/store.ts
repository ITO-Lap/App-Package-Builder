import { useSyncExternalStore } from 'react';
import { JobEvent } from '../shared/ipc';

export interface Job {
  id: string;
  name: string;
  status: 'running' | 'done' | 'failed';
  log: string[];
  error?: string;
  artifacts?: string[];
}

interface State { jobs: Record<string, Job>; error: { title: string; message: string } | null }

/**
 * App-level store, deliberately outside any screen component: job state and
 * logs survive navigation, and every failure funnels into one error alert.
 */
let state: State = { jobs: {}, error: null };
const listeners = new Set<() => void>();
const set = (next: State) => { state = next; listeners.forEach(l => l()); };

export const store = {
  subscribe: (l: () => void) => { listeners.add(l); return () => { listeners.delete(l); }; },
  get: () => state,
  showError(title: string, message: string) { set({ ...state, error: { title, message } }); },
  dismissError() { set({ ...state, error: null }); },
  /** Registers a job, then asks the main process to start it. Start-time rejections (bad input, missing PowerShell) become an alert. */
  async startJob(id: string, name: string, launch: () => Promise<void>, header?: string) {
    set({ ...state, jobs: { ...state.jobs, [id]: { id, name, status: 'running', log: header ? [header] : [] } } });
    try {
      await launch();
    } catch (err) {
      const message = (err instanceof Error ? err.message : String(err)).replace(/^Error invoking remote method '[^']+': (Error: )?/, '');
      this.handleEvent({ jobId: id, kind: 'error', message });
    }
  },
  handleEvent(e: JobEvent) {
    const job = state.jobs[e.jobId];
    if (!job) return;
    if (e.kind === 'log') {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, log: [...job.log, e.line ?? ''] } } });
    } else if (e.kind === 'done') {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, status: 'done', artifacts: e.artifacts } } });
    } else {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, status: 'failed', error: e.message } }, error: { title: `${job.name} failed`, message: e.message ?? 'Unknown error' } });
    }
  }
};

export const useStore = () => useSyncExternalStore(store.subscribe, store.get);
