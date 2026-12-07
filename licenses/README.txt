Third-party code compiled into GoobBar.app, and the licences it comes under. build.sh copies this folder into
the app (Contents/Resources/licenses/). The full list, with origins, is THIRD_PARTY.md in the source repository.

GoobBar itself: MIT licence (LICENSE in the source repository).

The settings window's page (Contents/Resources/settings.html) contains, minified:
  - Svelte 5 runtime ............................ MIT, Copyright (c) 2016-2026 Svelte Contributors   svelte-MIT.txt
  - Lucide icons (@lucide/svelte) ............... ISC, Copyright (c) 2026 Lucide Icons and Contributors lucide-ISC.txt
  - GoobKit (@goobkit/ui) ....................... MIT                                                goobkit-MIT.txt
  - Material Color Utilities 0.4.0 (a subset, vendored in GoobKit and changed there as its
    ui/src/lib/mcu/README.md says) .............. Apache-2.0, Copyright 2021 Google LLC
                                                                   material-color-utilities-Apache-2.0.txt
