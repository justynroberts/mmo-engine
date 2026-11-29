extends CanvasLayer
## A new character's first hour: a page that says where they are and what there is to do, then a walk through the
## first things a player does, each ticked off as it is done (not read): walk, take work from someone with a gold
## "!", do it and hand it in, look in the bag, pick a target, strike a beast, cast, catch a breath. While a step
## sends the player somewhere (to the nearest "!", to their quest's goal) an arrow in the panel points the way and
## says how far. Where they got to is kept on this machine (user://tutorial.cfg), so leaving half way picks up where
## it stopped; it can be skipped, and asked for again with /walkthrough. main.gd tells it what the player has done
## (`did`) and where the arrow should point (`point`).

const HUD := preload("res://scripts/hud.gd")
const SAVED := "user://tutorial.cfg"
## Each step: what `did` it, its heading, what to do, and what the arrow points at ("giver": the nearest "!",
## "goal": where the quest in hand sends us, "": nothing). The last has nothing to do and closes itself.
const STEPS := [
	{"did": "walk", "title": "Find your feet", "points": "",
		"text": "Walk with W and S (or the arrow keys); Q and E turn. Space jumps, and the mouse wheel brings the view nearer or further."},
	{"did": "quest", "title": "Find work", "points": "giver",
		"text": "Someone with a gold ! over their head has work for you; the arrow here points to the nearest. Walk up close, press F, and take what they offer."},
	{"did": "handin", "title": "Do the work", "points": "goal",
		"text": "Your quest is listed on the right, and the arrow now points where it sends you. When it is done a gold ? stands over whoever wants to hear of it: walk up and press F."},
	{"did": "bag", "title": "Your bag", "points": "",
		"text": "Press I for your bag. Its first eight places are the number keys: press one to eat bread when you are hurt, or to put on gear you have been given."},
	{"did": "target", "title": "Pick a target", "points": "",
		"text": "Click someone, or press Tab for whoever is nearest. Their name and health show at the top. A name in grey will leave you be; one in red is more than you can handle yet."},
	{"did": "strike", "title": "Strike", "points": "",
		"text": "A strikes your target. Hunt the beasts out past the walls, not the townsfolk: the town and its watch take that badly."},
	{"did": "cast", "title": "Cast a spell", "points": "",
		"text": "Your spells are on the bar above the others, on R, T, Y and the rest. Hover one to read it, then try it on your target."},
	{"did": "rest", "title": "Catch your breath", "points": "",
		"text": "Out of a fight your health comes back by itself, twice as fast sitting: press Enter, type /sit and press Enter again. Stand by walking."},
	{"did": "", "title": "The rest", "points": "",
		"text": "M is the map, F3 your quests, F2 your spells, F1 every key. If you fall you rise in the nearest safe town, and the screen says what did it. The Seed Trader will teach you to farm. Ádh mór ort!"},
]
const INTRO := [
	"You have come to Áth Cliath with a sword, a wool tunic, a little silver and a handful of seed. Nobody here knows your name yet.",
	"There is work for those who ask: the watch, the traders and the craftsfolk pay for errands, the Seed Trader will show you how to till a plot of your own, and past the walls there are beasts to hunt, raiders to drive off and old places best not entered alone.",
	"The next few minutes walk you through the first of it. You can skip that, and ask for it again by typing /walkthrough.",
]

var panel := PanelContainer.new()
var _title := Label.new()
var _text := Label.new()
var _count := Label.new()
var _way := HBoxContainer.new()   # the arrow and what it points at
var _arrow := Arrow.new()
var _where := Label.new()
var _intro := Control.new()
var step := -1                 # -1 when not running
var _last_for := 0.0           # time on the last step (it closes itself)
var _reading := false          # the opening page is up
var _keep := true              # whether where we got to is written down (not for a picture)

static func done() -> bool:
	var cfg := ConfigFile.new()
	cfg.load(SAVED)
	return bool(cfg.get_value("tutorial", "done", false))

func _box() -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = Color(0.04, 0.045, 0.05, 0.92)
	b.border_color = HUD.ACCENT
	b.set_border_width_all(1)
	b.set_corner_radius_all(3)
	b.set_content_margin_all(14)
	return b

func _ready() -> void:
	layer = 5
	HUD.use_fonts()
	panel.visible = false
	panel.add_theme_stylebox_override("panel", _box())
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	panel.offset_top = 96
	panel.offset_left = -270
	panel.offset_right = 270
	panel.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	panel.add_child(v)
	var head := HBoxContainer.new()
	_title.add_theme_font_override("font", HUD.TITLE)
	_title.add_theme_font_size_override("font_size", 20)
	_title.add_theme_color_override("font_color", HUD.ACCENT)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)
	_count.add_theme_font_size_override("font_size", 12)
	_count.add_theme_color_override("font_color", HUD.MUTED)
	head.add_child(_count)
	var skip := Button.new()
	skip.text = "Skip"
	skip.focus_mode = Control.FOCUS_NONE
	skip.flat = true
	skip.add_theme_font_size_override("font_size", 12)
	skip.pressed.connect(finish)
	head.add_child(skip)
	v.add_child(head)
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.custom_minimum_size = Vector2(510, 0)
	_text.add_theme_color_override("font_color", HUD.TEXT)
	v.add_child(_text)
	_way.add_theme_constant_override("separation", 8)
	_way.visible = false
	_way.add_child(_arrow)
	_where.add_theme_color_override("font_color", HUD.ACCENT)
	_where.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_way.add_child(_where)
	v.add_child(_way)
	_build_intro()

## The opening page: the world dimmed, and a few lines on where we are and what there is to do.
func _build_intro() -> void:
	_intro.set_anchors_preset(Control.PRESET_FULL_RECT)
	_intro.visible = false
	add_child(_intro)
	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	_intro.add_child(dim)
	var page := PanelContainer.new()
	page.add_theme_stylebox_override("panel", _box())
	page.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	page.offset_left = -300
	page.offset_right = 300
	page.grow_vertical = Control.GROW_DIRECTION_BOTH
	_intro.add_child(page)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	page.add_child(v)
	var t := Label.new()
	t.text = "Hibernia"
	t.add_theme_font_override("font", HUD.TITLE)
	t.add_theme_font_size_override("font_size", 34)
	t.add_theme_color_override("font_color", HUD.ACCENT)
	v.add_child(t)
	for line in INTRO:
		var l := Label.new()
		l.text = line
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size = Vector2(570, 0)
		l.add_theme_color_override("font_color", HUD.TEXT)
		v.add_child(l)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	v.add_child(row)
	var go := Button.new()
	go.text = "Begin"
	go.focus_mode = Control.FOCUS_NONE
	go.custom_minimum_size = Vector2(160, 36)
	go.pressed.connect(_begin)
	row.add_child(go)
	var no := Button.new()
	no.text = "Skip the walk through"
	no.focus_mode = Control.FOCUS_NONE
	no.flat = true
	no.pressed.connect(finish)
	row.add_child(no)
	var hint := Label.new()
	hint.text = "Enter begins"
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", HUD.MUTED)
	hint.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(hint)

## Begin: the opening page for someone who has not seen it, else straight on from the step they had reached.
## `again` (asked for with /walkthrough) starts from the top whatever was done before.
func start(again := false) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVED)
	var at := 0 if again else clampi(int(cfg.get_value("tutorial", "step", 0)), 0, STEPS.size() - 1)
	step = at
	if at == 0:
		_reading = true
		_intro.visible = true
		_intro.modulate.a = 0.0
		create_tween().tween_property(_intro, "modulate:a", 1.0, 0.4)
		return
	_show()

## For a picture (--tutorial N with --shot): the opening page (0) or step N as it stands, nothing kept.
func preview(n: int) -> void:
	_keep = false
	if n <= 0:
		start(true)
	else:
		step = clampi(n - 1, 0, STEPS.size() - 1)
		_show()

func _begin() -> void:
	_reading = false
	_intro.visible = false
	_show()

func running() -> bool:
	return step >= 0

## Whether the opening page is up (the player is reading, not playing: nothing they do counts yet).
func reading() -> bool:
	return _reading

## What the arrow of the step in hand points at: "giver", "goal" or "".
func points() -> String:
	return String(STEPS[step]["points"]) if step >= 0 and not _reading else ""

## Where that is: its name, how far, and the way to it as an angle on the screen (0 straight ahead, clockwise).
## An empty name hides the arrow (nothing to point at just now).
func point(what: String, metres: float, angle: float) -> void:
	_way.visible = what != ""
	if what == "":
		return
	_arrow.set_angle(angle)
	var far := "%d m" % int(round(metres)) if metres < 1000.0 else "%.1f km" % (metres / 1000.0)
	var text := "%s, %s" % [what, far]
	if _where.text != text:
		_where.text = text

func _show() -> void:
	_title.text = STEPS[step]["title"]
	_text.text = STEPS[step]["text"]
	_count.text = "%d of %d  " % [step + 1, STEPS.size()]
	_way.visible = false
	panel.visible = true
	panel.modulate.a = 0.0
	create_tween().tween_property(panel, "modulate:a", 1.0, 0.3)
	if _keep:
		var cfg := ConfigFile.new()
		cfg.load(SAVED)
		cfg.set_value("tutorial", "step", step)
		cfg.save(SAVED)

## The player did something: if it is what the step in hand asks, on to the next.
func did(what: String) -> void:
	if step < 0 or _reading or step >= STEPS.size() - 1:
		return
	if what == String(STEPS[step]["did"]):
		step += 1
		_last_for = 0.0
		_show()

func _process(delta: float) -> void:
	if step == STEPS.size() - 1 and not _reading:
		_last_for += delta
		if _last_for > 20.0:
			finish()

func _unhandled_key_input(event: InputEvent) -> void:
	if _reading and event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
		_begin()
		get_viewport().set_input_as_handled()

func finish() -> void:
	step = -1
	_reading = false
	_intro.visible = false
	panel.visible = false
	if _keep:
		var cfg := ConfigFile.new()
		cfg.set_value("tutorial", "done", true)
		cfg.save(SAVED)

## The arrow: a small head that turns to the way to go, as seen on the screen (up is straight ahead).
class Arrow extends Control:
	var angle := 0.0

	func _init() -> void:
		custom_minimum_size = Vector2(22, 22)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func set_angle(a: float) -> void:
		if absf(angle_difference(a, angle)) > 0.02:
			angle = a
			queue_redraw()

	func _draw() -> void:
		var c := size / 2.0
		var pts := PackedVector2Array([Vector2(0, -9), Vector2(6.5, 7), Vector2(0, 3.5), Vector2(-6.5, 7)])
		for i in pts.size():
			pts[i] = c + pts[i].rotated(angle)
		draw_colored_polygon(pts, HUD.ACCENT)
