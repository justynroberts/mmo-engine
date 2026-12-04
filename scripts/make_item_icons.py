#!/usr/bin/env python3
"""Item, spell and button pictures for the Godot client, from the game-icons.net set (CC BY 3.0, a few CC0).

    git clone --depth 1 https://github.com/game-icons/icons.git SRC
    scripts/make_item_icons.py SRC

Writes godot/ui/items/<stem>.png (white on clear, 128 px: the client tints each with its item's colour) and
CREDITS.md beside them, and the same pictures to ui/public/items/ for the console and the browser client. Which item
gets which picture is godot/ui/items/rules.json (edited by hand; godot/scripts/icons.gd reads it), copied here with
the list of pictures into ui/src/itemIcons.json for ui/src/itemIcons.ts: run this after changing the rules too.
Needs rsvg-convert.
"""
import json, shutil, subprocess, sys
from pathlib import Path

ICONS = {
    "sword": "lorc/broadsword", "sword_old": "delapouite/ancient-sword", "sword_great": "delapouite/two-handed-sword",
    "sword_shining": "lorc/winged-sword", "sword_rune": "lorc/rune-sword",
    "axe": "lorc/battle-axe", "hatchet": "lorc/wood-axe", "axe_war": "delapouite/war-axe", "axe_great": "delapouite/sharp-axe",
    "staff": "lorc/wizard-staff", "staff_crescent": "delapouite/crescent-staff",
    "wand": "lorc/crystal-wand", "wand_fairy": "lorc/fairy-wand",
    "knife": "lorc/bowie-knife", "knife_bone": "lorc/bone-knife", "dagger": "lorc/plain-dagger", "fang": "lorc/sacrificial-dagger",
    "crossbow": "carl-olsen/crossbow",
    "tunic": "lucasms/shirt", "jerkin": "delapouite/leather-armor", "mail": "lorc/mail-shirt", "fur": "delapouite/fur-shirt",
    "scale_mail": "lorc/scale-mail", "hauberk": "willdabeast/chain-mail", "cloak": "lucasms/cloak", "helm": "delapouite/viking-helmet",
    "ring": "delapouite/ring", "brooch": "delapouite/triquetra", "torc": "cathelineau/torc", "stone": "lorc/rune-stone",
    "charm": "lorc/charm", "raven": "lorc/raven", "necklace": "delapouite/primitive-necklace", "crystal": "lorc/floating-crystal",
    "armring": "delapouite/bracer",
    "bread": "delapouite/bread", "mead": "delapouite/beer-horn", "ale": "lorc/beer-stein",
    "potion": "lorc/standing-potion", "potion_round": "caro-asercion/round-potion", "potion_health": "delapouite/health-potion",
    "potion_magic": "delapouite/magic-potion",
    "coin": "delapouite/two-coins", "coin_gold": "lorc/crown-coin", "pelt": "delapouite/animal-hide", "horse": "lorc/horse-head",
    "seed": "delapouite/plant-seed", "wheat": "lorc/wheat", "oats": "lorc/oat", "carrot": "delapouite/carrot",
    "cabbage": "delapouite/cabbage", "bowl": "caro-asercion/bowl-of-rice", "stew": "lorc/cauldron", "dye": "delapouite/powder-bag",
    "stool": "delapouite/bar-stool", "table": "delapouite/table", "chest": "delapouite/chest", "barrel": "delapouite/barrel",
    "candles": "delapouite/candles", "banner": "delapouite/vertical-banner", "keg": "delapouite/cellar-barrels",
    "ore": "faithtoken/ore", "bar": "lorc/metal-bar", "coal": "delapouite/coal-pile", "timber": "delapouite/log",
    "branch": "lorc/tree-branch", "wool": "delapouite/wool", "scale": "lorc/metal-scales", "bone": "lorc/broken-bone",
    "feather": "lorc/feather", "horn": "lorc/bull-horns", "silk": "lorc/spider-web", "herbs": "delapouite/herbs-bundle",
    "heart": "lorc/heart-organ", "crown": "lorc/crown", "tooth": "lorc/saber-tooth",
    "meat": "lorc/meat", "roast": "delapouite/steak", "fish": "various-artists/salmon", "cheese": "lorc/cheese-wedge",
    "butter": "delapouite/butter", "milk": "delapouite/jug", "egg": "sbed/big-egg", "honey": "lorc/honeypot",
    "berries": "delapouite/raspberry", "nuts": "lorc/acorn", "cake": "lorc/cake-slice",
    "bag": "lorc/knapsack", "bricks": "delapouite/brick-pile", "planks": "delapouite/planks", "torch": "delapouite/primitive-torch",
    "key": "lorc/key", "scroll": "lorc/scroll-unfurled", "book": "lorc/book-cover", "shield": "willdabeast/round-shield",
    "bow": "lorc/high-shot", "boots": "lorc/boots", "gloves": "delapouite/gauntlet", "hammer": "lorc/flat-hammer", "pick": "delapouite/war-pick",
    # Spells by their effect, and the bars' own buttons.
    "fx_fire": "lorc/fireball", "fx_frost": "lorc/ice-bolt", "fx_shock": "lorc/lightning-arc", "fx_shock_area": "lorc/lightning-storm",
    "fx_shadow": "lorc/cursed-star", "fx_blood": "skoll/blood", "fx_poison": "lorc/poison-gas", "fx_mind": "lorc/sleepy",
    "fx_holy": "delapouite/healing", "fx_holy_area": "lorc/sunbeams", "fx_nature": "lorc/sprout", "fx_arcane": "lorc/magic-swirl",
    "fx_speed": "lorc/sprint", "fx_lift": "lorc/feathered-wing",
    "act_attack": "lorc/crossed-swords", "act_jump": "delapouite/jump-across", "act_map": "lorc/treasure-map",
    "act_build": "lorc/hammer-nails", "act_group": "delapouite/meeple-group", "act_social": "delapouite/chat-bubble",
    "gem": "lorc/gems", "apple": "lorc/shiny-apple", "mushroom": "lorc/mushroom",
}
AUTHORS = {"lorc": "Lorc", "delapouite": "Delapouite", "carl-olsen": "Carl Olsen", "lucasms": "Lucas", "willdabeast": "Willdabeast",
           "cathelineau": "Cathelineau", "caro-asercion": "Caro Asercion", "faithtoken": "Faithtoken", "sbed": "Sbed",
           "various-artists": "various artists", "skoll": "Skoll"}

def main() -> None:
    src = Path(sys.argv[1])
    out = Path(__file__).resolve().parent.parent / "godot/ui/items"
    out.mkdir(parents=True, exist_ok=True)
    rows = []
    for stem, path in sorted(ICONS.items()):
        svg = (src / (path + ".svg")).read_text()
        svg = svg.replace('<path d="M0 0h512v512H0z"/>', "")          # the set's black square behind each picture
        assert 'fill="#fff"' in svg, path
        subprocess.run(["rsvg-convert", "-w", "128", "-h", "128", "-o", str(out / f"{stem}.png")], input=svg.encode(), check=True)
        who, name = path.split("/")
        rows.append(f"| `{stem}.png` | {name} | {AUTHORS[who]} |")
    (out / "CREDITS.md").write_text(
        "# Item pictures\n\nFrom [game-icons.net](https://game-icons.net) ([the set](https://github.com/game-icons/icons)), "
        "[CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) (each by the artist named below), recoloured in the client. "
        "Made by `scripts/make_item_icons.py`.\n\n| File | Picture | By |\n|---|---|---|\n" + "\n".join(rows) + "\n")
    # The same for the console and the browser client: the pictures as files Vite serves, the rules beside the code.
    ui = out.parent.parent.parent / "ui"
    web = ui / "public/items"
    web.mkdir(parents=True, exist_ok=True)
    for old in web.glob("*.png"):
        old.unlink()
    for stem in ICONS:
        shutil.copyfile(out / f"{stem}.png", web / f"{stem}.png")
    rules = json.loads((out / "rules.json").read_text())
    used = set(rules["named"].values()) | {stem for _, stem in rules["words"]}
    assert used <= set(ICONS), f"rules.json names pictures that are not made: {sorted(used - set(ICONS))}"
    # Items' pictures first, then the spells' and buttons'.
    stems = sorted(ICONS, key=lambda s: (s.startswith(("fx_", "act_")), s))
    body = json.dumps({"named": rules["named"], "words": rules["words"], "stems": stems}, ensure_ascii=False, separators=(",", ":"))
    (ui / "src/itemIcons.json").write_text(body + "\n")
    print(len(rows), "pictures")

if __name__ == "__main__":
    main()
