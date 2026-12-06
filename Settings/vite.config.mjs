// Builds GoobBar's settings page with GoobKit's own toolchain and components (../../GoobKit), into dist/.
// build.mjs then folds it into one HTML file for the app's Resources.
import { resolve } from 'node:path'
const kit = resolve(import.meta.dirname, '../../GoobKit')
const { svelte } = await import(resolve(kit, 'node_modules/@sveltejs/vite-plugin-svelte/src/index.js'))

export default {
  root: import.meta.dirname,
  base: './',
  plugins: [svelte()],
  resolve: {
    alias: [
      { find: /^@goobkit\/ui\/(tokens|base)\.css$/, replacement: resolve(kit, 'ui/src/$1.css') },
      { find: /^@goobkit\/ui$/, replacement: resolve(kit, 'ui/src/index.js') },
    ],
    conditions: ['svelte', 'browser'],
  },
  build: { outDir: 'dist', emptyOutDir: true, assetsInlineLimit: 100000000, cssCodeSplit: false, modulePreload: false,
           rollupOptions: { output: { codeSplitting: false } } },
  logLevel: 'warn',
}
