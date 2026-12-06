// node Settings/build.mjs: builds the settings page (vite, with GoobKit's node_modules) and writes it as one
// self-contained file, Settings/settings.html, which build.sh copies into the app. One file, because a page loaded
// from disk can't load module scripts from other files in WKWebView.
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, readdirSync, existsSync, symlinkSync } from 'node:fs'
import { resolve } from 'node:path'
const here = import.meta.dirname
// GoobKit's packages (svelte, @lucide/svelte, vite) are used where they are: node_modules here is a link to them
if (!existsSync(resolve(here, 'node_modules'))) symlinkSync('../../GoobKit/node_modules', resolve(here, 'node_modules'))
const vite = resolve(here, '../../GoobKit/node_modules/vite/bin/vite.js')
execFileSync(process.execPath, [vite, 'build', '--config', resolve(here, 'vite.config.mjs')], { stdio: 'inherit', cwd: here })
const dist = resolve(here, 'dist'), assets = resolve(dist, 'assets')
let html = readFileSync(resolve(dist, 'index.html'), 'utf8')
for (const f of readdirSync(assets)) {
  const body = readFileSync(resolve(assets, f), 'utf8')
  if (f.endsWith('.js')) html = html.replace(new RegExp(`<script[^>]*src="\\./assets/${f}"[^>]*></script>`), () => `<script type="module">${body.replaceAll('</script', '<\\/script')}</script>`)
  if (f.endsWith('.css')) html = html.replace(new RegExp(`<link[^>]*href="\\./assets/${f}"[^>]*>`), () => `<style>${body}</style>`)
}
if (/assets\//.test(html)) throw new Error('an asset was left out of settings.html')
writeFileSync(resolve(here, 'settings.html'), html)
console.log(`settings.html: ${html.length} bytes`)
