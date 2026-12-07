# Third-party software and assets

GoobBar itself is under the MIT licence (`LICENSE`). The host, the media plugin, the SDK and the tools are plain Swift and C against Apple's system frameworks; **no third-party Swift or C code is used or vendored**. Third-party code reaches GoobBar only through its settings page.

## The settings page (`Settings/`, built into `Settings/settings.html`)

The page is built with [GoobKit](https://github.com/crispy-09/goobkit)'s toolchain and packages (GoobBar has no `package.json` of its own: `Settings/node_modules` is a link to GoobKit's), and the result, `Settings/settings.html`, is committed. Versions are those pinned by GoobKit's `package-lock.json` when the page was last built; licences are as declared by each package and read from the licence file it ships.

| Package | Version | Licence | In `settings.html` |
| --- | --- | --- | --- |
| [`svelte`](https://github.com/sveltejs/svelte) | 5.60.0 | MIT | Yes (runtime) |
| [`@lucide/svelte`](https://github.com/lucide-icons/lucide) | 1.86.0 | ISC | Yes (only the icons imported) |
| `@goobkit/ui` (GoobKit) | 0.1.0 | MIT | Yes |
| Material Color Utilities (a subset vendored in GoobKit, `ui/src/lib/mcu/`) | 0.4.0 | Apache-2.0, Copyright 2021 Google LLC | Yes (the palette code) |
| [`vite`](https://github.com/vitejs/vite) | 8.4.1 | MIT | No (build tool) |
| [`@sveltejs/vite-plugin-svelte`](https://github.com/sveltejs/vite-plugin-svelte) | 7.3.2 | MIT | No (build tool) |

The minifier drops licence comments, so the licence texts of everything compiled into the page are kept in [`licenses/`](licenses/), and `build.sh` copies that folder into the app (`GoobBar.app/Contents/Resources/licenses/`).

## Images and other assets

| Path | Origin | Licence |
| --- | --- | --- |
| `Resources/AppIcon.icns`, `Resources/MenuBarIcon.png` | Drawn by GoobKit's own `tools/icons/make.py` | MIT (GoobKit / this repository) |
| `docs/screenshots/` | Screenshots of GoobBar's preview window and settings window, with the test source's made-up songs and test themes | MIT (this repository) |

No fonts are bundled: the bar uses the system font and SF Symbols through AppKit, which come with macOS and are not redistributed.

## Not determined

Nothing above is unknown. If you add a dependency or an asset, add it here (and its licence text to `licenses/` if it is compiled into the app), or write "unknown" until you have found it.
