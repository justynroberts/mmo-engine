extends RefCounted
## Items' pictures: which of res://ui/items (scripts/make_item_icons.py, white on clear) an item gets, and the picture
## tinted with the item's own colour. The game file's `icon` where it names one; else from the words of its title, so
## a new item gets one with nothing done here as long as its title says what it is ("... Sword", "... Draught"); else
## by what it does (a weapon, armour, a trinket, a potion, a mount), else a bag.

## The rules, from res://ui/items/rules.json (the console's ui/src/itemIcons.ts reads the same file, copied by
## scripts/make_item_icons.py): "named", by item name, where the title's words would pick wrongly or say nothing; and
## "words", [a word of the title (or its plural), the picture], the first that matches wins, so what a thing is comes
## before what it is made of ("Iron Sword" is a sword, "Iron Bar" a bar).
const RULES := "res://ui/items/rules.json"
static var _named := {}
static var _words := []
static var _loaded := false

static func _rules() -> void:
	if _loaded:
		return
	_loaded = true
	var got = JSON.parse_string(FileAccess.get_file_as_string(RULES))
	if not (got is Dictionary):
		push_error("icons: %s is missing or not JSON" % RULES)
		return
	if got.get("named") is Dictionary:
		_named = got["named"]
	if got.get("words") is Array:
		_words = got["words"]

## The colour of each rarity above common: a slot's edge.
const RARITY := {"uncommon": Color("5fbf5a"), "rare": Color("4f9bea"), "epic": Color("b072e8"), "legendary": Color("f0a030")}

static var _stems := {}     # item name -> picture
static var _rare := {}      # item name -> its rarity's colour
static var _tex := {}       # picture -> Texture2D (null where the file is missing)

## From /play/info "items", once they are known.
static func setup(items: Array) -> void:
	_stems.clear()
	_rare.clear()
	for it in items:
		if it is Dictionary and it.has("name"):
			_stems[String(it["name"])] = _pick(it)
			if RARITY.has(String(it.get("rarity", ""))):
				_rare[String(it["name"])] = RARITY[String(it["rarity"])]

## The colour of an item's rarity, or `plain` for a common one.
static func edge(item: String, plain: Color) -> Color:
	return _rare.get(item, plain)

static func _pick(it: Dictionary) -> String:
	_rules()
	var name := String(it["name"])
	# The game file's own choice, where there is such a picture.
	var asked := String(it.get("icon", ""))
	if asked.is_valid_filename() and ResourceLoader.exists("res://ui/items/%s.png" % asked):
		return asked
	if _named.has(name):
		return String(_named[name])
	var words := []
	for w in String(it.get("title", name)).to_lower().replace("-", " ").replace(",", " ").split(" ", false):
		w = w.trim_suffix("'s")
		words.append(w)
		if w.ends_with("ies"):
			words.append(w.trim_suffix("ies") + "y")
		elif w.ends_with("s"):
			words.append(w.trim_suffix("s"))
	for rule in _words:
		if rule is Array and rule.size() == 2 and String(rule[0]) in words:
			return String(rule[1])
	if it.get("equip") is Dictionary:
		return ["sword", "tunic", "ring"][clampi(int(it["equip"].get("slot", 0)), 0, 2)]
	if it.get("potion") is Dictionary:
		return "potion"
	if it.has("mount"):
		return "horse"
	return "bag"

## The picture of an item (by name), null for no item.
static func of(item: String) -> Texture2D:
	return null if item == "" else tex(String(_stems.get(item, "bag")))

## A spell's picture, from /play/info's action: what it does first (floating, running faster), else its effect, with
## the wide one of that effect for a spell over an area.
static func spell(a: Dictionary) -> String:
	if a.has("lift"):
		return "fx_lift"
	if "faster" in String(a.get("desc", "")):
		return "fx_speed"
	var fx := String(a.get("fx", ""))
	if fx == "":
		return "act_attack"
	if a.has("area") and ResourceLoader.exists("res://ui/items/fx_%s_area.png" % fx):
		return "fx_%s_area" % fx
	return "fx_" + fx

## A picture by its file's name, null where there is none.
static func tex(stem: String) -> Texture2D:
	if stem == "":
		return null
	if not _tex.has(stem):
		var t: Texture2D = null
		var path := "res://ui/items/%s.png" % stem
		if ResourceLoader.exists(path):
			var img := (load(path) as Texture2D).get_image()
			if img.is_compressed():
				img.decompress()
			img.generate_mipmaps()      # drawn at a third of its size: without them it sparkles
			t = ImageTexture.create_from_image(img)
		_tex[stem] = t
	return _tex[stem]

## An item's colour made bright enough to read as a picture on a dark slot (charcoal is still grey, not gone).
static func tint(c: Color) -> Color:
	var out := Color.from_hsv(c.h, minf(c.s, 0.8), maxf(c.v, 0.66), 1.0)
	return out.lightened(0.12)

## Draw it into `r` of `on`: a soft shadow, then the picture in the item's colour.
static func draw(on: CanvasItem, r: Rect2, item: String, colour: Color) -> bool:
	return draw_tex(on, r, of(item), tint(colour))

static func draw_tex(on: CanvasItem, r: Rect2, t: Texture2D, colour: Color) -> bool:
	if t == null:
		return false
	on.draw_texture_rect(t, Rect2(r.position + Vector2(1.0, 2.0), r.size), false, Color(0, 0, 0, 0.7))
	on.draw_texture_rect(t, r, false, colour)
	return true

## The picture as a control of `px` a side, for rows of goods.
static func rect(item: String, colour: Color, px: float) -> TextureRect:
	var tr := TextureRect.new()
	tr.texture = of(item)
	tr.modulate = tint(colour)
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tr.custom_minimum_size = Vector2(px, px)
	tr.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return tr
