import { useSyncExternalStore } from 'react';
import { JobEvent } from '../shared/ipc';

export interface Job {
  id: string;
  name: string;
  status: 'running' | 'done' | 'failed';
  log: string[];
  error?: string;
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
  async startJob(id: string, name: string, command: string, args: string[]) {
    set({ ...state, jobs: { ...state.jobs, [id]: { id, name, status: 'running', log: [`$ ${command} ${args.join(' ')}`] } } });
    try {
      await window.desktop.startJob({ jobId: id, name, command, args });
    } catch (err) {
      this.handleEvent({ jobId: id, kind: 'error', message: err instanceof Error ? err.message : String(err) });
    }
  },
  handleEvent(e: JobEvent) {
    const job = state.jobs[e.jobId];
    if (!job) return;
    if (e.kind === 'log') {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, log: [...job.log, e.line ?? ''] } } });
    } else if (e.kind === 'done') {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, status: 'done' } } });
    } else {
      set({ ...state, jobs: { ...state.jobs, [e.jobId]: { ...job, status: 'failed', error: e.message } }, error: { title: `${job.name} failed`, message: e.message ?? 'Unknown error' } });
    }
  }
};

export const useStore = () => useSyncExternalStore(store.subscribe, store.get);
