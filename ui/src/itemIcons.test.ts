import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'
import data from './itemIcons.json'
import { autoIcon, iconTint, iconWords, ICON_STEMS, itemIcon } from './itemIcons'

describe('an item gets the picture the Godot client gives it', () => {
  it('goes by the words of its title, what it is before what it is made of', () => {
    expect(itemIcon({ name: 'claiomh iarainn', title: 'Iron Sword' })).toBe('sword')
    expect(itemIcon({ name: 'barra iarainn', title: 'Iron Bar' })).toBe('bar')
    expect(itemIcon({ name: 'siol cruithneachta', title: 'Wheat Seed' })).toBe('seed')
    expect(itemIcon({ name: 'cleite fiaigh', title: 'Raven Feather' })).toBe('feather')
    expect(itemIcon({ name: 'x', title: 'Healing Draught' })).toBe('potion_health')
  })

  it('reads plurals, possessives, hyphens and commas', () => {
    expect(iconWords("Smith's Cross-bow, Berries")).toEqual(['smith', 'cross', 'cros', 'bow', 'berries', 'berry'])
    expect(itemIcon({ name: 'x', title: 'Wild Berries' })).toBe('berries')
    expect(itemIcon({ name: 'x', title: 'Riding Boots' })).toBe('boots')
    expect(itemIcon({ name: 'x', title: "Wolf's Pelt" })).toBe('pelt')
  })

  it('goes by name before the title, and by the name when there is no title', () => {
    expect(itemIcon({ name: 'caca meala', title: 'Honey Cake' })).toBe('cake')
    expect(itemIcon({ name: 'fragarach', title: 'The Answerer' })).toBe('sword_rune')
    expect(itemIcon({ name: 'iron sword' })).toBe('sword')
  })

  it('falls back on what the item does, then a bag', () => {
    expect(itemIcon({ name: 'x', title: 'Gae Bulga', equip: { slot: 'weapon' } })).toBe('sword')
    expect(itemIcon({ name: 'x', title: 'Gae Bulga', equip: { slot: 0 } })).toBe('sword')
    expect(itemIcon({ name: 'x', title: 'Leine', equip: { slot: 'armour' } })).toBe('tunic')
    expect(itemIcon({ name: 'x', title: 'Dealg', equip: { slot: 2 } })).toBe('ring')
    expect(itemIcon({ name: 'x', title: 'Uisce', potion: { secs: 30 } })).toBe('potion')
    expect(itemIcon({ name: 'x', title: 'Capall', mount: 0.8 })).toBe('horse')
    expect(itemIcon({ name: 'x', title: 'Capall', mount: 0 })).toBe('bag')
    expect(itemIcon({ name: 'x', title: 'Oddment' })).toBe('bag')
    expect(itemIcon({ name: 'constructor' })).toBe('bag')
  })

  it('takes the icon the game file names, where there is such a picture', () => {
    expect(itemIcon({ name: 'x', title: 'Iron Sword', icon: 'crown' })).toBe('crown')
    expect(itemIcon({ name: 'x', title: 'Iron Sword', icon: 'no_such' })).toBe('sword')
    expect(autoIcon({ name: 'x', title: 'Iron Sword', icon: 'crown' })).toBe('sword')
  })

  it('tints as the client does: bright enough for a dark slot', () => {
    expect(iconTint('#000000')).toBe('#b3b3b3')
    expect(iconTint('#ffffff')).toBe('#ffffff')
    expect(iconTint('#ff0000')).toBe('#ff4b4b')
    expect(iconTint('#3a7d44')).toBe('#63b36f')
    expect(iconTint('nonsense')).toBe('#d8d8d8')
  })
})

describe('the rules and pictures are the ones the Godot client has', () => {
  // The Docker build has only ui/: there is nothing to compare against there.
  const godot = resolve(process.cwd(), '../godot/ui/items')
  it.skipIf(!existsSync(godot))('itemIcons.json is godot/ui/items/rules.json (rerun scripts/make_item_icons.py)', () => {
    const rules = JSON.parse(readFileSync(resolve(godot, 'rules.json'), 'utf8'))
    expect(data.named).toEqual(rules.named)
    expect(data.words).toEqual(rules.words)
    const pngs = (dir: string) => readdirSync(dir).filter((f) => f.endsWith('.png')).map((f) => f.slice(0, -4)).sort()
    expect([...ICON_STEMS].sort()).toEqual(pngs(godot))
    expect(pngs(resolve(process.cwd(), 'public/items'))).toEqual(pngs(godot))
  })

  it('every rule names a picture there is', () => {
    for (const stem of [...Object.values(data.named), ...data.words.map((w) => w[1]), 'sword', 'tunic', 'ring', 'potion', 'horse', 'bag']) expect(ICON_STEMS).toContain(stem)
  })
})
