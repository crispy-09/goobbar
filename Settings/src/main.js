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
