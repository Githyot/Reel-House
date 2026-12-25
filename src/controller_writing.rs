//! The writing practice of Study (Study > Writing): the commands and state of the choice screen and the drawing
//! screen. The engine is `strokes.rs` (the shapes and the check of a stroke) and `writing.rs` (the writing decks).
//! This file is part of `controller`.
//!
//! - state "writing" (also inside the `learn` state's `kana.writing`, since the writing practice lives in Learn >
//!   Characters, on the same chart as the lessons): the look-alike groups, the kanji of the user's decks, what is due
//!   today and how many new kanji are left for today.
//! - write_session {set}: the characters to practise ("row:h:0:3", "group:2", "due", "kanji", "chars:…").
//! - write_check {c, strokes, level}: the last stroke of `strokes` (in KanjiVG's 109 box) checked.
//! - write_suggest {errors, hints, revealed}: the grade a character written from memory earns.
//! - write_grade {c, ease, errors}: that grade given to its writing card.
use super::*;
use crate::json::Json;
use crate::strokes::{self, Level, Miss};
use crate::writing;

impl Core {
    pub fn writing_json(&self) -> Json {
        let now = crate::util::now_unix() as i64;
        let col = &self.study;
        let per_day = self.settings.general.writing_new as usize;
        let left = per_day.saturating_sub(writing::new_today(col, now));
        let (next, kanji) = writing::kanji_plan(col, now, left);
        let due = writing::due(col, now);
        Json::obj(vec![
            // the small characters (っ, ゃ…), a section of the chart the Learn lessons do not have
            ("small_h", writing::chart('h', col, now).at(2).clone()),
            ("small_k", writing::chart('k', col, now).at(2).clone()),
            ("similar", writing::look_alike_groups(col)),
            ("kanji", kanji),
            ("kanjiNext", Json::Num(next.len() as f64)),
            ("due", Json::Arr(due.iter().map(|c| Json::Str(c.to_string())).collect())),
            ("newPerDay", Json::Num(per_day as f64)),
            ("newLeft", Json::Num(left as f64)),
            ("strokesKnown", Json::Num(strokes::count() as f64)),
        ])
    }

    pub fn writing_cmd(&mut self, cmd: &str, j: &Json) -> Result<Json, String> {
        let now = crate::util::now_unix() as i64;
        match cmd {
            "write_session" => {
                let set = j.get("set").str();
                let chars: Vec<char> = if let Some(row) = set.strip_prefix("row:") {
                    writing::chart_row(row)
                } else if let Some(g) = set.strip_prefix("group:") {
                    let n: usize = g.parse().unwrap_or(usize::MAX);
                    strokes::LOOK_ALIKES.get(n).map(|g| g.iter().filter_map(|s| s.chars().next()).collect()).unwrap_or_default()
                } else if set == "due" {
                    writing::due(&self.study, now)
                } else if set == "kanji" {
                    let left = (self.settings.general.writing_new as usize).saturating_sub(writing::new_today(&self.study, now));
                    writing::kanji_plan(&self.study, now, left).0
                } else if let Some(cs) = set.strip_prefix("chars:") {
                    let mut v: Vec<char> = Vec::new();
                    for c in cs.chars() {
                        if !c.is_whitespace() && !v.contains(&c) {
                            v.push(c);
                        }
                    }
                    v
                } else {
                    return Err("Unknown practice.".into());
                };
                let sounds = crate::learn::kana::sounds(&self.data_dir);
                let items: Vec<Json> = chars.iter().take(30).filter_map(|c| writing::item(&self.study, *c, &sounds)).collect();
                if items.is_empty() {
                    return Err("Nothing to write here.".into());
                }
                Ok(Json::obj(vec![("items", Json::Arr(items))]))
            }
            "write_check" => {
                let c = j.get("c").str().chars().next().ok_or("No character.")?;
                let drawn = strokes::parse_strokes(j.get("strokes"));
                let level = Level::parse(&j.get("level").str());
                let v = strokes::check(c, &drawn, level).ok_or("No strokes for this character.")?;
                let model = strokes::strokes(c).unwrap_or_default();
                let (reason, later, similar) = match &v.miss {
                    None => ("", -1.0, String::new()),
                    Some(Miss::Backwards) => ("backwards", -1.0, String::new()),
                    Some(Miss::Later(k)) => ("later", *k as f64, String::new()),
                    Some(Miss::Shape) => ("shape", -1.0, String::new()),
                    Some(Miss::LooksLike(o)) => ("similar", -1.0, o.to_string()),
                };
                let mut out = vec![
                    ("ok", Json::Bool(v.ok)),
                    ("reason", Json::Str(reason.into())),
                    ("index", Json::Num(v.index as f64)),
                    ("dist", Json::Num((v.dist as f64 * 1000.0).round() / 1000.0)),
                    ("later", Json::Num(later)),
                    ("similar", Json::Str(similar)),
                    ("done", Json::Bool(v.ok && v.index + 1 == model.len())),
                ];
                if v.ok {
                    if let Some(m) = model.get(v.index) {
                        out.push(("fit", strokes::stroke_json(m)));
                    }
                }
                Ok(Json::obj(out))
            }
            "write_suggest" => {
                let errors: Vec<u32> = match j.get("errors") {
                    Json::Arr(v) => v.iter().map(|x| x.as_f64().unwrap_or(0.0).max(0.0) as u32).collect(),
                    _ => vec![],
                };
                let ease = strokes::grade(&errors, j.get("hints").as_f64().unwrap_or(0.0).max(0.0) as u32, j.get("revealed").as_bool().unwrap_or(false));
                Ok(Json::obj(vec![("ease", Json::Num(ease as f64))]))
            }
            "write_grade" => {
                let c = j.get("c").str().chars().next().ok_or("No character.")?;
                if !strokes::has(c) {
                    return Err("No strokes for this character.".into());
                }
                let ease = j.get("ease").as_f64().unwrap_or(3.0).clamp(1.0, 4.0) as u8;
                let missed: u32 = match j.get("errors") {
                    Json::Arr(v) => v.iter().filter(|x| x.as_f64().unwrap_or(0.0) > 0.0).count() as u32,
                    _ => 0,
                };
                writing::answer(&mut self.study, c, ease, missed, now).ok_or("Could not save the card.")?;
                self.save_study();
                crate::debug::log("study", &format!("writing: {} graded {} ({} strokes missed)", c, ease, missed));
                Ok(Json::obj(vec![("ease", Json::Num(ease as f64))]))
            }
            _ => Err(format!("unknown command: {}", cmd)),
        }
    }
}
