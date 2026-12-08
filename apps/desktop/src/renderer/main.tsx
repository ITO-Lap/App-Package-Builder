import React from 'react';
import { createRoot } from 'react-dom/client';
import { App } from './App';
import { store } from './store';
import './styles.css';

window.desktop.onJobEvent(e => store.handleEvent(e));
// Anything that slips through still gets a visible alert.
window.addEventListener('unhandledrejection', ev => store.showError('Unexpected error', String(ev.reason)));
window.addEventListener('error', ev => store.showError('Unexpected error', ev.message));

createRoot(document.getElementById('root')!).render(<App />);
