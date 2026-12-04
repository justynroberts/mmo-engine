# Improvement journal

Things found by playing, testing and measuring that would make the game better, kept as they turn up. `ROADMAP.md`
is the feature plan; this is the running list of fixes and polish beside it. "Continue the roadmap" means: take the
top open item here (or the next phase of `ROADMAP.md` when this is empty), do it with tests, deploy it, and move it
to Done with the date.

Each item: what is wrong or missing, why it matters to a player, and where to start. Ordered by what a player meets
first.

## Open

### Play-testing reach
1. **The autoplay walks to the Miller for a crop it has in the ground.** With a field planted for a "Bring N" step it
   still follows the tracker to whoever sells the crop; it should wait on the field (or hunt near it). It has not
   sold anything in a run yet either (`_sell` is untried: no spoils beside a trader in 11 minutes), and fleeing deer
   still outrun it.

- **The autoplay cannot find its way.** It walks straight at a goal, sidesteps, and (since 2026-11-23) looks along
  a wall for a gap from the world file; it still loses minutes to the Smith in his forge, the Miller indoors and
  the city walls. 2026-11-23 runs reached level 2-3 in 30 minutes (the server play-through reaches level 10 at
  about the thirtieth quest). Give it a path: the flow fields the server builds for bots, or A* over the walls
  by tile the client already has (`/play/tiles`).

### Content
5. **Characters saved before 2026-11-22 under older curves** were not given their level back (saves only now keep
   the level). Only test characters are affected.

### Client
6. **Windows client is unsigned**, so Windows warns before running it.

### Server and performance
8. **Towns hold the frame at about 35-40 fps on an M1 once loaded.** The heaviest pieces now have plain copies
   (Done, 2026-12-04). What is left is how many pieces there are (plaster walls and windows by the thousand) and that
   the engine picks a plainer mesh by the whole cell (128 units), so the cell we stand in is drawn whole: batch by
   quarter cells near us.

## Done

- **2026-12-04 Plainer heavy pieces.** The kit's brick corner was 3,100 triangles and stood 2,400-3,500 times round
  a player in Áth Cliath, a quarter of every triangle loaded; the round-tile roofs ran to 6,000, a door to 6,000.
  `tools/plain_piece.gd` makes plainer copies with the importer's own simplifier (corners 3,102 to 774, roofs to
  about 40% with their wood trim kept whole, which simplified poked through the tiles), saved in `plain/` and drawn
  instead (`theme.gd` `_plain_of`). For the same stretch of city about a third fewer triangles. Batching near cells
  smaller so the engine's own LODs work there is still open (see 8).

- **2026-12-04 Fewer stalls streaming the city.** Cutting the sun's shadow in the capital gained nothing measurable
  once the city had loaded (about 40 fps on Automatic either way). The stutter was the main thread: a cell needing a
  piece still on the loader's thread loaded it there (`cell load`, up to 160 ms), and a new Hibernia tree's first
  drawing (~30 ms) landed on top of the rest of a frame. A cell now waits for such a piece over frames
  (`theme.gd` `_piece_loaded`) and gives a fresh piece a frame of its own; new characters are made at most ~6 ms a
  frame (`main.gd` `ENTITY_MS`), and each body's scene is loaded once (`_bodies`). Cell stalls of 30 ms or more
  while walking into the city: 13-117 a run before, 1-3 after.

- **2026-12-04 Kinds of country.** The map was one green from coast to coast. Places now have a mood: lovely
  country (fair: brighter, richer light, pollen on the air, a meadow, glen or lake shore by every town), wild country
  (the lesser mountains and great lakes: greener, mistier), dangerous country (the strongest beasts' haunts, the
  bandits' camp, the caves, Brú na Bóinne, the wolf wood, the Liberties: grey, dim, the sky closed over, ash on the
  air, the trees dead) and holy ground (gold). Walking in says which, and the map washes each over the land.
- **2026-12-04 A capital of districts, and ground that varies.** Áth Cliath was 942 identical red-roofed terraces
  on a grid round a small castle. The recipe's `city_plan: 2` lays it out in districts inside the same wall (the
  country outside is unchanged: 8 bushes of 3.4 million objects): a citadel with a great keep and donjon in the
  north-east, the upper town of tall pale stone houses in gardens with a park, the cathedral (spire, buttresses,
  coloured glass) in its close, the merchants' tall terraces of many colours round a fountain square and guildhall,
  the craftsmen's quarter round a market and its hall, and the Liberties: low dark houses on crooked earth lanes,
  fallen-in plots, no lanterns, a gallows yard. Each is a place of its own; the Liberties are not safe (footpads,
  bruisers after dark, the cutpurses' den), nobles, castle guards and priests walk the others. The square has a
  monument in place of the castle. Paving is laid three ways in stretches, toned, worn and mossed, and the meadow
  has bleached and damp stretches, bare earth and washes of flowers, so no ground is one sheet.
- **2026-12-04 Smooth on a laptop, and the rest of the list.** Full screen on an M1's Retina display the city ran
  at 9 frames a second. Measured from one character standing still (`--identity`, `--perf`): shadows, effects and
  detail made no difference, half the resolution trebled it, so it was the cost of each pixel, and over half of
  that was the ground shader working out a hundred and more noise values a pixel. Its noise is now read from a
  texture and each part (a region, the cold north, fields, rock, roads, snow, puddles) is skipped where it adds
  nothing: 10 to 16 at full resolution. Graphics has an Automatic level, now the default (`main.gd` `_govern`):
  the 3D view is drawn at as much of the screen as keeps the frame rate up, and once stepped down the sun's shadow
  reaches half as far in two bands; the same view settles at 36-38. (`--perf`'s triangle count counts a multimesh's
  piece once, so the numbers in the entry below are low, and the engine does draw far cells plainer already.) A
  house's lit windows, light and label are made when first lit, not for every dark house (7,500 fewer nodes in the
  city). Dublin's castle has battlements and its towers stand a storey higher under slate caps with pennants;
  thatch is straw in courses (a shader), not tiles tinted yellow; loot on the ground carries its item's picture;
  an item may name its picture in the game file (`icon`, set in the console, which shows the pictures too, as
  does the browser bag); the pictures are credited on the F1 panel.
- **2026-12-03 Pictures for things, a lighter town, ground with a grain.** Items were coloured squares with half a
  word on them: each now has a picture (`godot/ui/items`, 123 from game-icons.net, CC BY, `scripts/make_item_icons.py`)
  picked from the words of its title (`godot/scripts/icons.gd`; a new item gets one with nothing done), tinted its own
  colour, with its rarity at the slot's edge, on the action bar, in the bag, the shop, trade and the auction house;
  spells and the bars' own buttons have pictures too. The bag's recipe list ran off the screen: it wraps and scrolls.
  `--perf` now also says what the triangles are (`main.gd` `_perf_meshes`), which found Áth Cliath loading 54 million
  and drawing 2.5 to 5.6 million a frame (about 30 fps on an M1): small pieces (windows, shutters, logs) are no
  longer drawn past 200 units, 5.6 to 3.0 million from one fixed view (`preview.gd` prints triangles; `--no_far 1`
  compares). The ground was flat colour: near us it has a grain that takes the light (`grain` in the ground shader).
- **2026-12-03 Nothing hangs in the air.** Houses, keeps, towers and ponds hung over slopes (houses up to 8
  units, a pond's water 11): the heights have a sample every 32 units on the 65,536 world, too few to hold the
  level ground worldgen lays under a 10-unit house or the bowl of a 20-unit pond. The client now finishes the
  ground itself (`world_data.gd` `height`): level under every building and easing out to the land round it, a
  bowl under each pond, and round every lake a shore no lower than its water (a wandering beach inside, a bank
  outside). `godot/tools/check_ground.gd` measures it: 0 of 23,698 buildings off their floor and 0 of 3,865 lakes
  with water over the ground at their edge (were 2,235 and most). Also: the city's squares are paved and a
  village's worn to bare earth (they were lawn), lake and crag rim rocks are the region's own stone, and the
  picture has a little more contrast and colour and less haze.
- **2026-12-03 One look, and Irish villages.** The older kits' cartoon trees (a cube among them) stood beside the
  pack's; now every tree, bush and rock in Hibernia is the pack's, with ferns, fungi and flowers at the trees'
  feet and sallow on the river banks. Three houses in five were three-storey towers with spires (any near-square
  footprint); villages and farmsteads are now whitewashed cottages of one storey under thatch or slate, each its
  own, with a single stone tower house, while the market towns keep their storeys; ringfort villages (Lios na
  Móna, Ráth na Coille) and some of the west live in round thatched houses with stepping stones to the door.

- **2026-12-02 Hibernia's regions.** The new Hibernia pack (3,097 pieces in `godot/themes/fantasy/assets/hibernia/`)
  dresses the country by Ireland's own regions (`themes/fantasy/regions.gd`): the Burren's limestone pavement, the
  midland and western bogs with turf cuttings, the Killarney and Wicklow oakwoods with bluebells, the Erne lake
  country with crannogs, heather and granite on the mountains, thrift and stacks on the coast, the Causeway's
  columns, dry stone walls west and hedges east. Its own ground and grass colours by region, and four in five
  trees and rocks the region's own. Named places carry their own history (Tara's Lia Fáil in its rings, Brú na
  Bóinne's tombs, Clonmacnoise's towers and crosses) and villages what their Irish names say (a church and
  graves for Cill, a ringfort for Ráth, turf for Móna). Seen in previews of the regenerated world; the frame
  rate in a full town with every piece in is still to be measured in play.

- 2026-11-30 — Signing in by name. The desktop client's first screen takes a passphrase (or a recovery code): a free
  name with one becomes a passphrase account, the same name and passphrase open it from any computer; a character
  already made on this computer is given the passphrase (its identity wrapped under it, `/account wrap`, kept by
  the server; `proto::secure::wrap_identity`) so it is reachable from elsewhere without starting over; a name that
  is someone else's is refused before connecting (`/play/account`). `/recovery` shows the recovery code. Checked
  against a server (`tools/check_signin.gd`, ten cases) and end to end (`a_named_character_can_be_given_...`).
  No email: a lost passphrase is the recovery code or nothing.

- 2026-11-29 — `/reset` starts a character over (`Sim::start_over`): asked twice (`/reset yes`), it makes a newcomer of
  them in the start place with the starter kit, and keeps their name, bank and land. There was no way to try the
  opening again under the same name (a new identity cannot take a name already claimed).

- 2026-11-29 — Faces and a first hour. The unit frames show a face in place of a letter: a picture of the
  character's own model (their class's look and what they wear, a beast's own head), taken in a small studio of its
  own (`godot/scripts/faces.gd`, kept by look). The walk through is rebuilt (`tutorial.gd`): an opening page on
  where the newcomer is and what there is to do, then nine steps ticked off by doing them (walk, take work, hand it
  in, the bag, a target, strike, cast, rest), with an arrow and a distance to the nearest "!" or the quest's goal;
  it picks up where it was left, and `/walkthrough` shows it again. Not yet played through by a person.

- 2026-11-28 — The fallen screen says what did it and what unworn gear would have helped (`fallen.gd` `set_cause`,
  `set_advice`, from the server's two lines). A new character puts on what of the starter kit can be worn (the
  sword and the tunic lay in the bag: `Sim::give_starter`). The autoplay farms: out of town with seeds or soil to
  lay it tills a row, plants, and comes back to break the ripe crop (`_farm`); it sells spoils beside a trader
  (`_sell`) and takes on no more than five quests at once. An 11-minute run on a local server (2026-11-28): The
  First Furrow and A New Arrival handed in, A Plot of Your Own's soil laid, 8 planted, 4 harvested, level 2, no falls.

- 2026-11-27 — Fights a player can read and survive. A beast's own blow comes no faster than `rules.bot_blow_secs`
  (1 in Hibernia; a level 3 White Wolf's two blows a second had brought a level 5 Kern down in eight seconds);
  bosses keep their pace. Falling says what did it ("White Wolf (level 3) did 142 harm in 8 seconds.", or the foes
  counted with the worst first: `Sim::harm`, `fell_to`), and falling or gaining a level with better gear lying
  unworn in the bag says so (`better_in_bag`; a Mail Shirt was carried to that death). White Wolves and the Norse
  raiders have loot tables. A raid to be beaten off starts only while somebody is online (`needs_players` on an
  event; the wolves had come down on Cill Dara 33 times and the Norse on Loch Garman 20, all lost to an empty
  world). Hedge plants are settled so no two leave a way narrower than a body and a half (`hedge_halves`: a crack
  is shut, a squeeze opened, else the bush is walked through); `relief_rev` 3 makes the live world again. Seed
  version 24.

- 2026-11-26 — A newcomer's first minute: the watch's welcome comes first, The First Furrow follows it (it gives the
  wheat seed that quest asks for), and the craftsfolk's bring-N errands wait behind the Seed Trader's two lessons
  (the farm goods behind The First Furrow, ore, salmon, herbs, wool and iron bars behind A Plot of Your Own). In
  `QUEST_FIXES` (`scripts/hibernia_content.py`) and the game file, seed version 23. The road test measures ground
  for each server tick between two snapshots at full stride, so a busy machine cannot fail it. Windows: the join
  screen says when the game's folder cannot be written to and how to put it right (`join.gd` `folder_trouble`,
  `tools/check_folder.gd`), refuses an update there instead of failing part way, and the update gives the copied
  files the folder's own permissions (`icacls /reset`), so an update run as an administrator no longer leaves a
  copy only an administrator can open. Not tried on a Windows machine. God: Enter and the square brackets select
  creatures from the keyboard, a refusal is marked on the control that sent it, and the rack's sections fold.

- 2026-11-23 — Quest folk keep their posts: the Seed Trader (A New Arrival, Deer for the Pot, the Shepherd's
  Errand all end with them) went indoors at dusk, by night and in the rain, out of sight, so half the newcomer
  quests could not be finished after dark. Givers, those quests are handed in to or name to speak to, and traders
  now skip `indoors` (`Sim::keeps_post`). The autoplay got its way about: progress towards a goal (not just
  movement) decides it is stuck, a wider search round a long wall (the city's west wall is 300 units), built
  blocks counted as walls, one quarry chased at a time, no pulls into a pack, kills counted only when they pay.

- 2026-11-23 — The Answerer takes a Fomorian champion's bone instead of Crom Dubh's heart (both it and The Stone
  That Roars wanted the one weekly heart; troll hides and wyrm teeth drop from ordinary beasts, so sharing them
  is fine). Travel stones can want a level (`exit.level`); the one to Doire, in the north's great region of
  Fomorian champions and snow trolls, wants 10 (`gate_stones`).

- 2026-11-23 — Hunting made a player a villain: every bot with a home and no weapon counted as a townsperson, so
  each fox, hare or deer beaten was a murder in its hunting ground (which counts as a town, farm buildings in it),
  carried to Áth Cliath at a third, and the watch came for the hunter (found by the play test: shunned in a dozen
  places after "Foxes at the Fold"). Game (a bot type that pays experience) is not townsfolk now; stags no longer
  brawl in villages either.

- 2026-11-23 — Hunting grounds brought in: small game a median 500 units from its town (was 1,467; Áth Cliath's
  600, was 1,373), deer 800 (was 3,405), boars and bulls 1,100 (was 3,524), each the nearest dry, gentle ground
  clear of buildings. A console edit that moves a bot type's home places its bots again (only a change of name
  did).

- 2026-11-22 — A play test to level 10 (autoplay, live content and land). Found and fixed: a quest ready to hand in
  stayed "ready" after another quest's hand-in took its goods (the giver refused it for good; it goes back to the
  collect step now); a newcomer's purse (10 pennies) could not pay for one errand's goods, and errands paid less
  than their goods cost (40 pennies, and pay half again over cost); beasts paid 10-34 experience against 16,800 for
  level 10 (now by level, 10 x level^1.5: a boar 80, a bull 112); night ambushes sent any of six kinds up to
  level 14 in packs of three at a level-2 player (now their match, one at a time early); the seed trader worked the
  fields where nobody could find them (now the square); the curve's first levels were slow (250 x 1.9: level 3 by
  the fourth quest). The autoplay hunts quest beasts when it has nothing near to do, rests when hurt, and leaves
  deadly foes be.

- 2026-11-22 — A bolder land: worldgen's `drama` (Hibernia 2) lifts the mountains to about 260 with ridged crests
  and lays upland hills, long valleys and hollows over the open country, fading out round towns, roads, rivers,
  fields and the shore so nothing laid out moves; the ground under players' builds is held (`keep`). The hunting
  grounds stay gentle (steepest 0.19 of the 0.2 allowed). The first deploy's keep boxes also took away the
  lesser relief under the builds, so the server re-seated 790 columns and dropped 512; worldgen fixed (only the
  bold relief is held back), the world made again, and every block put back from the export taken before
  (`POST /api/blocks/restore`: all 3,218, owners included). Before changing land under a live world, export
  `/api/blocks` first.

- 2026-11-22 — Resting: out of a fight, health and mana come back (2.5% a second on Hibernia, from 6 s after the
  last blow, twice as fast sitting); health never came back at all before, but by potion or a fall.

- 2026-11-22 — Fights as a group game: every bot keeps a hate list (damage, half of heals, taunts; it turns on
  whoever passes the one it is on by a tenth and goes for the next when they fall or get away, so a tank holds it
  and a healer draws it); a beast that starts a fight calls its kind within a few strides (`rules.assist_reach`,
  25 on Hibernia: pull one wolf and its pack comes); a fighter five levels under a player leaves them be
  (`rules.calm_levels`); names and the target frame coloured by level against yours, with a word for the fight
  ("A deadly fight" to "No threat to you").

- 2026-11-22 — Travel stones carry only a player who stands on one (`rules.exit_dwell_secs`, 2 s on Hibernia) and
  say where they go: walking Áth Cliath's square carried the autoplay to Droichead Átha and back four times in ten
  seconds; and Áth Cliath's stones moved from round the castle walls (where the market folk stand, so a player
  stopping to buy was carried off) to the edge of its square, each on the side of the town it goes to. The tracker
  points to the one to speak to when they are in sight, not to their town's middle (finding the
  seed trader took four minutes).
- 2026-11-22 — `--autoplay SECONDS` in the Godot client: plays as a new player (class, the nearest "!", the
  tracker's goals, buying from traders, fighting, rising, handing in) through the real network, and prints what
  happened. It found traders named as places to fetch from (now "bring N" steps point at the nearest seller or
  dropper), the travel stones, and the towns below.
- 2026-11-22 — Hostile beasts no longer live on top of towns (`clear_towns`): Sligeach had a level-13 gruagach,
  a bear, a púca and wisps in its square, Cathair na Mart, Dún Dealgan, Ceatharlach and Cill Airne others.
- 2026-11-22 — Hunting grounds checked against the world file (`Terrain`: dry land, gentle ground; one was
  under water, six a quarter to half wet); the play-through gives each quest's strongest foe against the player's
  level (none more than two up) and pays for what it buys from a purse; a console save that changes no bot type's
  count or homes leaves every bot where it is (it respawned all 19,000 each time). Travel already exists: the
  stones in Áth Cliath's square (the world map names them again).

- 2026-11-22 — A play-through of every quest offered in Áth Cliath as a server test
  (`hibernia_quests_play_through`); it found a giver offering only a repeatable quest once done (now a quest never
  done comes first) and a level curve that left a questing player stuck at 4 (refitted to 500 x 1.6: all 61 quests,
  level 20).
- 2026-11-22 — Deer and stags in a wood by each town; hunting grounds for every town, inland where no farm or
  village is near (Derry, Coleraine); quest steps for dungeon foes point at the dungeon's door; the starter quests'
  words no longer name Áth Cliath in other towns, and its Teamhair journeys are offered only there.
- 2026-11-22 — A save keeps the character's level, so a steeper curve gives back the experience instead of taking
  levels; `in_safe` uses the place index;
  console UI tests given time on a busy machine. `/play/info` was already gzipped by the proxy (69 KB sent).

- 2026-11-22 — Quest steps name every kind that serves them and `/play/info` gives all their homes, so markers point
  to the nearest (`kinds`, `homes_all`); collect steps get markers from the bots that drop the item.
- 2026-11-22 — A console edit that changes a bot type's homes places its bots again.
- 2026-11-22 — Hunting grounds inland of each town for foxes, hares, badgers, boars and bulls; fox pelts and the
  shepherd's pelt quests; every town a place to rise, the wolf wood not; a quest no lower than the one it follows;
  the Wexford fisher's journey level 6.
- 2026-11-22 — New players arrive in Áth Cliath; quests can be tied to a town (`offered_at`); early quests sized to
  the 65,536 map and journeys held to higher levels; level curve refitted; starter sword and tunic; arrival square
  uncrowded; tutorial no longer sends players at townsfolk; the world map useful on a big world; console saves
  0.3-0.5 s instead of 2-3 s; holly, timber and milk obtainable; spell bar by class.
