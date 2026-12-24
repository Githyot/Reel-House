//! The strokes of Japanese characters for the writing practice of Study (hiragana, katakana, kanji): their shape,
//! direction and order, and the check of a stroke drawn with the finger, a pen or the mouse.
//!
//! The data is KanjiVG (Ulrich Apel and contributors, CC BY-SA 3.0, https://kanjivg.tagaini.net), converted by
//! `tools/kanjivg-convert.py` into `assets/strokes/kanjivg.txt.gz`: one line per character, "<char>\t<path>|<path>…",
//! each path the SVG `d` of one stroke in stroke order, in KanjiVG's 109 × 109 box. The converted file keeps the same
//! licence (assets/strokes/LICENSE.md); the About page credits it.
//!
//! The check needs no AI and no internet: the drawn stroke and the expected one are both cut into 32 points evenly
//! spaced, and their mean distance (divided by the side of the box) must be under a limit and smaller than the
//! distance to the expected stroke drawn backwards. A miss tells why: drawn backwards, a later stroke, or the shape.
//! From memory, the drawing is also compared with characters that look alike (シ/ツ, わ/れ…), so drawing the wrong
//! one is named.
use std::collections::HashMap;
use std::sync::OnceLock;

/// The side of KanjiVG's box.
pub const BOX: f32 = 109.0;
/// Points per stroke for the comparison.
pub const SAMPLES: usize = 32;

pub type Pt = (f32, f32);

static DATA: &[u8] = include_bytes!("../assets/strokes/kanjivg.txt.gz");
static TABLE: OnceLock<HashMap<char, Vec<String>>> = OnceLock::new();

fn table() -> &'static HashMap<char, Vec<String>> {
    TABLE.get_or_init(|| {
        let mut m = HashMap::new();
        let Ok(raw) = crate::gzip::gunzip(DATA) else { return m };
        let text = String::from_utf8_lossy(&raw);
        for line in text.lines() {
            let Some((c, paths)) = line.split_once('\t') else { continue };
            let mut cs = c.chars();
            let (Some(ch), None) = (cs.next(), cs.next()) else { continue };
            m.insert(ch, paths.split('|').map(|s| s.to_string()).collect());
        }
        m
    })
}

/// How many characters the data has.
pub fn count() -> usize {
    table().len()
}

pub fn has(c: char) -> bool {
    table().contains_key(&c)
}

/// The strokes of a character, in order, each as a polyline in the 109 box (curves cut into short lines).
pub fn strokes(c: char) -> Option<Vec<Vec<Pt>>> {
    table().get(&c).map(|ps| ps.iter().map(|d| path_points(d)).collect())
}

pub fn stroke_count(c: char) -> usize {
    table().get(&c).map(|v| v.len()).unwrap_or(0)
}

// ---------------------------------------------------------------- SVG path (M, C, S, L, H, V; upper and lower case)

fn numbers(s: &str) -> Vec<f32> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut dot = false;
    let flush = |cur: &mut String, out: &mut Vec<f32>| {
        if !cur.is_empty() {
            if let Ok(v) = cur.parse::<f32>() {
                out.push(v);
            }
            cur.clear();
        }
    };
    for ch in s.chars() {
        match ch {
            '0'..='9' => cur.push(ch),
            '.' => {
                if dot {
                    flush(&mut cur, &mut out);
                }
                dot = true;
                cur.push(ch);
            }
            '-' | '+' => {
                if !(cur.ends_with('e') || cur.ends_with('E')) {
                    flush(&mut cur, &mut out);
                    dot = false;
                }
                cur.push(ch);
            }
            'e' | 'E' => cur.push(ch),
            _ => {
                flush(&mut cur, &mut out);
                dot = false;
            }
        }
    }
    flush(&mut cur, &mut out);
    out
}

fn cubic(out: &mut Vec<Pt>, p0: Pt, p1: Pt, p2: Pt, p3: Pt) {
    const N: usize = 10;
    for i in 1..=N {
        let t = i as f32 / N as f32;
        let u = 1.0 - t;
        let x = u * u * u * p0.0 + 3.0 * u * u * t * p1.0 + 3.0 * u * t * t * p2.0 + t * t * t * p3.0;
        let y = u * u * u * p0.1 + 3.0 * u * u * t * p1.1 + 3.0 * u * t * t * p2.1 + t * t * t * p3.1;
        out.push((x, y));
    }
}

/// The points of one SVG path.
pub fn path_points(d: &str) -> Vec<Pt> {
    let mut out: Vec<Pt> = Vec::new();
    let mut cur: Pt = (0.0, 0.0);
    let mut last_ctrl: Option<Pt> = None;
    // split into (command, numbers)
    let mut cmds: Vec<(char, Vec<f32>)> = Vec::new();
    let mut start = None;
    for (i, ch) in d.char_indices() {
        if ch.is_ascii_alphabetic() && ch != 'e' && ch != 'E' {
            if let Some((c, s)) = start {
                cmds.push((c, numbers(&d[s..i])));
            }
            start = Some((ch, i + ch.len_utf8()));
        }
    }
    if let Some((c, s)) = start {
        cmds.push((c, numbers(&d[s..])));
    }
    for (c, nums) in cmds {
        let rel = c.is_ascii_lowercase();
        let base = |cur: Pt, x: f32, y: f32| if rel { (cur.0 + x, cur.1 + y) } else { (x, y) };
        match c.to_ascii_uppercase() {
            'M' => {
                for p in nums.chunks_exact(2) {
                    cur = base(cur, p[0], p[1]);
                    out.push(cur);
                }
                last_ctrl = None;
            }
            'L' => {
                for p in nums.chunks_exact(2) {
                    cur = base(cur, p[0], p[1]);
                    out.push(cur);
                }
                last_ctrl = None;
            }
            'H' => {
                for x in nums {
                    cur = if rel { (cur.0 + x, cur.1) } else { (x, cur.1) };
                    out.push(cur);
                }
                last_ctrl = None;
            }
            'V' => {
                for y in nums {
                    cur = if rel { (cur.0, cur.1 + y) } else { (cur.0, y) };
                    out.push(cur);
                }
                last_ctrl = None;
            }
            'C' => {
                for p in nums.chunks_exact(6) {
                    let c1 = base(cur, p[0], p[1]);
                    let c2 = base(cur, p[2], p[3]);
                    let e = base(cur, p[4], p[5]);
                    cubic(&mut out, cur, c1, c2, e);
                    last_ctrl = Some(c2);
                    cur = e;
                }
            }
            'S' => {
                for p in nums.chunks_exact(4) {
                    let c1 = match last_ctrl {
                        Some(lc) => (2.0 * cur.0 - lc.0, 2.0 * cur.1 - lc.1),
                        None => cur,
                    };
                    let c2 = base(cur, p[0], p[1]);
                    let e = base(cur, p[2], p[3]);
                    cubic(&mut out, cur, c1, c2, e);
                    last_ctrl = Some(c2);
                    cur = e;
                }
            }
            _ => last_ctrl = None,
        }
    }
    out
}

// ---------------------------------------------------------------- comparison

fn len(a: Pt, b: Pt) -> f32 {
    ((a.0 - b.0).powi(2) + (a.1 - b.1).powi(2)).sqrt()
}

/// A polyline cut into `n` points evenly spaced along it (one point repeated for a tap).
pub fn resample(pts: &[Pt], n: usize) -> Vec<Pt> {
    if pts.is_empty() {
        return vec![(0.0, 0.0); n];
    }
    let total: f32 = pts.windows(2).map(|w| len(w[0], w[1])).sum();
    if total <= f32::EPSILON || pts.len() == 1 {
        return vec![pts[0]; n];
    }
    let step = total / (n - 1) as f32;
    let mut out = Vec::with_capacity(n);
    out.push(pts[0]);
    let mut need = step;
    let mut acc = 0.0f32;
    for w in pts.windows(2) {
        let (a, b) = (w[0], w[1]);
        let seg = len(a, b);
        if seg <= f32::EPSILON {
            continue;
        }
        while acc + seg >= need && out.len() < n - 1 {
            let t = (need - acc) / seg;
            out.push((a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t));
            need += step;
        }
        acc += seg;
    }
    while out.len() < n {
        out.push(*pts.last().unwrap());
    }
    out
}

/// The mean distance between two strokes of `SAMPLES` points each, divided by the side of the box.
fn mean_dist(a: &[Pt], b: &[Pt]) -> f32 {
    a.iter().zip(b.iter()).map(|(p, q)| len(*p, *q)).sum::<f32>() / a.len().max(1) as f32 / BOX
}

/// (forward, backward): how far a drawn stroke is from an expected one, and from the expected one reversed.
pub fn distances(drawn: &[Pt], model: &[Pt]) -> (f32, f32) {
    let a = resample(drawn, SAMPLES);
    let b = resample(model, SAMPLES);
    let rb: Vec<Pt> = b.iter().rev().copied().collect();
    (mean_dist(&a, &b), mean_dist(&a, &rb))
}

/// The three levels of help.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Level {
    /// the whole character in grey, with the number and arrow of each stroke
    Copy,
    /// only the start of the next stroke
    Hint,
    /// an empty square: only the sound and the meaning
    Memory,
}

impl Level {
    pub fn parse(s: &str) -> Level {
        match s {
            "copy" => Level::Copy,
            "hint" => Level::Hint,
            _ => Level::Memory,
        }
    }
    /// The largest mean distance accepted.
    pub fn limit(self) -> f32 {
        match self {
            Level::Copy => 0.15,
            _ => 0.18,
        }
    }
}

/// Why a stroke was refused.
#[derive(Clone, Debug, PartialEq)]
pub enum Miss {
    /// the expected stroke drawn backwards fits better
    Backwards,
    /// it fits a stroke that comes later (its index)
    Later(usize),
    /// out of the limit
    Shape,
    /// another character that looks alike fits the drawing better (from memory)
    LooksLike(char),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Verdict {
    pub ok: bool,
    pub miss: Option<Miss>,
    /// the forward distance to the expected stroke
    pub dist: f32,
    /// the stroke checked (its index in the character)
    pub index: usize,
}

/// Characters that are easily confused, for the "Look-alikes" practice and the check from memory.
pub const LOOK_ALIKES: &[&[&str]] = &[
    &["シ", "ツ"],
    &["ソ", "ン", "リ"],
    &["ぬ", "ね", "め"],
    &["る", "ろ"],
    &["わ", "れ", "ね"],
    &["ク", "タ", "ケ"],
    &["ウ", "ワ", "フ"],
    &["コ", "ユ"],
    &["チ", "テ"],
    &["ナ", "メ"],
    &["さ", "ち", "き"],
    &["は", "ほ"],
    &["あ", "お"],
    &["い", "り"],
    &["ア", "マ"],
    &["シ", "ミ"],
    &["ツ", "ッ", "ソ"],
];

/// The look-alikes of a character with the same number of strokes (pairs that only differ in size, like つ/っ, and
/// near twins of the two scripts, like へ/ヘ, are left out by the table).
pub fn look_alikes(c: char) -> Vec<char> {
    let n = stroke_count(c);
    let mut out: Vec<char> = Vec::new();
    for g in LOOK_ALIKES {
        if !g.iter().any(|s| s.starts_with(c)) {
            continue;
        }
        for s in g.iter() {
            let Some(o) = s.chars().next() else { continue };
            if o != c && !out.contains(&o) && stroke_count(o) == n && !same_but_size(c, o) {
                out.push(o);
            }
        }
    }
    out
}

/// つ/っ, ツ/ッ, や/ゃ…: the small form is the same character.
fn same_but_size(a: char, b: char) -> bool {
    const SMALL: &str = "ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶ";
    const BIG: &str = "あいうえおつやゆよわかけアイウエオツヤユヨワカケ";
    let pair = |x: char| SMALL.chars().position(|s| s == x).and_then(|i| BIG.chars().nth(i));
    pair(a) == Some(b) || pair(b) == Some(a)
}

/// Checks the last of `drawn` (the strokes so far, in the 109 box) against the stroke of `c` at that place.
pub fn check(c: char, drawn: &[Vec<Pt>], level: Level) -> Option<Verdict> {
    let model = strokes(c)?;
    let index = drawn.len().checked_sub(1)?;
    if index >= model.len() {
        return Some(Verdict { ok: false, miss: Some(Miss::Shape), dist: 1.0, index });
    }
    let limit = level.limit();
    let stroke = &drawn[index];
    let (fwd, back) = distances(stroke, &model[index]);
    let mut v = Verdict { ok: fwd <= limit && fwd < back, miss: None, dist: fwd, index };
    if !v.ok {
        v.miss = Some(if back <= limit && back < fwd {
            Miss::Backwards
        } else if let Some(j) = (index + 1..model.len()).find(|&j| {
            let (f, b) = distances(stroke, &model[j]);
            f <= limit && f < b
        }) {
            Miss::Later(j)
        } else {
            Miss::Shape
        });
    }
    if level == Level::Memory {
        // the drawing so far against each look-alike: when one fits better and this stroke fits it, say which
        let mine: f32 = (0..=index).map(|i| distances(&drawn[i], &model[i]).0).sum();
        let mut best: Option<(char, f32)> = None;
        for o in look_alikes(c) {
            let Some(om) = strokes(o) else { continue };
            if om.len() <= index {
                continue;
            }
            let (f, b) = distances(stroke, &om[index]);
            if f > limit || f >= b {
                continue;
            }
            let theirs: f32 = (0..=index).map(|i| distances(&drawn[i], &om[i]).0).sum();
            if theirs < mine && best.map(|(_, d)| theirs < d).unwrap_or(true) {
                best = Some((o, theirs));
            }
        }
        if let Some((o, _)) = best {
            v.ok = false;
            v.miss = Some(Miss::LooksLike(o));
        }
    }
    Some(v)
}

/// How a character went from memory, as a grade for the scheduler: 1 again, 2 hard, 3 good, 4 easy.
/// `errors[i]` is how many times stroke i was refused; `hints` how many hints were used; `revealed` when the answer
/// (the animation of the order) was shown.
pub fn grade(errors: &[u32], hints: u32, revealed: bool) -> u8 {
    let worst = errors.iter().copied().max().unwrap_or(0);
    let missed = errors.iter().filter(|&&e| e > 0).count();
    if revealed || worst >= 3 {
        1
    } else if hints > 0 || missed >= 2 {
        2
    } else if missed == 1 {
        3
    } else {
        4
    }
}

/// The points of a JSON stroke list [[x, y, x, y…], …] (already in the 109 box).
pub fn parse_strokes(j: &crate::json::Json) -> Vec<Vec<Pt>> {
    use crate::json::Json;
    let mut out = Vec::new();
    if let Json::Arr(list) = j {
        for s in list {
            let mut pts = Vec::new();
            if let Json::Arr(v) = s {
                let nums: Vec<f32> = v.iter().filter_map(|x| x.as_f64()).map(|x| x as f32).collect();
                for p in nums.chunks_exact(2) {
                    pts.push((p[0], p[1]));
                }
            }
            out.push(pts);
        }
    }
    out
}

/// A stroke as a flat JSON list [x, y, x, y…], rounded to a tenth.
pub fn stroke_json(pts: &[Pt]) -> crate::json::Json {
    use crate::json::Json;
    let mut v = Vec::with_capacity(pts.len() * 2);
    for p in pts {
        v.push(Json::Num(((p.0 * 10.0).round() / 10.0) as f64));
        v.push(Json::Num(((p.1 * 10.0).round() / 10.0) as f64));
    }
    Json::Arr(v)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every kana of the practice (both scripts).
    fn kana() -> Vec<char> {
        let mut v: Vec<char> = Vec::new();
        for k in crate::learn::kana::all() {
            for c in k.h.chars().chain(crate::learn::kana::to_katakana(k.h).chars()) {
                if !v.contains(&c) {
                    v.push(c);
                }
            }
        }
        for c in "ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮー".chars() {
            if !v.contains(&c) {
                v.push(c);
            }
        }
        v
    }

    /// A small deterministic random number generator for the shaky strokes.
    struct Lcg(u64);
    impl Lcg {
        fn next(&mut self) -> f32 {
            self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            ((self.0 >> 33) as f32 / (1u64 << 31) as f32) * 2.0 - 1.0
        }
    }

    /// A stroke drawn by a shaky hand: a slow wobble plus a little noise, and a small shift of the whole stroke.
    fn shaky(pts: &[Pt], amount: f32, r: &mut Lcg) -> Vec<Pt> {
        let dense = resample(pts, 60);
        let (sx, sy) = (r.next() * amount * 1.5, r.next() * amount * 1.5);
        let (ph, ph2) = (r.next() * 3.0, r.next() * 3.0);
        dense
            .iter()
            .enumerate()
            .map(|(i, p)| {
                let t = i as f32 / 60.0;
                (p.0 + sx + (t * 6.0 + ph).sin() * amount + r.next() * amount * 0.4, p.1 + sy + (t * 5.0 + ph2).cos() * amount + r.next() * amount * 0.4)
            })
            .collect()
    }

    #[test]
    fn data_covers_the_kana() {
        assert!(count() > 6000, "{}", count());
        for c in kana() {
            assert!(has(c), "no strokes for {}", c);
        }
        assert_eq!(stroke_count('あ'), 3);
        assert_eq!(stroke_count('シ'), 3);
        assert_eq!(stroke_count('日'), 4);
        let s = strokes('一').unwrap();
        assert_eq!(s.len(), 1);
        // left to right
        assert!(s[0].first().unwrap().0 < s[0].last().unwrap().0);
    }

    #[test]
    fn path_numbers() {
        assert_eq!(numbers("1.5.5-2,3e1"), vec![1.5, 0.5, -2.0, 30.0]);
        let p = path_points("M10,10c0,0,10,0,10,0s10,0,10,0");
        assert_eq!(p[0], (10.0, 10.0));
        assert!((p.last().unwrap().0 - 30.0).abs() < 0.01);
    }

    #[test]
    fn each_model_is_its_own_answer() {
        for c in kana() {
            let m = strokes(c).unwrap();
            for level in [Level::Copy, Level::Hint, Level::Memory] {
                for i in 0..m.len() {
                    let v = check(c, &m[..=i], level).unwrap();
                    assert!(v.ok, "{} stroke {} refused at {:?}: {:?}", c, i, level, v);
                }
            }
        }
    }

    #[test]
    fn backwards_is_refused() {
        let mut n = 0;
        for c in kana() {
            let m = strokes(c).unwrap();
            for i in 0..m.len() {
                let (_, back) = distances(&m[i], &m[i]);
                // a closed loop drawn the other way is the same line: only open strokes are checked
                if back < 0.02 {
                    continue;
                }
                let mut d = m[..i].to_vec();
                d.push(m[i].iter().rev().copied().collect());
                let v = check(c, &d, Level::Copy).unwrap();
                assert!(!v.ok, "{} stroke {} backwards accepted", c, i);
                n += 1;
            }
        }
        assert!(n > 400, "{}", n);
    }

    #[test]
    fn backwards_says_so() {
        let m = strokes('一').unwrap();
        let v = check('一', &[m[0].iter().rev().copied().collect()], Level::Copy).unwrap();
        assert_eq!(v.miss, Some(Miss::Backwards));
    }

    #[test]
    fn later_stroke_says_so() {
        // 三: the bottom line drawn first
        let m = strokes('三').unwrap();
        let v = check('三', &[m[2].clone()], Level::Copy).unwrap();
        assert!(!v.ok);
        assert_eq!(v.miss, Some(Miss::Later(2)));
    }

    #[test]
    fn look_alikes_are_named() {
        for (a, b) in [('シ', 'ツ'), ('ソ', 'ン'), ('ぬ', 'ね'), ('る', 'ろ'), ('わ', 'れ')] {
            for (want, drawn) in [(a, b), (b, a)] {
                let d = strokes(drawn).unwrap();
                // somewhere along the drawing, the app must refuse and name what was drawn
                let mut named = false;
                for i in 0..d.len() {
                    let v = check(want, &d[..=i], Level::Memory).unwrap();
                    if !v.ok {
                        assert_eq!(v.miss, Some(Miss::LooksLike(drawn)), "{} drawn for {}: {:?}", drawn, want, v);
                        named = true;
                        break;
                    }
                }
                assert!(named, "{} drawn for {} was accepted", drawn, want);
            }
        }
        assert!(!look_alikes('つ').contains(&'っ'));
    }

    #[test]
    fn shaky_strokes_mostly_pass() {
        let mut r = Lcg(7);
        let (mut ok, mut all) = (0, 0);
        for c in kana() {
            let m = strokes(c).unwrap();
            let d: Vec<Vec<Pt>> = m.iter().map(|s| shaky(s, 2.5, &mut r)).collect();
            all += 1;
            if (0..d.len()).all(|i| check(c, &d[..=i], Level::Hint).map(|v| v.ok).unwrap_or(false)) {
                ok += 1;
            }
        }
        assert!(ok * 100 >= all * 95, "{} of {}", ok, all);
    }

    #[test]
    fn grades() {
        assert_eq!(grade(&[0, 0, 0], 0, false), 4);
        assert_eq!(grade(&[0, 1, 0], 0, false), 3);
        assert_eq!(grade(&[1, 1, 0], 0, false), 2);
        assert_eq!(grade(&[0, 0], 1, false), 2);
        assert_eq!(grade(&[0, 3], 0, false), 1);
        assert_eq!(grade(&[0, 0], 0, true), 1);
    }

    #[test]
    fn fast_enough() {
        let t = std::time::Instant::now();
        let m = strokes('鬱').unwrap();
        for i in 0..m.len() {
            check('鬱', &m[..=i], Level::Memory);
        }
        // the first call also unpacks the data
        assert!(t.elapsed().as_millis() < 2000);
        let t = std::time::Instant::now();
        let m = strokes('わ').unwrap();
        check('わ', &m[..], Level::Memory);
        assert!(t.elapsed().as_millis() < 100);
    }
}
