# Needs in other apps' code

Found while making GoobBar's media plugin replace LyricsBar's bar. Nothing here was changed from GoobBar.

## GoobMusic

- **`levels`, `like` and `queueEdit`** (in the contract since GoobKit 3c749e9; another agent is adding them): until GoobMusic offers them, the bar shows no visualiser, no like button and a read-only Up Next with it. All three are built and checked against the test source.
- **Word timings with the user's real library:** the song tried had line-synced lyrics only (`synced: true`, lines with `t`, no `words`, no `end`), so the bar lit whole lines. That is the server's data, not GoobMusic's fault; worth a look whether the server offers word timings for other songs or GoobMusic could fetch them from elsewhere (LyricsBar's lyrics service did).
- **No line `end` times** means the plugin can't blank a line for an instrumental break (it shows ♪ only when a line has an `end` and the gap to the next line is over 1.5 s); LyricsBar works out gaps from its own lyrics. If the server's lyrics have no ends, a source could still send an `end` for a line followed by a long gap (e.g. 8 s after its start when the next line is more than 12 s away), or leave it to consumers.
