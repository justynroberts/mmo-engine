extends CanvasLayer
## The overlay, laid out the way MMO players expect: your frame and your target's top left, the minimap top right,
## chat bottom left, the action bar bottom centre, announcements across the top. The keys live behind F1.
## Built in code so there is no scene to keep in sync.

signal slot_pressed(slot: int)
signal chat_submitted(text: String)
signal material_pressed(kind: int)
signal mode_pressed                     # the mode chip was clicked (toggle Action / Build)
signal ability_pressed(name: String)    # attack, jump, torch, map, build
signal spell_pressed(i: int)            # a slot on the spell bar
signal party_cmd(text: String)          # a party button: "/invite Name", "/accept", "/decline", "/leave"
signal land_cmd(text: String)           # a land button: "/claim", "/plot grow", "/unclaim"

const ACCENT := Color("ffd27a")
const INK := Color(0.05, 0.055, 0.065, 0.84)
const EDGE := Color(0.79, 0.64, 0.36, 0.55)
const TEXT := Color("f3ead2")
const MUTED := Color(0.95, 0.92, 0.82, 0.55)
const Icons := preload("res://scripts/icons.gd")
const KEYS := ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "-", "=", "[", "]", "\\"]   # the keys that pick each material
const HELP_ACTION := [["W / S", "forward, back"], ["Q / E", "turn"], ["Left / Right", "step sideways"], ["Mouse wheel", "zoom, in past the closest for first person"],
	["V", "first person"], ["Click", "target"], ["Tab", "next target"], ["A", "attack (hold to keep swinging)"],
	["Space", "jump"], ["Click a pile", "walk over and pick it up"], ["R T Y U O P Z C ' , . ;", "spells, on the bar over the action bar"], ["H", "hail: a trader or the like stops for you"], ["L", "torch: auto, always, out"], ["1-8", "use an item"], ["Shift + 1-8", "drop it"], ["F", "talk to someone near, trade with the player targeted, or pick up"], ["F3", "quests"], ["F5", "group finder: queue for a dungeon"], ["F6", "guild, letters and standing"], ["T (build mode)", "blueprints"], ["I or F4", "bag and bank"],
	["Enter", "chat, start with ! to shout"], ["M", "world map"], ["N", "sound: all, no music, off"], ["G", "god mode"], ["F11", "full screen"]]
const HELP_BUILD := [["B", "build mode on and off (Esc leaves)"], ["1-0 - = [ ] \\", "pick a material (\\ is tilled soil: plant seeds beside it)"],
	["Click", "place a block"], ["Hold right click, X or Shift+click", "break one of yours (sweep to keep going)"]]

## The words: Alegreya for what you read (chat, bars, help, nameplates), Uncial Antiqua's Celtic lettering for titles (names,
## banners, places). Both SIL Open Font License, in res://fonts.
static var BODY: Font
static var TITLE: Font
## Items' English names by item name (/play/info "items" "title"), for every panel that shows one: `item`.
static var ITEM_TITLES := {}
## What a potion gives, by item name ("Lasts 60 s: blows 25% harder"), for tooltips (main.gd from /play/info items).
static var ITEM_NOTES := {}

## Text from anyone else (chat, names, a plot's name in a server line) made safe for the BBCode chat log, so
## nobody can restyle, resize or fake lines on another player's screen.
## How a foe of level `theirs` looks to a player of level `mine` (a "con"): its colour and a word. Grey when the
## game's `calm_levels` say it will leave them be; red three levels up and more.
static func con(mine: int, theirs: int, calm: int) -> Array:
	var gap := theirs - mine
	if calm > 0 and -gap >= calm:
		return [Color("a09c94"), "No threat to you"]
	if gap >= 3:
		return [Color("ff6450"), "A deadly fight"]
	if gap >= 1:
		return [Color("ffd24a"), "A hard fight"]
	if gap == 0:
		return [Color("f3ead2"), "An even fight"]
	if gap >= -2:
		return [Color("78b4ff"), "Should be no trouble"]
	return [Color("74d27a"), "An easy fight"]

static func esc(text: String) -> String:
	return text.replace("[", "[lb]")

## The base URL of a server's web side from what a player typed: "host:port" and bare IPs or localhost are plain
## http (port 7790 if none), a bare domain name is https on 443 (a server behind a TLS proxy), and a given
## http:// or https:// is kept.
static func web_base(server: String) -> String:
	var s := server.strip_edges().trim_suffix("/")
	if s.begins_with("http://") or s.begins_with("https://"):
		return s
	if ":" in s:
		return "http://" + s
	var local := s == "localhost" or s.is_valid_ip_address() or not "." in s
	return ("http://%s:7790" if local else "https://%s") % s

## The host a server's UDP game port is on, from the same text.
static func game_host(server: String) -> String:
	return server.strip_edges().trim_prefix("http://").trim_prefix("https://").get_slice("/", 0).get_slice(":", 0)

## What players call an item: its title, else its name.
static func item(name: String) -> String:
	return String(ITEM_TITLES.get(name, name))

## Load the fonts (res://fonts/body.tres: Alegreya, medium, level figures for numbers; title.tres: Uncial Antiqua). The
## project's default font is body.tres too, so every control and 3D label that names none uses it.
static func use_fonts() -> void:
	if BODY != null:
		return
	BODY = load("res://fonts/body.tres")
	TITLE = load("res://fonts/title.tres")

var status := Label.new()               # errors and the smoke test; empty while all is well
var me_frame := Frame.new()
var target_frame := Frame.new()
var minimap := Minimap.new()
var where := Label.new()                # under the minimap: the zone or the wilds
var when := Label.new()                 # time of day and weather
var net_line := Label.new()             # ping, and a note when the server is showing only the nearest
var chat_box := PanelContainer.new()
var chat_log := RichTextLabel.new()
var chat_in := LineEdit.new()
var chat_hint := Label.new()
var bar := HBoxContainer.new()          # the action bar: abilities, the bag, map and build
var slots: Array[Slot] = []
var spellbar := HBoxContainer.new()     # the game's spells (its actions after the first), over the action bar
var spell_slots: Array[Slot] = []
var attackers_box := VBoxContainer.new() # who is fighting you, under your target's frame (main.gd _show_attackers)
var _attackers_key := ""
var potion_row := HBoxContainer.new() # the potions working on you, under your frame, counting down
var meter_box := VBoxContainer.new()  # bottom right: the damage meter of your party's latest fight (set_meter)
var _potions: Array = []                 # [[title, colour, ends at (seconds since start)], ...]
var party_box := VBoxContainer.new()    # party mates under your frame: name and health
var party_head := HBoxContainer.new()   # over them: PARTY n/size and a Leave button
var _party_count := Label.new()
var invite_btn := Button.new()          # under a player you have targeted who could join you
var _invite_name := ""
var invite_ask := PanelContainer.new()  # someone asks you to join their party: Accept or Decline
var _invite_text := Label.new()
var _invite_tw: Tween
var spell_tip := PanelContainer.new()   # what the spell under the mouse does, over the bars
var _tip_title := Label.new()
var _tip_body := Label.new()
var abilities := {}                     # name -> Slot
var materials := HBoxContainer.new()   # the build bar, shown in build mode
var land_bar := HBoxContainer.new()     # over it: whose land this is, and claim / grow / name / give up
var _land_text := Label.new()
var _land_claim: Button
var _land_mine: Array[Button] = []
var _material_buttons: Array[Button] = []
var _materials_shown := -2               # the chosen material as last drawn, -1 = hidden
var _material_counts := []              # what each material's count was as last drawn
var mode_chip := Button.new()           # BUILD <material>, over the build bar; click to leave
var _mode_shown := ""
var crosshair := Control.new()          # first person: where clicks aim
var location := VBoxContainer.new()     # a place's title as you walk in or out, fading in and away
var loc_title := Label.new()
var loc_sub := Label.new()              # "Leaving" over the title on the way out, empty on the way in
var travel_cover := ColorRect.new()     # zone lines: the screen goes dark while the next zone loads
var travel_text := Label.new()
var banner := Label.new()               # big centred text: a zone, the weather
var toast := Label.new()                # small centred text: why a swing did nothing
var help := PanelContainer.new()
var loader := CanvasLayer.new()         # over everything until the world round you is in and drawn
var load_bar := ColorRect.new()         # the filled part of the bar
var load_track := ColorRect.new()
var load_text := Label.new()
var _load_frac := 0.0                   # how far loading has got
var _load_shown := 0.0                  # how far the bar is drawn: it eases towards _load_frac
var _load_since := 0.0                  # seconds the screen has been up
var _load_done := false                 # loaded() was called; it fades once the bar is full and it has been up a while
const LOAD_MIN := 2.2                   # long enough to read a line, however fast the world arrives
var help_hint := Label.new()
var prompt := Label.new()               # over the action bar: what F would do here ("F  Talk to the Shepherd")
var goal_mark := GoalMark.new()         # the tracked quest's goal: a ring over it, or an arrow at the screen's edge
var _banner_tw: Tween
var _loc_tw: Tween
var _toast_tw: Tween

func _ready() -> void:
	use_fonts()
	for f in [me_frame, target_frame]:
		f.title_font = TITLE
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Top left: you, then your target.
	me_frame.position = Vector2(14, 14)
	root.add_child(me_frame)
	target_frame.position = Vector2(14 + Frame.W + 12, 14)
	target_frame.visible = false
	target_frame.hostile = true
	root.add_child(target_frame)

	# Top right: the minimap and what it knows.
	var top_right := HBoxContainer.new()
	top_right.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	top_right.offset_left = -Minimap.SIDE - 16 - 48
	top_right.offset_top = 12
	top_right.offset_right = -16
	top_right.add_theme_constant_override("separation", 6)
	top_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top_right)
	# The map and build buttons sit beside the minimap, as minimap buttons do.
	var side := VBoxContainer.new()
	side.add_theme_constant_override("separation", 6)
	side.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_right.add_child(side)
	for a in [["map", "Map", "M"], ["build", "Build", "B"], ["journal", "Spells", "K"], ["quests", "Quests", "F3"], ["group", "Group", "F5"], ["social", "Social", "F6"]]:
		var s := _ability(a[0], a[1], a[2], side)
		s.custom_minimum_size = Vector2(42, 42)
	var mm := VBoxContainer.new()
	mm.add_theme_constant_override("separation", 1)
	mm.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_right.add_child(mm)
	mm.add_child(minimap)
	for l in [where, when, net_line]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.add_theme_font_size_override("font_size", 13 if l != where else 15)
		if l == where:
			l.add_theme_font_override("font", TITLE)
		l.add_theme_color_override("font_color", TEXT if l == where else MUTED)
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS # a long place name is cut short, never pushes off screen
		_outline(l, 4)
		mm.add_child(l)

	# Bottom left: chat. The line to type in shows only while you type.
	chat_box.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	chat_box.offset_left = 14
	chat_box.offset_right = 14 + 340
	chat_box.offset_top = -14 - 180
	chat_box.offset_bottom = -14
	chat_box.add_theme_stylebox_override("panel", _box(Color(0.03, 0.035, 0.04, 0.35), Color(1, 1, 1, 0.0), 8))
	chat_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(chat_box)
	var cv := VBoxContainer.new()
	cv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chat_box.add_child(cv)
	var tab := Label.new()
	tab.text = "General"
	tab.add_theme_font_override("font", TITLE)
	tab.add_theme_font_size_override("font_size", 12)
	tab.add_theme_color_override("font_color", ACCENT)
	cv.add_child(tab)
	chat_log.bbcode_enabled = true
	chat_log.scroll_following = true
	chat_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chat_log.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chat_log.add_theme_font_size_override("normal_font_size", 14)
	chat_log.add_theme_constant_override("outline_size", 3)
	chat_log.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	cv.add_child(chat_log)
	chat_in.placeholder_text = "Say something, start with ! to shout. Esc to cancel."
	chat_in.visible = false
	chat_in.add_theme_stylebox_override("normal", _box(Color(0, 0, 0, 0.55), EDGE, 6))
	chat_in.add_theme_stylebox_override("focus", _box(Color(0, 0, 0, 0.55), ACCENT, 6))
	chat_in.text_submitted.connect(func(t: String):
		close_chat()
		if t.strip_edges() != "":
			chat_submitted.emit(t))
	chat_in.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventKey and ev.pressed and ev.keycode == KEY_ESCAPE:
			close_chat()
			chat_in.accept_event())
	chat_in.focus_exited.connect(func():
		if chat_in.text == "":
			close_chat())
	cv.add_child(chat_in)
	chat_hint.text = "Enter to chat"
	chat_hint.add_theme_font_size_override("font_size", 12)
	chat_hint.add_theme_color_override("font_color", MUTED)
	cv.add_child(chat_hint)

	# Bottom centre: the action bar.
	bar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE)
	bar.add_theme_constant_override("separation", 4)
	bar.alignment = BoxContainer.ALIGNMENT_CENTER
	root.add_child(bar)
	for a in [["attack", "Attack", "A"], ["jump", "Jump", "Spc"], ["torch", "Torch", "L"]]:
		_ability(a[0], a[1], a[2], bar)
	bar.add_child(_gap())
	for i in 8:
		var s := Slot.new()
		s.key = str(i + 1)
		s.pressed.connect(func(): slot_pressed.emit(i))
		bar.add_child(s)
		slots.append(s)
	_place_bar.call_deferred()
	spellbar.add_theme_constant_override("separation", 4)
	spellbar.alignment = BoxContainer.ALIGNMENT_CENTER
	spellbar.visible = false
	root.add_child(spellbar)
	attackers_box.position = Vector2(14 + Frame.W + 12, 150)
	attackers_box.add_theme_constant_override("separation", 3)
	attackers_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	attackers_box.visible = false
	root.add_child(attackers_box)
	meter_box.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	meter_box.offset_left = -300
	meter_box.offset_top = -300
	meter_box.offset_right = -16
	meter_box.offset_bottom = -110
	meter_box.alignment = BoxContainer.ALIGNMENT_END
	meter_box.add_theme_constant_override("separation", 2)
	meter_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	meter_box.visible = false
	root.add_child(meter_box)
	potion_row.position = Vector2(16, 100)
	potion_row.add_theme_constant_override("separation", 4)
	potion_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(potion_row)
	var tick := Timer.new()
	tick.wait_time = 0.5
	tick.autostart = true
	tick.timeout.connect(_show_potions)
	add_child(tick)
	party_head.position = Vector2(16, 118)
	party_head.visible = false
	party_head.add_theme_constant_override("separation", 8)
	_party_count.add_theme_font_size_override("font_size", 12)
	_party_count.add_theme_color_override("font_color", Color("8fd3ff"))
	_outline(_party_count, 3)
	party_head.add_child(_party_count)
	party_head.add_child(_small_button("Leave", func(): party_cmd.emit("/leave")))
	root.add_child(party_head)
	party_box.position = Vector2(16, 142)
	party_box.add_theme_constant_override("separation", 4)
	party_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(party_box)
	invite_btn = _small_button("Invite to party", func(): party_cmd.emit("/invite " + _invite_name))
	invite_btn.position = Vector2(14 + Frame.W + 12, 118)
	invite_btn.visible = false
	root.add_child(invite_btn)
	invite_ask.add_theme_stylebox_override("panel", _box(Color(0.05, 0.06, 0.08, 0.92), Color("8fd3ff"), 12))
	invite_ask.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 150)
	invite_ask.visible = false
	var ask := VBoxContainer.new()
	ask.add_theme_constant_override("separation", 8)
	_invite_text.add_theme_font_size_override("font_size", 15)
	_invite_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ask.add_child(_invite_text)
	var answers := HBoxContainer.new()
	answers.alignment = BoxContainer.ALIGNMENT_CENTER
	answers.add_theme_constant_override("separation", 10)
	answers.add_child(_small_button("Accept", func(): _answer_invite("/accept")))
	answers.add_child(_small_button("Decline", func(): _answer_invite("/decline")))
	ask.add_child(answers)
	invite_ask.add_child(ask)
	root.add_child(invite_ask)
	spell_tip.visible = false
	spell_tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	spell_tip.add_theme_stylebox_override("panel", _box(Color(0.04, 0.045, 0.05, 0.94), EDGE, 12))
	spell_tip.custom_minimum_size = Vector2(320, 0)
	var tv := VBoxContainer.new()
	tv.mouse_filter = Control.MOUSE_FILTER_IGNORE
	spell_tip.add_child(tv)
	_tip_title.add_theme_font_override("font", TITLE)
	_tip_title.add_theme_font_size_override("font_size", 18)
	_tip_title.add_theme_color_override("font_color", ACCENT)
	tv.add_child(_tip_title)
	_tip_body.add_theme_font_size_override("font_size", 14)
	_tip_body.add_theme_color_override("font_color", TEXT)
	_tip_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tip_body.custom_minimum_size = Vector2(296, 0)
	tv.add_child(_tip_body)
	root.add_child(spell_tip)

	materials.add_theme_constant_override("separation", 4)
	materials.visible = false
	root.add_child(materials)
	land_bar.add_theme_constant_override("separation", 8)
	land_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	land_bar.visible = false
	_land_text.add_theme_font_size_override("font_size", 14)
	_outline(_land_text, 4)
	land_bar.add_child(_land_text)
	_land_claim = _small_button("Claim land here", func(): land_cmd.emit("/claim"))
	_land_claim.tooltip_text = "Make a plot round where you stand yours: only you and your guild may build on it"
	land_bar.add_child(_land_claim)
	for b in [["Grow", "/plot grow", "Buy the next size up"], ["Name", "", "Give your land a name (typed in chat)"], ["Give up", "/unclaim", "Give up this land"]]:
		var cmd: String = b[1]
		var btn := _small_button(b[0], func(): open_chat("/plot name ") if cmd == "" else land_cmd.emit(cmd))
		btn.tooltip_text = b[2]
		land_bar.add_child(btn)
		_land_mine.append(btn)
	land_bar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 84)
	land_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	root.add_child(land_bar)
	mode_chip.focus_mode = Control.FOCUS_NONE
	mode_chip.add_theme_font_size_override("font_size", 13)
	mode_chip.tooltip_text = "Back to action mode (B or Esc)"
	mode_chip.pressed.connect(func(): mode_pressed.emit())
	mode_chip.visible = false
	root.add_child(mode_chip)

	# Across the top: announcements, and a line for anything that went wrong.
	for l in [banner, toast, status]:
		l.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
		l.offset_left = -420
		l.offset_right = 420
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_outline(l, 6)
		root.add_child(l)
	banner.offset_top = 150
	banner.add_theme_font_override("font", TITLE)
	banner.add_theme_font_size_override("font_size", 28)
	banner.modulate.a = 0.0
	toast.offset_top = 196
	toast.add_theme_font_size_override("font_size", 16)
	toast.add_theme_color_override("font_color", Color("ffb4a0"))
	toast.modulate.a = 0.0
	status.offset_top = 236

	# Above them, the place you are in: its title fades in as you cross its edge, and fades away again.
	location.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	location.offset_left = -420
	location.offset_right = 420
	location.offset_top = 64
	location.mouse_filter = Control.MOUSE_FILTER_IGNORE
	location.add_theme_constant_override("separation", 0)
	location.modulate.a = 0.0
	for l in [loc_sub, loc_title]:
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_outline(l, 8)
		location.add_child(l)
	loc_sub.add_theme_font_size_override("font_size", 14)
	loc_sub.add_theme_color_override("font_color", MUTED)
	loc_sub.add_theme_font_override("font", TITLE)
	loc_title.add_theme_font_override("font", TITLE)
	loc_title.add_theme_font_size_override("font_size", 38)
	loc_title.add_theme_color_override("font_color", ACCENT)
	root.add_child(location)

	# Over everything: the dark between zones, with where you are going.
	travel_cover.set_anchors_preset(Control.PRESET_FULL_RECT)
	travel_cover.color = Color(0.02, 0.022, 0.026)
	travel_cover.mouse_filter = Control.MOUSE_FILTER_IGNORE
	travel_cover.modulate.a = 0.0
	travel_cover.visible = false
	travel_text.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	travel_text.offset_left = -400
	travel_text.offset_right = 400
	travel_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	travel_text.add_theme_font_override("font", TITLE)
	travel_text.add_theme_font_size_override("font_size", 26)
	travel_text.add_theme_color_override("font_color", ACCENT)
	travel_cover.add_child(travel_text)
	root.add_child(travel_cover)
	status.add_theme_color_override("font_color", Color("ff8a70"))

	# Loading: a dark screen, the stage, and a thin bar, over the HUD and the travel cover alike.
	loader.layer = 20
	loader.visible = false
	var lc := ColorRect.new()
	lc.set_anchors_preset(Control.PRESET_FULL_RECT)
	lc.color = Color(0.02, 0.022, 0.026)
	loader.add_child(lc)
	# The title art behind it, dimmed (res://ui/title.jpg); the bar sits low, under the art's lettering.
	var art: TextureRect = preload("res://scripts/join.gd").make_art()
	if art:
		art.modulate = Color(0.55, 0.55, 0.6)
		lc.add_child(art)
		lc.add_child(preload("res://scripts/join.gd").fade_rect(0.5))
	var lcol := VBoxContainer.new()
	lcol.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	lcol.offset_left = -180
	lcol.offset_right = 180
	lcol.offset_top = -130
	lcol.offset_bottom = -40
	lcol.add_theme_constant_override("separation", 10)
	lc.add_child(lcol)
	var lt := Label.new()
	lt.text = "Entering the world"
	lt.add_theme_font_override("font", TITLE)
	lt.add_theme_font_size_override("font_size", 30)
	lt.add_theme_color_override("font_color", ACCENT)
	lcol.add_child(lt)
	load_track.color = Color(1, 1, 1, 0.08)
	load_track.custom_minimum_size = Vector2(360, 4)
	lcol.add_child(load_track)
	load_bar.color = ACCENT
	load_bar.size = Vector2(0, 4)
	load_track.add_child(load_bar)
	load_text.add_theme_color_override("font_color", MUTED)
	lcol.add_child(load_text)
	add_child(loader)

	# Two short bars with a gap in the middle, so the crosshair never hides what it is on.
	crosshair.set_anchors_preset(Control.PRESET_CENTER)
	crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crosshair.visible = false
	for r in [Rect2(-9, -1, 6, 2), Rect2(3, -1, 6, 2), Rect2(-1, -9, 2, 6), Rect2(-1, 3, 2, 6)]:
		var b := ColorRect.new()
		b.color = Color(1, 1, 1, 0.85)
		b.position = r.position
		b.size = r.size
		b.mouse_filter = Control.MOUSE_FILTER_IGNORE
		crosshair.add_child(b)
	root.add_child(crosshair)

	# The keys, behind F1.
	prompt.add_theme_font_size_override("font_size", 16)
	prompt.add_theme_color_override("font_color", ACCENT)
	_outline(prompt, 5)
	prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 130)
	prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	prompt.visible = false
	root.add_child(prompt)
	goal_mark.set_anchors_preset(Control.PRESET_FULL_RECT)
	goal_mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(goal_mark)
	help_hint.text = "F1  controls"
	help_hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	help_hint.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	help_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	help_hint.add_theme_font_size_override("font_size", 12)
	help_hint.add_theme_color_override("font_color", MUTED)
	_outline(help_hint, 3)
	root.add_child(help_hint)
	help.add_theme_stylebox_override("panel", _box(INK, EDGE, 18))
	help.visible = false
	help.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var hv := VBoxContainer.new()
	help.add_child(hv)
	for part in [["Controls", HELP_ACTION], ["Building", HELP_BUILD]]:
		var h := Label.new()
		h.text = part[0]
		h.add_theme_font_override("font", TITLE)
		h.add_theme_font_size_override("font_size", 17)
		h.add_theme_color_override("font_color", ACCENT)
		hv.add_child(h)
		var g := GridContainer.new()
		g.columns = 2
		g.add_theme_constant_override("h_separation", 18)
		for row in part[1]:
			for j in 2:
				var c := Label.new()
				c.text = row[j]
				c.add_theme_font_size_override("font_size", 14)
				c.add_theme_color_override("font_color", TEXT if j == 0 else MUTED)
				g.add_child(c)
		hv.add_child(g)
	var thanks := Label.new()
	thanks.text = "Item and spell pictures from game-icons.net by Lorc, Delapouite and others (CC BY 3.0)."
	thanks.add_theme_font_size_override("font_size", 11)
	thanks.add_theme_color_override("font_color", MUTED)
	hv.add_child(thanks)
	var close := Label.new()
	close.text = "F1 to close"
	close.add_theme_font_size_override("font_size", 12)
	close.add_theme_color_override("font_color", MUTED)
	hv.add_child(close)
	root.add_child(help)

func _ability(name: String, title: String, key: String, into: Container) -> Slot:
	var s := Slot.new()
	s.key = key
	s.title = title
	s.glyph = true
	s.icon = {"attack": "act_attack", "jump": "act_jump", "torch": "torch", "map": "act_map", "build": "act_build", "journal": "book",
		"quests": "scroll", "group": "act_group", "social": "act_social"}.get(name, "")
	s.tooltip_text = "%s (%s)" % [title, key]
	s.pressed.connect(func(): ability_pressed.emit(name))
	into.add_child(s)
	abilities[name] = s
	return s

func _gap() -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(10, 0)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c

## The bar's width is only known once its slots are in.
func _place_bar() -> void:
	# Centred whatever their width turns out to be: they grow both ways from the middle, and up from the bottom.
	for b in [bar, spellbar]:
		b.grow_horizontal = Control.GROW_DIRECTION_BOTH
		b.grow_vertical = Control.GROW_DIRECTION_BEGIN
	bar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 16)
	spellbar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 16 + Slot.SIDE + 6)
	for b in [bar, spellbar]:
		b.reset_size()

## The spell bar: [{title, key, color, tip}, ...]; empty hides it.
func set_spells(list: Array) -> void:
	for s in spell_slots:
		s.queue_free()
	spell_slots.clear()
	for i in list.size():
		var d: Dictionary = list[i]
		var s := Slot.new()
		s.key = String(d["key"])
		s.title = String(d["title"])
		s.glyph = true
		s.color = d["color"]
		s.icon = String(d.get("icon", ""))
		s.pressed.connect(func(): spell_pressed.emit(i))
		s.hovered.connect(_show_tip.bind(s, String(d["tip_title"]), String(d["tip"])))
		spellbar.add_child(s)
		spell_slots.append(s)
	spellbar.visible = not list.is_empty()
	_place_bar.call_deferred()

## The spell under the mouse: its name and what it does, in a panel over the bars (clear of the buttons).
func _show_tip(on: bool, s: Slot, title: String, body: String) -> void:
	spell_tip.visible = on
	if not on:
		return
	_tip_title.text = title
	_tip_body.text = body
	spell_tip.reset_size()
	var r := s.get_global_rect()
	var top := spellbar.get_global_rect().position.y - 10.0
	spell_tip.position = Vector2(clampf(r.get_center().x - spell_tip.size.x * 0.5, 8.0, get_viewport().get_visible_rect().size.x - spell_tip.size.x - 8.0), top - spell_tip.size.y)

func _small_button(text: String, on: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 12)
	b.pressed.connect(on)
	return b

## What F would do here, shown over the action bar ("" hides it).
func set_prompt(text: String) -> void:
	if prompt.text != text:
		prompt.text = text
		prompt.visible = text != ""

## The invite button under the target: shown with the name of a player who could join us, hidden with "".
func show_invite(name: String) -> void:
	_invite_name = name
	invite_btn.visible = name != ""

## Someone asks us to join their party: the question stays half a minute, then goes (the server forgets it too
## when they ask someone else).
func ask_invite(from: String) -> void:
	_invite_text.text = "%s asks you to join their party." % from
	invite_ask.visible = true
	if _invite_tw:
		_invite_tw.kill()
	_invite_tw = create_tween()
	_invite_tw.tween_interval(30.0)
	_invite_tw.tween_callback(func(): invite_ask.visible = false)

func _answer_invite(cmd: String) -> void:
	invite_ask.visible = false
	party_cmd.emit(cmd)

## Party mates: [[name, health 0..1, or -1 when out of sight], ...], and how many a party may hold.
func set_party(mates: Array, size := 5) -> void:
	party_head.visible = not mates.is_empty()
	_party_count.text = "PARTY  %d/%d" % [mates.size() + 1, size]
	if party_box.get_child_count() != mates.size():
		for c in party_box.get_children():
			c.queue_free()
		for m in mates:
			var row := VBoxContainer.new()
			row.add_theme_constant_override("separation", 1)
			var n := Label.new()
			n.add_theme_font_size_override("font_size", 13)
			n.add_theme_color_override("font_color", Color("8fd3ff"))
			_outline(n, 3)
			row.add_child(n)
			var bar := ProgressBar.new()
			bar.custom_minimum_size = Vector2(160, 6)
			bar.show_percentage = false
			bar.max_value = 1.0
			var fill := StyleBoxFlat.new()
			fill.bg_color = Color("c23b2e")
			var bg := StyleBoxFlat.new()
			bg.bg_color = Color(0, 0, 0, 0.6)
			bar.add_theme_stylebox_override("fill", fill)
			bar.add_theme_stylebox_override("background", bg)
			row.add_child(bar)
			party_box.add_child(row)
	for i in mates.size():
		var row := party_box.get_child(i)
		(row.get_child(0) as Label).text = String(mates[i][0]) + ("" if float(mates[i][1]) >= 0.0 else "  (far)")
		(row.get_child(1) as ProgressBar).value = maxf(float(mates[i][1]), 0.0)

## Each spell's cooldown still to run (0..1) and whether it can be paid for now.
func update_spells(cools: Array, can: Array) -> void:
	for i in mini(spell_slots.size(), cools.size()):
		var s := spell_slots[i]
		var c := float(cools[i])
		var dim := not bool(can[i])
		if absf(s.cool - c) > 0.01 or s.dim != dim:
			s.cool = c
			s.dim = dim
			s.queue_redraw()

static func _box(bg: Color, edge: Color, pad: float) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = bg
	b.border_color = edge
	b.set_border_width_all(1 if edge.a > 0.0 else 0)
	b.set_corner_radius_all(3)
	b.set_content_margin_all(pad)
	return b

static func _outline(l: Label, px: int) -> void:
	l.add_theme_constant_override("outline_size", px)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE

# ---------------------------------------------------------------- what main.gd calls

## Your frame. bars: [[label, fraction, text, colour], ...]; badges: short words shown under it (GOD, SNEAKING).
func set_player(title: String, sub: String, initial: String, bars: Array, badges: Array) -> void:
	me_frame.set_data(title, sub, initial, bars, badges)

## Who is fighting you, nearest first: [[name, health 0..1, distance, targeted], ...]; hidden when nobody is.
func set_attackers(rows: Array) -> void:
	var key := str(rows.map(func(r): return [r[0], snappedf(r[1], 0.02), r[2], r[3]]))
	if key == _attackers_key:
		return
	_attackers_key = key
	for c in attackers_box.get_children():
		attackers_box.remove_child(c)
		c.queue_free()
	attackers_box.visible = not rows.is_empty()
	if rows.is_empty():
		return
	var head := Label.new()
	head.text = "ATTACKERS %d   Tab to switch" % rows.size()
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", Color("ff8a70"))
	_outline(head, 3)
	attackers_box.add_child(head)
	for r in rows.slice(0, 6):
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var mark := Label.new()
		mark.text = "▶" if r[3] else " "
		mark.custom_minimum_size = Vector2(12, 0)
		mark.add_theme_font_size_override("font_size", 11)
		mark.add_theme_color_override("font_color", ACCENT)
		_outline(mark, 3)
		row.add_child(mark)
		var name := Label.new()
		name.text = String(r[0])
		name.custom_minimum_size = Vector2(130, 0)
		name.clip_text = true
		name.add_theme_font_size_override("font_size", 12)
		name.add_theme_color_override("font_color", ACCENT if r[3] else TEXT)
		_outline(name, 3)
		row.add_child(name)
		var bar := ProgressBar.new()
		bar.show_percentage = false
		bar.custom_minimum_size = Vector2(90, 8)
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar.max_value = 1.0
		bar.value = float(r[1])
		var bg := StyleBoxFlat.new()
		bg.bg_color = Color(0, 0, 0, 0.6)
		var fill := StyleBoxFlat.new()
		fill.bg_color = Color("c0392b")
		bar.add_theme_stylebox_override("background", bg)
		bar.add_theme_stylebox_override("fill", fill)
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(bar)
		var d := Label.new()
		d.text = "%dm" % int(r[2])
		d.add_theme_font_size_override("font_size", 11)
		d.add_theme_color_override("font_color", MUTED)
		_outline(d, 3)
		row.add_child(d)
		attackers_box.add_child(row)
	if rows.size() > 6:
		var more := Label.new()
		more.text = "+%d more" % (rows.size() - 6)
		more.add_theme_font_size_override("font_size", 11)
		more.add_theme_color_override("font_color", MUTED)
		_outline(more, 3)
		attackers_box.add_child(more)

## The damage meter (chat channel 22): the fight's length in seconds and [[name, dealt, mended], ...], most dealt
## first; each row a bar of its share of the most dealt, with dealt and mended a second beside it.
func set_meter(secs: int, rows: Array) -> void:
	for c in meter_box.get_children():
		meter_box.remove_child(c)
		c.queue_free()
	meter_box.visible = not rows.is_empty()
	if rows.is_empty():
		return
	var head := Label.new()
	head.text = "DAMAGE   %d:%02d" % [secs / 60, secs % 60]
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", ACCENT)
	_outline(head, 3)
	meter_box.add_child(head)
	var top := 1.0
	for r in rows:
		top = maxf(top, maxf(float(r[1]), float(r[2])))
	var s := maxf(1.0, float(secs))
	for r in rows.slice(0, 10):
		var row := Control.new()
		row.custom_minimum_size = Vector2(284, 18)
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var bg := ColorRect.new()
		bg.color = Color(0, 0, 0, 0.55)
		bg.size = Vector2(284, 18)
		bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(bg)
		for part in [[float(r[1]), Color("c0392b")], [float(r[2]), Color("3aa856", 0.75)]]:
			if part[0] <= 0.0:
				continue
			var fill := ColorRect.new()
			fill.color = part[1]
			fill.size = Vector2(284.0 * part[0] / top, 18 if part[1] == Color("c0392b") else 4)
			fill.position = Vector2(0, 0 if part[1] == Color("c0392b") else 14)
			fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_child(fill)
		var l := Label.new()
		l.text = " %s" % r[0]
		l.size = Vector2(150, 18)
		l.clip_text = true
		l.add_theme_font_size_override("font_size", 12)
		l.add_theme_color_override("font_color", TEXT)
		_outline(l, 3)
		row.add_child(l)
		var n := Label.new()
		var dealt := float(r[1])
		var mended := float(r[2])
		n.text = "%d (%.0f/s)" % [int(dealt), dealt / s] if mended <= 0.0 else "%d (%.0f/s)  +%d" % [int(dealt), dealt / s, int(mended)]
		n.size = Vector2(280, 18)
		n.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		n.add_theme_font_size_override("font_size", 11)
		n.add_theme_color_override("font_color", TEXT)
		_outline(n, 3)
		row.add_child(n)
		meter_box.add_child(row)

## The potions working on you: [[title, colour, seconds left], ...] (chat channel 21); they count down here.
func set_potions(list: Array) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	_potions = list.map(func(p): return [p[0], p[1], now + float(p[2])])
	_show_potions()

func _show_potions() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	_potions = _potions.filter(func(p): return p[2] > now)
	while potion_row.get_child_count() < _potions.size():
		var chip := PanelContainer.new()
		chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 11)
		_outline(l, 3)
		chip.add_child(l)
		potion_row.add_child(chip)
	while potion_row.get_child_count() > _potions.size():
		var gone := potion_row.get_child(potion_row.get_child_count() - 1)
		potion_row.remove_child(gone)
		gone.queue_free()
	for i in _potions.size():
		var p: Array = _potions[i]
		var col: Color = p[1]
		var chip := potion_row.get_child(i) as PanelContainer
		var left := int(ceil(p[2] - now))
		chip.add_theme_stylebox_override("panel", _box(Color(col.r * 0.25, col.g * 0.25, col.b * 0.25, 0.85), col, 4))
		var l := chip.get_child(0) as Label
		l.text = "%s %s" % [p[0], ("%d:%02d" % [left / 60, left % 60]) if left >= 60 else "%ds" % left]
		l.add_theme_color_override("font_color", col.lightened(0.45))
		chip.modulate.a = 0.55 + 0.45 * absf(sin(now * 4.0)) if left <= 5 else 1.0

## Your target's frame; an empty title hides it.
func set_target(title: String, sub: String, bars: Array, col := TEXT, badges: Array = []) -> void:
	target_frame.visible = title != ""
	if target_frame.visible:
		target_frame.title_col = col
		target_frame.set_data(title, sub, "?", bars, badges)

## The picture under the minimap: the theme's map of the whole world.
func set_map(img: Image, world_size: float) -> void:
	minimap.tex = ImageTexture.create_from_image(img)
	minimap.world = world_size

## A close-up picture of the ground round us, for the minimap when what it shows fits inside (a big world's map of
## the whole is too coarse to read up close).
func set_local_map(img: Image, area: Rect2) -> void:
	minimap.local_tex = ImageTexture.create_from_image(img)
	minimap.local_area = area
	minimap.queue_redraw()

func update_minimap(me: Vector2, heading: float, others: Array) -> void:
	minimap.me = me
	minimap.facing = heading
	minimap.others = others
	minimap.queue_redraw()

func set_info(place: String, time_and_sky: String, ping_ms: int, crowd: String) -> void:
	where.text = place
	when.text = time_and_sky
	net_line.text = "%d ms%s" % [ping_ms, crowd]
	net_line.add_theme_color_override("font_color", Color("8fd18a") if ping_ms < 100 else Color("ffd27a") if ping_ms < 250 else Color("ff8a70"))

## Big text across the top, fading out: walking into a zone, the weather turning.
func announce(text: String, color := ACCENT) -> void:
	banner.text = text
	banner.add_theme_color_override("font_color", color)
	_banner_tw = _fade(banner, _banner_tw, 3.0)

## On arriving: "<name> begins their quest in <place>" and, in Irish, "Good luck, adventurer", held a while and
## faded away.
func welcome(who: String, where: String) -> void:
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	box.offset_top = 150
	box.offset_left = -500
	box.offset_right = 500
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 6)
	var a := Label.new()
	a.text = "%s begins their quest %s" % [who, where]
	a.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	a.add_theme_font_override("font", TITLE)
	a.add_theme_font_size_override("font_size", 30)
	a.add_theme_color_override("font_color", TEXT)
	_outline(a, 6)
	box.add_child(a)
	var b := Label.new()
	b.text = "Ádh mór ort, a eachtránaí!"
	b.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.add_theme_font_override("font", TITLE)
	b.add_theme_font_size_override("font_size", 40)
	b.add_theme_color_override("font_color", ACCENT)
	_outline(b, 7)
	box.add_child(b)
	var c := Label.new()
	c.text = "Good luck, adventurer"
	c.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	c.add_theme_font_size_override("font_size", 15)
	c.add_theme_color_override("font_color", MUTED)
	_outline(c, 4)
	box.add_child(c)
	box.modulate.a = 0.0
	add_child(box)
	var t := create_tween()
	t.tween_interval(0.6) # after the loading screen has begun to fade
	t.tween_property(box, "modulate:a", 1.0, 1.4).set_trans(Tween.TRANS_SINE)
	t.tween_interval(4.0)
	t.tween_property(box, "modulate:a", 0.0, 2.5).set_trans(Tween.TRANS_SINE)
	t.tween_callback(box.queue_free)

## A place's title, eased in over a second, held, then eased away; one already showing fades out first.
## `leaving` shows it smaller and dimmer under "Leaving".
func show_location(title: String, leaving := false) -> void:
	if _loc_tw:
		_loc_tw.kill()
	var t := create_tween()
	if location.modulate.a > 0.0:
		t.tween_property(location, "modulate:a", 0.0, 0.5 * location.modulate.a)
	t.tween_callback(func() -> void:
		loc_sub.text = "Leaving" if leaving else ""
		loc_sub.visible = leaving
		loc_title.text = title
		loc_title.add_theme_font_size_override("font_size", 26 if leaving else 38)
		loc_title.add_theme_color_override("font_color", MUTED if leaving else ACCENT))
	t.tween_property(location, "modulate:a", 1.0, 1.2).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	t.tween_interval(2.0 if leaving else 3.5)
	t.tween_property(location, "modulate:a", 0.0, 2.0).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	_loc_tw = t

## Zone lines: darken the screen over `secs` (0 for at once) and say where we are going.
func travel(text: String, secs := 0.6) -> void:
	travel_text.text = text
	travel_cover.visible = true
	if secs <= 0.0:
		travel_cover.modulate.a = 1.0
		return
	create_tween().tween_property(travel_cover, "modulate:a", 1.0, secs)

## Loading: show the screen at `frac` (0..1) with what is happening. The bar never goes backwards.
func loading(frac: float, text: String) -> void:
	if not loader.visible:
		loader.visible = true
		(loader.get_child(0) as Control).modulate.a = 1.0
		_load_frac = 0.0
		_load_shown = 0.0
		_load_since = 0.0
		_load_done = false
	_load_frac = maxf(_load_frac, clampf(frac, 0.0, 1.0))
	load_text.text = text

## Loaded: the bar runs to the end and the screen fades, once it has been up at least LOAD_MIN.
func loaded() -> void:
	if loader.visible:
		_load_frac = 1.0
		_load_done = true

func _process(delta: float) -> void:
	if not loader.visible or _load_done and _load_shown < 0.0:
		return
	_load_since += delta
	_load_shown = move_toward(_load_shown, minf(_load_frac, _load_since / LOAD_MIN), delta * 1.5)
	load_bar.size = Vector2(load_track.size.x * _load_shown, 4)
	if _load_done and _load_shown >= 1.0:
		_load_shown = -1.0 # fading
		var t := create_tween()
		t.tween_property(loader.get_child(0), "modulate:a", 0.0, 0.5).set_trans(Tween.TRANS_SINE)
		t.tween_callback(func() -> void: loader.visible = false)

## Arrived: lift the dark.
func arrive() -> void:
	var t := create_tween()
	t.tween_property(travel_cover, "modulate:a", 0.0, 0.8).set_trans(Tween.TRANS_SINE)
	t.tween_callback(func() -> void: travel_cover.visible = false)

## Small text under it: why something did not happen, a mode switched.
func notify(text: String) -> void:
	toast.text = text
	_toast_tw = _fade(toast, _toast_tw, 2.2)

func _fade(l: Label, tw: Tween, hold: float) -> Tween:
	if tw:
		tw.kill()
	l.modulate.a = 1.0
	var t := create_tween()
	t.tween_interval(hold)
	t.tween_property(l, "modulate:a", 0.0, 0.6)
	return t

func toggle_help() -> void:
	help.visible = not help.visible
	if help.visible:
		help.reset_size()
		help.position = (help.get_viewport_rect().size - help.size) / 2.0

func open_chat(prefill := "") -> void:
	if prefill != "":
		chat_in.text = prefill
		chat_in.caret_column = prefill.length()
	chat_in.visible = true
	chat_hint.visible = false
	chat_box.add_theme_stylebox_override("panel", _box(Color(0.03, 0.035, 0.04, 0.8), EDGE, 8))
	chat_in.grab_focus()

func close_chat() -> void:
	chat_in.clear()
	chat_in.release_focus()
	chat_in.visible = false
	chat_hint.visible = true
	chat_box.add_theme_stylebox_override("panel", _box(Color(0.03, 0.035, 0.04, 0.35), Color(1, 1, 1, 0.0), 8))

## torch: 0 auto (lit in the dark), 1 always, 2 out; lit: burning now.
func set_abilities(torch: int, lit: bool, building: bool, map_open: bool, can_build: bool) -> void:
	var t: Slot = abilities["torch"]
	t.title = ["Torch", "Torch", "Torch"][torch]
	t.sub = ["auto", "on", "off"][torch]
	t.active = lit
	t.queue_redraw()
	(abilities["map"] as Slot).active = map_open
	(abilities["map"] as Slot).queue_redraw()
	var b: Slot = abilities["build"]
	b.visible = can_build
	b.active = building
	b.queue_redraw()

## Item name -> how rare it is ("rare", "epic", ...), for anything better than common (from /play/info).
var rarity := {}

func set_bag(contents: Array) -> void:
	for i in slots.size():
		var s := slots[i]
		var d: Dictionary = contents[i] if i < contents.size() else {}
		var item := String(d.get("item", ""))
		var count := int(d.get("count", 0))
		var col := Color(str(d["color"])) if item != "" else Color(0, 0, 0, 0)
		if s.title == item(item) and s.count == count and s.color == col:
			continue
		s.title = item(item)
		s.item = item
		s.count = count
		s.color = col
		var rare := String(rarity.get(item, ""))
		var named := "%s (%s)" % [item(item), rare] if rare != "" else item(item)
		s.tooltip_text = "%s x%d  (%d to use, Shift+%d to drop)" % [named, count, i + 1, i + 1] if item != "" else "Empty"
		if ITEM_NOTES.has(item):
			s.tooltip_text += "\n" + String(ITEM_NOTES[item])
		s.queue_redraw()

## The build bar: one button per block material, a picture of it and its key.
func set_materials(names: Array, swatches: Array) -> void:
	for b in _material_buttons:
		b.queue_free()
	_material_buttons.clear()
	for i in names.size():
		var b := Button.new()
		b.text = KEYS[i] if i < KEYS.size() else ""
		b.tooltip_text = String(names[i])
		b.icon = swatches[i]
		b.expand_icon = true
		b.add_theme_constant_override("icon_max_width", 32)
		b.add_theme_font_size_override("font_size", 12)
		b.custom_minimum_size = Vector2(60, 50)
		b.focus_mode = Control.FOCUS_NONE
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.pressed.connect(func(): material_pressed.emit(i))
		materials.add_child(b)
		_material_buttons.append(b)
	# Where the action bar sits (the two never show together). Placed from the minimum size once the buttons are in.
	materials.set_anchors_and_offsets_preset.call_deferred(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 16)

## How many of each material the bag holds (-1, free): shown under its key, and a material you have none of dimmed.
func set_material_counts(counts: Array) -> void:
	if counts == _material_counts:
		return
	_material_counts = counts
	for i in mini(counts.size(), _material_buttons.size()):
		var b := _material_buttons[i]
		var n := int(counts[i])
		var key: String = KEYS[i] if i < KEYS.size() else ""
		b.text = key if n < 0 else "%s\n%d" % [key, n]
		b.modulate.a = 0.4 if n == 0 else 1.0

## In build mode, whose land you stand on: held (by anyone), yours, and a line saying so ("" text hides the bar).
func show_land(text: String, held: bool, mine: bool) -> void:
	land_bar.visible = text != ""
	if not land_bar.visible:
		return
	_land_text.text = text
	_land_text.add_theme_color_override("font_color", ACCENT if mine else (Color("ff8a70") if held else TEXT))
	_land_claim.visible = not held
	for b in _land_mine:
		b.visible = mine

## Show the build bar (or not), with the chosen material marked.
func show_materials(on: bool, chosen: int) -> void:
	materials.visible = on and not _material_buttons.is_empty()
	if (chosen if on else -1) == _materials_shown:
		return
	_materials_shown = chosen if on else -1
	for i in _material_buttons.size():
		var b := _material_buttons[i]
		var picked := i == chosen
		var box := _box(INK, ACCENT if picked else Color(1, 1, 1, 0.18), 6)
		box.set_border_width_all(2 if picked else 1)
		for state in ["normal", "hover", "pressed"]:
			b.add_theme_stylebox_override(state, box)
		b.add_theme_color_override("font_color", ACCENT if picked else Color(1, 1, 1, 0.7))

## Action mode shows the action bar; build mode swaps it for the material bar with a chip naming the material.
func set_mode(building: bool, can_build: bool, material: String) -> void:
	var on := building and can_build
	bar.visible = not on
	spellbar.visible = not on and not spell_slots.is_empty()
	mode_chip.visible = on
	var key := "%s|%s" % [on, material]
	if key == _mode_shown:
		return
	_mode_shown = key
	mode_chip.text = "BUILDING   %s   click to place, hold X to break   (B to stop)" % material.to_upper()
	var box := _box(INK, ACCENT, 0)
	box.border_width_left = 4
	box.content_margin_left = 12
	box.content_margin_right = 12
	box.content_margin_top = 4
	box.content_margin_bottom = 4
	for state in ["normal", "hover", "pressed", "disabled"]:
		mode_chip.add_theme_stylebox_override(state, box)
	for c in ["font_color", "font_hover_color", "font_pressed_color"]:
		mode_chip.add_theme_color_override(c, ACCENT)
	mode_chip.set_anchors_and_offsets_preset.call_deferred(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 78)

func set_crosshair(on: bool) -> void:
	crosshair.visible = on

func say(line: String) -> void:
	chat_log.append_text(line + "\n")

func typing() -> bool:
	return chat_in.has_focus()

## A phase of the day in words (ui/src/daylight.ts describe).
static func time_words(phase: float, night: float) -> String:
	var day := 1.0 - night
	if phase >= day:
		return "Dusk" if phase < day + 0.03 else "Before dawn" if phase > 0.97 else "Night"
	var u := phase / day
	return "Dawn" if u < 0.06 else "Morning" if u < 0.4 else "Noon" if u < 0.6 else "Afternoon" if u < 0.94 else "Sunset"

# ---------------------------------------------------------------- the pieces

## Their faces, for the two frames (null: the letter).
func set_faces(mine: Texture2D, theirs: Texture2D) -> void:
	me_frame.set_face(mine)
	target_frame.set_face(theirs)

## A unit frame: a portrait (their face, or an initial until it is taken), a name, bars, and badges underneath.
class Frame extends Control:
	const W := 290.0
	var title := ""
	var sub := ""
	var initial := ""
	var bars: Array = []
	var badges: Array = []
	var hostile := false
	var title_col := TEXT  # the name's colour: a foe's con
	var face: Texture2D    # their picture (scripts/faces.gd), when one has been taken: else the letter

	func set_face(t: Texture2D) -> void:
		if t != face:
			face = t
			queue_redraw()

	func _init() -> void:
		custom_minimum_size = Vector2(W, 64)
		size = custom_minimum_size
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_data(t: String, s: String, i: String, b: Array, g: Array) -> void:
		if t == title and s == sub and i == initial and b == bars and g == badges:
			return
		title = t
		sub = s
		initial = i
		bars = b
		badges = g
		queue_redraw()

	var title_font: Font  # the HUD's title face, for the name and the portrait's letter

	func _draw() -> void:
		var font := get_theme_default_font()
		var h := 64.0
		draw_rect(Rect2(0, 0, W, h), INK)
		draw_rect(Rect2(0, 0, W, h), EDGE, false, 1.0)
		# The portrait.
		var pr := Rect2(6, 6, h - 12, h - 12)
		draw_rect(pr, Color("3a1f1a") if hostile else Color("23201b"))
		draw_rect(pr, Color("c8503c") if hostile else ACCENT, false, 1.5)
		var isz := 26
		var tf: Font = title_font if title_font else font
		if face != null:
			draw_texture_rect(face, pr.grow(-1.0), false)
			draw_rect(pr, Color("c8503c") if hostile else ACCENT, false, 1.5)
		else:
			var iw := tf.get_string_size(initial, HORIZONTAL_ALIGNMENT_LEFT, -1, isz).x
			draw_string(tf, pr.position + Vector2((pr.size.x - iw) / 2.0, pr.size.y / 2.0 + 9), initial, HORIZONTAL_ALIGNMENT_LEFT, -1, isz, Color("ff9a80") if hostile else ACCENT)
		var x := h
		var bw := W - x - 8
		draw_string(tf, Vector2(x, 20), title, HORIZONTAL_ALIGNMENT_LEFT, bw - 60, 15, title_col)
		draw_string(font, Vector2(x, 20), sub, HORIZONTAL_ALIGNMENT_RIGHT, bw, 12, MUTED)
		var y := 27.0
		for i in bars.size():
			var b: Array = bars[i]
			var bh := 16.0 if i == 0 else 10.0
			draw_rect(Rect2(x, y, bw, bh), Color(0, 0, 0, 0.6))
			var col: Color = b[3]
			draw_rect(Rect2(x, y, bw * clampf(float(b[1]), 0.0, 1.0), bh), col.darkened(0.15))
			draw_rect(Rect2(x, y, bw * clampf(float(b[1]), 0.0, 1.0), bh * 0.4), col.lightened(0.15))
			draw_rect(Rect2(x, y, bw, bh), Color(0, 0, 0, 0.9), false, 1.0)
			if i == 0:
				draw_string_outline(font, Vector2(x, y + 12.5), String(b[2]), HORIZONTAL_ALIGNMENT_CENTER, bw, 12, 3, Color(0, 0, 0, 0.9))
				draw_string(font, Vector2(x, y + 12.5), String(b[2]), HORIZONTAL_ALIGNMENT_CENTER, bw, 12, TEXT)
			y += bh + 3.0
		# Badges under the frame, like buffs.
		var bx := 0.0
		for g in badges:
			var tw := font.get_string_size(String(g), HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 12
			draw_rect(Rect2(bx, h + 4, tw, 18), INK)
			draw_rect(Rect2(bx, h + 4, tw, 18), ACCENT, false, 1.0)
			draw_string(font, Vector2(bx + 6, h + 17), String(g), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ACCENT)
			bx += tw + 4

## One square on the action bar: an item from the bag, or an ability.
class Slot extends Control:
	signal pressed
	signal hovered(on: bool)
	const SIDE := 46.0
	var key := ""
	var title := ""
	var item := ""         # an item's name: its picture (Icons)
	var icon := ""         # a spell's or a button's picture (a file of res://ui/items)
	var sub := ""
	var count := 0
	var color := Color(0, 0, 0, 0)
	var glyph := false     # an ability: a word, not an item
	var cool := 0.0        # a spell's cooldown still to run, 0..1 (drawn as a shade falling away)
	var dim := false       # a spell that cannot be paid for now
	var active := false
	var _hover := false

	func _init() -> void:
		custom_minimum_size = Vector2(SIDE, SIDE)
		mouse_filter = Control.MOUSE_FILTER_STOP
		texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		mouse_entered.connect(_set_hover.bind(true))
		mouse_exited.connect(_set_hover.bind(false))

	func _set_hover(on: bool) -> void:
		_hover = on
		hovered.emit(on)
		queue_redraw()

	func _gui_input(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT:
			pressed.emit()
			accept_event()

	func _draw() -> void:
		var font := get_theme_default_font()
		var r := Rect2(Vector2.ZERO, size)
		draw_rect(r, INK)
		var empty := title == ""
		var pictured := false
		if not empty and not glyph:
			# The item's picture in its own colour, on a slot washed with that colour (lighter at the top).
			var inner := r.grow(-2)
			draw_rect(inner, color.darkened(0.78))
			draw_rect(Rect2(inner.position, Vector2(inner.size.x, inner.size.y * 0.5)), Color(color.darkened(0.6), 0.55))
			pictured = Icons.draw(self, r.grow(-6), item, color)
		if glyph:
			# A spell in its effect's colour, a button in the HUD's own; the name only where there is no picture.
			var ink := ACCENT if active else (color.lightened(0.25) if color.a > 0.0 else TEXT)
			var room := r.grow(-7) if sub == "" else Rect2(9, 5, size.x - 18, size.y - 18)
			if not Icons.draw_tex(self, room, Icons.tex(icon), ink):
				var ty := size.y * 0.5 + (8.0 if sub == "" else 4.0)
				draw_string_outline(font, Vector2(0, ty), title, HORIZONTAL_ALIGNMENT_CENTER, size.x, 11, 3, Color(0, 0, 0, 0.9))
				draw_string(font, Vector2(0, ty), title, HORIZONTAL_ALIGNMENT_CENTER, size.x, 11, ACCENT if active else TEXT)
			if sub != "":
				draw_string_outline(font, Vector2(0, size.y - 5), sub, HORIZONTAL_ALIGNMENT_CENTER, size.x, 10, 3, Color(0, 0, 0, 0.9))
				draw_string(font, Vector2(0, size.y - 5), sub, HORIZONTAL_ALIGNMENT_CENTER, size.x, 10, MUTED)
		elif not empty:
			if not pictured:
				var short := title if title.length() <= 7 else title.substr(0, 6) + "."
				draw_string_outline(font, Vector2(0, size.y * 0.5 + 6), short, HORIZONTAL_ALIGNMENT_CENTER, size.x, 11, 3, Color(0, 0, 0, 0.95))
				draw_string(font, Vector2(0, size.y * 0.5 + 6), short, HORIZONTAL_ALIGNMENT_CENTER, size.x, 11, TEXT)
			if count > 1:
				draw_string_outline(font, Vector2(0, size.y - 4), str(count), HORIZONTAL_ALIGNMENT_RIGHT, size.x - 4, 12, 3, Color(0, 0, 0, 0.95))
				draw_string(font, Vector2(0, size.y - 4), str(count), HORIZONTAL_ALIGNMENT_RIGHT, size.x - 4, 12, Color.WHITE)
		if glyph and color.a > 0.0:
			draw_rect(Rect2(3, size.y - 6, size.x - 6, 3), color.darkened(0.55) if dim else color)
		if dim:
			draw_rect(r, Color(0, 0, 0, 0.45))
		if cool > 0.0:
			draw_rect(Rect2(0, 0, size.x, size.y * cool), Color(0, 0, 0, 0.55))
		draw_string_outline(font, Vector2(4, 12), key, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, 3, Color(0, 0, 0, 0.9))
		draw_string(font, Vector2(4, 12), key, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(1, 1, 1, 0.75))
		var edge := ACCENT if active else (Color(1, 1, 1, 0.45) if _hover else Color(1, 1, 1, 0.16))
		if not glyph and not empty and not _hover:
			edge = Icons.edge(item, edge)      # a rare thing shows it at its edge
		draw_rect(r, edge, false, 2.0 if active else 1.0)

## The minimap: a round window on the world map, north up, you in the middle pointing the way you are going.
## The mouse wheel over it zooms.
## Where the tracked quest wants us, over the 3D view: a ring with the distance where the goal is on screen, an
## arrow at the edge pointing the way when it is off screen or behind us.
class GoalMark extends Control:
	var on := false
	var at := Vector2.ZERO     # the goal's place on screen (meaningless when behind)
	var behind := false
	var text := ""

	func show_goal(p_on: bool, p_at := Vector2.ZERO, p_behind := false, p_text := "") -> void:
		if p_on == on and p_at.distance_to(at) < 0.5 and p_behind == behind and p_text == text:
			return
		on = p_on
		at = p_at
		behind = p_behind
		text = p_text
		queue_redraw()

	func _draw() -> void:
		if not on:
			return
		var area := get_viewport_rect().size
		var mid := area / 2.0
		var margin := 48.0
		var inside := Rect2(Vector2(margin, margin), area - Vector2(margin, margin) * 2.0)
		var col := Color("ffe08a")
		var font := get_theme_default_font()
		if not behind and inside.has_point(at):
			draw_circle(at, 9.5, Color(0, 0, 0, 0.6))
			draw_arc(at, 8.0, 0.0, TAU, 24, col, 2.0, true)
			draw_circle(at, 2.5, col)
			var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			draw_string_outline(font, at + Vector2(-w / 2.0, 26), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, Color(0, 0, 0, 0.9))
			draw_string(font, at + Vector2(-w / 2.0, 26), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)
			return
		# Off screen: from the middle towards it (away from it when behind us), pinned to the edge.
		var d := (at - mid) * (-1.0 if behind else 1.0)
		if d.length() < 0.001:
			d = Vector2(0, 1)
		d = d.normalized()
		var k := minf(absf((inside.size.x / 2.0) / d.x) if absf(d.x) > 0.001 else INF, absf((inside.size.y / 2.0) / d.y) if absf(d.y) > 0.001 else INF)
		var p := mid + d * k
		var side := Vector2(-d.y, d.x)
		var tri := PackedVector2Array([p + d * 14.0, p - d * 6.0 + side * 10.0, p - d * 6.0 - side * 10.0])
		draw_colored_polygon(tri, col)
		tri.append(tri[0])
		draw_polyline(tri, Color(0, 0, 0, 0.85), 1.5)
		var w2 := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		var tp := p - d * 26.0 + Vector2(-w2 / 2.0, 5)
		draw_string_outline(font, tp, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, 4, Color(0, 0, 0, 0.9))
		draw_string(font, tp, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)

class Minimap extends Control:
	const SIDE := 180.0
	var tex: ImageTexture
	var world := 1024.0
	var me := Vector2.ZERO
	var facing := 0.0
	var others: Array = []
	var dungeons: Array = [] # [[Vector2, name, ...], ...]: marked, and pinned to the rim when out of view
	var goals: Array = []    # [[Vector2, title, r], ...]: where our quests want us, the same way
	var span := 500.0       # world units from the middle to the rim (past explored.gd SIGHT, so the fog shows)
	var local_tex: ImageTexture
	var local_area := Rect2()  # the world square local_tex shows
	var fog: ImageTexture      # explored.gd's fog of war over the whole world, laid over the picture
	var explored: RefCounted   # the same, to leave dungeons not yet found off

	func _init() -> void:
		custom_minimum_size = Vector2(SIDE, SIDE)
		mouse_filter = Control.MOUSE_FILTER_STOP
		tooltip_text = "Minimap: scroll to zoom, M for the world map"
		texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR # the fog's cells blend into a soft edge

	func _gui_input(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed:
			if ev.button_index == MOUSE_BUTTON_WHEEL_UP:
				span = maxf(span / 1.25, 40.0)
			elif ev.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				span = minf(span * 1.25, maxf(world / 2.0, 200.0))
			else:
				return
			accept_event()
			queue_redraw()

	func _draw() -> void:
		var c := Vector2(SIDE, SIDE) / 2.0
		var rad := SIDE / 2.0 - 4.0
		var pts := PackedVector2Array()
		var uvs := PackedVector2Array()
		# The close-up picture when the whole view is inside it, else the map of the world.
		var close := local_tex != null and local_area.encloses(Rect2(me - Vector2(span, span), Vector2(span, span) * 2.0))
		for i in 64:
			var a := TAU * i / 64.0
			var d := Vector2(cos(a), sin(a))
			pts.append(c + d * rad)
			uvs.append((me + d * span - local_area.position) / local_area.size if close else (me + d * span) / world)
		draw_circle(c, rad + 4.0, Color(0.03, 0.03, 0.03, 0.9))
		if close:
			draw_colored_polygon(pts, Color(1, 1, 1), uvs, local_tex)
		elif tex:
			draw_colored_polygon(pts, Color(1, 1, 1), uvs, tex)
		else:
			draw_colored_polygon(pts, Color(0.2, 0.25, 0.18))
		if fog:
			var fuv := PackedVector2Array()
			for i in 64:
				var a := TAU * i / 64.0
				fuv.append((me + Vector2(cos(a), sin(a)) * span) / world)
			draw_colored_polygon(pts, Color(1, 1, 1), fuv, fog)
		var k := rad / span
		for p in others:
			var o: Vector2 = (p - me) * k
			if o.length() < rad - 3.0:
				draw_circle(c + o, 3.0, Color(0, 0, 0, 0.8))
				draw_circle(c + o, 2.2, ACCENT)
		for d in dungeons:
			if explored != null and explored.seen(d[0]) <= 0.25:
				continue
			var o: Vector2 = (d[0] - me) * k
			if o.length() > rad - 8.0:
				o = o.normalized() * (rad - 8.0)
			preload("res://scripts/map.gd").draw_dungeon(self, c + o, 5.5)
		for g in goals:
			var o: Vector2 = (g[0] - me) * k
			if o.length() > rad - 8.0:
				o = o.normalized() * (rad - 8.0)
			preload("res://scripts/map.gd").draw_goal(self, c + o, 5.0)
		var fwd := Vector2(-sin(facing), -cos(facing))
		var right := Vector2(fwd.y, -fwd.x)
		# You are always the middle here, so a small quiet arrow will do (the world map makes more of you).
		var arrow := PackedVector2Array([c + fwd * 7.5, c - fwd * 4.5 + right * 4.5, c - fwd * 2.0, c - fwd * 4.5 - right * 4.5])
		draw_colored_polygon(arrow, Color("f3ead2"))
		arrow.append(arrow[0])
		draw_polyline(arrow, Color(0, 0, 0, 0.75), 1.0)
		draw_arc(c, rad + 1.0, 0.0, TAU, 72, Color("2a2218"), 5.0, true)
		draw_arc(c, rad + 3.5, 0.0, TAU, 72, EDGE, 1.5, true)
		draw_arc(c, rad - 1.5, 0.0, TAU, 72, Color(0, 0, 0, 0.6), 1.0, true)
		var font := get_theme_default_font()
		draw_circle(c + Vector2(0, -rad - 1.0), 9.0, Color("2a2218"))
		draw_arc(c + Vector2(0, -rad - 1.0), 9.0, 0.0, TAU, 24, EDGE, 1.0, true)
		draw_string(font, c + Vector2(-9, -rad + 3.5), "N", HORIZONTAL_ALIGNMENT_CENTER, 18, 12, ACCENT)
