// One line icon per plugin, in one colour: the media plugin a disc, GoobLink's a phone, every other a puzzle piece.
import Disc from '@lucide/svelte/icons/disc-3'
import Phone from '@lucide/svelte/icons/smartphone'
import Puzzle from '@lucide/svelte/icons/puzzle'
export const pluginIcon = (p) => (p.id === 'dev.goob.bar.media' ? Disc : /^dev\.goob\.?link/.test(p.id) ? Phone : Puzzle)
