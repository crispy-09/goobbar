// The page's only link to GoobBar: the host sends the whole state (window.goobbarUpdate) whenever anything changes,
// and the page asks for changes with send({type, ...}). Nothing here reads files or keeps its own copy.
export const host = $state({ ready: false, s: null })
const listeners = new Set()

window.goobbarUpdate = (s) => {
  host.s = s
  host.ready = true
  for (const fn of listeners) fn(s)
}
export function onUpdate(fn) { listeners.add(fn); return () => listeners.delete(fn) }

export function send(msg) {
  window.webkit?.messageHandlers?.goobbar?.postMessage(msg)
}
