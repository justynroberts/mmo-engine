//! worldgen: makes a world file for the mmo-engine server (`server --world FILE`).
//!
//! The file is data, not code: a heightfield with the rivers, lake beds and mountains already cut into it,
//! the water (river courses and lake surfaces), and a list of typed objects. Objects with a footprint
//! (`b`) that are `solid` become the server's walls; everything else is scenery. The server knows nothing
//! about what the objects are, and this tool knows nothing about how they look: a client theme maps each
//! type to models. A different world is a different run of this tool (or a different tool writing the same
//! format); a different look is a different theme. See WORLD.md for the format.
//!
//! Usage: worldgen [--recipe FILE] [--size 2048] [--seed 1] [--out world.json] [--no-city]
//!
//! A recipe (JSON) holds everything a world is made from: the seed and size, how much of each thing to lay out,
//! and hand edits on top of what the seed lays out (see `Params::from_recipe`). The recipe is written into the
//! world file, so a world can be opened, edited and made again. Flags given after `--recipe` override it.

mod coast;
mod fields;
mod roads;

use serde_json::{json, Value};
use std::collections::HashMap;
use std::rc::Rc;

// ------------------------------------------------------------------------------------------------ random and noise

/// SplitMix64: small, fast, and the same everywhere.
struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    fn f(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    fn range(&mut self, a: f32, b: f32) -> f32 {
        a + (b - a) * self.f()
    }
    fn v(&mut self) -> u32 {
        self.next() as u32
    }
}

fn hash(x: i64, y: i64, seed: u64) -> f32 {
    let mut h = (x as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ (y as u64).wrapping_mul(0xC2B2_AE3D_27D4_EB4F) ^ seed.wrapping_mul(0x1656_67B1_9E37_79F9);
    h = (h ^ (h >> 29)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    ((h ^ (h >> 32)) >> 40) as f32 / (1u64 << 24) as f32
}

fn noise(x: f32, y: f32, seed: u64) -> f32 {
    let (ix, iy) = (x.floor(), y.floor());
    let (fx, fy) = (x - ix, y - iy);
    let (ux, uy) = (fx * fx * (3.0 - 2.0 * fx), fy * fy * (3.0 - 2.0 * fy));
    let (i, j) = (ix as i64, iy as i64);
    let (a, b, c, d) = (hash(i, j, seed), hash(i + 1, j, seed), hash(i, j + 1, seed), hash(i + 1, j + 1, seed));
    a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy
}

fn fbm(x: f32, y: f32, seed: u64, octaves: u32) -> f32 {
    let (mut v, mut amp, mut x, mut y) = (0.0, 0.5, x, y);
    for k in 0..octaves {
        v += amp * noise(x, y, seed + k as u64 * 101);
        x *= 2.03;
        y *= 2.03;
        amp *= 0.5;
    }
    v
}

fn smooth(a: f32, b: f32, t: f32) -> f32 {
    let k = ((t - a) / (b - a)).clamp(0.0, 1.0);
    k * k * (3.0 - 2.0 * k)
}

// ------------------------------------------------------------------------------------------------ layout

type Box4 = [f32; 4];

#[derive(Clone)]
struct Solid {
    t: &'static str,
    b: Box4,
    v: u32,
    /// Ground height the thing stands on (filled in once the hills exist).
    base: f32,
    solid: bool,
}

/// Two boxes that overlap only in a band at most `JOIN` across: the ends of two strips of one lake. Both must be
/// strip-sized (at least `STRIP` each way), so a small pool at a big lake's edge is not taken for part of it.
const JOIN: f32 = 30.0;
const STRIP: f32 = 55.0;
fn thin_overlap(a: &Box4, b: &Box4) -> bool {
    let (ox, oy) = (a[2].min(b[2]) - a[0].max(b[0]), a[3].min(b[3]) - a[1].max(b[1]));
    let big = |q: &Box4| (q[2] - q[0]).min(q[3] - q[1]) >= STRIP;
    ox > 0.0 && oy > 0.0 && ox.min(oy) <= JOIN && big(a) && big(b)
}

fn overlaps(a: &Box4, b: &Box4, pad: f32) -> bool {
    a[0] < b[2] + pad && a[2] + pad > b[0] && a[1] < b[3] + pad && a[3] + pad > b[1]
}

struct Layout {
    size: f32,
    things: Vec<Solid>,
    /// The coastline, if the land has one: nothing is laid out at sea or on the beach.
    coast: Option<Rc<coast::Coast>>,
    /// River courses given by the recipe: nothing is laid out across them.
    courses: Vec<Vec<(f32, f32)>>,
}

impl Layout {
    fn free(&self, b: &Box4, pad: f32) -> bool {
        self.clear(b, pad) && self.dry(b)
    }
    /// Inside the world and clear of everything laid out so far (wet or not).
    fn clear(&self, b: &Box4, pad: f32) -> bool {
        b[0] >= 8.0 && b[1] >= 8.0 && b[2] <= self.size - 8.0 && b[3] <= self.size - 8.0 && !self.things.iter().any(|s| overlaps(&s.b, b, pad))
    }
    /// True if a box is well inland and clear of the recipe's rivers.
    fn dry(&self, b: &Box4) -> bool {
        let corners = [(b[0], b[1]), (b[2], b[1]), (b[0], b[3]), (b[2], b[3]), ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0)];
        if let Some(c) = &self.coast {
            if corners.iter().any(|&(x, y)| c.d(x, y) < 12.0) {
                return false;
            }
        }
        let keep = RIVER_HALF + RIVER_LIP + 8.0;
        !self.courses.iter().any(|r| {
            r.windows(2).any(|w| {
                let ((ax, ay), (bx, by)) = (w[0], w[1]);
                // Distance from the segment to the box, closely enough: the box grown by the keep-out, against the segment.
                let n = ((bx - ax).hypot(by - ay) / 4.0).ceil().max(1.0) as i32;
                (0..=n).any(|k| {
                    let t = k as f32 / n as f32;
                    let (x, y) = (ax + (bx - ax) * t, ay + (by - ay) * t);
                    x > b[0] - keep && x < b[2] + keep && y > b[1] - keep && y < b[3] + keep
                })
            })
        })
    }
    fn add(&mut self, t: &'static str, b: Box4, v: u32, solid: bool) {
        self.things.push(Solid { t, b, v, base: 0.0, solid });
    }
    /// Place a random box of the given type somewhere free; false if no room after many tries.
    fn scatter(&mut self, rng: &mut Rng, t: &'static str, w: (f32, f32), d: (f32, f32), pad: f32) -> bool {
        for _ in 0..200 {
            let (bw, bd) = (rng.range(w.0, w.1), rng.range(d.0, d.1));
            let x = rng.range(10.0, self.size - bw - 10.0);
            let y = rng.range(10.0, self.size - bd - 10.0);
            let b = [x, y, x + bw, y + bd];
            if self.free(&b, pad) {
                let v = rng.v();
                self.add(t, b, v, true);
                return true;
            }
        }
        false
    }
}

/// A walled city: curtain wall with towers and four gates, avenues to a central plaza and castle with corner
/// towers, side streets, terraced houses back to back along every street, and an open market square.
/// Returns the plaza's size and the city's streets (each a straight line), which become paved roads.
/// A city's wall: the curtain with its four gates and its towers, round the city's own open ground.
fn city_shell(l: &mut Layout, rng: &mut Rng, cx: f32, cy: f32, side: f32) {
    const WALL: f32 = 3.0;
    const GATE: f32 = 18.0;
    const TOWER: f32 = 9.0;
    let h = side / 2.0;
    let (x0, y0, x1, y1) = (cx - h, cy - h, cx + h, cy + h);
    l.add("city", [x0 - 6.0, y0 - 6.0, x1 + 6.0, y1 + 6.0], rng.v(), false);
    let gx = GATE / 2.0;
    for (ax, ay, bx, by, horiz) in [(x0, y0, x1, y0, true), (x0, y1, x1, y1, true), (x0, y0, x0, y1, false), (x1, y0, x1, y1, false)] {
        let v = rng.v();
        if horiz {
            let m = (ax + bx) / 2.0;
            l.add("wall", [ax, ay - WALL / 2.0, m - gx, ay + WALL / 2.0], v, true);
            l.add("wall", [m + gx, ay - WALL / 2.0, bx, ay + WALL / 2.0], v ^ 1, true);
        } else {
            let m = (ay + by) / 2.0;
            l.add("wall", [ax - WALL / 2.0, ay, ax + WALL / 2.0, m - gx], v, true);
            l.add("wall", [ax - WALL / 2.0, m + gx, ax + WALL / 2.0, by], v ^ 1, true);
        }
    }
    let t = TOWER / 2.0;
    let mut spots = vec![(x0, y0), (x1, y0), (x0, y1), (x1, y1)];
    for s in [-1.0, 1.0] {
        spots.extend([(cx + s * (gx + t), y0), (cx + s * (gx + t), y1), (x0, cy + s * (gx + t)), (x1, cy + s * (gx + t))]);
    }
    let n = ((h - GATE) / 70.0).max(1.0) as i32;
    for k in 1..=n {
        let f = k as f32 / (n + 1) as f32;
        for s in [-1.0, 1.0] {
            let o = s * (gx + f * (h - gx));
            spots.extend([(cx + o, y0), (cx + o, y1), (x0, cy + o), (x1, cy + o)]);
        }
    }
    for (sx, sy) in spots {
        let v = rng.v();
        l.add("tower", [sx - t, sy - t, sx + t, sy + t], v, true);
    }
}

fn city(l: &mut Layout, rng: &mut Rng, cx: f32, cy: f32, side: f32) -> (f32, Vec<[(f32, f32); 2]>) {
    const WALL: f32 = 3.0;
    const TOWER: f32 = 9.0;
    const ROW: f32 = 12.0;
    const STREET: f32 = 10.0;
    const AVENUE: f32 = 16.0;
    const BLOCK: f32 = 46.0;
    let h = side / 2.0;
    let (x0, y0, x1, y1) = (cx - h, cy - h, cx + h, cy + h);
    let _ = (x0, y0, x1, y1);
    city_shell(l, rng, cx, cy, side);
    let t = TOWER / 2.0;
    let plaza = (side * 0.24).max(70.0);
    let v = rng.v();
    l.add("castle", [cx - 18.0, cy - 14.0, cx + 18.0, cy + 14.0], v, true);
    for sx in [-1.0, 1.0] {
        for sy in [-1.0, 1.0] {
            let v = rng.v();
            l.add("tower", [cx + sx * 22.0 - t, cy + sy * 18.0 - t, cx + sx * 22.0 + t, cy + sy * 18.0 + t], v, true);
        }
    }
    l.add("square", [cx - plaza / 2.0, cy - plaza / 2.0, cx + plaza / 2.0, cy + plaza / 2.0], rng.v(), false);
    let inner = h - WALL / 2.0 - 12.0;
    let mut market = false;
    // A street runs round inside the wall, and between every row and column of blocks.
    let ring = h - WALL / 2.0 - 6.0;
    let mut streets = vec![
        [(cx - ring, cy - ring), (cx + ring, cy - ring)],
        [(cx + ring, cy - ring), (cx + ring, cy + ring)],
        [(cx + ring, cy + ring), (cx - ring, cy + ring)],
        [(cx - ring, cy + ring), (cx - ring, cy - ring)],
    ];
    for qx in [-1.0f32, 1.0] {
        for qy in [-1.0f32, 1.0] {
            let (lo_x, hi_x) = if qx < 0.0 { (cx - inner, cx - AVENUE / 2.0) } else { (cx + AVENUE / 2.0, cx + inner) };
            let (lo_y, hi_y) = if qy < 0.0 { (cy - inner, cy - AVENUE / 2.0) } else { (cy + AVENUE / 2.0, cy + inner) };
            let mut x = lo_x + BLOCK + STREET / 2.0;
            while x + STREET / 2.0 + BLOCK <= hi_x {
                streets.push([(x, lo_y - 6.0), (x, hi_y)]);
                x += BLOCK + STREET;
            }
            let mut y = lo_y + 2.0 * ROW + 1.0 + STREET / 2.0;
            while y + STREET / 2.0 + 2.0 * ROW + 1.0 <= hi_y {
                streets.push([(lo_x - 6.0, y), (hi_x, y)]);
                y += 2.0 * ROW + 1.0 + STREET;
            }
            let mut y = lo_y;
            while y + 2.0 * ROW + 1.0 <= hi_y {
                let mut x = lo_x;
                while x + BLOCK <= hi_x {
                    let blk = [x, y, x + BLOCK, y + 2.0 * ROW + 1.0];
                    let near_plaza = ((blk[0] + blk[2]) / 2.0 - cx).abs() < plaza / 2.0 + BLOCK / 2.0 && ((blk[1] + blk[3]) / 2.0 - cy).abs() < plaza / 2.0 + ROW;
                    if !near_plaza {
                        if !market && qx > 0.0 && qy > 0.0 {
                            market = true;
                            l.add("square", blk, rng.v(), false); // the market square
                        } else {
                            // Each row is a terrace: cut along its length into houses that share walls.
                            for (ry0, ry1) in [(blk[1], blk[1] + ROW), (blk[1] + ROW + 1.0, blk[3])] {
                                let parts = (BLOCK / 16.0).ceil() as i32;
                                for k in 0..parts {
                                    let a = blk[0] + BLOCK * k as f32 / parts as f32;
                                    let b = blk[0] + BLOCK * (k + 1) as f32 / parts as f32;
                                    let v = rng.v();
                                    l.add("house", [a, ry0, b, ry1], v, true);
                                }
                            }
                        }
                    }
                    x += BLOCK + STREET;
                }
                y += 2.0 * ROW + 1.0 + STREET;
            }
        }
    }
    (plaza, streets)
}

/// How a district of the districts plan is built up (`fill`): rows of houses back to back between streets.
struct Fill {
    /// A row's depth, a house's width along the street, a block's length before a cross lane.
    depth: (f32, f32),
    width: (f32, f32),
    block: (f32, f32),
    /// Between the backs of two rows, between neighbours (0: a terrace), the street between bands, the cross lane.
    back: f32,
    side: f32,
    street: f32,
    lane: f32,
    /// The share of plots left open, how far a front may stand back, and what an open plot is ("garden", "ruin"
    /// or "" for bare ground).
    gap: f32,
    setback: f32,
    open: &'static str,
    /// Streets and lanes paved (roads), or left as trodden earth.
    paved: bool,
}

/// A street from `a` to `b` (straight, along an axis), left out wherever it would cross one of `keep_out`.
fn push_street(streets: &mut Vec<[(f32, f32); 2]>, a: (f32, f32), b: (f32, f32), keep_out: &[Box4]) {
    let len = (b.0 - a.0).hypot(b.1 - a.1);
    let n = (len / 3.0).ceil().max(1.0) as i32;
    let at = |k: i32| (a.0 + (b.0 - a.0) * k as f32 / n as f32, a.1 + (b.1 - a.1) * k as f32 / n as f32);
    let open = |p: (f32, f32)| !keep_out.iter().any(|r| p.0 > r[0] && p.0 < r[2] && p.1 > r[1] && p.1 < r[3]);
    let mut from: Option<(f32, f32)> = None;
    let mut last = a;
    for k in 0..=n {
        let p = at(k);
        match (open(p), from) {
            (true, None) => from = Some(p),
            (false, Some(f)) => {
                if (last.0 - f.0).hypot(last.1 - f.1) >= 12.0 {
                    streets.push([f, last]);
                }
                from = None;
            }
            _ => {}
        }
        last = p;
    }
    if let Some(f) = from {
        if (last.0 - f.0).hypot(last.1 - f.1) >= 12.0 {
            streets.push([f, last]);
        }
    }
}

/// Build a district up: bands of two rows back to back across `region`, each band cut into blocks by cross lanes
/// that do not line up from one band to the next (so no street runs straight through), each block into houses of
/// their own widths, some standing back, some plots open. `upright` turns it so the rows run north to south.
/// Nothing is put on `keep_out` (squares, great buildings and their grounds).
fn fill(l: &mut Layout, rng: &mut Rng, region: Box4, upright: bool, st: &Fill, keep_out: &[Box4], streets: &mut Vec<[(f32, f32); 2]>) {
    // (u, w): along a row, across the rows.
    let (u0, u1, w0, w1) = if upright { (region[1], region[3], region[0], region[2]) } else { (region[0], region[2], region[1], region[3]) };
    let rect = |ua: f32, ub: f32, wa: f32, wb: f32| -> Box4 { if upright { [wa, ua, wb, ub] } else { [ua, wa, ub, wb] } };
    let pt = |u: f32, w: f32| if upright { (w, u) } else { (u, w) };
    let mut w = w0;
    loop {
        let (d1, d2) = (rng.range(st.depth.0, st.depth.1), rng.range(st.depth.0, st.depth.1));
        let band = d1 + st.back + d2;
        if w + band > w1 {
            break;
        }
        let mut u = u0;
        while u1 - u >= st.width.0 {
            let mut len = rng.range(st.block.0, st.block.1);
            if u + len > u1 || u1 - (u + len) < st.width.0 + st.lane {
                len = u1 - u;
            }
            for (wa, wb, front_low) in [(w, w + d1, true), (w + d1 + st.back, w + band, false)] {
                let mut hu = u;
                while u + len - hu >= st.width.0 {
                    let mut wide = rng.range(st.width.0, st.width.1);
                    if u + len - (hu + wide + st.side) < st.width.0 {
                        wide = u + len - hu;
                    }
                    let open = rng.f() < st.gap;
                    let back = if st.setback > 0.0 { rng.range(0.0, st.setback) } else { 0.0 };
                    let v = rng.v();
                    let plot = rect(hu, hu + wide, wa, wb);
                    if !keep_out.iter().any(|r| overlaps(r, &plot, 3.0)) {
                        if open {
                            if !st.open.is_empty() {
                                l.add(st.open, plot, v, false);
                            }
                        } else {
                            let b = if front_low { rect(hu, hu + wide, wa + back, wb) } else { rect(hu, hu + wide, wa, wb - back) };
                            l.add("house", b, v, true);
                            if st.open == "garden" && st.side >= 4.0 {
                                l.add("garden", rect(hu + wide, hu + wide + st.side, wa, wb), v ^ 0x9E37, false);
                            }
                        }
                    }
                    hu += wide + st.side;
                }
            }
            u += len;
            if u1 - u >= st.width.0 + st.lane {
                if st.paved {
                    push_street(streets, pt(u + st.lane / 2.0, w - st.street / 2.0), pt(u + st.lane / 2.0, w + band + st.street / 2.0), keep_out);
                }
                u += st.lane;
            }
        }
        w += band;
        if st.paved && w + st.street / 2.0 < w1 {
            push_street(streets, pt(u0 - 6.0, w + st.street / 2.0), pt(u1 + 6.0, w + st.street / 2.0), keep_out);
        }
        w += st.street;
    }
}

/// The capital as a city of districts (recipe `city_plan` 2): the same wall, gates, avenues and middle square as
/// `city`, so the land outside and the roads to the gates are as they were, and inside:
/// - the square itself open, a monument in its middle;
/// - the citadel in the north-east corner: its own curtain wall and towers, a gate to the south, the great keep,
///   a hall and a well in its ward;
/// - the upper town round it: big houses standing apart in their gardens, and a park;
/// - the cathedral in its close in the south-east, and the merchants' streets of tall terraces with a guildhall
///   and a fountain square;
/// - the craftsmen's quarter in the south-west round a market square with its hall;
/// - the Liberties in the north-west: small houses crowded on crooked unpaved lanes, a few fallen in, round a
///   bare yard with a gallows.
/// Each district is marked with a `district_*` box and its open places with `plaza`, `park`, `garden`, `close`, `ruin`
/// (none solid: the client dresses them, the server takes no notice). Returns what `city` does.
fn city_districts(l: &mut Layout, rng: &mut Rng, cx: f32, cy: f32, side: f32) -> (f32, Vec<[(f32, f32); 2]>) {
    const WALL: f32 = 3.0;
    const TOWER: f32 = 9.0;
    const AVENUE: f32 = 16.0;
    let h = side / 2.0;
    city_shell(l, rng, cx, cy, side);
    let t = TOWER / 2.0;
    let plaza = (side * 0.24).max(70.0);
    let sq = [cx - plaza / 2.0, cy - plaza / 2.0, cx + plaza / 2.0, cy + plaza / 2.0];
    l.add("square", sq, rng.v(), false);
    l.add("monument", [cx - 4.0, cy - 4.0, cx + 4.0, cy + 4.0], rng.v(), true);
    let inner = h - WALL / 2.0 - 12.0;
    let ring = h - WALL / 2.0 - 6.0;
    let mut streets = vec![
        [(cx - ring, cy - ring), (cx + ring, cy - ring)],
        [(cx + ring, cy - ring), (cx + ring, cy + ring)],
        [(cx + ring, cy + ring), (cx - ring, cy + ring)],
        [(cx - ring, cy + ring), (cx - ring, cy - ring)],
    ];
    let a = AVENUE / 2.0;
    // Lengths below are for a city 600 across; a smaller one is the same plan drawn smaller.
    let k = side / 600.0;
    let at = |dx: f32, dy: f32| (cx + dx * k, cy + dy * k);
    let bx = |x0: f32, y0: f32, x1: f32, y1: f32| -> Box4 { [cx + x0 * k, cy + y0 * k, cx + x1 * k, cy + y1 * k] };
    let around = [sq[0] - 10.0, sq[1] - 10.0, sq[2] + 10.0, sq[3] + 10.0]; // a street round the square
    let (ne, se, sw, nw) = ([cx + a, cy - inner, cx + inner, cy - a], [cx + a, cy + a, cx + inner, cy + inner], [cx - inner, cy + a, cx - a, cy + inner], [cx - inner, cy - inner, cx - a, cy - a]);

    // The citadel.
    let c = bx(112.0, -284.0, 284.0, -128.0);
    l.add("district_citadel", c, rng.v(), false);
    let gate = 7.0;
    let gm = (c[0] + c[2]) / 2.0;
    let w2 = WALL / 2.0;
    for b in [
        [c[0], c[1] - w2, c[2], c[1] + w2],
        [c[0] - w2, c[1], c[0] + w2, c[3]],
        [c[2] - w2, c[1], c[2] + w2, c[3]],
        [c[0], c[3] - w2, gm - gate, c[3] + w2],
        [gm + gate, c[3] - w2, c[2], c[3] + w2],
    ] {
        l.add("wall", b, rng.v(), true);
    }
    for (x, y) in [(c[0], c[1]), (c[2], c[1]), (c[0], c[3]), (c[2], c[3]), (gm - gate - t, c[3]), (gm + gate + t, c[3]), (gm, c[1]), (c[0], (c[1] + c[3]) / 2.0), (c[2], (c[1] + c[3]) / 2.0)] {
        l.add("tower", [x - t, y - t, x + t, y + t], rng.v(), true);
    }
    let (kx, ky) = (gm, c[1] + 58.0 * k);
    l.add("castle", [kx - 34.0 * k, ky - 26.0 * k, kx + 34.0 * k, ky + 26.0 * k], rng.v(), true);
    for (sx, sy) in [(-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0), (1.0, 1.0)] {
        let (x, y) = (kx + sx * 34.0 * k, ky + sy * 26.0 * k);
        l.add("tower", [x - t, y - t, x + t, y + t], rng.v(), true);
    }
    l.add("hall", [c[0] + 14.0, c[3] - 44.0 * k, c[0] + 30.0, c[3] - 12.0], rng.v(), true); // the garrison's hall
    l.add("hall", [c[2] - 30.0, c[3] - 44.0 * k, c[2] - 14.0, c[3] - 12.0], rng.v(), true); // the stables
    l.add("well", [gm - 2.0, c[3] - 30.0 * k - 2.0, gm + 2.0, c[3] - 30.0 * k + 2.0], rng.v(), true);
    push_street(&mut streets, (gm, c[3] - 40.0 * k), (gm, cy - a), &[]);

    // The upper town, with its park.
    l.add("district_noble", ne, rng.v(), false);
    let park = bx(14.0, -284.0, 100.0, -214.0);
    l.add("park", park, rng.v(), false);
    let grand = Fill { depth: (14.0, 17.0), width: (15.0, 21.0), block: (60.0, 90.0), back: 9.0, side: 6.0, street: 11.0, lane: 9.0, gap: 0.08, setback: 3.0, open: "garden", paved: true };
    let keep_ne = [around, [c[0] - 10.0, c[1] - 10.0, c[2] + 10.0, c[3] + 12.0], [park[0] - 4.0, park[1] - 4.0, park[2] + 4.0, park[3] + 6.0]];
    fill(l, rng, ne, false, &grand, &keep_ne, &mut streets);

    // The cathedral in its close, and the merchants' quarter.
    l.add("district_merchant", se, rng.v(), false);
    let close = bx(118.0, 96.0, 262.0, 190.0);
    l.add("close", close, rng.v(), false);
    l.add("district_close", close, rng.v(), false);
    let (mx, my) = ((close[0] + close[2]) / 2.0, (close[1] + close[3]) / 2.0);
    l.add("cathedral", [mx - 40.0 * k, my - 15.0 * k, mx + 40.0 * k, my + 15.0 * k], rng.v(), true);
    let fountain = bx(34.0, 214.0, 84.0, 262.0);
    l.add("plaza", fountain, rng.v(), false);
    let (fx, fy) = ((fountain[0] + fountain[2]) / 2.0, (fountain[1] + fountain[3]) / 2.0);
    l.add("fountain", [fx - 4.0, fy - 4.0, fx + 4.0, fy + 4.0], rng.v(), true);
    let guild = bx(96.0, 222.0, 140.0, 246.0);
    l.add("hall", guild, rng.v(), true);
    let tall = Fill { depth: (12.0, 14.0), width: (8.0, 13.0), block: (44.0, 76.0), back: 2.0, side: 0.0, street: 10.0, lane: 8.0, gap: 0.0, setback: 0.0, open: "", paved: true };
    let keep_se = [around, [close[0] - 9.0, close[1] - 9.0, close[2] + 9.0, close[3] + 9.0], [fountain[0] - 3.0, fountain[1] - 3.0, fountain[2] + 3.0, fountain[3] + 3.0], [guild[0] - 8.0, guild[1] - 8.0, guild[2] + 8.0, guild[3] + 8.0]];
    fill(l, rng, se, false, &tall, &keep_se, &mut streets);

    // The craftsmen's quarter, its rows running the other way, round the market.
    l.add("district_craft", sw, rng.v(), false);
    let market = bx(-236.0, 104.0, -150.0, 176.0);
    l.add("plaza", market, rng.v(), false);
    let (hx, hy) = at(-193.0, 140.0);
    l.add("hall", [hx - 17.0 * k, hy - 11.0 * k, hx + 17.0 * k, hy + 11.0 * k], rng.v(), true); // the market hall
    let craft = Fill { depth: (11.0, 13.0), width: (9.0, 16.0), block: (40.0, 70.0), back: 5.0, side: 0.0, street: 9.0, lane: 7.0, gap: 0.1, setback: 1.5, open: "", paved: true };
    let keep_sw = [around, [market[0] - 3.0, market[1] - 3.0, market[2] + 3.0, market[3] + 3.0]];
    fill(l, rng, sw, true, &craft, &keep_sw, &mut streets);

    // The Liberties.
    l.add("district_slum", nw, rng.v(), false);
    let yard = bx(-226.0, -214.0, -186.0, -178.0);
    l.add("plaza", yard, rng.v(), false);
    let (gx, gy) = ((yard[0] + yard[2]) / 2.0, (yard[1] + yard[3]) / 2.0);
    l.add("gallows", [gx - 2.5, gy - 2.5, gx + 2.5, gy + 2.5], rng.v(), true);
    let poor = Fill { depth: (7.5, 10.0), width: (6.0, 10.0), block: (26.0, 52.0), back: 1.5, side: 0.0, street: 5.5, lane: 4.5, gap: 0.14, setback: 2.2, open: "ruin", paved: false };
    let keep_nw = [around, [yard[0] - 2.0, yard[1] - 2.0, yard[2] + 2.0, yard[3] + 2.0]];
    fill(l, rng, nw, false, &poor, &keep_nw, &mut streets);
    // One paved way through it, from the west avenue up to the yard and on to the north wall's street.
    push_street(&mut streets, (gx, cy - a), (gx, cy - ring), &[]);
    (plaza, streets)
}

/// A village along a high street: houses facing the street on both sides with gaps between, a green where the
/// street widens in the middle, a church tower by the green, and a lane of cottages behind. Returns the street's two
/// ends, where the roads come in.
fn village(l: &mut Layout, rng: &mut Rng) -> Option<[(f32, f32); 2]> {
    for _ in 0..60 {
        let (cx, cy) = (rng.range(140.0, l.size - 140.0), rng.range(140.0, l.size - 140.0));
        let half = rng.range(45.0, 80.0);
        if let Some(ends) = village_at(l, rng, cx, cy, half, false) {
            return Some(ends);
        }
    }
    None
}

/// A village (or, `town`, a market town: a longer street and a manor by the green) with its green at (cx, cy), if
/// there is room; the street ends, as `village` returns them.
fn village_at(l: &mut Layout, rng: &mut Rng, cx: f32, cy: f32, half: f32, town: bool) -> Option<[(f32, f32); 2]> {
    const STREET: f32 = 5.0;
    {
        // Room for it among what is already laid out; each house then finds its own dry ground, so a village can
        // come down to the shore or a river bank.
        let area = [cx - half - 20.0, cy - half - 20.0, cx + half + 20.0, cy + half + 20.0];
        let green = [cx - 20.0, cy - 20.0, cx + 20.0, cy + 20.0];
        if !l.clear(&area, 30.0) || !l.dry(&green) {
            return None;
        }
        // Lay it out as if the street ran east to west, then turn it a quarter for a north-south one.
        let across = rng.f() < 0.5;
        let put = |l: &mut Layout, t: &'static str, x0: f32, y0: f32, x1: f32, y1: f32, v: u32, solid: bool| {
            let (a, b, c, d) = if across { (cx + y0, cy + x0, cx + y1, cy + x1) } else { (cx + x0, cy + y0, cx + x1, cy + y1) };
            l.add(t, [a.min(c), b.min(d), a.max(c), b.max(d)], v, solid);
        };
        let fits = |l: &Layout, x0: f32, y0: f32, x1: f32, y1: f32, pad: f32| {
            let (a, b, c, d) = if across { (cx + y0, cy + x0, cx + y1, cy + x1) } else { (cx + x0, cy + y0, cx + x1, cy + y1) };
            l.free(&[a.min(c), b.min(d), a.max(c), b.max(d)], pad)
        };
        let green = rng.range(12.0, 16.0);
        put(l, "square", -green, -green, green, green, rng.v(), false);
        // A church tower on the green's north side, set back from the street.
        if rng.f() < 0.7 {
            let x = rng.range(-green + 6.0, green - 6.0);
            if fits(l, x - 4.5, -green - 14.0, x + 4.5, -green - 5.0, 3.0) {
                put(l, "tower", x - 4.5, -green - 14.0, x + 4.5, -green - 5.0, rng.v(), true);
            }
        }
        for side in [-1.0f32, 1.0] {
            // Frontages: houses shoulder to shoulder with now and then a gap, a few set back.
            let mut x = -half;
            while x < half {
                let w = rng.range(9.0, 15.0);
                let d = rng.range(8.0, 12.0);
                let back = if rng.f() < 0.25 { rng.range(2.0, 5.0) } else { 0.0 };
                let (y0, y1) = if side < 0.0 { (-STREET - back - d, -STREET - back) } else { (STREET + back, STREET + back + d) };
                let on_green = x + w > -green - 2.0 && x < green + 2.0;
                if !on_green && rng.f() < 0.85 && fits(l, x, y0, x + w, y1, 1.0) {
                    put(l, "house", x, y0, x + w, y1, rng.v(), true);
                }
                x += w + if rng.f() < 0.3 { rng.range(6.0, 12.0) } else { rng.range(1.5, 3.0) };
            }
            // A back lane of cottages, sparser.
            let mut x = -half * 0.8;
            while x < half * 0.8 {
                let w = rng.range(8.0, 12.0);
                let d = rng.range(7.0, 10.0);
                let off = STREET + 12.0 + 14.0;
                let (y0, y1) = if side < 0.0 { (-off - d, -off) } else { (off, off + d) };
                if rng.f() < 0.5 && fits(l, x, y0, x + w, y1, 4.0) {
                    put(l, "house", x, y0, x + w, y1, rng.v(), true);
                }
                x += w + rng.range(8.0, 18.0);
            }
        }
        // A town's manor house stands behind the green on the south side.
        if town {
            let (w, d) = (rng.range(20.0, 28.0), rng.range(16.0, 22.0));
            if fits(l, -w / 2.0, green + 6.0, w / 2.0, green + 6.0 + d, 3.0) {
                put(l, "keep", -w / 2.0, green + 6.0, w / 2.0, green + 6.0 + d, rng.v(), true);
            }
        }
        let end = half + 12.0;
        Some(if across { [(cx, cy - end), (cx, cy + end)] } else { [(cx - end, cy), (cx + end, cy)] })
    }
}

/// Lay out a settlement near a point the recipe gives, trying a little way round it if the spot itself is taken.
/// Where it went: the green's middle (or the fort's), and for a town or village its street's ends.
fn settle(l: &mut Layout, rng: &mut Rng, s: &Settlement) -> Option<((f32, f32), Option<[(f32, f32); 2]>)> {
    // Spiral out from the spot, a step at a time; a town or village that does not fit shrinks before it moves far.
    for k in 0..90 {
        let (r, a) = (k as f32 * 4.0, k as f32 * 2.39996);
        let (x, y) = (s.at.0 + r * a.cos(), s.at.1 + r * a.sin());
        let shrink = 1.0 - (k as f32 / 90.0) * 0.45;
        match s.kind {
            "town" | "village" => {
                let town = s.kind == "town";
                let half = if town { rng.range(90.0, 120.0) } else { rng.range(45.0, 75.0) } * shrink;
                if let Some(e) = village_at(l, rng, x, y, half, town) {
                    return Some(((x, y), Some(e)));
                }
            }
            _ => {
                let (w, d) = (rng.range(22.0, 34.0), rng.range(18.0, 28.0));
                let b = [x - w / 2.0, y - d / 2.0, x + w / 2.0, y + d / 2.0];
                if l.free(&b, 20.0) {
                    let v = rng.v();
                    l.add("keep", b, v, true);
                    return Some(((x, y), None));
                }
            }
        }
    }
    None
}

// ------------------------------------------------------------------------------------------------ land

const RIVER_HALF: f32 = 5.0;
const RIVER_LIP: f32 = 1.5;
const RIVER_DEPTH: f32 = 1.6;
const FLAT_PAD: f32 = 10.0;

struct Land {
    size: f32,
    seed: u64,
    /// How tall the hills are (1 = as designed, 0 = flat).
    hills: f32,
    coast: Option<Rc<coast::Coast>>,
    /// A big world's mountains (`Relief`): where the crags stand thick, the ground rises into a range. With it, the
    /// land also varies by region, flat lowland in one place and rugged upland in another.
    relief: Option<Rc<Relief>>,
}

/// How mountainous each part of a big world is, 0..1: the crags laid out, counted on a coarse grid and blurred, so a
/// named range (dozens of crags close together) is a mountain mass and a lone crag only a knoll. Read bilinearly.
struct Relief {
    cell: f32,
    n: usize,
    m: Vec<f32>,
}

impl Relief {
    fn new(size: f32, crags: &[Box4]) -> Relief {
        let cell = 96.0f32;
        let n = (size / cell).ceil() as usize + 2;
        let mut d = vec![0.0f32; n * n];
        for b in crags {
            let (cx, cy) = ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0);
            let (i, j) = ((cx / cell) as usize, (cy / cell) as usize);
            if i < n && j < n {
                d[j * n + i] += ((b[2] - b[0]) * (b[3] - b[1]) / (cell * cell)).min(1.0);
            }
        }
        // A few box blurs, about a third of a range's width each.
        for _ in 0..4 {
            let r = 6i32;
            let mut out = vec![0.0f32; n * n];
            for j in 0..n as i32 {
                for i in 0..n as i32 {
                    let mut sum = 0.0;
                    let mut cnt = 0.0;
                    for dj in -r..=r {
                        for di in -r..=r {
                            let (a, b) = (i + di, j + dj);
                            if a >= 0 && b >= 0 && (a as usize) < n && (b as usize) < n {
                                sum += d[b as usize * n + a as usize];
                                cnt += 1.0;
                            }
                        }
                    }
                    out[j as usize * n + i as usize] = sum / cnt;
                }
            }
            d = out;
        }
        let m = d.iter().map(|&v| 1.0 - (-v * 14.0).exp()).collect();
        Relief { cell, n, m }
    }

    fn at(&self, x: f32, y: f32) -> f32 {
        let (fx, fy) = ((x / self.cell).max(0.0), (y / self.cell).max(0.0));
        let (i, j) = ((fx as usize).min(self.n - 2), (fy as usize).min(self.n - 2));
        let (tx, ty) = ((fx - i as f32).min(1.0), (fy - j as f32).min(1.0));
        let g = |a: usize, b: usize| self.m[b * self.n + a];
        let top = g(i, j) + (g(i + 1, j) - g(i, j)) * tx;
        let bot = g(i, j + 1) + (g(i + 1, j + 1) - g(i, j + 1)) * tx;
        top + (bot - top) * ty
    }
}

/// The sea's surface, for land with a coast, and the height of the shore just above it.
const SEA_LEVEL: f32 = 0.0;
const SHORE: f32 = 1.2;
/// How far out from the shore the sea floor is shallow enough to wade.
const SHALLOWS: f32 = 10.0;

impl Land {
    /// Hills, rising into mountains past the playable edge; or, with a coast, hills that rise from a beach inland and a
    /// sea floor that falls away outside it.
    fn raw(&self, x: f32, y: f32) -> f32 {
        let mut h = ((fbm(x / 170.0, y / 170.0, self.seed + 31, 3) - 0.5) * 30.0 + (noise(x / 35.0, y / 35.0, self.seed + 7) - 0.5) * 1.8) * self.hills;
        if let Some(r) = &self.relief {
            // Regions: how rugged the land is changes slowly across the world, from flat lowland to upland; over it
            // hills big enough to read at this scale; and mountains, ridged, where the crags stand thick.
            let m = r.at(x, y);
            // The foothills round a range are rough whatever region they are in.
            let rug = 0.2 + 1.4 * smooth(0.32, 0.68, fbm(x / 9000.0, y / 9000.0, self.seed + 91, 3)) + 1.2 * smooth(0.05, 0.4, m);
            h = h * rug.min(1.2) + (fbm(x / 1500.0, y / 1500.0, self.seed + 93, 3) - 0.5) * 36.0 * rug * self.hills;
            if m > 0.01 {
                let ridge = 1.0 - (noise(x / 380.0, y / 380.0, self.seed + 97) * 2.0 - 1.0).abs();
                h += m.powf(1.1) * (70.0 + 60.0 * ridge) * self.hills;
            }
        }
        if let Some(c) = &self.coast {
            let d = c.d(x, y);
            return if d >= 0.0 {
                SHORE + smooth(0.0, 140.0, d) * (h + 16.0 * self.hills).max(0.0) * 0.85
            } else {
                (SHORE + d * 0.45).max(-12.0 + 2.0 * noise(x / 40.0, y / 40.0, self.seed + 11))
            };
        }
        let out = (-x).max(x - self.size).max(-y).max(y - self.size);
        if out > 0.0 {
            h += smooth(0.0, 110.0, out) * (55.0 + 30.0 * (fbm(x / 60.0, y / 60.0, self.seed + 3, 4) * 2.0 - 1.0));
        }
        h
    }
}

/// Small tarns in the open country, each a lake laid out like any other (a basin, water the server knows), kept
/// well clear of everything already there, the coast, rivers, roads and fields, on gentle ground below the
/// mountains. Their own random stream, so nothing else moves.
fn tarns(l: &mut Layout, land: &Land, rv: &[River], ri: &RiverIndex, roads: &roads::Cells, fields: &fields::FieldIndex, seed: u64, amount: f32) {
    let size = land.size;
    let mut rng = Rng(seed ^ 0x7A27_5EED);
    let tries = ((size / 1000.0).powi(2) * 0.8 * amount) as usize;
    // Everything laid out, by 512 unit bucket, so each try looks only near it.
    let mut near: HashMap<(i32, i32), Vec<Box4>> = HashMap::new();
    for s in &l.things {
        for cx in ((s.b[0] - 80.0) / 512.0).floor() as i32..=((s.b[2] + 80.0) / 512.0).floor() as i32 {
            for cy in ((s.b[1] - 80.0) / 512.0).floor() as i32..=((s.b[3] + 80.0) / 512.0).floor() as i32 {
                near.entry((cx, cy)).or_default().push(s.b);
            }
        }
    }
    for _ in 0..tries {
        // Big enough for the heights (a cell is tens of units on a big world) to round the basin into a loch's shape.
        let (w, d) = (rng.range(140.0, 320.0), rng.range(120.0, 260.0));
        let (x, y) = (rng.range(400.0, size - 400.0), rng.range(400.0, size - 400.0));
        let b = [x - w / 2.0, y - d / 2.0, x + w / 2.0, y + d / 2.0];
        if land.coast.as_ref().is_some_and(|c| c.d(x, y) < 260.0) {
            continue;
        }
        let h = land.raw(x, y);
        let corners = [(b[0], b[1]), (b[2], b[1]), (b[0], b[3]), (b[2], b[3])];
        let (lo, hi) = corners.iter().fold((h, h), |(a, c), &(px, py)| { let v = land.raw(px, py); (a.min(v), c.max(v)) });
        if !(2.0..46.0).contains(&h) || hi - lo > 6.0 {
            continue;
        }
        if near.get(&((x / 512.0).floor() as i32, (y / 512.0).floor() as i32)).is_some_and(|v| v.iter().any(|o| overlaps(o, &b, 70.0))) {
            continue;
        }
        if roads.near(x, y, w.max(d) / 2.0 + 40.0) || ri.at(rv, x, y).is_some() {
            continue;
        }
        if corners.iter().chain(std::iter::once(&(x, y))).any(|&(px, py)| fields.at(px, py)) || fields.at(x, y - d) || fields.at(x, y + d) {
            continue;
        }
        let v = rng.v();
        l.add("lake", b, v, true);
        l.things.last_mut().unwrap().base = h;
        for cx in ((b[0] - 80.0) / 512.0).floor() as i32..=((b[2] + 80.0) / 512.0).floor() as i32 {
            for cy in ((b[1] - 80.0) / 512.0).floor() as i32..=((b[3] + 80.0) / 512.0).floor() as i32 {
                near.entry((cx, cy)).or_default().push(b);
            }
        }
    }
}

/// Lesser relief laid over the heights once everything stands where it will (so nothing moves): ground rolling over
/// a kilometre or so, knolls, and in some country winding gullies, all stronger in some regions than others. It
/// fades to nothing near anything laid out, roads, rivers and the shore (the samples round them keep their heights
/// exactly) and is gentle over fields.
#[allow(clippy::too_many_arguments)]
fn relief_detail(hs: &mut [f32], n: usize, x0: f32, cell: f32, l: &Layout, land: &Land, rv: &[River], roads: &roads::Cells, fields: &fields::FieldIndex, seed: u64, amount: f32, drama: f32, kept: &[Box4]) {
    // Samples that must keep their height: within a cell of something laid out (crags aside: they are mountains),
    // a road or a river.
    let mut keep = vec![false; n * n];
    let mut mark = |b: [f32; 4], pad: f32| {
        let i0 = (((b[0] - pad - x0) / cell).ceil().max(0.0)) as usize;
        let j0 = (((b[1] - pad - x0) / cell).ceil().max(0.0)) as usize;
        let i1 = (((b[2] + pad - x0) / cell).floor().max(-1.0) as i64).min(n as i64 - 1);
        let j1 = (((b[3] + pad - x0) / cell).floor().max(-1.0) as i64).min(n as i64 - 1);
        for j in j0 as i64..=j1 {
            for i in i0 as i64..=i1 {
                keep[j as usize * n + i as usize] = true;
            }
        }
    };
    for s in &l.things {
        if s.t != "crag" {
            mark(s.b, cell + 4.0);
        }
    }
    for (x, y) in roads.centres() {
        mark([x, y, x, y], cell);
    }
    for r in rv {
        for w in r.pts.windows(2) {
            let (a, b) = (w[0], w[1]);
            let k = ((b.0 - a.0).hypot(b.1 - a.1) / 8.0).ceil().max(1.0) as i32;
            for t in 0..=k {
                let f = t as f32 / k as f32;
                let (x, y) = (a.0 + (b.0 - a.0) * f, a.1 + (b.1 - a.1) * f);
                mark([x, y, x, y], RIVER_HALF + RIVER_LIP + cell);
            }
        }
    }
    let dist = chamfer(&keep, n);
    // The bold relief also leaves alone the ground where players have built (`kept` boxes), which keeps the lesser
    // relief it already had: only the bold relief is held back there.
    let dist_bold = if kept.is_empty() {
        dist.clone()
    } else {
        let mut hold = keep.clone();
        for b in kept {
            let i0 = (((b[0] - cell - x0) / cell).ceil().max(0.0)) as usize;
            let j0 = (((b[1] - cell - x0) / cell).ceil().max(0.0)) as usize;
            let i1 = (((b[2] + cell - x0) / cell).floor().max(-1.0) as i64).min(n as i64 - 1);
            let j1 = (((b[3] + cell - x0) / cell).floor().max(-1.0) as i64).min(n as i64 - 1);
            for j in j0 as i64..=j1 {
                for i in i0 as i64..=i1 {
                    hold[j as usize * n + i as usize] = true;
                }
            }
        }
        chamfer(&hold, n)
    };
    for j in 0..n {
        for i in 0..n {
            let k = j * n + i;
            let mut m = smooth(1.5, 5.0, dist[k]);
            // The bold relief fades in further out, so a village or a road sits in its own level ground.
            let mut md = smooth(2.0, 7.0, dist_bold[k]);
            if m <= 0.0 {
                continue;
            }
            let (x, y) = (x0 + i as f32 * cell, x0 + j as f32 * cell); // the grid starts at (x0, x0)
            if let Some(c) = &land.coast {
                let sh = smooth(60.0, 320.0, c.d(x, y));
                m *= sh;
                md *= smooth(120.0, 600.0, c.d(x, y));
                if m <= 0.0 {
                    continue;
                }
            }
            if fields.at(x, y) {
                m *= 0.5;
                md *= 0.6;
            }
            // Never down into the sea: low country stays above the tide whatever the relief says.
            let was = hs[k];
            let floor = if land.coast.is_some() { was.min(SHORE + 1.5) } else { f32::MIN };
            let bold = if drama > 0.0 && md > 0.0 { md * drama * big_relief(x, y, was, seed) } else { 0.0 };
            hs[k] = (was + m * amount * lesser_relief(x, y, seed) + bold).max(floor);
        }
    }
}

/// Distance of each sample from the nearest marked one, in cells (two-pass chamfer).
fn chamfer(marked: &[bool], n: usize) -> Vec<f32> {
    let mut dist: Vec<f32> = marked.iter().map(|&k| if k { 0.0 } else { 1e9 }).collect();
    let d2 = std::f32::consts::SQRT_2;
    for j in 0..n {
        for i in 0..n {
            let k = j * n + i;
            let mut v = dist[k];
            if i > 0 { v = v.min(dist[k - 1] + 1.0) }
            if j > 0 {
                v = v.min(dist[k - n] + 1.0);
                if i > 0 { v = v.min(dist[k - n - 1] + d2) }
                if i + 1 < n { v = v.min(dist[k - n + 1] + d2) }
            }
            dist[k] = v;
        }
    }
    for j in (0..n).rev() {
        for i in (0..n).rev() {
            let k = j * n + i;
            let mut v = dist[k];
            if i + 1 < n { v = v.min(dist[k + 1] + 1.0) }
            if j + 1 < n {
                v = v.min(dist[k + n] + 1.0);
                if i + 1 < n { v = v.min(dist[k + n + 1] + d2) }
                if i > 0 { v = v.min(dist[k + n - 1] + d2) }
            }
            dist[k] = v;
        }
    }
    dist
}

/// The bold relief at a point over ground at height `was`, in units up or down: what stands above the foothills
/// lifted again with ridged crests, broad hills in upland country, long valleys, and here and there a hollow.
fn big_relief(x: f32, y: f32, was: f32, seed: u64) -> f32 {
    let high = (was - 14.0).max(0.0);
    let ridge = 1.0 - (noise(x / 520.0, y / 520.0, seed + 301) * 2.0 - 1.0).abs();
    let mountains = high * 1.2 + smooth(8.0, 45.0, high) * ridge * ridge * 45.0;
    // (fbm keeps near its middle: these bands are where it wanders above it.)
    let upland = smooth(0.4, 0.55, fbm(x / 8000.0, y / 8000.0, seed + 303, 2));
    let hills = smooth(0.4, 0.6, fbm(x / 1400.0, y / 1400.0, seed + 305, 3)) * 40.0 * (0.4 + upland);
    let v = (noise(x / 3200.0, y / 3200.0, seed + 307) * 2.0 - 1.0).abs();
    let valley = -(1.0 - smooth(0.0, 0.16, v)) * 24.0;
    mountains + hills + valley + hollow(x, y, seed + 309)
}

/// Hollows: about one square in three of a 1,100-unit grid has a round pit, 100 to 280 across and 12 to 30 deep,
/// with a lip round it a quarter as high.
fn hollow(x: f32, y: f32, seed: u64) -> f32 {
    const G: f32 = 1100.0;
    let (gx, gy) = ((x / G).floor() as i64, (y / G).floor() as i64);
    let mut h = 0.0;
    for dj in -1..=1 {
        for di in -1..=1 {
            let (cx, cy) = (gx + di, gy + dj);
            if hash(cx, cy, seed) > 0.3 {
                continue;
            }
            let px = (cx as f32 + 0.25 + 0.5 * hash(cx, cy, seed + 1)) * G;
            let py = (cy as f32 + 0.25 + 0.5 * hash(cx, cy, seed + 2)) * G;
            let r = 50.0 + 90.0 * hash(cx, cy, seed + 3);
            let depth = 12.0 + 18.0 * hash(cx, cy, seed + 4);
            let d = (x - px).hypot(y - py) / r;
            if d < 1.0 {
                h -= depth * (1.0 - d * d).powi(2);
            } else if d < 1.5 {
                h += 0.25 * depth * (1.0 - ((d - 1.25) / 0.25).powi(2)).max(0.0); // the lip, a quarter as high as it is deep
            }
        }
    }
    h
}

/// The lesser relief at a point, in units up or down.
fn lesser_relief(x: f32, y: f32, seed: u64) -> f32 {
    let region = 0.35 + 1.3 * smooth(0.3, 0.7, fbm(x / 7000.0, y / 7000.0, seed + 201, 3));
    let roll = (fbm(x / 900.0, y / 900.0, seed + 203, 3) - 0.5) * 26.0;
    let knoll = (noise(x / 220.0, y / 220.0, seed + 205) - 0.5) * 7.0;
    // Gullies wind along where a slow noise crosses its middle, only in some country.
    let v = (noise(x / 600.0, y / 600.0, seed + 207) * 2.0 - 1.0).abs();
    let gully = -(1.0 - smooth(0.0, 0.09, v)) * 9.0 * smooth(0.35, 0.6, fbm(x / 3000.0, y / 3000.0, seed + 209, 2));
    region * (roll + knoll) + gully
}

struct River {
    pts: Vec<(f32, f32, f32)>, // x, y, level
}

/// River courses: from an edge across the land, meandering, pulled towards the far side, bending round
/// anything solid, and never running uphill (the level only falls, so a river cuts a gorge through a rise).
fn rivers(land: &Land, l: &Layout, rng: &mut Rng, count: Option<usize>) -> Vec<River> {
    let size = land.size;
    let count = count.unwrap_or((2 + (size / 2000.0) as usize).min(6)).min(12);
    let blocked = |x: f32, y: f32| l.things.iter().any(|s| s.solid && x > s.b[0] - 18.0 && x < s.b[2] + 18.0 && y > s.b[1] - 18.0 && y < s.b[3] + 18.0);
    let ground = |x: f32, y: f32, hd: f32| {
        let (sx, sy) = (-hd.sin() * (RIVER_HALF + RIVER_LIP + 1.0), hd.cos() * (RIVER_HALF + RIVER_LIP + 1.0));
        land.raw(x, y).min(land.raw(x + sx, y + sy)).min(land.raw(x - sx, y - sy))
    };
    let mut out = Vec::new();
    // Each river has its own random stream, so one bending round something new leaves the others where they were.
    let base = rng.next();
    for k in 0..count {
        let rng = &mut Rng(base ^ (k as u64 + 1).wrapping_mul(0x9E37_79B9_7F4A_7C15));
        let side = (rng.f() * 4.0) as usize % 4;
        let along = (0.15 + 0.7 * rng.f()) * size;
        let (mut x, mut y) = [(along, 0.0), (size, along), (along, size), (0.0, along)][side];
        let aim = [std::f32::consts::FRAC_PI_2, std::f32::consts::PI, -std::f32::consts::FRAC_PI_2, 0.0][side];
        let mut hd = aim + rng.range(-0.4, 0.4);
        let mut pts = vec![(x, y, ground(x, y, hd))];
        for n in 0..4000 {
            hd += rng.range(-0.175, 0.175);
            let mut off = (aim - hd + std::f32::consts::PI).rem_euclid(std::f32::consts::TAU) - std::f32::consts::PI;
            if off < -std::f32::consts::PI {
                off += std::f32::consts::TAU;
            }
            hd += off * 0.06;
            let mut nx = x + hd.cos() * 10.0;
            let mut ny = y + hd.sin() * 10.0;
            if blocked(nx, ny) {
                let course = hd;
                for t in 0..8 {
                    hd = course + 0.4 * (t / 2 + 1) as f32 * if t % 2 == 0 { 1.0 } else { -1.0 };
                    nx = x + hd.cos() * 10.0;
                    ny = y + hd.sin() * 10.0;
                    if !blocked(nx, ny) {
                        break;
                    }
                }
            }
            let outside = nx < 0.0 || ny < 0.0 || nx > size || ny > size;
            if outside && n < 30 {
                hd = aim;
                continue;
            }
            let lvl = pts.last().unwrap().2.min(ground(nx, ny, hd));
            pts.push((nx, ny, lvl));
            if outside {
                break;
            }
            x = nx;
            y = ny;
        }
        out.push(River { pts });
    }
    out
}

/// Rivers along the recipe's courses: each line followed in 10 unit steps with a gentle meander of its own, the
/// level falling (never rising) from source to mouth as the ground does.
fn courses(land: &Land, list: &[Vec<(f32, f32)>], seed: u64) -> Vec<River> {
    let mut out = Vec::new();
    for (k, c) in list.iter().enumerate() {
        let mut pts: Vec<(f32, f32, f32)> = Vec::new();
        let mut along = 0.0f32;
        for w in c.windows(2) {
            let ((ax, ay), (bx, by)) = (w[0], w[1]);
            let len = (bx - ax).hypot(by - ay);
            if len < 1e-3 {
                continue;
            }
            let (nx, ny) = (-(by - ay) / len, (bx - ax) / len);
            let n = (len / 10.0).ceil() as i32;
            for i in 0..n {
                let t = i as f32 / n as f32;
                // The meander fades out at the course's own points, so the river still passes through each of them.
                let wiggle = (fbm(along / 90.0, k as f32 * 7.3, seed + 61, 2) - 0.5) * 2.0 * (len * 0.12).min(14.0) * (std::f32::consts::PI * t).sin();
                let (x, y) = (ax + (bx - ax) * t + nx * wiggle, ay + (by - ay) * t + ny * wiggle);
                let ground = land.raw(x, y);
                let lvl = pts.last().map_or(ground, |p| p.2.min(ground));
                pts.push((x, y, lvl));
                along += len / n as f32;
            }
        }
        if let Some(&(x, y)) = c.last() {
            let lvl = pts.last().map_or(land.raw(x, y), |p| p.2.min(land.raw(x, y)));
            pts.push((x, y, lvl));
        }
        if pts.len() >= 2 {
            out.push(River { pts });
        }
    }
    out
}

/// Spatial index of river segments by 64 unit cell.
struct RiverIndex {
    cells: HashMap<(i32, i32), Vec<(usize, usize)>>,
}

impl RiverIndex {
    fn new(rivers: &[River]) -> Self {
        let mut cells: HashMap<(i32, i32), Vec<(usize, usize)>> = HashMap::new();
        let pad = RIVER_HALF + RIVER_LIP + 40.0;
        for (ri, r) in rivers.iter().enumerate() {
            for k in 0..r.pts.len().saturating_sub(1) {
                let (a, b) = (r.pts[k], r.pts[k + 1]);
                for cx in ((a.0.min(b.0) - pad) / 64.0).floor() as i32..=((a.0.max(b.0) + pad) / 64.0).floor() as i32 {
                    for cy in ((a.1.min(b.1) - pad) / 64.0).floor() as i32..=((a.1.max(b.1) + pad) / 64.0).floor() as i32 {
                        cells.entry((cx, cy)).or_default().push((ri, k));
                    }
                }
            }
        }
        RiverIndex { cells }
    }
    /// Distance to the nearest river and its level there.
    fn at(&self, rivers: &[River], x: f32, y: f32) -> Option<(f32, f32)> {
        let mut best: Option<(f32, f32)> = None;
        for &(ri, k) in self.cells.get(&((x / 64.0).floor() as i32, (y / 64.0).floor() as i32))? {
            let (a, b) = (rivers[ri].pts[k], rivers[ri].pts[k + 1]);
            let (abx, aby) = (b.0 - a.0, b.1 - a.1);
            let t = (((x - a.0) * abx + (y - a.1) * aby) / (abx * abx + aby * aby).max(1e-4)).clamp(0.0, 1.0);
            let d = ((a.0 + abx * t - x).powi(2) + (a.1 + aby * t - y).powi(2)).sqrt();
            if best.is_none_or(|(bd, _)| d < bd) {
                best = Some((d, a.2 + (b.2 - a.2) * t));
            }
        }
        best
    }
}

fn water_level(level: f32) -> f32 {
    level - RIVER_DEPTH + 1.0
}

/// The ground everywhere: hills, rivers cut into them (a flat bed, a short lip just above the water, then
/// valley sides, steep in hills), lake beds with ragged shores, crags raised into mountains, and the ground
/// levelled round buildings and across a city.
fn height(land: &Land, l: &Layout, near: &[usize], rivers: &[River], ri: &RiverIndex, road: &roads::Cells, x: f32, y: f32) -> f32 {
    let mut h = land.raw(x, y);
    if let Some((d, lvl)) = ri.at(rivers, x, y) {
        // Where a road crosses, a ford: the bed comes up to just under the water, so the road wades across.
        let ford = d <= RIVER_HALF + RIVER_LIP + 2.0 && road.near(x, y, 2.0);
        let bed = lvl - RIVER_DEPTH;
        let top = water_level(lvl) + 0.5;
        h = if d <= RIVER_HALF {
            h.min(bed + 0.3 * d / RIVER_HALF)
        } else if d <= RIVER_HALF + RIVER_LIP {
            h.min(bed + 0.3 + (top - bed - 0.3) * (d - RIVER_HALF) / RIVER_LIP)
        } else {
            let bank = 6.0f32.max((h - top) * 1.3);
            h.min(top + (h - top) * smooth(RIVER_HALF + RIVER_LIP, RIVER_HALF + RIVER_LIP + bank, d))
        };
        if ford {
            h = h.max(water_level(lvl) - 0.3);
        }
    }
    let (mut best, mut target) = (0.0f32, h);
    // Where lakes overlap (one water laid as strips) the bed is the deepest of them, so no shore shows at a join.
    let mut lake_bed: Option<f32> = None;
    for &i in near {
        let s = &l.things[i];
        let b = &s.b;
        let dx = (b[0] - x).max(x - b[2]).max(0.0);
        let dy = (b[1] - y).max(y - b[3]).max(0.0);
        let inside = dx == 0.0 && dy == 0.0;
        match s.t {
            "lake" if inside => {
                // A basin rounded well in at the corners whose shore wanders in and out, inside the box, so the
                // water's outline is a loch's and not the box's. A side the rest of the lake carries on past is open.
                let (cx, cy) = ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0);
                let (hx, hy) = ((b[2] - b[0]) / 2.0, (b[3] - b[1]) / 2.0);
                let open = |px: f32, py: f32| {
                    near.iter().any(|&j| j != i && l.things[j].t == "lake" && {
                        let o = &l.things[j].b;
                        px > o[0] - 1.5 && px < o[2] + 1.5 && py > o[1] - 1.5 && py < o[3] + 1.5
                    })
                };
                let (mut px, mut py) = ((x - cx).abs(), (y - cy).abs());
                if (x > cx && open(b[2] + 1.0, y)) || (x < cx && open(b[0] - 1.0, y)) {
                    px = 0.0;
                }
                if (y > cy && open(x, b[3] + 1.0)) || (y < cy && open(x, b[1] - 1.0)) {
                    py = 0.0;
                }
                let short = hx.min(hy);
                let r = short * 0.8;
                let (qx, qy) = (px - (hx - r), py - (hy - r));
                // Bends a few height cells (4.5 units) wide, or the grid would square them off again.
                let wobble = (short * 0.25).min(12.0) * noise(x / 30.0, y / 30.0, land.seed + 78);
                let ins = r - (qx.max(0.0).powi(2) + qy.max(0.0).powi(2)).sqrt() - qx.max(qy).min(0.0) - wobble;
                let shore = 1.0 + 2.0 * noise(x / 5.0, y / 5.0, land.seed + 77);
                let depth = ins - shore;
                let bed = if depth > 0.0 {
                    s.base - 0.6 - (depth * 0.9).min(6.0)
                } else if ins > 0.0 {
                    s.base - 0.15 * ins / shore
                } else {
                    // Past the shore the ground rises back towards the land round about (never below the water), to
                    // the box's level at its edge so it meets the ground outside.
                    let edge = (x - b[0]).min(b[2] - x).min(y - b[1]).min(b[3] - y);
                    s.base + (h - s.base).max(0.0) * smooth(0.0, 6.0, -ins) * smooth(0.0, 4.0, edge)
                };
                lake_bed = Some(lake_bed.map_or(bed, |b| b.min(bed)));
                continue;
            }
            "crag" if inside => {
                let ins = (x - b[0]).min(b[2] - x).min(y - b[1]).min(b[3] - y);
                let r = (b[2] - b[0]).min(b[3] - b[1]) / 2.0;
                let peak = ((b[2] - b[0]).min(b[3] - b[1]) * 0.7).clamp(8.0, 28.0);
                let rough = 0.75 + 0.5 * fbm(x / 6.0, y / 6.0, land.seed + 91, 3);
                return s.base + peak * (0.35 * smooth(0.0, 3.0, ins) + 0.65 * smooth(0.0, r, ins).powf(0.8)) * rough;
            }
            "square" | "dock" => continue,
            _ => {}
        }
        if lake_bed.is_some() {
            continue;
        }
        let pad = if s.t == "city" { 14.0 } else { FLAT_PAD };
        let w = 1.0 - smooth(0.0, pad, (dx * dx + dy * dy).sqrt());
        if w > best {
            best = w;
            target = s.base;
        }
    }
    if let Some(b) = lake_bed {
        return b;
    }
    h + (target - h) * best
}

// ------------------------------------------------------------------------------------------------ output

fn base64(bytes: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if c.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if c.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

/// Half the side of a scenery object's solid footprint at scale `s`, for the kinds that are solid: about a trunk
/// for a tree, most of the stone for a rock.
/// Half the narrow width of each bush model the fantasy theme draws, by `v % 22` (godot/themes/fantasy/theme.gd
/// `BUSHES`, in its order), at scale 1: a bush is solid a little inside its leaves.
const BUSH_HALF: [f32; 22] = [0.12, 0.36, 0.6, 0.78, 0.66, 0.94, 0.87, 0.26, 0.43, 0.66, 0.51, 1.0, 0.8, 0.52, 0.84, 1.25, 0.29, 0.5, 0.79, 0.64, 1.14, 1.07];

/// The least way between two hedge plants that a body walks through freely: a body and a half (bodies are 1 across).
/// A narrower one is a pocket to wedge in.
const HEDGE_WAY: f32 = 1.5;
/// A way this narrow is shut, by letting the bush's footprint out to its neighbour (no further than a leaf's edge).
const HEDGE_SHUT: f32 = 0.4;

/// The open way between two square footprints (centre and half side): 0 or less when they touch or overlap.
fn way_between(a: (f32, f32, f32), b: (f32, f32, f32)) -> f32 {
    let (gx, gy) = ((a.0 - b.0).abs() - a.2 - b.2, (a.1 - b.1).abs() - a.2 - b.2);
    if gx > 0.0 && gy > 0.0 { gx.hypot(gy) } else { gx.max(gy) }
}

/// The solid half side of each hedge plant (kind, x, y, the half its model gives it), settled so that no two of
/// them stand a way apart that is open and narrower than `HEDGE_WAY`: a bush is let out to shut a crack, drawn in
/// to open a squeeze, and left to be walked through (None) when neither will do. Trees keep their trunks.
fn hedge_halves(plants: &[(&str, f32, f32, Option<f32>)]) -> Vec<Option<f32>> {
    const CELL: f32 = 8.0;
    let cell = |x: f32, y: f32| ((x / CELL).floor() as i32, (y / CELL).floor() as i32);
    let mut out: Vec<Option<f32>> = plants.iter().map(|p| p.3).collect();
    let mut placed: HashMap<(i32, i32), Vec<(f32, f32, f32)>> = HashMap::new();
    // Trees first: they are what the bushes give way to.
    let order = (0..plants.len()).filter(|&k| plants[k].0 != "bush").chain((0..plants.len()).filter(|&k| plants[k].0 == "bush"));
    for k in order {
        let (t, x, y, Some(mut h)) = plants[k] else { continue };
        let (ci, cj) = cell(x, y);
        let near: Vec<(f32, f32, f32)> = (-1..=1).flat_map(|dj| (-1..=1).map(move |di| (ci + di, cj + dj))).filter_map(|c| placed.get(&c)).flatten().copied().collect();
        let tight = |h: f32| near.iter().map(|&n| way_between((x, y, h), n)).filter(|&w| w > 0.0 && w < HEDGE_WAY).fold(None, |m: Option<f32>, w| Some(m.map_or(w, |m| m.min(w))));
        if t == "bush" {
            for _ in 0..4 {
                let Some(w) = tight(h) else { break };
                h = if w <= HEDGE_SHUT { h + w + 0.01 } else { h - (HEDGE_WAY - w) - 0.01 };
                if h < 0.25 {
                    break;
                }
            }
            if h < 0.25 || tight(h).is_some() {
                out[k] = None;
                continue;
            }
            out[k] = Some(h);
        }
        placed.entry((ci, cj)).or_default().push((x, y, h));
    }
    out
}

fn scenery_half(t: &str, s: f32, v: u32) -> Option<f32> {
    match t {
        "tree" | "tree_bare" => Some(0.3 * s),
        "bush" => Some((BUSH_HALF[(v % 22) as usize] * 0.85 * s).clamp(0.25, 2.2)),
        "rock" => Some(0.35 * s),
        "boulder" | "spire" => Some(0.6 * s),
        _ => None,
    }
}

fn r1(v: f32) -> f64 {
    (v as f64 * 10.0).round() / 10.0
}
fn r2(v: f32) -> f64 {
    (v as f64 * 100.0).round() / 100.0
}

#[derive(Clone)]
pub struct Params {
    pub size: f32,
    pub seed: u64,
    pub city: bool,
    /// How the city is laid out inside its wall: 1 a grid of terraces (`city`), 2 districts (`city_districts`).
    pub city_plan: u32,
    /// How many of each thing to lay out, as a multiple of the usual amount for the size (1 = usual, 0 = none).
    pub villages: f32,
    pub forts: f32,
    pub crags: f32,
    pub lakes: f32,
    /// River count; None for the usual number for the size.
    pub rivers: Option<usize>,
    /// How wooded the land is (1 = usual, 0 = open meadow) and how tall the hills are (1 = usual, 0 = flat).
    pub forest: f32,
    pub hills: f32,
    /// Lesser relief over the open country (rolling ground, knolls, winding gullies), 0 for none; and small tarns
    /// scattered in it, as a multiple of the usual number (0 for none). Both leave what is laid out where it was.
    pub detail: f32,
    pub tarns: f32,
    /// Bold relief over the open country (`big_relief`: taller mountains with ridged tops, upland hills, long
    /// valleys, deep hollows), 0 for none; it too leaves what is laid out where it was, fading out further round it.
    pub drama: f32,
    /// Boxes [x0, y0, x1, y1] whose ground keeps its height whatever the relief (where players have built).
    pub keep: Vec<Box4>,
    /// Roads between the places, high streets and avenues.
    pub roads: bool,
    /// The land's outlines, if it has a coast (sea outside them); none is land to the edge, with mountains past it.
    pub coast: Vec<Vec<(f32, f32)>>,
    /// Rivers along these courses, source to mouth, instead of ones the seed lays out.
    pub courses: Vec<Vec<(f32, f32)>>,
    /// Places the recipe puts where it wants them, before the seed lays out the rest.
    pub settlements: Vec<Settlement>,
    /// Hand edits on top of what the seed lays out, applied in order.
    pub edits: Vec<Edit>,
}

/// A city, town, village or fort at a chosen point (`side`: a city's width).
#[derive(Clone, Debug, PartialEq)]
pub struct Settlement {
    pub kind: &'static str,
    pub at: (f32, f32),
    pub side: Option<f32>,
    /// What it is called, carried through to the world file's `settled` list.
    pub name: Option<String>,
}

const SETTLEMENT_KINDS: [&str; 4] = ["city", "town", "village", "fort"];

#[derive(Clone, Debug, PartialEq)]
pub enum Edit {
    /// Take away what is at this point: the smallest footprint containing it (a whole city, with everything in
    /// it, if the point is on a city's open ground).
    Remove(f32, f32),
    /// Put a footprint here, clearing whatever it overlaps.
    Add(&'static str, Box4),
}

/// Footprint types an edit may add, and whether each is solid.
const ADDABLE: [(&str, bool); 9] =
    [("house", true), ("keep", true), ("tower", true), ("castle", true), ("wall", true), ("crag", true), ("lake", true), ("square", false), ("city", false)];

impl Default for Params {
    fn default() -> Self {
        Params { size: 2048.0, seed: 1, city: true, city_plan: 1, villages: 1.0, forts: 1.0, crags: 1.0, lakes: 1.0, rivers: None, forest: 1.0, hills: 1.0, detail: 0.0, tarns: 0.0, drama: 0.0, keep: Vec::new(), roads: true, coast: Vec::new(), courses: Vec::new(), settlements: Vec::new(), edits: Vec::new() }
    }
}

impl Params {
    /// Read a recipe: `{"size", "seed", "city", "villages", "forts", "crags", "lakes", "rivers", "forest", "hills",
    /// "edits": [{"remove": [x, y]} | {"add": {"t": type, "b": [x0, y0, x1, y1]}}]}`. Anything left out is usual.
    pub fn from_recipe(v: &Value) -> Result<Params, String> {
        let mut p = Params::default();
        let num = |k: &str, lo: f64, hi: f64| -> Result<Option<f64>, String> {
            match v.get(k) {
                None | Some(Value::Null) => Ok(None),
                Some(n) => n.as_f64().filter(|n| (lo..=hi).contains(n)).map(Some).ok_or(format!("{k} must be a number from {lo} to {hi}")),
            }
        };
        if let Some(n) = num("size", 64.0, 65536.0)? {
            p.size = n as f32;
        }
        if let Some(n) = num("seed", 0.0, 9.0e15)? {
            p.seed = n as u64;
        }
        if let Some(b) = v.get("city") {
            p.city = b.as_bool().ok_or("city must be true or false")?;
        }
        if let Some(n) = v.get("city_plan") {
            p.city_plan = n.as_u64().filter(|n| (1..=2).contains(n)).ok_or("city_plan is 1 (a grid) or 2 (districts)")? as u32;
        }
        if let Some(b) = v.get("roads") {
            p.roads = b.as_bool().ok_or("roads must be true or false")?;
        }
        for (k, f) in [("villages", &mut p.villages), ("forts", &mut p.forts), ("crags", &mut p.crags), ("lakes", &mut p.lakes), ("forest", &mut p.forest), ("hills", &mut p.hills), ("detail", &mut p.detail), ("tarns", &mut p.tarns), ("drama", &mut p.drama)] {
            if let Some(n) = num(k, 0.0, 5.0)? {
                *f = n as f32;
            }
        }
        p.rivers = num("rivers", 0.0, 12.0)?.map(|n| n as usize);
        let line = |v: &Value, what: String, min: usize| -> Result<Vec<(f32, f32)>, String> {
            let pts: Option<Vec<(f32, f32)>> = v.as_array().map(|a| a.iter().map(|q| Some((q[0].as_f64()? as f32, q[1].as_f64()? as f32))).collect()).flatten();
            pts.filter(|p| p.len() >= min && p.len() <= 5000 && p.iter().all(|q| q.0.is_finite() && q.1.is_finite())).ok_or(format!("{what}: a list of at least {min} [x, y] points"))
        };
        for (i, o) in v.get("coast").and_then(|c| c.as_array()).map_or(&[][..], |a| a.as_slice()).iter().enumerate() {
            p.coast.push(line(o, format!("coast {i}"), 3)?);
        }
        for (i, r) in v.get("river_courses").and_then(|c| c.as_array()).map_or(&[][..], |a| a.as_slice()).iter().enumerate() {
            p.courses.push(line(r, format!("river course {i}"), 2)?);
        }
        for (i, b) in v.get("keep").and_then(|c| c.as_array()).map_or(&[][..], |a| a.as_slice()).iter().enumerate() {
            let q: Option<Vec<f32>> = b.as_array().filter(|a| a.len() == 4).map(|a| a.iter().filter_map(|x| x.as_f64()).map(|x| x as f32).collect());
            let q = q.filter(|q| q.len() == 4 && q.iter().all(|v| v.is_finite())).ok_or(format!("keep {i}: [x0, y0, x1, y1]"))?;
            p.keep.push([q[0].min(q[2]), q[1].min(q[3]), q[0].max(q[2]), q[1].max(q[3])]);
        }
        for (i, s) in v.get("settlements").and_then(|c| c.as_array()).map_or(&[][..], |a| a.as_slice()).iter().enumerate() {
            let t = s.get("t").and_then(|t| t.as_str()).unwrap_or("");
            let kind = SETTLEMENT_KINDS.iter().find(|k| **k == t).copied().ok_or(format!("settlement {i}: t is one of city, town, village, fort"))?;
            let at = line(s.get("at").map(|a| Value::Array(vec![a.clone()])).as_ref().unwrap_or(&Value::Null), format!("settlement {i}: at"), 1)?[0];
            let side = s.get("side").and_then(|v| v.as_f64()).map(|v| (v as f32).clamp(160.0, 800.0));
            let name = s.get("name").and_then(|n| n.as_str()).map(|n| n.chars().take(60).collect());
            p.settlements.push(Settlement { kind, at, side, name });
        }
        for (i, e) in v.get("edits").and_then(|e| e.as_array()).map_or(&[][..], |a| a.as_slice()).iter().enumerate() {
            let pt = |a: &Value, n: usize| -> Option<Vec<f32>> {
                let a = a.as_array()?;
                let v: Vec<f32> = a.iter().filter_map(|x| x.as_f64()).map(|x| x as f32).collect();
                (v.len() == n && a.len() == n).then_some(v)
            };
            if let Some(r) = e.get("remove") {
                let q = pt(r, 2).ok_or(format!("edit {i}: remove needs [x, y]"))?;
                p.edits.push(Edit::Remove(q[0], q[1]));
            } else if let Some(a) = e.get("add") {
                let t = a.get("t").and_then(|t| t.as_str()).unwrap_or("");
                let t = ADDABLE.iter().find(|(n, _)| *n == t).map(|(n, _)| *n).ok_or(format!("edit {i}: cannot add a '{t}'"))?;
                let b = a.get("b").and_then(|b| pt(b, 4)).ok_or(format!("edit {i}: add needs b = [x0, y0, x1, y1]"))?;
                let b = [b[0].min(b[2]), b[1].min(b[3]), b[0].max(b[2]), b[1].max(b[3])];
                if b[2] - b[0] < 1.0 || b[3] - b[1] < 1.0 {
                    return Err(format!("edit {i}: footprint too small"));
                }
                p.edits.push(Edit::Add(t, b));
            } else {
                return Err(format!("edit {i}: expected remove or add"));
            }
        }
        Ok(p)
    }

    /// The recipe as written into the world file.
    pub fn recipe(&self) -> Value {
        let edits: Vec<Value> = self
            .edits
            .iter()
            .map(|e| match e {
                Edit::Remove(x, y) => json!({ "remove": [r1(*x), r1(*y)] }),
                Edit::Add(t, b) => json!({ "add": { "t": t, "b": [r1(b[0]), r1(b[1]), r1(b[2]), r1(b[3])] } }),
            })
            .collect();
        let mut r = json!({
            "size": self.size, "seed": self.seed, "city": self.city, "villages": self.villages, "forts": self.forts, "crags": self.crags,
            "lakes": self.lakes, "rivers": self.rivers, "forest": self.forest, "hills": self.hills, "detail": self.detail, "tarns": self.tarns, "drama": self.drama, "roads": self.roads, "edits": edits,
            "keep": self.keep.iter().map(|b| json!([r1(b[0]), r1(b[1]), r1(b[2]), r1(b[3])])).collect::<Vec<_>>(),
            "coast": self.coast.iter().map(|o| o.iter().map(|&(x, y)| json!([r1(x), r1(y)])).collect::<Vec<_>>()).collect::<Vec<_>>(),
            "river_courses": self.courses.iter().map(|o| o.iter().map(|&(x, y)| json!([r1(x), r1(y)])).collect::<Vec<_>>()).collect::<Vec<_>>(),
            "settlements": self.settlements.iter().map(|s| {
                let mut o = json!({ "t": s.kind, "at": [r1(s.at.0), r1(s.at.1)] });
                if let Some(side) = s.side { o["side"] = json!(side); }
                if let Some(n) = &s.name { o["name"] = json!(n); }
                o
            }).collect::<Vec<_>>(),
        });
        if self.city_plan != 1 {
            r["city_plan"] = json!(self.city_plan);
        }
        r
    }
}

impl Layout {
    fn apply(&mut self, e: &Edit, rng: &mut Rng) {
        match *e {
            Edit::Remove(x, y) => {
                let inside = |b: &Box4| x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3];
                let area = |b: &Box4| (b[2] - b[0]) * (b[3] - b[1]);
                let Some(i) = (0..self.things.len()).filter(|&i| inside(&self.things[i].b)).min_by(|&a, &b| area(&self.things[a].b).total_cmp(&area(&self.things[b].b))) else {
                    return;
                };
                let gone = self.things.swap_remove(i);
                if gone.t == "city" {
                    self.things.retain(|s| !overlaps(&gone.b, &s.b, -0.01));
                }
            }
            Edit::Add(t, b) => {
                let solid = ADDABLE.iter().any(|(n, s)| *n == t && *s);
                let b = [b[0].clamp(0.0, self.size), b[1].clamp(0.0, self.size), b[2].clamp(0.0, self.size), b[3].clamp(0.0, self.size)];
                // A new open area keeps what stands in it; anything else clears the ground it covers.
                if solid {
                    // A lake laid running on into another, a thin overlap at their ends, joins it (a big lake is laid as
                    // strips like that); anything else it covers goes.
                    let join = |s: &Solid| t == "lake" && s.t == "lake" && thin_overlap(&s.b, &b);
                    self.things.retain(|s| !s.solid || join(s) || !overlaps(&s.b, &b, -0.01));
                    self.things.retain(|s| s.solid || s.t == "city" || !overlaps(&s.b, &b, -0.01));
                }
                let v = rng.v();
                self.add(t, b, v, solid);
            }
        }
    }
}

/// The whole world as the JSON value written to the file.
/// A generated world, ready to write: everything but the objects as a value, and each object as its own JSON text
/// (a few dozen bytes, where a JSON value is ten times that), so a 65,536 unit world of six million objects fits in
/// the memory of a small server.
pub struct Generated {
    head: Value,
    objects: Vec<String>,
    pub solid: usize,
}

impl Generated {
    pub fn objects(&self) -> usize {
        self.objects.len()
    }

    /// Write the world file, exactly as `serde_json` would write `to_value()`; returns the bytes written.
    pub fn write(&self, out: &mut impl std::io::Write) -> std::io::Result<usize> {
        // Keys come out sorted, so the objects go where the empty list is in the head.
        let head = self.head.to_string();
        let at = head.find(r#""objects":[]"#).expect("the head has an empty object list");
        let mut n = 0;
        let mut put = |b: &[u8]| -> std::io::Result<()> {
            n += b.len();
            out.write_all(b)
        };
        put(head[..at].as_bytes())?;
        put(br#""objects":["#)?;
        for (i, o) in self.objects.iter().enumerate() {
            if i > 0 {
                put(b",")?;
            }
            put(o.as_bytes())?;
        }
        put(b"]")?;
        put(head[at + r#""objects":[]"#.len()..].as_bytes())?;
        Ok(n)
    }

    pub fn to_value(&self) -> Value {
        let mut v = self.head.clone();
        v["objects"] = Value::Array(self.objects.iter().map(|o| serde_json::from_str(o).expect("written by us")).collect());
        v
    }
}

pub fn generate(p: &Params) -> Value {
    build(p).to_value()
}

pub fn build(p: &Params) -> Generated {
    let size = p.size;
    let mut rng = Rng(p.seed ^ 0x5EED_0F_3A7);
    let coast = (!p.coast.is_empty()).then(|| Rc::new(coast::Coast::new(size, p.coast.clone())));
    let mut land = Land { size, seed: p.seed, hills: p.hills, coast: coast.clone(), relief: None };
    let mut l = Layout { size, things: Vec::new(), coast: coast.clone(), courses: p.courses.clone() };
    let mut city_at = None;
    let given = p.settlements.iter().find(|s| s.kind == "city");
    if (p.city || given.is_some()) && size >= 1024.0 {
        let mut side = (size / 6.0).clamp(240.0, 600.0);
        let (mut cx, mut cy) = (rng.range(0.3, 0.7) * size, rng.range(0.3, 0.7) * size);
        if let Some(s) = given {
            (cx, cy) = s.at;
            side = s.side.unwrap_or(side);
        }
        let (plaza, streets) = if p.city_plan >= 2 && side >= 480.0 {
            // The old plan is still drawn, on a sheet thrown away, so the seed's stream goes on from where it
            // always has and everything outside the walls stands where it stood; the districts have their own.
            let mut scrap = Layout { size, things: Vec::new(), coast: None, courses: Vec::new() };
            city(&mut scrap, &mut rng, cx, cy, side);
            city_districts(&mut l, &mut Rng(p.seed ^ 0xC17E_D157), cx, cy, side)
        } else {
            city(&mut l, &mut rng, cx, cy, side)
        };
        city_at = Some((cx, cy, side / 2.0, plaza, streets));
    }
    let mut streets = Vec::new();
    // The recipe's own places go in first, where it wants them; then the seed lays out the rest round them.
    let mut srng = Rng(p.seed ^ 0x5E77);
    let mut settled: Vec<Value> = Vec::new();
    // How much of a place each high street is (`roads::Place`): towns 1, named villages 2, the rest 3; and where
    // the named forts stand, so their keeps rank with the named villages.
    let mut street_rank: Vec<u8> = Vec::new();
    let mut named_forts: Vec<(f32, f32)> = Vec::new();
    for s in &p.settlements {
        let at = if s.kind == "city" {
            city_at.as_ref().map(|c| (c.0, c.1))
        } else {
            settle(&mut l, &mut srng, s).map(|(at, ends)| {
                if let Some(e) = ends {
                    streets.push(e);
                    street_rank.push(if s.kind == "town" { 1 } else { 2 });
                }
                if s.kind == "fort" {
                    named_forts.push(at);
                }
                at
            })
        };
        let mut o = json!({ "t": s.kind, "asked": [r1(s.at.0), r1(s.at.1)], "at": at.map(|a| json!([r1(a.0), r1(a.1)])) });
        if let Some(n) = &s.name {
            o["name"] = json!(n);
        }
        settled.push(o);
    }
    let per = size * size / 1_000_000.0;
    // How many of a thing: the usual number for the size times the recipe's dial (at least one when it is on).
    let n = |usual: f32, dial: f32| if dial <= 0.0 { 0 } else { ((per * usual * dial).round() as usize).max(1) };
    for _ in 0..n(2.5, p.villages) {
        if let Some(ends) = village(&mut l, &mut rng) {
            streets.push(ends);
        }
    }
    for _ in 0..n(2.0, p.forts) {
        l.scatter(&mut rng, "keep", (18.0, 36.0), (16.0, 32.0), 24.0);
    }
    for _ in 0..n(7.0, p.crags) {
        l.scatter(&mut rng, "crag", (14.0, 45.0), (14.0, 45.0), 12.0);
    }
    for _ in 0..n(3.5, p.lakes) {
        l.scatter(&mut rng, "lake", (18.0, 48.0), (16.0, 40.0), 16.0);
    }
    // Hand edits go in before the land is shaped round the layout, so what they add gets level ground, a clear
    // patch and rivers that bend round it, as anything the seed laid out does. Their own random stream keeps the
    // rest of the world the same when an edit is added.
    let mut erng = Rng(p.seed ^ 0xED17);
    for e in &p.edits {
        l.apply(e, &mut erng);
    }
    // A big world's mountains rise where its crags stand thick (and its regions vary): known before anything is set on
    // the ground.
    if size > roads::MAX_NETWORK_SIZE {
        let crags: Vec<Box4> = l.things.iter().filter(|s| s.t == "crag").map(|s| s.b).collect();
        land.relief = Some(Rc::new(Relief::new(size, &crags)));
    }
    let land = land;
    // Everything stands on the ground its middle is on; a city's buildings all stand on the city's level.
    let city_base = l.things.iter().find(|s| s.t == "city").map(|s| land.raw((s.b[0] + s.b[2]) / 2.0, (s.b[1] + s.b[3]) / 2.0));
    let city_box = l.things.iter().find(|s| s.t == "city").map(|s| s.b);
    for s in &mut l.things {
        s.base = match (city_box, city_base) {
            (Some(cb), Some(h)) if overlaps(&cb, &s.b, 0.0) => h,
            _ => land.raw((s.b[0] + s.b[2]) / 2.0, (s.b[1] + s.b[3]) / 2.0),
        };
    }
    // Lakes that touch are one water (a big lake is laid as strips): all at the lowest level among them.
    let lakes: Vec<usize> = (0..l.things.len()).filter(|&i| l.things[i].t == "lake").collect();
    let mut group: Vec<usize> = (0..lakes.len()).collect();
    fn root(g: &mut [usize], mut i: usize) -> usize {
        while g[i] != i {
            g[i] = g[g[i]];
            i = g[i];
        }
        i
    }
    for a in 0..lakes.len() {
        for b in a + 1..lakes.len() {
            if overlaps(&l.things[lakes[a]].b, &l.things[lakes[b]].b, 1.0) {
                let (ra, rb) = (root(&mut group, a), root(&mut group, b));
                group[ra] = rb;
            }
        }
    }
    let mut low: HashMap<usize, f32> = HashMap::new();
    for k in 0..lakes.len() {
        let r = root(&mut group, k);
        let e = low.entry(r).or_insert(f32::MAX);
        *e = e.min(l.things[lakes[k]].base);
    }
    for k in 0..lakes.len() {
        let r = root(&mut group, k);
        l.things[lakes[k]].base = low[&r];
    }
    let rv = if p.courses.is_empty() { rivers(&land, &l, &mut rng, p.rivers) } else { courses(&land, &p.courses, p.seed) };
    let ri = RiverIndex::new(&rv);
    // Roads, once the rivers are known (they cross them as little as they can), and then the houses that line the
    // roads out of the city's gates. Their own random stream leaves everything else as it was.
    let (mut road_list, mut road_cells, fords) = if p.roads {
        let mut net = roads::Net::new(&land, &l, &rv, &ri);
        let mut places = Vec::new();
        if let Some((cx, cy, h, plaza, streets)) = &city_at {
            for (dx, dy) in [(0.0, -1.0), (0.0, 1.0), (-1.0, 0.0), (1.0, 0.0)] {
                let out = (cx + dx * (h + 18.0), cy + dy * (h + 18.0));
                let inn = (cx + dx * plaza / 2.0, cy + dy * plaza / 2.0);
                net.lay(roads::Road { half: roads::AVENUE_HALF, pts: vec![out, inn] });
            }
            for s in streets {
                net.lay(roads::Road { half: roads::STREET_HALF, pts: s.to_vec() });
            }
        }
        let big = size > roads::MAX_NETWORK_SIZE;
        if big {
            if let Some((cx, cy, h, _, _)) = &city_at {
                let g = |dx: f32, dy: f32| (cx + dx * (h + 18.0), cy + dy * (h + 18.0));
                places.push(roads::Place::City([g(0.0, -1.0), g(0.0, 1.0), g(-1.0, 0.0), g(1.0, 0.0)]));
            }
        }
        places.extend(streets.iter().enumerate().map(|(i, &e)| roads::Place::Village(e, street_rank.get(i).copied().unwrap_or(3))));
        // A fort's track comes to its door, on the side facing the middle of the world.
        for s in l.things.iter().filter(|s| s.t == "keep") {
            let (kx, ky) = ((s.b[0] + s.b[2]) / 2.0, (s.b[1] + s.b[3]) / 2.0);
            let (mx, my) = city_at.as_ref().map_or((size / 2.0, size / 2.0), |c| (c.0, c.1));
            let (dx, dy) = (mx - kx, my - ky);
            let at = if dx.abs() > dy.abs() { (if dx > 0.0 { s.b[2] + 8.0 } else { s.b[0] - 8.0 }, ky) } else { (kx, if dy > 0.0 { s.b[3] + 8.0 } else { s.b[1] - 8.0 }) };
            let named = named_forts.iter().any(|f| (f.0 - kx).hypot(f.1 - ky) < 60.0);
            places.push(roads::Place::Fort(at, if named { 2 } else { 4 }));
        }
        let mut rrng = Rng(p.seed ^ 0x40AD);
        let centre = city_at.as_ref().map_or((size / 2.0, size / 2.0), |c| (c.0, c.1));
        if big {
            roads::network_big(&mut net, &places, &mut rrng);
        } else {
            roads::network(&mut net, &places, &mut rrng, centre);
        }
        let fords = roads::fords(&net);
        let roads::Net { roads: list, cells, .. } = net;
        (list, cells, fords)
    } else {
        (Vec::new(), roads::Cells::default(), Vec::new())
    };
    if let Some(&(cx, cy, h, _, _)) = city_at.as_ref() {
        let mut srng = Rng(p.seed ^ 0x5B5B);
        let city_box = [cx - h - 10.0, cy - h - 10.0, cx + h + 10.0, cy + h + 10.0];
        for r in road_list.iter().filter(|r| r.half >= roads::MAIN_HALF) {
            for (x, y, a) in roads::along(r, 16.0) {
                let gate = (x - cx).abs().max((y - cy).abs()) - h;
                if !(10.0..160.0).contains(&gate) || srng.f() > 0.75 - gate / 400.0 {
                    continue;
                }
                // A house either side, its front a little back from the road, squared to whichever way it runs more.
                for side in [-1.0f32, 1.0] {
                    let (w, d) = (srng.range(9.0, 14.0), srng.range(8.0, 11.0));
                    let off = r.half + 5.0 + d / 2.0;
                    let (nx, ny) = (-a.sin() * side, a.cos() * side);
                    let (hx, hy) = (x + nx * off, y + ny * off);
                    let (bw, bd) = if a.cos().abs() > a.sin().abs() { (w, d) } else { (d, w) };
                    let b = [hx - bw / 2.0, hy - bd / 2.0, hx + bw / 2.0, hy + bd / 2.0];
                    let wet = |x: f32, y: f32| ri.at(&rv, x, y).is_some_and(|(d, _)| d < RIVER_HALF + RIVER_LIP + 4.0);
                    if overlaps(&b, &city_box, 0.0) || !l.free(&b, 2.0) || wet(hx, hy) {
                        continue;
                    }
                    if [(b[0], b[1]), (b[2], b[1]), (b[0], b[3]), (b[2], b[3]), (hx, hy)].iter().any(|&(px, py)| road_cells.near(px, py, 0.0)) {
                        continue;
                    }
                    let v = srng.v();
                    l.add("house", b, v, true);
                    l.things.last_mut().unwrap().base = land.raw(hx, hy);
                }
            }
        }
    }
    // A big world's farms: farmsteads along the lanes, fields round them and the villages, hedgerows between.
    let farms = if size > roads::MAX_NETWORK_SIZE && p.roads {
        let city = city_at.as_ref().map(|&(cx, cy, h, _, _)| [cx - h, cy - h, cx + h, cy + h]);
        let g = fields::Ground { land: &land, rivers: &rv, ri: &ri, roads: &road_cells, city };
        let mut frng = Rng(p.seed ^ 0xFA4E);
        fields::lay(&mut l, &g, &road_list, &streets, &mut frng)
    } else {
        fields::Farms { fields: Vec::new(), tracks: Vec::new(), hedges: Vec::new() }
    };
    for t in farms.tracks {
        road_cells.add(&t, road_list.len());
        road_list.push(t);
    }
    let in_field = fields::FieldIndex::new(&farms.fields);
    if p.tarns > 0.0 && land.coast.is_some() {
        tarns(&mut l, &land, &rv, &ri, &road_cells, &in_field, p.seed, p.tarns);
    }
    // Things by 64 unit cell (padded), so each height sample checks only those nearby.
    let mut cells: HashMap<(i32, i32), Vec<usize>> = HashMap::new();
    for (i, s) in l.things.iter().enumerate() {
        let pad = 16.0;
        for cx in ((s.b[0] - pad) / 64.0).floor() as i32..=((s.b[2] + pad) / 64.0).floor() as i32 {
            for cy in ((s.b[1] - pad) / 64.0).floor() as i32..=((s.b[3] + pad) / 64.0).floor() as i32 {
                cells.entry((cx, cy)).or_default().push(i);
            }
        }
    }
    let empty = Vec::new();
    let h_at = |x: f32, y: f32| height(&land, &l, cells.get(&((x / 64.0).floor() as i32, (y / 64.0).floor() as i32)).unwrap_or(&empty), &rv, &ri, &road_cells, x, y);

    // Heightfield over the world plus a margin past each edge, where the mountains are.
    let margin = 256.0f32.min(size / 4.0).max(64.0);
    // Big worlds keep their heights twice as fine (hills and ranges need it), at four times the bytes.
    let cell = (4.0f32).max((size + 2.0 * margin) / if size > roads::MAX_NETWORK_SIZE { 2048.0 } else { 1024.0 });
    let n = ((size + 2.0 * margin) / cell).ceil() as usize + 1;
    let mut hs = Vec::with_capacity(n * n);
    for j in 0..n {
        for i in 0..n {
            hs.push(h_at(-margin + i as f32 * cell, -margin + j as f32 * cell));
        }
    }
    if p.detail > 0.0 || p.drama > 0.0 {
        relief_detail(&mut hs, n, -margin, cell, &l, &land, &rv, &road_cells, &in_field, p.seed, p.detail, p.drama, &p.keep);
    }
    let (lo, hi) = hs.iter().fold((f32::MAX, f32::MIN), |(a, b), &v| (a.min(v), b.max(v)));
    let span = (hi - lo).max(1e-3);
    let mut bytes = Vec::with_capacity(hs.len() * 2);
    for v in &hs {
        bytes.extend_from_slice(&(((v - lo) / span * 65535.0).round() as u16).to_le_bytes());
    }

    // Scenery: forests where a slow noise says so, meadows elsewhere, kept off water, buildings and streets;
    // a belt of forest just past the edge and rocks on the mountains beyond.
    let mut objects: Vec<String> = Vec::new();
    let mut solid = 0;
    for s in &l.things {
        let mut o = json!({ "t": s.t, "b": [r2(s.b[0]), r2(s.b[1]), r2(s.b[2]), r2(s.b[3])], "v": s.v, "y": r2(s.base) });
        if s.solid {
            o["solid"] = true.into();
            solid += 1;
        }
        objects.push(o.to_string());
    }
    let near_thing = |x: f32, y: f32, pad: f32| {
        cells.get(&((x / 64.0).floor() as i32, (y / 64.0).floor() as i32)).is_some_and(|v| {
            v.iter().any(|&i| {
                let s = &l.things[i];
                let p = if s.t == "city" { 0.0 } else { pad };
                x > s.b[0] - p && x < s.b[2] + p && y > s.b[1] - p && y < s.b[3] + p
            })
        })
    };
    let step = 16.0;
    let span_c = ((size + 2.0 * margin) / step) as i32;
    for j in 0..span_c {
        for i in 0..span_c {
            // Each patch has its own random stream, so an edit only changes the scenery where it is.
            let rng = &mut Rng(p.seed ^ (i as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ (j as u64).wrapping_mul(0xC2B2_AE3D_27D4_EB4F) ^ 0x5CE7);
            let (x, y) = (-margin + (i as f32 + rng.f()) * step, -margin + (j as f32 + rng.f()) * step);
            let out = (-x).max(x - size).max(-y).max(y - size);
            let forest = smooth(0.45, 0.7, fbm(x / 260.0, y / 260.0, p.seed + 50, 3)) * p.forest;
            let wood = p.forest.min(1.0);
            // With a coast, the world's edge is open sea: nothing grows at sea or on the beach.
            if land.coast.as_ref().is_some_and(|c| c.d(x, y) < 3.0) {
                continue;
            }
            // Fields are kept clear: their hedgerows are laid with them.
            if in_field.at(x, y) {
                continue;
            }
            // A big world's treeline: woods thin out up the mountains and stop short of the tops, which are rock and
            // scrub (the theme's snow lies above that).
            let high = if land.relief.is_some() && out <= 0.0 { smooth(40.0, 52.0, land.raw(x, y)) } else { 0.0 };
            let (t, s): (&str, f32) = if out > 70.0 {
                if rng.f() < 0.12 { ("spire", rng.range(2.5, 6.0)) } else { continue }
            } else if out > 25.0 {
                if rng.f() < 0.2 { ("boulder", rng.range(2.5, 6.0)) } else { continue }
            } else if out > -12.0 && rng.f() < 0.85 * wood {
                ("tree", rng.range(1.3, 1.9))
            } else if high > 0.0 && rng.f() < high {
                // Above the trees: bare rock, and now and then a stunted bush.
                let roll = rng.f();
                if roll < 0.12 {
                    ("rock", rng.range(1.4, 2.6))
                } else if roll < 0.2 {
                    ("bush", rng.range(1.6, 2.4))
                } else {
                    continue;
                }
            } else {
                let roll = rng.f();
                if roll < 0.05 * wood + 0.6 * forest {
                    (if rng.f() < 0.07 { "tree_bare" } else { "tree" }, rng.range(1.3, 1.9))
                } else if roll < 0.2 + 0.6 * forest {
                    ("bush", rng.range(2.2, 4.0))
                } else if roll < 0.27 + 0.6 * forest {
                    ("rock", rng.range(1.2, 2.2))
                } else {
                    continue;
                }
            };
            let tree = t.starts_with("tree");
            let (turn, v) = (rng.range(0.0, std::f32::consts::TAU), rng.v());
            // A bush is solid as far as its leaves, so it keeps that much further off.
            let leaves = if t == "bush" { scenery_half(t, s, v).unwrap_or(0.0) } else { 0.0 };
            if out <= 0.0 && near_thing(x, y, if tree { 7.0 } else { 2.5 + leaves }) {
                continue;
            }
            if ri.at(&rv, x, y).is_some_and(|(d, _)| d < RIVER_HALF + RIVER_LIP + 2.0 + leaves) {
                continue;
            }
            if out <= 0.0 && road_cells.near(x, y, if tree { 4.0 } else { 2.0 + leaves }) {
                continue;
            }
            let mut o = json!({ "t": t, "p": [r1(x), r1(y)], "s": r2(s), "r": r2(turn), "v": v });
            // Trunks and stones are solid where they stand (bushes are walked through): a square footprint the
            // size of the trunk or stone, if it is inside the world, where the engine makes it a wall. `scenery`
            // tells clients this file draws it, so they add no block of their own.
            if let Some(h) = scenery_half(t, s, v) {
                let (x0, y0, x1, y1) = (r2(x - h), r2(y - h), r2(x + h), r2(y + h));
                if x0 >= 0.0 && y0 >= 0.0 && x1 <= size as f64 && y1 <= size as f64 {
                    o["solid"] = true.into();
                    o["scenery"] = true.into();
                    o["b"] = json!([x0, y0, x1, y1]);
                    solid += 1;
                }
            }
            objects.push(o.to_string());
        }
    }
    for f in &farms.fields {
        let q: Vec<f64> = f.q.iter().flat_map(|&(x, y)| [r1(x), r1(y)]).collect();
        let (cx, cy) = (f.q.iter().map(|p| p.0).sum::<f32>() / 4.0, f.q.iter().map(|p| p.1).sum::<f32>() / 4.0);
        objects.push(json!({ "t": "field", "p": [r1(cx), r1(cy)], "q": q, "k": f.kind, "r": r2(f.furrow), "v": (cx.to_bits() ^ cy.to_bits().rotate_left(7)) }).to_string());
    }
    let mut hrng = Rng(p.seed ^ 0x4ED6);
    let drawn: Vec<(f32, u32)> = farms.hedges.iter().map(|_| (hrng.range(0.0, std::f32::consts::TAU), hrng.v())).collect();
    let halves = hedge_halves(&farms.hedges.iter().zip(&drawn).map(|(&(t, x, y, s), &(_, v))| (t, x, y, scenery_half(t, s, v))).collect::<Vec<_>>());
    for (k, &(t, x, y, s)) in farms.hedges.iter().enumerate() {
        let (turn, v) = drawn[k];
        let mut o = json!({ "t": t, "p": [r1(x), r1(y)], "s": r2(s), "r": r2(turn), "v": v });
        if let Some(h) = halves[k] {
            let (x0, y0, x1, y1) = (r2(x - h), r2(y - h), r2(x + h), r2(y + h));
            o["solid"] = true.into();
            o["scenery"] = true.into();
            o["b"] = json!([x0, y0, x1, y1]);
            solid += 1;
        }
        objects.push(o.to_string());
    }
    for &(x, y, a) in &fords {
        objects.push(json!({ "t": "ford", "p": [r1(x), r1(y)], "r": r2(a), "v": (x.to_bits() ^ y.to_bits()) }).to_string());
    }
    // The open sea, past the shallows, is solid (nobody walks the sea floor); it is drawn as water, so it is scenery.
    if let Some(c) = &coast {
        for b in coast::sea_boxes(c, size, SHALLOWS) {
            objects.push(json!({ "t": "sea", "b": [r2(b[0]), r2(b[1]), r2(b[2]), r2(b[3])], "solid": true, "scenery": true, "v": 0, "y": SEA_LEVEL }).to_string());
            solid += 1;
        }
    }
    let roads: Vec<Value> = road_list
        .iter()
        .map(|r| json!({ "half_width": r.half, "pts": r.pts.iter().map(|&(x, y)| json!([r1(x), r1(y)])).collect::<Vec<_>>() }))
        .collect();
    // Water surfaces: lakes laid overlapping (strips of one) are cut back to the middle of where they overlap, so two
    // surfaces never lie on top of each other.
    let mut wet: Vec<Box4> = l.things.iter().filter(|s| s.t == "lake").map(|s| s.b).collect();
    let levels: Vec<f32> = l.things.iter().filter(|s| s.t == "lake").map(|s| s.base - 0.45).collect();
    for a in 0..wet.len() {
        for b in a + 1..wet.len() {
            let (p, q) = (wet[a], wet[b]);
            let (ox, oy) = (p[2].min(q[2]) - p[0].max(q[0]), p[3].min(q[3]) - p[1].max(q[1]));
            if ox <= 0.0 || oy <= 0.0 || !thin_overlap(&p, &q) {
                continue;
            }
            // Cut across the thinner way of the overlap: that is the way the two run on from each other.
            if oy <= ox {
                let mid = (p[1].max(q[1]) + p[3].min(q[3])) / 2.0;
                if p[1] < q[1] { wet[a][3] = mid; wet[b][1] = mid } else { wet[b][3] = mid; wet[a][1] = mid }
            } else {
                let mid = (p[0].max(q[0]) + p[2].min(q[2])) / 2.0;
                if p[0] < q[0] { wet[a][2] = mid; wet[b][0] = mid } else { wet[b][2] = mid; wet[a][0] = mid }
            }
        }
    }
    let lakes: Vec<Value> = wet.iter().zip(&levels).map(|(b, lvl)| json!({ "b": [r2(b[0]), r2(b[1]), r2(b[2]), r2(b[3])], "level": r2(*lvl) })).collect();
    let rivers: Vec<Value> = rv
        .iter()
        .map(|r| json!({ "half_width": RIVER_HALF, "pts": r.pts.iter().map(|&(x, y, lvl)| json!([r1(x), r1(y), r2(water_level(lvl))])).collect::<Vec<_>>() }))
        .collect();
    let head = json!({
        "format": 1,
        "generator": format!("worldgen {} (fantasy)", env!("CARGO_PKG_VERSION")),
        "size": size,
        "seed": p.seed,
        "recipe": p.recipe(),
        "heights": { "x0": -margin, "y0": -margin, "cell": cell, "w": n, "h": n, "lo": lo, "hi": hi, "u16le": base64(&bytes) },
        "water": if coast.is_some() { json!({ "rivers": rivers, "lakes": lakes, "sea": { "level": SEA_LEVEL } }) } else { json!({ "rivers": rivers, "lakes": lakes }) },
        "roads": roads,
        "settled": settled,
        "objects": [],
    });
    let mut head = head;
    if !farms.fields.is_empty() {
        // Fields are in the objects (`t: "field"`): a theme draws those rather than making up its own round farms.
        head["farms"] = true.into();
    }
    Generated { head, objects, solid }
}

fn main() {
    let mut p = Params::default();
    let mut out = "world.json".to_string();
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut i = 0;
    while i < args.len() {
        let val = || args.get(i + 1).cloned().unwrap_or_else(|| usage());
        match args[i].as_str() {
            "--recipe" => {
                let path = val();
                let text = if path == "-" {
                    let mut t = String::new();
                    std::io::Read::read_to_string(&mut std::io::stdin(), &mut t).map(|_| t)
                } else {
                    std::fs::read_to_string(&path)
                };
                let v: Value = text.ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_else(|| fail(&format!("{path}: not a JSON recipe")));
                // A whole world file works as a recipe too: it carries the one it was made from.
                let r = if v.get("format").is_some() { v.get("recipe").cloned().unwrap_or(json!({})) } else { v };
                p = Params::from_recipe(&r).unwrap_or_else(|e| fail(&e));
            }
            "--size" => p.size = val().parse().unwrap_or_else(|_| usage()),
            "--seed" => p.seed = val().parse().unwrap_or_else(|_| usage()),
            "--out" => out = val(),
            "--no-city" => {
                p.city = false;
                i += 1;
                continue;
            }
            _ => usage(),
        }
        i += 2;
    }
    if !(64.0..=65536.0).contains(&p.size) {
        usage();
    }
    let w = build(&p);
    // Written beside the target and renamed into place, so a reader never sees half a file.
    let tmp = format!("{out}.tmp");
    let written = std::fs::File::create(&tmp).and_then(|f| {
        let mut f = std::io::BufWriter::with_capacity(1 << 20, f);
        let n = w.write(&mut f)?;
        std::io::Write::flush(&mut f)?;
        Ok(n)
    });
    let n = written.and_then(|n| std::fs::rename(&tmp, &out).map(|_| n)).unwrap_or_else(|e| {
        let _ = std::fs::remove_file(&tmp);
        eprintln!("{out}: {e}");
        std::process::exit(1)
    });
    let water = &w.head["water"];
    println!("wrote {out}: {} KB, {} objects ({} solid), {} rivers, {} lakes", n / 1024, w.objects(), w.solid, water["rivers"].as_array().map_or(0, |a| a.len()), water["lakes"].as_array().map_or(0, |a| a.len()));
}

fn usage() -> ! {
    eprintln!("usage: worldgen [--recipe FILE|-] [--size 2048] [--seed 1] [--out world.json] [--no-city]");
    std::process::exit(2)
}

fn fail(msg: &str) -> ! {
    eprintln!("worldgen: {msg}");
    std::process::exit(1)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn world(size: f32, seed: u64) -> Value {
        generate(&Params { size, seed, ..Params::default() })
    }

    fn count(w: &Value, t: &str) -> usize {
        w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == t).count()
    }

    #[test]
    fn a_recipe_round_trips_through_the_world_file() {
        let r = json!({ "size": 1024, "seed": 9, "city": false, "villages": 2, "forest": 0.5, "rivers": 3,
            "edits": [{ "remove": [10, 10] }, { "add": { "t": "tower", "b": [500, 500, 490, 512] } }] });
        let p = Params::from_recipe(&r).unwrap();
        assert_eq!(p.edits[1], Edit::Add("tower", [490.0, 500.0, 500.0, 512.0]), "corners are put in order");
        let w = generate(&p);
        let again = Params::from_recipe(&w["recipe"]).unwrap();
        assert_eq!(generate(&again).to_string(), w.to_string());
        assert_eq!(w["water"]["rivers"].as_array().unwrap().len(), 3);
        assert_eq!(count(&w, "city"), 0);
        for bad in [json!({ "size": 10 }), json!({ "forest": -1 }), json!({ "edits": [{ "add": { "t": "spaceship", "b": [0, 0, 9, 9] } }] }), json!({ "edits": [{ "move": 1 }] })] {
            assert!(Params::from_recipe(&bad).is_err(), "{bad}");
        }
    }

    fn roads_of(w: &Value) -> Vec<(f32, Vec<(f32, f32)>)> {
        w["roads"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| (r["half_width"].as_f64().unwrap() as f32, r["pts"].as_array().unwrap().iter().map(|p| (p[0].as_f64().unwrap() as f32, p[1].as_f64().unwrap() as f32)).collect()))
            .collect()
    }

    /// Points along a road's centre line, every unit or so.
    fn samples(pts: &[(f32, f32)]) -> Vec<(f32, f32)> {
        let mut out = Vec::new();
        for w in pts.windows(2) {
            let n = ((w[1].0 - w[0].0).hypot(w[1].1 - w[0].1)).ceil().max(1.0) as i32;
            out.extend((0..=n).map(|k| (w[0].0 + (w[1].0 - w[0].0) * k as f32 / n as f32, w[0].1 + (w[1].1 - w[0].1) * k as f32 / n as f32)));
        }
        out
    }

    #[test]
    fn a_city_of_districts_changes_nothing_outside_its_wall() {
        let r = json!({ "size": 4096, "seed": 7, "villages": 0.5, "settlements": [{ "t": "city", "at": [2000, 2000], "side": 600 }] });
        let grid = generate(&Params::from_recipe(&r).unwrap());
        let mut r2 = r.clone();
        r2["city_plan"] = json!(2);
        let plan = Params::from_recipe(&r2).unwrap();
        assert_eq!(plan.recipe()["city_plan"], 2);
        let made = generate(&plan);
        let (a, b) = (grid, made);
        let inside = |o: &Value| o["b"].as_array().is_some_and(|b| b[0].as_f64().unwrap() > 1690.0 && b[2].as_f64().unwrap() < 2310.0 && b[1].as_f64().unwrap() > 1690.0 && b[3].as_f64().unwrap() < 2310.0);
        let outside = |w: &Value| w["objects"].as_array().unwrap().iter().filter(|o| !inside(o)).cloned().collect::<Vec<_>>();
        assert_eq!(outside(&a), outside(&b), "the country is as it was");
        let objs: Vec<&Value> = b["objects"].as_array().unwrap().iter().filter(|o| inside(o)).collect();
        let count = |t: &str| objs.iter().filter(|o| o["t"] == t).count();
        assert!(count("house") > 500, "{} houses", count("house"));
        assert_eq!((count("cathedral"), count("castle"), count("monument"), count("gallows"), count("fountain")), (1, 1, 1, 1, 1));
        assert_eq!(count("hall"), 4);
        for d in ["district_citadel", "district_noble", "district_merchant", "district_close", "district_craft", "district_slum"] {
            assert_eq!(count(d), 1, "{d}");
        }
        // Nothing solid stands in anything else solid (towers sit on their walls, as they always have).
        let solid: Vec<(String, [f64; 4])> = objs.iter().filter(|o| o["solid"] == true).map(|o| {
            let b = o["b"].as_array().unwrap();
            (o["t"].as_str().unwrap().to_string(), [b[0].as_f64().unwrap(), b[1].as_f64().unwrap(), b[2].as_f64().unwrap(), b[3].as_f64().unwrap()])
        }).collect();
        for (i, (ta, x)) in solid.iter().enumerate() {
            for (tb, y) in &solid[i + 1..] {
                if ta == "tower" || tb == "tower" || (ta == "wall" && tb == "wall") {
                    continue;
                }
                assert!(!(x[0] < y[2] - 0.01 && x[2] > y[0] + 0.01 && x[1] < y[3] - 0.01 && x[3] > y[1] + 0.01), "{ta} {x:?} stands in {tb} {y:?}");
            }
        }
        // The square is where it was, and open but for the monument.
        let sq = objs.iter().find(|o| o["t"] == "square").unwrap()["b"].as_array().unwrap().iter().map(|n| n.as_f64().unwrap()).collect::<Vec<_>>();
        assert_eq!(sq, vec![1928.0, 1928.0, 2072.0, 2072.0]);
        assert!(!solid.iter().any(|(t, x)| t != "monument" && x[0] < sq[2] && x[2] > sq[0] && x[1] < sq[3] && x[3] > sq[1]));
    }

    #[test]
    fn roads_join_every_village_and_fort_to_the_city_and_go_round_what_is_solid() {
        for seed in [1, 1066] {
            let w = world(2048.0, seed);
            let roads = roads_of(&w);
            assert!(roads.len() > 20, "seed {seed}: {} roads", roads.len());
            // Roads that share a 4 unit cell are joined; every road should be joined to every other.
            let mut owner: HashMap<(i32, i32), usize> = HashMap::new();
            let mut parent: Vec<usize> = (0..roads.len()).collect();
            fn find(p: &mut Vec<usize>, i: usize) -> usize {
                if p[i] != i {
                    let r = find(p, p[i]);
                    p[i] = r;
                }
                p[i]
            }
            for (i, (half, pts)) in roads.iter().enumerate() {
                for (x, y) in samples(pts) {
                    let reach = (half / 4.0).ceil() as i32 + 1;
                    for dj in -reach..=reach {
                        for di in -reach..=reach {
                            let c = ((x / 4.0).floor() as i32 + di, (y / 4.0).floor() as i32 + dj);
                            if let Some(&j) = owner.get(&c) {
                                let (a, b) = (find(&mut parent, i), find(&mut parent, j));
                                parent[a] = b;
                            } else if di.abs() <= 1 && dj.abs() <= 1 {
                                owner.insert(c, i);
                            }
                        }
                    }
                }
            }
            let root = find(&mut parent, 0);
            let apart = (0..roads.len()).filter(|&i| find(&mut parent, i) != root).count();
            assert!(apart <= roads.len() / 10, "seed {seed}: {apart} of {} roads are not joined to the rest", roads.len());
            let solids: Vec<[f32; 4]> = w["objects"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|o| o["solid"] == true)
                .map(|o| {
                    let b = o["b"].as_array().unwrap();
                    [0, 1, 2, 3].map(|k| b[k].as_f64().unwrap() as f32)
                })
                .collect();
            for (_, pts) in &roads {
                for (x, y) in samples(pts) {
                    assert!(!solids.iter().any(|b| x > b[0] + 0.5 && x < b[2] - 0.5 && y > b[1] + 0.5 && y < b[3] - 0.5), "seed {seed}: a road runs through something solid at ({x}, {y})");
                }
            }
        }
    }

    #[test]
    fn a_big_world_has_tiered_roads_farms_and_fields() {
        // Past the fine-grid limit: highways between the city and the towns, lanes and tracks, and farms.
        let p = Params::from_recipe(&json!({
            "size": 17000, "seed": 3, "villages": 0.3, "forts": 0.2, "crags": 0.2, "lakes": 0.2, "forest": 0.6,
            "settlements": [
                { "t": "city", "at": [8500, 8500], "name": "Capital" },
                { "t": "town", "at": [3500, 4000], "name": "West" },
                { "t": "town", "at": [13500, 12500], "name": "East" },
                { "t": "village", "at": [8000, 14000], "name": "South" }
            ]
        }))
        .unwrap();
        let w = generate(&p);
        let roads = roads_of(&w);
        let wide = |lo: f32, hi: f32| roads.iter().filter(|(h, _)| (lo..=hi).contains(h)).count();
        assert!(wide(3.4, 3.6) >= 2, "highways between the city and the towns");
        assert!(wide(1.7, 1.9) > 0 && wide(1.2, 1.4) > 0, "lanes and farm tracks");
        assert_eq!(w["farms"], true);
        let fields: Vec<&Value> = w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == "field").collect();
        assert!(fields.len() > 100, "{} fields", fields.len());
        // A field is never laid over a road: no road runs through its middle.
        for f in fields.iter().step_by(7) {
            let (x, y) = (f["p"][0].as_f64().unwrap() as f32, f["p"][1].as_f64().unwrap() as f32);
            for (half, pts) in &roads {
                assert!(!samples(pts).iter().any(|s| (s.0 - x).hypot(s.1 - y) < *half), "a road through the field at ({x}, {y})");
            }
            assert_eq!(f["q"].as_array().unwrap().len(), 8);
        }
    }

    #[test]
    fn villages_line_a_street_and_roads_can_be_left_out() {
        let w = world(2048.0, 5);
        assert!(count(&w, "house") > 150, "{} houses", count(&w, "house"));
        let trees: Vec<(f32, f32)> = w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == "tree").map(|o| (o["p"][0].as_f64().unwrap() as f32, o["p"][1].as_f64().unwrap() as f32)).collect();
        for (half, pts) in roads_of(&w) {
            for (x, y) in samples(&pts).into_iter().step_by(4) {
                assert!(!trees.iter().any(|t| (t.0 - x).hypot(t.1 - y) < half), "a tree stands on the road at ({x}, {y})");
            }
        }
        let p = Params::from_recipe(&json!({ "size": 2048, "seed": 5, "roads": false })).unwrap();
        let bare = generate(&p);
        assert!(roads_of(&bare).is_empty() && count(&bare, "ford") == 0);
        assert_eq!(bare["recipe"]["roads"], false);
    }

    #[test]
    fn a_coast_makes_an_island_and_the_recipe_puts_its_places_and_rivers_where_it_says() {
        let island = json!([[[300, 300], [1700, 300], [1700, 1700], [300, 1700]]]);
        let r = json!({ "size": 2048, "seed": 4, "villages": 0, "forts": 0, "coast": island,
            "river_courses": [[[1000, 600], [1000, 1000], [1000, 1800]]],
            "settlements": [{ "t": "city", "at": [700, 700], "side": 240, "name": "Áth Cliath" }, { "t": "town", "at": [1400, 1400], "name": "Corcaigh" },
                { "t": "village", "at": [600, 1400] }, { "t": "fort", "at": [1400, 600], "name": "Teamhair" }] });
        let p = Params::from_recipe(&r).unwrap();
        let w = generate(&p);
        assert_eq!(generate(&Params::from_recipe(&w["recipe"]).unwrap()).to_string(), w.to_string(), "the recipe round trips");
        assert_eq!(w["water"]["sea"]["level"], 0.0);
        // Every place went in, near where it was asked for, and says so by name.
        let settled = w["settled"].as_array().unwrap();
        assert_eq!(settled.len(), 4);
        for s in settled {
            let (a, b) = (&s["asked"], &s["at"]);
            let d = (a[0].as_f64().unwrap() - b[0].as_f64().unwrap()).hypot(a[1].as_f64().unwrap() - b[1].as_f64().unwrap());
            assert!(d < 120.0, "{s}");
        }
        assert_eq!(settled[0]["name"], "Áth Cliath");
        assert_eq!(count(&w, "city"), 1);
        // The sea is solid scenery, all of it well out from the shore; nothing else stands at sea.
        let objs = w["objects"].as_array().unwrap();
        let sea: Vec<&Value> = objs.iter().filter(|o| o["t"] == "sea").collect();
        assert!(!sea.is_empty() && sea.iter().all(|o| o["solid"] == true && o["scenery"] == true));
        for o in objs.iter().filter(|o| o["t"] == "house" || o["t"] == "tree") {
            let (x, y) = if o["t"] == "tree" { (o["p"][0].as_f64().unwrap(), o["p"][1].as_f64().unwrap()) } else { ((o["b"][0].as_f64().unwrap() + o["b"][2].as_f64().unwrap()) / 2.0, (o["b"][1].as_f64().unwrap() + o["b"][3].as_f64().unwrap()) / 2.0) };
            assert!((300.0..=1700.0).contains(&x) && (300.0..=1700.0).contains(&y), "a {} at sea at ({x}, {y})", o["t"]);
        }
        // The river follows its course, and no house stands in it.
        let river = &w["water"]["rivers"][0]["pts"];
        assert!(river.as_array().unwrap().iter().all(|p| (p[0].as_f64().unwrap() - 1000.0).abs() < 40.0));
        for o in objs.iter().filter(|o| o["t"] == "house") {
            let b = o["b"].as_array().unwrap();
            assert!(!(b[0].as_f64().unwrap() < 1005.0 && b[2].as_f64().unwrap() > 995.0 && b[1].as_f64().unwrap() > 650.0 && b[3].as_f64().unwrap() < 1650.0), "a house in the river: {o}");
        }
        assert!(Params::from_recipe(&json!({ "settlements": [{ "t": "castle", "at": [1, 1] }] })).is_err());
        assert!(Params::from_recipe(&json!({ "coast": [[[1, 1], [2, 2]]] })).is_err(), "a coast needs three points");
    }

    #[test]
    fn dials_change_how_much_of_each_thing_there_is() {
        // Without the city, whose streets of houses would swamp the villages' count.
        let base = generate(&Params { size: 2048.0, seed: 4, city: false, ..Params::default() });
        let more = generate(&Params { size: 2048.0, seed: 4, city: false, villages: 3.0, crags: 0.0, forest: 0.0, ..Params::default() });
        assert!(count(&more, "house") > count(&base, "house") * 2, "{} vs {}", count(&more, "house"), count(&base, "house"));
        assert_eq!(count(&more, "crag"), 0);
        assert!(count(&more, "tree") < count(&base, "tree") / 3, "{} vs {}", count(&more, "tree"), count(&base, "tree"));
    }

    #[test]
    fn edits_add_and_remove_footprints_and_the_land_is_shaped_round_them() {
        let base = world(2048.0, 6);
        let house = base["objects"].as_array().unwrap().iter().find(|o| o["t"] == "house").unwrap().clone();
        let b: Vec<f32> = house["b"].as_array().unwrap().iter().map(|v| v.as_f64().unwrap() as f32).collect();
        let (mx, my) = ((b[0] + b[2]) / 2.0, (b[1] + b[3]) / 2.0);
        let p = Params {
            size: 2048.0,
            seed: 6,
            edits: vec![Edit::Remove(mx, my), Edit::Add("castle", [100.0, 100.0, 160.0, 150.0])],
            ..Params::default()
        };
        let w = generate(&p);
        let objs = w["objects"].as_array().unwrap();
        assert!(!objs.iter().any(|o| o["b"] == house["b"]), "the house is gone");
        let castle = objs.iter().find(|o| o["t"] == "castle" && o["b"][0] == 100.0).expect("the castle is there");
        assert_eq!(castle["solid"], true);
        // Nothing solid overlaps it and no tree stands on it.
        for o in objs {
            if let Some(q) = o["p"].as_array() {
                let (x, y) = (q[0].as_f64().unwrap(), q[1].as_f64().unwrap());
                assert!(!(x > 100.0 && x < 160.0 && y > 100.0 && y < 150.0), "a {} at {x},{y}", o["t"]);
            } else if o["solid"] == true && o["t"] != "castle" {
                let ob = o["b"].as_array().unwrap();
                let ov = ob[0].as_f64().unwrap() < 160.0 && ob[2].as_f64().unwrap() > 100.0 && ob[1].as_f64().unwrap() < 150.0 && ob[3].as_f64().unwrap() > 100.0;
                assert!(!ov, "{} overlaps the castle", o["t"]);
            }
        }
        assert_eq!(count(&w, "house"), count(&base, "house") - 1);
        // Edits are local: rivers that do not pass the castle keep their course, and trees far from it stay put.
        let tree_far = |w: &Value| w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == "tree" && o["p"][0].as_f64().unwrap() > 1200.0 && o["p"][1].as_f64().unwrap() > 1200.0).count();
        assert_eq!(tree_far(&w), tree_far(&base));
        let same = (0..w["water"]["rivers"].as_array().unwrap().len()).filter(|&k| w["water"]["rivers"][k] == base["water"]["rivers"][k]).count();
        assert!(same >= 1, "every river moved");
    }

    #[test]
    fn same_seed_same_world_different_seed_different_world() {
        assert_eq!(world(1024.0, 7).to_string(), world(1024.0, 7).to_string());
        assert_ne!(world(1024.0, 7).to_string(), world(1024.0, 8).to_string());
    }

    #[test]
    fn solids_are_inside_the_world_and_do_not_overlap() {
        let w = world(2048.0, 3);
        // Fortifications are meant to meet: wall runs overlap at corners and towers straddle them, so they are
        // left out here.
        // Scenery (trunks, stones, bushes) may touch other scenery: a bush's leaves grow into its neighbour's.
        let solids: Vec<([f64; 4], bool)> = w["objects"].as_array().unwrap().iter().filter(|o| o["solid"] == true && o["t"] != "tower" && o["t"] != "wall").map(|o| {
            let b = o["b"].as_array().unwrap();
            ([b[0].as_f64().unwrap(), b[1].as_f64().unwrap(), b[2].as_f64().unwrap(), b[3].as_f64().unwrap()], o["scenery"] == true)
        }).collect();
        assert!(solids.len() > 100, "{} solids", solids.len());
        for (i, (a, sa)) in solids.iter().enumerate() {
            assert!(a[0] >= 0.0 && a[1] >= 0.0 && a[2] <= 2048.0 && a[3] <= 2048.0 && a[0] < a[2] && a[1] < a[3], "{a:?}");
            for (b, sb) in &solids[i + 1..] {
                if *sa && *sb {
                    continue;
                }
                // Terraced houses and the castle's towers share edges, which is not an overlap.
                let ov = a[0] < b[2] - 0.01 && a[2] > b[0] + 0.01 && a[1] < b[3] - 0.01 && a[3] > b[1] + 0.01;
                assert!(!ov, "{a:?} overlaps {b:?}");
            }
        }
    }

    #[test]
    fn lesser_relief_leaves_what_is_laid_out_where_it_was() {
        let base = Params { size: 20000.0, seed: 7, coast: vec![vec![(2000.0, 2000.0), (18000.0, 2000.0), (18000.0, 18000.0), (2000.0, 18000.0)]], ..Params::default() };
        let plain = generate(&base);
        let rich = generate(&Params { detail: 1.0, ..base });
        let things = |w: &Value| w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == "house" || o["t"] == "square").cloned().collect::<Vec<_>>();
        assert_eq!(things(&plain), things(&rich), "houses and squares stay where they were, at their heights");
        assert_eq!(plain["roads"], rich["roads"]);
        assert_ne!(plain["heights"]["u16le"], rich["heights"]["u16le"], "the open country changes");
    }

    /// The heights a world file keeps, decoded: (x0, cell, w, samples).
    fn heights_of(w: &Value) -> (f32, f32, usize, Vec<f32>) {
        let h = &w["heights"];
        let (lo, hi) = (h["lo"].as_f64().unwrap() as f32, h["hi"].as_f64().unwrap() as f32);
        let txt = h["u16le"].as_str().unwrap().as_bytes();
        let val = |c: u8| match c { b'A'..=b'Z' => c - b'A', b'a'..=b'z' => c - b'a' + 26, b'0'..=b'9' => c - b'0' + 52, b'+' => 62, _ => 63 } as u32;
        let mut bytes = Vec::new();
        for q in txt.chunks(4) {
            let n = q.iter().take_while(|&&c| c != b'=').count();
            let v = q.iter().take(n).enumerate().fold(0u32, |a, (i, &c)| a | val(c) << (18 - 6 * i));
            bytes.extend_from_slice(&[(v >> 16) as u8, (v >> 8) as u8, v as u8][..n.saturating_sub(1)]);
        }
        let hs = bytes.chunks_exact(2).map(|b| lo + (hi - lo) * u16::from_le_bytes([b[0], b[1]]) as f32 / 65535.0).collect();
        (h["x0"].as_f64().unwrap() as f32, h["cell"].as_f64().unwrap() as f32, h["w"].as_u64().unwrap() as usize, hs)
    }

    #[test]
    fn bold_relief_raises_the_country_and_leaves_what_is_laid_out_and_kept_where_it_was() {
        let base = Params { size: 20000.0, seed: 7, detail: 1.0, coast: vec![vec![(2000.0, 2000.0), (18000.0, 2000.0), (18000.0, 18000.0), (2000.0, 18000.0)]], ..Params::default() };
        let plain = generate(&base);
        let kept = [9000.0, 9000.0, 9400.0, 9400.0];
        let bold = generate(&Params { drama: 1.0, keep: vec![kept], ..base });
        let things = |w: &Value| w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == "house" || o["t"] == "square").cloned().collect::<Vec<_>>();
        assert_eq!(things(&plain), things(&bold), "houses and squares stay where they were, at their heights");
        assert_eq!(plain["roads"], bold["roads"]);
        let (x0, cell, n, a) = heights_of(&plain);
        let (_, _, _, b) = heights_of(&bold);
        let land: Vec<usize> = (0..a.len()).filter(|&k| a[k] > 3.0).collect();
        let moved = land.iter().filter(|&&k| (b[k] - a[k]).abs() > 5.0).count() as f32 / land.len() as f32;
        let hi = |h: &[f32]| land.iter().map(|&k| h[k]).fold(0.0f32, f32::max);
        assert!(moved > 0.3, "a third of the land changes by more than 5: {moved}");
        assert!(hi(&b) > hi(&a) * 1.4, "taller tops: {} against {}", hi(&b), hi(&a));
        let mut most = 0.0f32;
        for j in 0..n {
            for i in 0..n {
                let (x, y) = (x0 + i as f32 * cell, x0 + j as f32 * cell);
                if x >= kept[0] && x <= kept[2] && y >= kept[1] && y <= kept[3] {
                    most = most.max((a[j * n + i] - b[j * n + i]).abs()); // as it was, lesser relief and all
                }
            }
        }
        assert!(most < 0.05, "the kept ground moved {most}");
    }

    #[test]
    fn tarns_are_lakes_laid_in_open_country() {
        let base = Params { size: 20000.0, seed: 7, lakes: 0.0, villages: 0.2, coast: vec![vec![(2000.0, 2000.0), (18000.0, 2000.0), (18000.0, 18000.0), (2000.0, 18000.0)]], ..Params::default() };
        let lakes = |w: &Value| w["water"]["lakes"].as_array().unwrap().len();
        let (plain, wet) = (generate(&base), generate(&Params { tarns: 1.0, ..base.clone() }));
        assert!(lakes(&wet) >= lakes(&plain) + 5, "{} lakes, {} with tarns", lakes(&plain), lakes(&wet));
    }

    #[test]
    fn has_a_city_villages_rivers_and_scenery() {
        let w = world(2048.0, 1);
        let count = |t: &str| w["objects"].as_array().unwrap().iter().filter(|o| o["t"] == t).count();
        assert_eq!(count("city"), 1);
        assert!(count("house") > 100, "{} houses", count("house"));
        assert!(count("tree") > 1000, "{} trees", count("tree"));
        assert!(w["water"]["rivers"].as_array().unwrap().len() >= 2);
        let hs = &w["heights"];
        let n = hs["w"].as_u64().unwrap() * hs["h"].as_u64().unwrap();
        assert_eq!(hs["u16le"].as_str().unwrap().len() as u64, (n * 2).div_ceil(3) * 4);
    }

    #[test]
    fn base64_matches_the_standard() {
        assert_eq!(base64(b"Man"), "TWFu");
        assert_eq!(base64(b"Ma"), "TWE=");
        assert_eq!(base64(b"M"), "TQ==");
    }

    #[test]
    fn the_streamed_file_is_the_value_written_out() {
        let g = build(&Params { size: 1024.0, seed: 3, ..Params::default() });
        let mut out = Vec::new();
        let n = g.write(&mut out).unwrap();
        assert_eq!((String::from_utf8(out).unwrap(), n), (g.to_value().to_string(), g.to_value().to_string().len()));
        assert_eq!(g.solid, g.to_value()["objects"].as_array().unwrap().iter().filter(|o| o["solid"] == true).count());
    }

    #[test]
    fn no_two_hedge_plants_leave_a_way_too_narrow_for_a_body() {
        // By hand: a crack is shut, a squeeze is opened, and a bush that can be neither is walked through.
        let h = hedge_halves(&[("bush", 0.0, 0.0, Some(1.0)), ("bush", 2.2, 0.0, Some(1.0)), ("bush", 10.0, 0.0, Some(1.0)), ("bush", 13.0, 0.0, Some(1.0)), ("tree", 20.0, 0.0, Some(0.4)), ("bush", 21.3, 0.0, Some(0.3))]);
        assert_eq!(h[0], Some(1.0));
        assert!(h[1].unwrap() > 1.2, "let out to its neighbour: {:?}", h[1]);
        assert!(h[3].unwrap() < 0.6, "drawn in to leave a way: {:?}", h[3]);
        assert_eq!((h[4], h[5]), (Some(0.4), None), "a small bush by a trunk is walked through");
        // And along hedges laid as the fields lay them (a plant every 3.5 to 5.5, off the line by up to 0.6, bushes
        // of every model and size, a tree now and then, two hedges crossing): no pair is left with a pocket.
        let mut rng = Rng(7);
        let mut plants: Vec<(&str, f32, f32, Option<f32>)> = Vec::new();
        for line in 0..40 {
            let mut t = 0.0;
            while t < 400.0 {
                let (x, y) = if line % 2 == 0 { (t, line as f32 * 9.0) } else { (line as f32 * 9.0, t) };
                if rng.f() < 0.045 {
                    plants.push(("tree", x, y, scenery_half("tree", rng.range(1.2, 1.7), 0)));
                } else {
                    plants.push(("bush", x + rng.range(-0.6, 0.6), y + rng.range(-0.6, 0.6), scenery_half("bush", rng.range(1.8, 2.8), rng.v())));
                }
                t += rng.range(3.5, 5.5);
            }
        }
        let was: usize = pockets(&plants.iter().filter_map(|p| p.3.map(|h| (p.1, p.2, h))).collect::<Vec<_>>());
        let halves = hedge_halves(&plants);
        let now: Vec<(f32, f32, f32)> = plants.iter().zip(&halves).filter_map(|(p, h)| h.map(|h| (p.1, p.2, h))).collect();
        assert!(was > 50, "the hedges as first laid had pockets to mend: {was}");
        assert_eq!(pockets(&now), 0);
        assert!(now.len() * 10 > plants.len() * 9, "nearly every plant is still solid: {} of {}", now.len(), plants.len());
    }

    /// Pairs of footprints with an open way between them narrower than a body and a half.
    fn pockets(solid: &[(f32, f32, f32)]) -> usize {
        let mut n = 0;
        for (i, a) in solid.iter().enumerate() {
            for b in &solid[i + 1..] {
                let way = way_between(*a, *b);
                if way > 0.0 && way < HEDGE_WAY {
                    n += 1;
                }
            }
        }
        n
    }

    #[test]
    fn trees_rocks_and_bushes_are_solid_where_they_stand() {
        let w = generate(&Params { size: 1024.0, ..Params::default() });
        let objs = w["objects"].as_array().unwrap();
        let solid = |t: &str| objs.iter().filter(|o| o["t"] == t && o["solid"] == true && o["scenery"] == true).count();
        assert!(solid("tree") > 200, "{} solid trees", solid("tree"));
        assert!(solid("rock") > 0 && solid("bush") > 200, "{} solid bushes", solid("bush"));
        // Each footprint is inside the world and centred on the object.
        for o in objs.iter().filter(|o| o["t"] == "tree" && o["solid"] == true) {
            let (b, p) = (o["b"].as_array().unwrap(), o["p"].as_array().unwrap());
            let f = |v: &Value| v.as_f64().unwrap();
            assert!(f(&b[0]) >= 0.0 && f(&b[2]) <= 1024.0 && f(&b[0]) < f(&p[0]) && f(&p[0]) < f(&b[2]));
        }
    }
}
