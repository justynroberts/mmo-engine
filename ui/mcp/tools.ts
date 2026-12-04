// What the MCP server can do: everything the console does, as tools an AI can call. Every tool goes through the
// server's admin API (/api/*), and game file edits use the console's own editing functions (gameEdit.ts,
// directorEdit.ts), so a rename or a removal here rewrites the references to it exactly as the console does.

import { z } from 'zod'
import type { Archetype, EntityRow, GameFile, Info, PutResult, State } from '../src/api'
import { FX, KIND_BOT, KIND_DRIVEN, KIND_GHOST, KIND_PLAYER, MATERIALS } from '../src/api'
import { DEFAULT_DAYLIGHT, describe, moment, phase } from '../src/daylight'
import type { Daylight } from '../src/daylight'
import {
  addEvent,
  addWeather,
  directorProblems,
  EVENT_PRESETS,
  newItem,
  removeArch,
  removeEvent,
  removeItem,
  removeWeather,
  removeZone,
  renameArch,
  renameEvent,
  renameItem,
  renameWeather,
  renameZone,
  WEATHER_PRESETS,
} from '../src/directorEdit'
import {
  addFromTemplate,
  BOT_TEMPLATES,
  cleanAction,
  cleanClass,
  cleanQuest,
  generatedWalls,
  needsReset,
  newAction,
  newArchetype,
  newAttr,
  newClass,
  newQuest,
  removeAction,
  removeAttr,
  removeClass,
  removeFaction,
  removePlace,
  removeQuest,
  removeRoute,
  renameAction,
  renameAttr,
  renameClass,
  renameFaction,
  renamePlace,
  renameQuest,
  renameRoute,
} from '../src/gameEdit'
import { defaultRecipe } from '../src/world'
import apiTypes from '../src/api.ts?raw'
import { ICON_STEMS } from '../src/itemIcons'

/** How a tool reaches the server: one admin API request, its status and parsed body. */
export interface Ctx {
  call(path: string, method?: string, body?: unknown): Promise<{ status: number; body: any }>
  /** Point at another server (another zone's admin port). */
  setBase(url: string): void
  base(): string
}

export interface ToolDef {
  name: string
  description: string
  input: z.ZodRawShape
  /** Changes nothing. */
  readOnly?: boolean
  /** Can take away what someone made (blocks, bots, the land). */
  destructive?: boolean
  run(args: any, ctx: Ctx): Promise<unknown>
}

/** A refusal the AI can act on: it becomes the tool's error text. */
export class Refused extends Error {}

const refuse = (msg: string): never => {
  throw new Refused(msg)
}

async function ok<T = any>(ctx: Ctx, path: string, method = 'GET', body?: unknown): Promise<T> {
  const r = await ctx.call(path, method, body)
  if (r.status >= 400 || r.body?.ok === false) refuse(r.body?.error ?? `${method} ${path}: HTTP ${r.status}`)
  return r.body as T
}

// ---------------------------------------------------------------- the game file

type Section = 'places' | 'routes' | 'archetypes' | 'items' | 'weather' | 'events' | 'zones' | 'quests' | 'classes' | 'factions' | 'attrs' | 'actions' | RealmSection
type RealmSection = 'loot' | 'recipes' | 'crops' | 'dungeons' | 'skills' | 'achievements'

interface SectionOps {
  list(g: GameFile): { name: string }[]
  put(g: GameFile, list: any[]): GameFile
  /** A new entry with every field filled in, before the caller's fields go over it. */
  fresh(g: GameFile): any
  rename(g: GameFile, i: number, name: string): GameFile
  remove(g: GameFile, i: number): GameFile
}

/** A realm section: a named list nothing else refers to, except loot tables, which bot types name (`loot`). */
function realmOps(key: RealmSection, fresh: (g: GameFile) => any): SectionOps {
  const list = (g: GameFile) => ((g[key] as { name: string }[] | undefined) ?? [])
  const put = (g: GameFile, l: any[]) => ({ ...g, [key]: l })
  // A skill's name in bot types, recipes and crops follows it (or goes with it).
  const reskill = <T extends { skill?: string }>(e: T, from: string, to: string | null): T => {
    if (e.skill !== from) return e
    const out = { ...e }
    if (to === null) delete out.skill
    else out.skill = to
    return out
  }
  const pointers = (g: GameFile, from: string, to: string | null): GameFile =>
    key === 'skills'
      ? { ...g, archetypes: g.archetypes.map((a) => reskill(a, from, to)), recipes: g.recipes?.map((r) => reskill(r, from, to)), crops: g.crops?.map((c) => reskill(c, from, to)) }
      : key !== 'loot'
      ? g
      : {
          ...g,
          archetypes: g.archetypes.map((a) => {
            if (a.loot !== from) return a
            const out = { ...a }
            if (to === null) delete out.loot
            else out.loot = to
            return out
          }),
        }
  return {
    list,
    put,
    fresh,
    rename: (g, i, name) => pointers(put(g, list(g).map((e, k) => (k === i ? { ...e, name } : e))), list(g)[i]!.name, name),
    remove: (g, i) => pointers(put(g, list(g).filter((_, k) => k !== i)), list(g)[i]!.name, null),
  }
}

const SECTIONS: Record<Section, SectionOps> = {
  places: { list: (g) => g.places, put: (g, l) => ({ ...g, places: l }), fresh: () => ({ x: 0, y: 0, r: 12 }), rename: renamePlace, remove: removePlace },
  routes: { list: (g) => g.routes, put: (g, l) => ({ ...g, routes: l }), fresh: () => ({ points: [], loop: false }), rename: renameRoute, remove: removeRoute },
  archetypes: { list: (g) => g.archetypes, put: (g, l) => ({ ...g, archetypes: l }), fresh: newArchetype, rename: renameArch, remove: removeArch },
  items: { list: (g) => g.items ?? [], put: (g, l) => ({ ...g, items: l }), fresh: newItem, rename: renameItem, remove: removeItem },
  weather: {
    list: (g) => g.weather ?? [],
    put: (g, l) => ({ ...g, weather: l }),
    fresh: () => ({ color: '#8899aa', intensity: 0.5, sight_mult: 1, drain: [] }),
    rename: renameWeather,
    remove: removeWeather,
  },
  events: { list: (g) => g.events ?? [], put: (g, l) => ({ ...g, events: l }), fresh: () => ({ every_secs: 0, chance_pct: 100, steps: [] }), rename: renameEvent, remove: removeEvent },
  zones: { list: (g) => g.zones ?? [], put: (g, l) => ({ ...g, zones: l }), fresh: () => ({ active: true, height: 30 }), rename: renameZone, remove: removeZone },
  quests: {
    list: (g) => g.quests ?? [],
    put: (g, l) => ({ ...g, quests: l }),
    fresh: (g) => newQuest(g) ?? { title: 'A new quest', text: '', giver: '', steps: [] },
    rename: renameQuest,
    remove: removeQuest,
  },
  classes: { list: (g) => g.classes ?? [], put: (g, l) => ({ ...g, classes: l }), fresh: newClass, rename: renameClass, remove: removeClass },
  factions: {
    list: (g) => g.factions ?? [],
    put: (g, l) => ({ ...g, factions: l }),
    fresh: () => ({ color: '#c0c0c0', kill: -10, hostile: -30, bounty: 2 }),
    rename: renameFaction,
    remove: removeFaction,
  },
  attrs: { list: (g) => g.attrs, put: (g, l) => ({ ...g, attrs: l }), fresh: newAttr, rename: renameAttr, remove: removeAttr },
  actions: { list: (g) => g.actions, put: (g, l) => ({ ...g, actions: l }), fresh: newAction, rename: renameAction, remove: removeAction },
  loot: realmOps('loot', () => ({ rolls: 1, entries: [] })),
  recipes: realmOps('recipes', () => ({ needs: [], count: 1 })),
  crops: realmOps('crops', () => ({ min: 1, max: 1, grow_secs: 300 })),
  dungeons: realmOps('dungeons', () => ({ bots: [] })),
  skills: realmOps('skills', () => ({ max: 100 })),
  achievements: realmOps('achievements', () => ({ deed: 'kills', count: 10 })),
}
const SECTION_NAMES = Object.keys(SECTIONS) as [Section, ...Section[]]

const RESTART_NOTE =
  'This changes attributes, actions or movement settings, which restarts the world and disconnects every player. Call again with allow_restart: true if that is what you want. (Spell fields of an action alone, aim, area, hits, hold, fx, bolt, school and effect secs, apply live and need no restart.)'

/** Read the live game file, change it, and apply it: what the console's Apply does. */
async function edit(ctx: Ctx, change: (g: GameFile) => GameFile, allowRestart = false): Promise<{ applied: PutResult; game: GameFile }> {
  const live = await ok<GameFile>(ctx, '/api/game')
  const next = change(live)
  if (next === live) refuse('Nothing to change.')
  if (needsReset(live, next) && !allowRestart) refuse(RESTART_NOTE)
  const problems = directorProblems(next)
  if (problems.length) refuse(`The game file would not be valid:\n- ${problems.join('\n- ')}`)
  const r = await ctx.call('/api/game', 'PUT', next)
  const applied = r.body as PutResult
  if (r.status >= 400 || !applied?.ok) refuse(`The server refused the change: ${applied?.error ?? `HTTP ${r.status}`}`)
  return { applied, game: next }
}

const indexOf = (g: GameFile, s: Section, name: string): number => {
  const i = SECTIONS[s].list(g).findIndex((e) => e.name === name)
  if (i < 0) refuse(`There is no ${s} entry called "${name}". It has: ${SECTIONS[s].list(g).map((e) => e.name).join(', ') || 'none'}.`)
  return i
}

/** What came of an apply, without the noise. */
const outcome = (a: PutResult) => ({ applied: true, restarted: !!a.reset, ...(a.reset ? { dropped_clients: a.dropped_clients } : {}), saved: a.saved ?? null })

// ---------------------------------------------------------------- live state

const KIND_NAME: Record<number, string> = { [KIND_BOT]: 'bot', [KIND_PLAYER]: 'player', [KIND_DRIVEN]: 'driven', [KIND_GHOST]: 'ghost' }

function entity(row: EntityRow, s: State, game: GameFile | null) {
  const [id, x, y, arch, kind, ...vals] = row as [number, number, number, number, number, ...number[]]
  return {
    id,
    kind: KIND_NAME[kind] ?? String(kind),
    type: arch >= 0 ? (game?.archetypes[arch]?.name ?? arch) : null,
    ...(s.names?.[String(id)] ? { name: s.names[String(id)] } : {}),
    x: Math.round(x * 10) / 10,
    y: Math.round(y * 10) / 10,
    attrs: Object.fromEntries(s.attrs.map((a, i) => [a, vals[i]])),
  }
}

const dist = (ax: number, ay: number, bx: number, by: number) => Math.hypot(ax - bx, ay - by)

async function placeArea(ctx: Ctx, name: string): Promise<{ x: number; y: number; r: number }> {
  const g = await ok<GameFile>(ctx, '/api/game')
  const p = g.places.find((p) => p.name === name)
  if (!p) refuse(`There is no place called "${name}". Places: ${g.places.map((p) => p.name).join(', ') || 'none'}.`)
  return { x: p!.x, y: p!.y, r: p!.r }
}

// ---------------------------------------------------------------- blocks

/** Block size in world units and the layers in a column (proto::world::BLOCK, COLUMN_LAYERS). */
export const BLOCK = 2
export const LAYERS = 16
/** The materials, by number (godot/scripts/theme.gd BLOCK_NAMES; proto::game::BLOCK_KINDS). */
export { MATERIALS }
const MAX_CELLS = 20000

export function materialChar(m: string | number): string {
  const k = typeof m === 'number' ? m : MATERIALS.indexOf(m.trim().toLowerCase())
  if (!Number.isInteger(k) || k < 0 || k >= MATERIALS.length) refuse(`Unknown material "${m}". Materials: ${MATERIALS.join(', ')} (or 0 to ${MATERIALS.length - 1}).`)
  return k.toString(36)
}

/** The block cells a shape covers, given in world units. */
export function shapeCells(shape: 'fill' | 'walls' | 'line', x0: number, y0: number, x1: number, y1: number): [number, number][] {
  const c = (v: number) => Math.floor(v / BLOCK)
  let [ax, ay, bx, by] = [c(x0), c(y0), c(x1), c(y1)]
  if (shape === 'line') {
    const out: [number, number][] = []
    const n = Math.max(Math.abs(bx - ax), Math.abs(by - ay))
    if (n > MAX_CELLS) refuse(`That line is ${n} blocks long; at most ${MAX_CELLS}.`)
    for (let i = 0; i <= n; i++) {
      const t = n === 0 ? 0 : i / n
      const p: [number, number] = [Math.round(ax + (bx - ax) * t), Math.round(ay + (by - ay) * t)]
      if (!out.some((q) => q[0] === p[0] && q[1] === p[1])) out.push(p)
    }
    return out
  }
  ;[ax, bx] = [Math.min(ax, bx), Math.max(ax, bx)]
  ;[ay, by] = [Math.min(ay, by), Math.max(ay, by)]
  const area = (bx - ax + 1) * (by - ay + 1)
  if (area > MAX_CELLS) refuse(`That covers ${area} block cells; at most ${MAX_CELLS} in one go.`)
  const out: [number, number][] = []
  for (let cy = ay; cy <= by; cy++)
    for (let cx = ax; cx <= bx; cx++) if (shape === 'fill' || cx === ax || cx === bx || cy === ay || cy === by) out.push([cx, cy])
  return out
}

/** Lay `ch` (or '.' to clear) over layers [bottom, bottom + height) of an existing column's text. */
export function overlay(existing: string, bottom: number, height: number, ch: string): string {
  const cells = existing.padEnd(LAYERS, '.').split('')
  for (let k = bottom; k < bottom + height && k < LAYERS; k++) cells[k] = ch
  return cells.join('').replace(/\.+$/, '')
}

// ---------------------------------------------------------------- the tools

const num = z.number()
const area = {
  place: z.string().optional().describe('Only inside this place.'),
  x: num.optional().describe('With y and r: only inside this circle (world units).'),
  y: num.optional(),
  r: num.optional(),
}
const allowRestart = z
  .boolean()
  .optional()
  .describe(
    'Needed for changes to attributes, actions or movement settings: they restart the world and disconnect every player. Not needed for spell fields alone (aim, area, hits, hold, fx, bolt, school, effect secs), which apply live.',
  )

/** How spells work, for game_schema and upsert: the action fields that make one, all optional and all live. */
export const SPELLS_NOTE = [
  'An action becomes a spell through optional fields, all applied live without a restart (adding or removing an action, or changing its id, name, range, cooldown_ticks, requires or effect deltas, still restarts the world):',
  'aim "target" (default) or "self" (a self heal, or a nova round the caster);',
  'area 0..64, a radius round the target (or the caster, aimed at self) in which effects "to target" land on everyone; 0 = one target;',
  'hits "any" (default), "foes" or "friends" (players are one side, bots the other);',
  'hold { kind: "mez" | "stun" | "root", secs: above 0, at most 30 } (mez: no moving or acting, broken by damage; stun: the same, not broken; root: no moving, can still act);',
  `fx, how it looks, one of ${FX.join(', ')} (absent for a plain blow);`,
  'bolt true to draw it flying from the caster to the target;',
  'school, free text of at most 24 characters to group spells by ("black", "white");',
  'desc, what it does in plain words for players\' tooltips (at most 200 characters; write it in the players\' language even when the spell has a name in another);',
  'lift 0..300 seconds levitates everyone it lands on (blows and areas miss them, as in a jump);',
  'level, the level a player must be to use it (with levels on);',
  'and on each effect, secs 0..60 spreads its delta over that many seconds (a burn, a slow heal; 0 or absent = at once), or lasts 0..300 takes it back after that many seconds (a buff, a curse that lifts), not both.',
  'The reserved attribute "speed" (define it replicated, min 0.5 or so, max 2 or 3, default 1) multiplies movement, so { to: "self", attr: "speed", delta: 0.6, lasts: 10 } is a ten second haste.',
  'Leave a field out for its default; null or "" clears it. The reserved attribute "held" (define it replicated, min 0, max 3) is set by the server to 1 mez, 2 stun or 3 root while an entity is held, else 0.',
].join(' ')

/** How quests work, for game_schema and upsert. */
export const QUESTS_NOTE = [
  'Quests (section "quests", at most 512) apply live: adding, changing or removing one never restarts the world or disconnects anyone.',
  'A quest: { name (unique id, at most 48 bytes), title (at most 64 characters, shown to players), text (what the giver says offering it, at most 600), done_text (optional, said on hand-in, at most 600),',
  'giver (a bot type name: players talk to a bot of that type to take it), turn_in (optional bot type to hand it in to; absent = the giver), offered_at (optional place name: only givers who live there offer it, for town errands), level (optional minimum player level), after (optional name of another quest that must be done first),',
  'steps (1 to 8, done in order), xp (optional experience on hand-in), reward (optional [{ item, count 1..255 }]), repeatable (optional, true = may be taken again once done), daily (optional, true = may be taken again each UTC day once handed in) }.',
  'A player holds at most 25 quests at once (taken, not handed in); done quests do not count.',
  'Steps: { kind: "kill", archetype, count 1..65535 } beat bots of a type (counts for everyone who hurt the one that fell); { kind: "visit", place } walk into a place; { kind: "collect", item, count 1..255 } carry items (taken on hand-in); { kind: "talk", archetype } talk to a bot of a type.',
  'Everything named must exist: bot types, places, items, and the after quest. Renaming a bot type, place, item or quest rewrites the quests; removing one drops the steps and rewards that needed it, a quest whose giver goes, and a quest left with no steps.',
  'Experience: with levels on (set_settings levels), players earn the xp of bot types they beat (archetype xp, shared by everyone who hurt it), levels.discover_xp for finding a named place, and quest xp, plus life experience for everything they do (levels.life: walk per 100 units 1.5, act per blow or spell 0.5, build per block 0.5, deed per item used, trade, talk or quest taken 1, at most per_min 30 a minute; 0 turns one off). Bot types have a level (absent 1) and actions a level to learn them at.',
].join(' ')

/** How character classes work, for game_schema and upsert. */
export const CLASSES_NOTE = [
  'Classes (section "classes", at most 15) apply live: adding, changing or removing one never restarts the world or disconnects anyone (they are not in the content hash).',
  'A class: { name (unique id, at most 32 bytes), title (at most 32 characters, shown to players), desc (optional, at most 300 characters), look (optional model key a client draws it with; the Godot fantasy theme has knight, barbarian, mage, rogue),',
  'might (optional 0..2: blows and heals land that share harder) and toughness (optional 0..2: harm divided by 1 + that share), both added to the level\'s and the gear\'s,',
  'spells (optional action names the class may use besides the plain attack, which is the game\'s first action and every class has; absent or empty = every action) }.',
  'A player picks a class once, in game, the first time they come into a game that has classes, and keeps it (saved by name). The reserved attribute "class" (define it replicated, min 0, max 15) is set by the server to the class index + 1, 0 for none and for every bot, so clients can draw players by class.',
  'Spells must name actions. Renaming an action renames it in classes\' spells; removing one drops it from them (a class left with none may then use every action). Leave optional fields out, or null to clear one.',
].join(' ')

/** How money, shops, gear and mounts work, and the chat commands players type, for game_schema. */
export const TRADE_NOTE = [
  'Trade, gear and mounts all apply live (none is in the content hash, so no restart).',
  'currency (set_settings currency, or the game file\'s currency): the name of the item that is money; null or absent, there is no money. Shops take it and merchants pay in it.',
  'A bot type sells through shop: [{ item, price 0..65535 }] (section "archetypes"); players talk to one to buy, and sell it any item whose value (0..65535, absent = 0 = not bought) is above 0, for that much currency each.',
  'An item with equip: { slot: "weapon" | "armour" | "trinket", might 0..2, toughness 0..2, level (optional: the level a player needs to wear it) } is worn, not used up: using it puts it on in its slot, adding might (blows and heals land that share harder) and toughness (harm divided by 1 + that share), like levels do.',
  'An item with mount 0..4 is a mount: using it rides (or gets down), adding that to the "speed" attribute (define speed replicated so it shows); any harm, or using an action, gets the rider down.',
  'An item with potion {secs, might?, toughness?, speed?, every?} is a potion: drinking it (its uses at once) leaves that on the drinker for secs (might and toughness shares 0..2 as gear, speed 0..4 added to the speed attribute, every = attribute changes each second); rules.potion_cooldown_secs between drinks; the same potion again starts afresh, different ones add up, a fall ends them.',
  `An item's icon (optional) is its picture in every client, one of: ${ICON_STEMS.filter((s) => !/^(fx|act)_/.test(s)).join(', ')}. Leave it out and clients pick one from the words of the title ("Iron Sword" a sword, "Wheat Seed" a seed), else from what the item does (weapon, armour, trinket, potion, mount), else a bag; set it only where that would be wrong.`,
  'Leave value, equip and mount out for none. Renaming an item renames it in shops and the currency; removing one drops it from shops and clears the currency if it was the money.',
  'A boss\'s drops and loot table are rolled for each player credited with it, into their own bag, once a week per boss per character. Chat commands players type (server-side, no setup): /w Name text whispers, /r replies to the last whisper, /who lists who is on, /invite Name asks someone into your party, /accept and /decline answer, /leave leaves it, /p text talks to the party, /party lists it, /raid makes it a raid of up to rules.raid_size. A party shares experience and quest kill credit.',
].join(' ')

/** How the realm sections work, for game_schema and upsert. */
/** How bosses work, for game_schema and upsert. */
const BOSS_NOTE = [
  'A bot type with boss: BossFile fights by script as well as by its rules (applies live). It goes for whoever has the most threat: damage done to it adds threat, a heal on someone in the fight adds half to the healer, and an action with taunt: true used on it puts the user on top. It turns on someone new only when they pass the one it is on by a tenth.',
  'phases (1..8, below a health percent, highest first, the first at 100): say is a banner as it begins, adds [{ bot, count 1..16 }] come to its side (not bosses), moves (0..8) are actions used every every_secs (0.5..600). A move with warn_secs (0..10) marks a circle (radius, else the action area, else 3) at the tank, a random or the farthest player in the fight, or round itself (at: self), and lands on whoever is still in it: players can walk out.',
  'enrage_secs (0 never) makes its blows count enrage_might (default 3) times; defeat is a banner when it falls. With nobody left fighting it (fallen, past its leash, in a safe place) it heals fully and its adds go.',
].join('\n')

const REALM_NOTE = [
  'The realm sections all apply live (none restarts the world): loot, recipes, crops, dungeons, skills, achievements (upsert by name; achievements: { name, title, deed: kills|quests|places|crafts|harvests|builds|falls|dungeons|kill:<bot type>, count, grants (a title players may wear with /title), xp }; skills: { name, title, max }, named by a recipe\'s skill + level, a crop\'s skill and a bot type\'s skill, rising with use), and plots (put_game, or the game file\'s plots: { size, per_player, cost, sizes: [{ size, cost }] }).',
  'factions (the same section as standing, see FactionFile): players may also join one as their side with /faction name (not one they stand below hostile with); the same side never harms each other, whatever pvp says, and its fighters never take a member for an enemy. color is #rrggbb. A game with a replicated attribute named "faction" (0..32, 8 bits) lets clients tell friend from foe.',
  'classes (see ClassFile and the classes note): schools: [...] lets a class use every action of those schools as well as its spells (and actions without a school); /class name chooses one over chat, once, like the class picker.',
  'Item rarity: common (absent), uncommon, rare, epic, legendary. A bot type names a loot table (loot: name) rolled when it falls, rolls times, each a weighted pick among entries { item, weight, min, max } and nothing; a drop of rare or better is announced to players near it.',
  'recipes: /craft name takes needs [{ item, count }] from the bag and gives count of makes, only within near (a place) if set. /recipes lists them.',
  'crops: { name, seed, yields, min, max, grow_secs }: using a seed item beside tilled soil (block material soil) plants it on top; it ripens after grow_secs and breaking it ripe gives min..max of yields (a sprout gives the seed back). A merchant selling seeds makes farming open to all.',
  'plots: /claim takes size x size blocks where you stand (not over a safe place); only the owner and their guild build or break there. /unclaim, /plot.',
  'dungeons: { name, place, bots: [{ bot, count }], xp, reward: { item, count }, group }: walking into the place gives you and your party your own copy of those bots (nobody else sees them); clearing it rewards everyone inside; it closes 30 s after the last one leaves. group (default 3) is how many players the group finder (/queue Dungeon [tank|healer|damage], /unqueue) brings together and takes to its door; it waits rules.finder_wait_secs for a tank and a healer, then takes whoever is queued. raid: true lets in only a raid (a party grown with /raid; the finder makes its group a raid). respawn_mins (default 30) is how long each player who cleared it waits before running it again (the finder refuses them too). interior: { place, rooms (2..8, default 4), seed } gives it rooms: walking into its place takes the party inside, rooms laid out in that other place (put it out at sea, away from land: its footprint is cut out of the solid sea), the boss (a bot type with boss) in the last room, the way out in the first; bots inside take the interior place as home. Interior walls move only on a restart.',
  'Guilds need no setup: /guild create Name, /guild invite Name, /guild accept, /guild leave, /guild kick Name, /g words.',
  'Renaming or removing an item, bot type or place rewrites or drops the loot entries, recipes, crops and dungeons that named it.',
].join(' ')

/** null in an entry means "clear this optional field". */
const nullsOut = (o: Record<string, unknown>) => Object.fromEntries(Object.entries(o).filter(([, v]) => v !== null))

export const TOOLS: ToolDef[] = [
  {
    name: 'use_server',
    description:
      'Choose which server to control by its admin URL (default http://127.0.0.1:7780, or MMO_ADMIN). With zone lines or strips each zone is its own server with its own admin port, so switch to work on another zone.',
    input: { admin: z.string().describe('For example http://127.0.0.1:7980') },
    async run({ admin }, ctx) {
      ctx.setBase(admin)
      const info = await ok<Info>(ctx, '/api/info')
      return { now: ctx.base(), world_size: info.world_size }
    },
  },
  {
    name: 'overview',
    description:
      'Start here. The server and world at a glance: world size, players and bots by type, server load, weather, time of day, running events, this zone, blocks built, and the names of every place, bot type, item, weather, event, quest and class.',
    input: {},
    readOnly: true,
    async run(_, ctx) {
      const [info, s, g] = await Promise.all([ok<Info>(ctx, '/api/info'), ok<State>(ctx, '/api/state?limit=20000'), ok<GameFile>(ctx, '/api/game')])
      const byType: Record<string, number> = {}
      let players = 0
      for (const row of s.e) {
        const kind = row[4]
        if (kind === KIND_PLAYER) players++
        else if (kind === KIND_BOT || kind === KIND_DRIVEN) {
          const t = g.archetypes[row[3] ?? -1]?.name ?? '?'
          byType[t] = (byType[t] ?? 0) + 1
        }
      }
      const d: Daylight = g.daylight ?? DEFAULT_DAYLIGHT
      const p = phase(d, Date.now())
      return {
        admin: ctx.base(),
        world_size: info.world_size,
        seed: info.seed,
        players,
        bots: byType,
        load: { tick_avg_ms: s.perf.tick_avg_ms, tick_p99_ms: s.perf.tick_p99_ms, budget_ms: 1000 / s.hz },
        time_of_day: describe(d, p),
        weather: s.director?.weather ?? null,
        weather_zones: s.director?.zones ?? [],
        running_events: s.director?.runs ?? [],
        zone: s.zone ? { this: s.zone.names[s.zone.index] ?? s.zone.index, all: s.zone.names, mode: s.zone.lines ? 'lines' : 'strips' } : null,
        blocks: s.blocks?.total ?? 0,
        ground_items: s.game.ground_items ?? 0,
        game: {
          places: g.places.map((p) => `${p.name} (${p.x}, ${p.y}) r${p.r}${p.title ? ` "${p.title}"` : ''}${p.exit ? ` exit to ${p.exit.zone || 'here'} (${p.exit.x}, ${p.exit.y})` : ''}`),
          routes: g.routes.map((r) => r.name),
          bot_types: g.archetypes.map((a) => `${a.name} x${a.count}`),
          items: (g.items ?? []).map((i) => i.name),
          weather: (g.weather ?? []).map((w) => w.name),
          weather_zones: (g.zones ?? []).map((z) => z.name),
          events: (g.events ?? []).map((e) => e.name),
          quests: (g.quests ?? []).map((q) => `${q.name} "${q.title}" from ${q.giver}`),
          classes: (g.classes ?? []).map((c) => `${c.name} "${c.title}"`),
          attributes: g.attrs.map((a) => a.name),
          actions: g.actions.map((a) => a.name),
        },
      }
    },
  },
  {
    name: 'game_schema',
    description:
      'The TypeScript types of the game file (places, routes, bot types and their rules, items, weather, weather zones, events and their steps, quests and their steps, levels, attributes, actions and their spell fields, daylight), with comments, plus how spells work (aim, area, hits, hold, fx, bolt, school, effect secs, the reserved "held" attribute), how quests and experience work, how character classes work (and the reserved "class" attribute), how currency, shops, item value, gear (equip) and mounts work, the chat commands players can type, boss fights (threat, phases, telegraphed moves, adds, enrage), the realm (factions as sides players join, item rarity and loot tables, recipes, crops, land, dungeons, guilds), and the fx list. Read this before writing entries with upsert.',
    input: {},
    readOnly: true,
    async run() {
      const end = apiTypes.indexOf('export interface Perf')
      return { types: apiTypes.slice(0, end < 0 ? undefined : end).trim(), block_materials: MATERIALS, spells: SPELLS_NOTE, quests: QUESTS_NOTE, classes: CLASSES_NOTE, trade: TRADE_NOTE, realm: REALM_NOTE, boss: BOSS_NOTE, fx: FX }
    },
  },
  {
    name: 'get_game',
    description: 'The live game file, whole or one section.',
    input: { section: z.enum([...SECTION_NAMES, 'walls', 'daylight', 'settings']).optional() },
    readOnly: true,
    async run({ section }, ctx) {
      const g = await ok<GameFile>(ctx, '/api/game')
      if (!section) return g
      if (section === 'settings') return { move_speed: g.move_speed, road_speed: g.road_speed ?? 1.5, entity_radius: g.entity_radius, interest_radius: g.interest_radius, max_visible: g.max_visible, pvp: g.pvp !== false, currency: g.currency ?? null }
      if (section === 'walls') return g.walls ?? 'generated from the world seed'
      if (section === 'daylight') return g.daylight ?? DEFAULT_DAYLIGHT
      return SECTIONS[section as Section].list(g)
    },
  },
  {
    name: 'upsert',
    description:
      'Add or change one entry of the game file, applied live: a place (a location players see named, an exit, a safe place where players cannot fight (safe: true), or a sound zone: sound one of sea, river, forest, night, wind, rain, fire, town, market, crypt, holy, battle, and music one of explore, town, night, battle, eerie, holy, city, none; mood one of fair, wild, dread, blessed colours the light, air and map there and dread warns players), a route, a bot type (archetypes; leash sets how far a player it is fighting may run before it gives up; faction names its faction), a faction (killing its members lowers standing with it, killing members of factions it hates raises it, and below hostile its fighters attack on sight and its traders and quest givers refuse; see game_schema FactionFile), an item, a weather, a weather zone, an event, a quest (given by a bot type, with kill/visit/collect/talk/build steps, daily to come back each day, xp and item rewards; applies live, see game_schema quests), a character class (title, look, might, toughness, the spells it may use and talents: [{ name, title, ranks 1..5, level, might, toughness }] bought with a point a level by /talent Name, unlearned with /respec at a market for rules.respec_cost; applies live, see game_schema classes), an attribute or an action (an action is a spell when it sets aim, area, hits, hold, fx, bolt, school or effect secs; those apply live without allow_restart, and null clears one). Entries are matched by name. By default the fields given are merged over the existing entry (or over sensible defaults for a new one), so { "name": "camp", "r": 30 } only changes the radius. See game_schema for every field.',
    input: {
      section: z.enum(SECTION_NAMES),
      entry: z.record(z.string(), z.any()).describe('The entry, with at least its name.'),
      replace: z.boolean().optional().describe('Replace the whole entry instead of merging into it.'),
      allow_restart: allowRestart,
    },
    async run({ section, entry, replace, allow_restart }, ctx) {
      const s = section as Section
      const name = typeof entry.name === 'string' ? entry.name.trim() : ''
      if (!name) refuse('The entry needs a name.')
      let created = false
      const { applied, game } = await edit(
        ctx,
        (g) => {
          const ops = SECTIONS[s]
          const list = ops.list(g)
          const i = list.findIndex((e) => e.name === name)
          created = i < 0
          const raw = { ...(replace ? {} : i >= 0 ? list[i] : ops.fresh(g)), ...entry, name }
          // Spell fields at their defaults (or null) are left out, as the console and the server write them; quests too.
          const merged = s === 'actions' ? cleanAction(raw as any) : s === 'quests' ? cleanQuest(nullsOut(raw) as any) : s === 'classes' ? cleanClass(nullsOut(raw) as any) : raw
          return ops.put(g, i >= 0 ? list.map((e, k) => (k === i ? merged : e)) : [...list, merged])
        },
        allow_restart,
      )
      return { ...outcome(applied), [created ? 'added' : 'changed']: SECTIONS[s].list(game).find((e) => e.name === name) }
    },
  },
  {
    name: 'rename',
    description: 'Rename an entry of the game file. Everything that refers to it (bot rules, homes, event steps, weather zones, drops, quest givers, steps, rewards and after, class spells) follows the new name.',
    input: { section: z.enum(SECTION_NAMES), from: z.string(), to: z.string(), allow_restart: allowRestart },
    async run({ section, from, to, allow_restart }, ctx) {
      const s = section as Section
      const name = to.trim()
      if (!name) refuse('The new name is empty.')
      const { applied } = await edit(
        ctx,
        (g) => {
          if (SECTIONS[s].list(g).some((e) => e.name === name)) refuse(`There is already a ${s} entry called "${name}".`)
          return SECTIONS[s].rename(g, indexOf(g, s, from), name)
        },
        allow_restart,
      )
      return { ...outcome(applied), renamed: { from, to: name } }
    },
  },
  {
    name: 'remove',
    description:
      'Remove an entry of the game file. What referred to it goes with it, as in the console: bot rules that used a place or route, event steps that named it, a home, quest steps and rewards that needed it (and a quest whose giver it was, or left with no steps). Removing a bot type takes its bots out of the world.',
    input: { section: z.enum(SECTION_NAMES), name: z.string(), allow_restart: allowRestart },
    destructive: true,
    async run({ section, name, allow_restart }, ctx) {
      const s = section as Section
      const { applied } = await edit(ctx, (g) => SECTIONS[s].remove(g, indexOf(g, s, name)), allow_restart)
      return { ...outcome(applied), removed: name }
    },
  },
  {
    name: 'add_preset',
    description: `Add a ready-made starting point, then adjust it with upsert. Bot types: ${BOT_TEMPLATES.map((t) => `${t.id} (${t.label})`).join('; ')}. Weather: ${WEATHER_PRESETS.map((t) => `${t.id} (${t.label})`).join('; ')}. Events: ${EVENT_PRESETS.map((t) => `${t.id} (${t.label})`).join('; ')}.`,
    input: {
      kind: z.enum(['bot', 'weather', 'event']),
      preset: z.string(),
      name: z.string().optional().describe('Name it this instead of the preset name.'),
    },
    async run({ kind, preset, name }, ctx) {
      const known = kind === 'bot' ? BOT_TEMPLATES : kind === 'weather' ? WEATHER_PRESETS : EVENT_PRESETS
      if (!known.some((p) => p.id === preset)) refuse(`No ${kind} preset "${preset}". Presets: ${known.map((p) => p.id).join(', ')}.`)
      const s: Section = kind === 'bot' ? 'archetypes' : kind === 'weather' ? 'weather' : 'events'
      let added = ''
      const { applied, game } = await edit(ctx, (g) => {
        const before = SECTIONS[s].list(g).length
        let next = kind === 'bot' ? addFromTemplate(g, preset) : kind === 'weather' ? addWeather(g, preset) : addEvent(g, preset)
        const list = SECTIONS[s].list(next)
        if (list.length === before) refuse(`There is no room for another ${kind}.`)
        added = list[list.length - 1]!.name
        if (name && name !== added) {
          if (list.some((e) => e.name === name)) refuse(`There is already a ${s} entry called "${name}".`)
          next = SECTIONS[s].rename(next, list.length - 1, name)
          added = name
        }
        return next
      })
      return { ...outcome(applied), added: SECTIONS[s].list(game).find((e) => e.name === added) }
    },
  },
  {
    name: 'set_settings',
    description:
      'Movement and visibility settings (road_speed: how much faster on roads), whether players may fight each other (pvp, live; places with safe: true stay peaceful), the currency (live: the item that is money for shops), and the daylight schedule. Daylight, pvp and currency apply live; the movement settings restart the world. Daylight is one of { mode: "cycle", day_minutes, night_share (0 to 0.9), offset }, { mode: "clock", sunrise: "HH:MM", sunset: "HH:MM", utc_offset_minutes }, or { mode: "fixed", phase (0 sunrise ... 1) }.',
    input: {
      move_speed: num.optional(),
      road_speed: num.min(1).max(4).optional().describe('How much faster everyone moves on a road (1 = no faster; default 1.5).'),
      entity_radius: num.optional(),
      interest_radius: num.optional(),
      max_visible: num.optional(),
      pvp: z.boolean().optional().describe('Players may harm each other outside safe places (default true).'),
      levels: z
        .record(z.string(), z.any())
        .nullable()
        .optional()
        .describe('Experience and levels, live: { cap (20), base (xp for level 2, 100), exponent (1.6), might (0.06 per level), toughness (0.05 per level), discover_xp (10), life ({ walk 1.5, act 0.5, build 0.5, deed 1, per_min 30 }: experience for everything done) }; null turns levels off. Bot types give xp and have a level; actions have a level to learn them at.'),
      daylight: z.record(z.string(), z.any()).optional(),
      currency: z.string().nullable().optional().describe('The item that is money (shops take it, merchants pay in it); null for none. See game_schema trade.'),
      allow_restart: allowRestart,
    },
    async run({ allow_restart, daylight, levels, currency, ...rest }, ctx) {
      const set = Object.fromEntries(Object.entries(rest).filter(([, v]) => v !== undefined))
      const { applied, game } = await edit(
        ctx,
        (g) => {
          const next: GameFile = { ...g, ...set, ...(set.pvp === true ? { pvp: undefined } : {}), ...(levels === null ? { levels: undefined } : levels ? { levels: levels as GameFile['levels'] } : {}), ...(daylight ? { daylight: daylight as Daylight } : {}) }
          if (currency === null || currency === '') delete next.currency
          else if (currency !== undefined) {
            if (!(g.items ?? []).some((i) => i.name === currency)) refuse(`There is no item called “${currency}” to be the currency. Items: ${(g.items ?? []).map((i) => i.name).join(', ') || 'none'}.`)
            next.currency = currency
          }
          return next
        },
        allow_restart,
      )
      return { ...outcome(applied), settings: { move_speed: game.move_speed, road_speed: game.road_speed ?? 1.5, entity_radius: game.entity_radius, interest_radius: game.interest_radius, max_visible: game.max_visible, pvp: game.pvp !== false, currency: game.currency ?? null }, daylight: game.daylight ?? DEFAULT_DAYLIGHT }
    },
  },
  {
    name: 'walls',
    description:
      'Hand-placed walls (flat boxes [x0, y0, x1, y1] that block movement). By default walls come from the world. add puts walls in (taking the generated ones over first), remove_in_area takes out those touching a circle or place, use_generated goes back to the world\'s own.',
    input: {
      op: z.enum(['add', 'remove_in_area', 'use_generated']),
      walls: z.array(z.tuple([num, num, num, num])).optional().describe('For add: [x0, y0, x1, y1] each.'),
      ...area,
    },
    async run({ op, walls, place, x, y, r }, ctx) {
      if (op === 'use_generated') return outcome((await edit(ctx, generatedWalls)).applied)
      if (op === 'add') {
        if (!walls?.length) refuse('Give the walls to add.')
        const current = (await ok<{ boxes: [number, number, number, number][] }>(ctx, '/api/world')).boxes
        const { applied, game } = await edit(ctx, (g) => ({ ...g, walls: [...(g.walls ?? current), ...walls] }))
        return { ...outcome(applied), walls: game.walls?.length }
      }
      const c = place ? await placeArea(ctx, place) : x !== undefined && y !== undefined && r !== undefined ? { x, y, r } : refuse('Give a place, or x, y and r.')
      const touches = (w: number[]) => {
        const nx = Math.max(w[0]!, Math.min(c.x, w[2]!))
        const ny = Math.max(w[1]!, Math.min(c.y, w[3]!))
        return dist(nx, ny, c.x, c.y) <= c.r
      }
      const current = (await ok<{ boxes: [number, number, number, number][] }>(ctx, '/api/world')).boxes
      let removed = 0
      const { applied } = await edit(ctx, (g) => {
        const all = g.walls ?? current
        const kept = all.filter((w) => !touches(w))
        removed = all.length - kept.length
        if (!removed) refuse('No walls there.')
        return { ...g, walls: kept }
      })
      return { ...outcome(applied), removed }
    },
  },
  {
    name: 'put_game',
    description: 'Replace the whole game file (as from get_game). Prefer upsert, rename and remove, which keep references right.',
    input: { game: z.record(z.string(), z.any()), allow_restart: allowRestart },
    destructive: true,
    async run({ game, allow_restart }, ctx) {
      return outcome((await edit(ctx, () => game as GameFile, allow_restart)).applied)
    },
  },

  // ------------------------------------------------------------ the world right now
  {
    name: 'list_entities',
    description: 'Who and what is in the world: players and bots with position and attributes. Filter by kind, bot type, or a circle.',
    input: {
      kind: z.enum(['player', 'bot', 'all']).optional(),
      type: z.string().optional().describe('Bot type name.'),
      ...area,
      limit: z.number().int().min(1).max(1000).optional().describe('Default 50.'),
    },
    readOnly: true,
    async run({ kind, type, place, x, y, r, limit }, ctx) {
      const [s, g] = await Promise.all([ok<State>(ctx, '/api/state?limit=20000'), ok<GameFile>(ctx, '/api/game')])
      const c = place ? await placeArea(ctx, place) : x !== undefined && y !== undefined && r !== undefined ? { x, y, r } : null
      const all = s.e
        .map((row) => entity(row, s, g))
        .filter((e) => e.kind !== 'ghost')
        .filter((e) => !kind || kind === 'all' || (kind === 'bot' ? e.kind === 'bot' || e.kind === 'driven' : e.kind === kind))
        .filter((e) => !type || e.type === type)
        .filter((e) => !c || dist(e.x, e.y, c.x, c.y) <= c.r)
      return { total: all.length, shown: all.slice(0, limit ?? 50) }
    },
  },
  {
    name: 'get_entity',
    description: 'One player or bot: position, attributes and what is in their bag.',
    input: { id: z.number().int() },
    readOnly: true,
    async run({ id }, ctx) {
      const [s, g] = await Promise.all([ok<State>(ctx, '/api/state?limit=20000'), ok<GameFile>(ctx, '/api/game')])
      const row = s.e.find((row) => row[0] === id)
      if (!row) refuse(`Nobody with id ${id} is in the world.`)
      const bag = await ctx.call(`/api/inventory?id=${id}`)
      return { ...entity(row!, s, g), bag: bag.status < 400 ? bag.body.bag : null }
    },
  },
  {
    name: 'spawn',
    description: 'Put bots of a type into the world now: at a place, around a point, or wherever the type lives.',
    input: {
      type: z.string().describe('Bot type name.'),
      count: z.number().int().min(1).max(5000).optional(),
      place: z.string().optional(),
      x: num.optional(),
      y: num.optional(),
      radius: num.optional().describe('Scatter within this distance of the point (default: the place radius).'),
    },
    async run({ type, count, place, x, y, radius }, ctx) {
      const at = place ? await placeArea(ctx, place) : x !== undefined && y !== undefined ? { x, y, r: radius ?? 0 } : null
      return ok(ctx, '/api/spawn', 'POST', { archetype: type, count: count ?? 1, ...(at ? { x: at.x, y: at.y, radius: radius ?? at.r } : {}) })
    },
  },
  {
    name: 'remove_entities',
    description: 'Take bots out of the world: one by id, every bot of a type, or every bot. Players cannot be removed.',
    input: { id: z.number().int().optional(), type: z.string().optional(), all_bots: z.boolean().optional() },
    destructive: true,
    async run({ id, type, all_bots }, ctx) {
      if (id !== undefined) return ok(ctx, '/api/kill', 'POST', { id })
      if (all_bots) return ok(ctx, '/api/kill', 'POST', { all_bots: true })
      if (!type) refuse('Give an id, a type, or all_bots.')
      const [s, g] = await Promise.all([ok<State>(ctx, '/api/state?limit=20000'), ok<GameFile>(ctx, '/api/game')])
      const a = g.archetypes.findIndex((a: Archetype) => a.name === type)
      if (a < 0) refuse(`There is no bot type called "${type}".`)
      const ids = s.e.filter((row) => row[3] === a && row[4] === KIND_BOT).map((row) => row[0]!)
      let killed = 0
      for (const id of ids) killed += (await ctx.call('/api/kill', 'POST', { id })).body?.killed ?? 0
      return { ok: true, killed }
    },
  },
  {
    name: 'drive',
    description: 'Take control of a bot: move it by (dx, dy) and optionally perform an action on the nearest thing in range. It stays driven until release.',
    input: { id: z.number().int(), dx: num.optional(), dy: num.optional(), action: z.string().optional() },
    async run({ id, dx, dy, action }, ctx) {
      return ok(ctx, '/api/drive', 'POST', { id, dx: dx ?? 0, dy: dy ?? 0, ...(action ? { action } : {}) })
    },
  },
  {
    name: 'release',
    description: 'Hand a driven bot back to its own rules.',
    input: { id: z.number().int() },
    async run({ id }, ctx) {
      return ok(ctx, '/api/release', 'POST', { id })
    },
  },
  {
    name: 'say',
    description: 'Make a bot say something in chat (nearby, or shouted to everyone). For a message to every player from the server itself, use announce.',
    input: { id: z.number().int(), text: z.string(), shout: z.boolean().optional() },
    async run({ id, text, shout }, ctx) {
      return ok(ctx, '/api/say', 'POST', { id, text, shout: !!shout })
    },
  },
  {
    name: 'announce',
    description: 'A message from the server to every player now: a line in chat, or with banner a line across the screen.',
    input: { text: z.string(), banner: z.boolean().optional() },
    async run({ text, banner }, ctx) {
      return ok(ctx, '/api/announce', 'POST', { text, banner: !!banner })
    },
  },
  {
    name: 'read_chat',
    description: 'Recent chat, newest last: who said what, banners, whispers and party talk (players type /w, /r, /p and the other commands in game_schema trade).',
    input: { limit: z.number().int().min(1).max(500).optional() },
    readOnly: true,
    async run({ limit }, ctx) {
      const log = await ok<{ lines: [number, number, number, string, string?][] }>(ctx, '/api/chat')
      const ch = ['say', 'shout', 'name', 'banner', 'whisper', 'whisper', 'party']
      return log.lines.slice(-(limit ?? 50)).map(([tick, from, c, text, name]) => ({ tick, from: name ?? (from === 0 ? 'server' : from), channel: ch[c] ?? c, text }))
    },
  },
  {
    name: 'god_mode',
    description: 'Make a player unhurtable (or not).',
    input: { id: z.number().int(), on: z.boolean() },
    async run({ id, on }, ctx) {
      return ok(ctx, '/api/god', 'POST', { id, on })
    },
  },
  {
    name: 'give_item',
    description: 'Put items in a player\'s bag (what does not fit drops at their feet).',
    input: { id: z.number().int(), item: z.string(), count: z.number().int().min(1).max(255).optional() },
    async run({ id, item, count }, ctx) {
      return ok(ctx, '/api/give', 'POST', { id, item, count: count ?? 1 })
    },
  },
  {
    name: 'drop_items',
    description: 'Leave items on the ground for players to pick up: at a place (scattered over it) or a point.',
    input: { item: z.string(), count: z.number().int().min(1).max(500).optional(), place: z.string().optional(), x: num.optional(), y: num.optional() },
    async run({ item, count, place, x, y }, ctx) {
      return ok(ctx, '/api/ground', 'POST', { item, count: count ?? 1, ...(place ? { place } : {}), ...(x !== undefined && y !== undefined ? { x, y } : {}) })
    },
  },
  {
    name: 'clear_ground_items',
    description: 'Take away items lying on the ground: in a place, in a circle, or everywhere (everything: true).',
    input: { ...area, everything: z.boolean().optional() },
    destructive: true,
    async run(args, ctx) {
      return ok(ctx, '/api/ground/clear', 'POST', clearBody(args))
    },
  },

  // ------------------------------------------------------------ sky and events, now
  {
    name: 'set_weather',
    description: 'Change the weather everywhere now, for a while or until changed (name null clears it).',
    input: { name: z.string().nullable(), duration_secs: z.number().int().min(0).max(86400).optional().describe('0 or absent: until changed.') },
    async run({ name, duration_secs }, ctx) {
      return ok(ctx, '/api/weather', 'POST', { name, duration_secs: duration_secs ?? 0 })
    },
  },
  {
    name: 'switch_weather_zone',
    description: 'Turn a weather zone (weather that stays over one place) on or off now.',
    input: { name: z.string(), on: z.boolean() },
    async run({ name, on }, ctx) {
      return ok(ctx, '/api/zone', 'POST', { name, on })
    },
  },
  {
    name: 'set_time',
    description: 'Move the time of day now: dawn, noon, dusk or midnight, or a phase (0 sunrise, rising through the day to 1).',
    input: { at: z.enum(['dawn', 'noon', 'dusk', 'midnight']).optional(), phase: num.min(0).max(1).optional() },
    async run({ at, phase: p }, ctx) {
      const g = await ok<GameFile>(ctx, '/api/game')
      const d = g.daylight ?? DEFAULT_DAYLIGHT
      const to = at ? moment(d, at) : p ?? refuse('Give at or phase.')
      const r = await ok(ctx, '/api/daylight', 'POST', { phase: to })
      return { ...r, now: describe(d, to) }
    },
  },
  {
    name: 'event',
    description: 'Start an event now, or stop one that is running (its bots leave).',
    input: { name: z.string(), op: z.enum(['start', 'stop']) },
    async run({ name, op }, ctx) {
      return ok(ctx, op === 'start' ? '/api/events/fire' : '/api/events/stop', 'POST', { name })
    },
  },
  {
    name: 'director_status',
    description: 'Weather, weather zones, each event (times started, when next, how it last ended), running events step by step, and the recent director log.',
    input: {},
    readOnly: true,
    async run(_, ctx) {
      const s = await ok<State>(ctx, '/api/state?limit=0')
      return s.director ?? null
    },
  },

  // ------------------------------------------------------------ building
  {
    name: 'build',
    description: `Place or clear blocks (${BLOCK}x${BLOCK} world units each, ${LAYERS} layers stacked from the ground up). Shapes over a rectangle or along a line in world coordinates: fill (solid), walls (the outline only: a building's walls), line (a wall from one point to another). Layers bottom .. bottom + height - 1 are set to the material, keeping what else is in each column; material "air" clears them. Materials: ${MATERIALS.join(', ')} (lamp and fire glow at night). A new column is refused where someone stands.`,
    input: {
      shape: z.enum(['fill', 'walls', 'line']),
      x0: num,
      y0: num,
      x1: num,
      y1: num,
      material: z.union([z.string(), z.number().int()]).describe('A material name or number, or "air" to clear.'),
      bottom: z.number().int().min(0).max(LAYERS - 1).optional().describe('First layer, 0 at the ground (default 0).'),
      height: z.number().int().min(1).max(LAYERS).optional().describe('Layers (default 1).'),
    },
    async run({ shape, x0, y0, x1, y1, material, bottom, height }, ctx) {
      const cells = shapeCells(shape, x0, y0, x1, y1)
      const ch = material === 'air' ? '.' : materialChar(material)
      const b = bottom ?? 0
      const h = Math.min(height ?? 1, LAYERS - b)
      const have = await ok<{ cols: [number, number, number, string, number[]][] }>(ctx, '/api/blocks')
      const now = new Map(have.cols.map((c) => [`${c[0]},${c[1]}`, c[3]]))
      const cols = cells.map(([cx, cy]) => [cx, cy, overlay(now.get(`${cx},${cy}`) ?? '', b, h, ch)])
      const r = await ok<{ set: number; refused: number; total: number }>(ctx, '/api/blocks', 'POST', { cols })
      return { ...r, cells: cells.length, layers: [b, b + h - 1] }
    },
  },
  {
    name: 'get_blocks',
    description: 'Built blocks in a circle or place: each column as [cx, cy, text], where cell (cx, cy) covers world x cx*2 .. cx*2+2 and the text has one character per layer from the ground (. empty, else the material number in base 36).',
    input: { ...area, limit: z.number().int().min(1).max(5000).optional() },
    readOnly: true,
    async run({ place, x, y, r, limit }, ctx) {
      const c = place ? await placeArea(ctx, place) : x !== undefined && y !== undefined && r !== undefined ? { x, y, r } : refuse('Give a place, or x, y and r.')
      const have = await ok<{ total: number; cols: [number, number, number, string, number[]][] }>(ctx, '/api/blocks')
      const near = have.cols.filter((k) => dist((k[0] + 0.5) * BLOCK, (k[1] + 0.5) * BLOCK, c.x, c.y) <= c.r)
      return { total_in_world: have.total, columns: near.length, shown: near.slice(0, limit ?? 500).map((k) => [k[0], k[1], k[3]]), materials: MATERIALS }
    },
  },
  {
    name: 'clear_blocks',
    description: 'Take away built blocks: in a place, in a circle, those built by one account (owner tag from the console), or every block in the world (everything: true; cannot be undone).',
    input: { ...area, owner: z.string().optional(), everything: z.boolean().optional() },
    destructive: true,
    async run({ owner, ...args }, ctx) {
      return ok(ctx, '/api/blocks/clear', 'POST', { ...clearBody(args, owner !== undefined), ...(owner !== undefined ? { owner } : {}) })
    },
  },

  // ------------------------------------------------------------ the land
  {
    name: 'get_world',
    description:
      'The land: size, the recipe it was generated from (city, villages, forts, crags, lakes, rivers, roads, forest, hills, hand edits), counts of what is on it and how many roads, and the objects (houses, keeps, towers, walls, trees...) in a circle or place, or of chosen types anywhere. Villages are a square (the green) on a high street lined with houses; forts are keeps.',
    input: {
      ...area,
      types: z.array(z.string()).optional().describe('Only objects of these types (for example ["city", "castle", "keep", "square", "lake", "crag"]): over the whole world when no area is given.'),
      limit: z.number().int().min(1).max(2000).optional(),
    },
    readOnly: true,
    async run({ place, x, y, r, types, limit }, ctx) {
      const file = await ctx.call('/api/worldfile')
      if (file.status === 404) {
        const info = await ok<Info>(ctx, '/api/info')
        return { size: info.world_size, recipe: null, note: 'This server has no world file: its land and walls come from its seed. world_preview and world_apply make one.' }
      }
      if (file.status >= 400) refuse(file.body?.error ?? `HTTP ${file.status}`)
      const w = file.body
      const c = place ? await placeArea(ctx, place) : x !== undefined && y !== undefined && r !== undefined ? { x, y, r } : null
      const objs: any[] = w.objects ?? []
      const want = types?.length ? new Set<string>(types) : null
      const near = c || want
        ? objs.filter((o) => {
            if (want && !want.has(o.t)) return false
            if (!c) return true
            const [ox, oy] = o.p ?? [(o.b[0] + o.b[2]) / 2, (o.b[1] + o.b[3]) / 2]
            return dist(ox, oy, c.x, c.y) <= c.r
          })
        : []
      return {
        size: w.size,
        recipe: w.recipe ?? null,
        counts: countBy(objs.map((o) => o.t)),
        rivers: (w.water?.rivers ?? w.rivers ?? []).length,
        lakes: (w.water?.lakes ?? w.lakes ?? []).length, roads: (w.roads ?? []).length,
        ...(c || want ? { objects_here: near.slice(0, limit ?? 200).map((o) => ({ t: o.t, ...(o.b ? { b: o.b } : { p: o.p }) })), objects_here_total: near.length } : {}),
      }
    },
  },
  {
    name: 'world_preview',
    description:
      'Generate land from a recipe without applying it: the fields given go over the current recipe (size, seed, city, villages, forts, crags, lakes, rivers, roads (true/false: a network of roads joining the city, villages and forts, which everyone moves faster on), forest, hills, coast ([[[x, y], ...]]: land inside the outlines, sea outside), river_courses ([[[x, y], ...]] source to mouth), settlements ([{ "t": city|town|village|fort, "at": [x, y], "name": "...", "side": city width }] placed where asked; settled, in the world file, says where each went), and edits: [{ "remove": [x, y] } | { "add": { "t": house|keep|tower|castle|wall|crag|lake|square|city, "b": [x0, y0, x1, y1] } }] applied in order). Returns what the land would hold; world_apply makes it real.',
    input: { recipe: z.record(z.string(), z.any()) },
    readOnly: true,
    async run({ recipe }, ctx) {
      const cur = await ctx.call('/api/worldfile')
      const info = await ok<Info>(ctx, '/api/info')
      const base = (cur.status < 400 && cur.body?.recipe) || defaultRecipe(info.world_size, info.seed)
      const full = { ...base, ...recipe }
      const w = await ok<any>(ctx, '/api/world/generate', 'POST', full)
      return { recipe: full, size: w.size, counts: countBy((w.objects ?? []).map((o: any) => o.t)), rivers: (w.water?.rivers ?? w.rivers ?? []).length, lakes: (w.water?.lakes ?? w.lakes ?? []).length, roads: (w.roads ?? []).length }
    },
  },
  {
    name: 'world_apply',
    description: 'Make the last world_preview the world, live: the land, its walls and its objects change for everyone. Built blocks stay.',
    input: {},
    destructive: true,
    async run(_, ctx) {
      return ok(ctx, '/api/world/apply', 'POST', {})
    },
  },
]

function countBy(xs: string[]): Record<string, number> {
  const out: Record<string, number> = {}
  for (const x of xs) out[x] = (out[x] ?? 0) + 1
  return out
}

/** A clear-down's filters. Nothing at all means the whole world, so that has to be asked for in so many words. */
function clearBody({ place, x, y, r, everything }: { place?: string; x?: number; y?: number; r?: number; everything?: boolean }, filtered = false) {
  if (place) return { place }
  if (x !== undefined || y !== undefined || r !== undefined) return { x, y, r }
  if (!everything && !filtered) refuse('Give a place, or x, y and r, or everything: true to clear the whole world.')
  return {}
}
