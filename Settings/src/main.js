import '@goobkit/ui/tokens.css'
import '@goobkit/ui/base.css'
import { mount } from 'svelte'
import { followSuiteTheme } from '@goobkit/ui'
import { host, onUpdate, send } from './bridge.svelte.js'
import App from './App.svelte'

// The suite theme, applied by GoobKit's own code from what the host read (GoobBar only reads the shared file:
// `locked` keeps the page from offering to change it). GoobBar's own accent is blue.
const first = new Promise((ok) => onUpdate((s) => ok(s)))
send({ type: 'ready' })
const s = await first
await followSuiteTheme({
  accent: 'blue',
  get: async () => (host.s ?? s).theme,
  set: async () => { throw new Error('GoobBar only reads the theme') },
  subscribe: (fn) => onUpdate((st) => fn(st.theme)),
})
mount(App, { target: document.getElementById('app') })

// The page covers the window's title bar, so the host moves the window when a press lands on one of GoobKit's drag
// areas (`.gk-drag`: the strip beside the window buttons) and not on a control inside it.
const draggable = (el) => el instanceof Element && getComputedStyle(el).getPropertyValue('--wails-draggable').trim() === 'drag'
  && !el.closest('button, a, input, select, textarea, label, [role="button"], [role="switch"], [role="slider"], [contenteditable]')
addEventListener('mousedown', (e) => { if (e.button === 0 && e.detail === 1 && draggable(e.target)) send({ type: 'windowDrag' }) })
addEventListener('dblclick', (e) => { if (draggable(e.target)) send({ type: 'windowZoom' }) })
