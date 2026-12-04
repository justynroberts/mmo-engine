// MIT License - Copyright (c) fintonlabs.com
// Which picture an item gets: the same pick as the Godot client's godot/scripts/icons.gd `_pick`, from the same rules.
// itemIcons.json is written by scripts/make_item_icons.py from godot/ui/items/rules.json (edit that, then run the
// script); the pictures themselves are ui/public/items/<stem>.png, white on clear.
import data from './itemIcons.json'

const NAMED: Record<string, string> = data.named
const WORDS: string[][] = data.words
/** Every picture there is, items' first, then the spells' (fx_) and the buttons' (act_). */
export const ICON_STEMS: string[] = data.stems
const KNOWN = new Set(ICON_STEMS)
const SLOTS = ['weapon', 'armour', 'trinket']
const BY_SLOT = ['sword', 'tunic', 'ring'] as const

/** What the pick reads of an item: a game file's (slot by name) or /play/info's (slot by number). */
export interface Pictured {
  name: string
  title?: string
  icon?: string
  equip?: { slot?: string | number } | null
  potion?: unknown
  mount?: number
}

/** The words of a title as the rules see them: lower case, "-" and "," as spaces, no "'s", and each plural's singular. */
export function iconWords(title: string): string[] {
  const out: string[] = []
  for (let w of title.toLowerCase().replace(/[-,]/g, ' ').split(' ')) {
    if (w === '') continue
    if (w.endsWith("'s")) w = w.slice(0, -2)
    out.push(w)
    if (w.endsWith('ies')) out.push(w.slice(0, -3) + 'y')
    else if (w.endsWith('s')) out.push(w.slice(0, -1))
  }
  return out
}

/** The picture an item gets with no `icon` of its own: by name, by its title's words, by what it does, else a bag. */
export function autoIcon(it: Pictured): string {
  const named = Object.hasOwn(NAMED, it.name) ? NAMED[it.name] : undefined
  if (named) return named
  const words = iconWords(it.title || it.name)
  for (const [word, stem] of WORDS) if (word && stem && words.includes(word)) return stem
  if (it.equip && typeof it.equip === 'object') {
    const s = it.equip.slot
    const n = typeof s === 'number' ? Math.trunc(s) : Math.max(0, SLOTS.indexOf(s ?? 'weapon'))
    return BY_SLOT[Math.min(2, Math.max(0, n))] ?? 'sword'
  }
  if (it.potion && typeof it.potion === 'object') return 'potion'
  if ((it.mount ?? 0) > 0) return 'horse'
  return 'bag'
}

/** The picture an item gets: its own `icon` where there is such a picture, else `autoIcon`. */
export function itemIcon(it: Pictured): string {
  return it.icon && KNOWN.has(it.icon) ? it.icon : autoIcon(it)
}

/** An item's colour made bright enough to read as a picture on a dark slot (icons.gd `tint`). */
export function iconTint(hex: string): string {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex.trim())
  if (!m) return '#d8d8d8'
  const n = parseInt(m[1]!, 16)
  const [r, g, b] = [(n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255]
  const max = Math.max(r, g, b)
  const min = Math.min(r, g, b)
  const d = max - min
  let h = 0
  if (d > 0) h = max === r ? ((g - b) / d + 6) % 6 : max === g ? (b - r) / d + 2 : (r - g) / d + 4
  const s = Math.min(max === 0 ? 0 : d / max, 0.8)
  const v = Math.max(max, 0.66)
  const f = (k: number) => {
    const x = (k + h) % 6
    const c = v - v * s * Math.max(0, Math.min(x, 4 - x, 1))
    return Math.round((c + (1 - c) * 0.12) * 255)
  }
  return '#' + [f(5), f(3), f(1)].map((c) => c.toString(16).padStart(2, '0')).join('')
}

/** Where a picture is served from, beside the page (the console under /admin/, the play page at /). */
export const iconUrl = (stem: string): string => `${import.meta.env.BASE_URL}items/${stem}.png`
