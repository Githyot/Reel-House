//! Where the decks added from AnkiWeb's shared decks came from, so their heavy media need not travel through sync.
//!
//! `study/sources.json` (synced like the other study files) keeps, per shared deck added: its AnkiWeb id, title, the
//! top-level decks it made, the names of its media files and their total size. The cards themselves (and their
//! progress) always go through sync inside `study/collection.json`, which is text and small once gzipped.
//!
//! - A deck whose media are light (up to `INLINE_MAX`) is sent whole: its media go to the sync bucket like any other.
//! - A heavier one is sent only as this relation: its media stay off the server. Another device (or this one after a
//!   restored backup without media) sees media of the relation missing, downloads the deck again from AnkiWeb and
//!   writes only its media; the collection is not touched, so the studied cards keep their progress in place.
use crate::json::Json;
use std::collections::HashSet;
use std::path::Path;

/// The file, relative to the profile folder.
pub const FILE: &str = "study/sources.json";
/// Decks whose media weigh up to this go whole to the server; heavier ones only as the relation.
pub const INLINE_MAX: u64 = 25 * 1024 * 1024;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Source {
    /// The deck's id on AnkiWeb (shared decks).
    pub id: u32,
    pub title: String,
    /// The top-level decks the package made ("Kaishi 1.5k"); the relation counts only while one of them exists.
    pub decks: Vec<String>,
    /// The package's media file names.
    pub media: Vec<String>,
    /// Their total size in bytes.
    pub bytes: u64,
    /// When it was added (unix seconds).
    pub at: i64,
}

impl Source {
    /// The media travel as the relation only (re-downloaded from AnkiWeb), not through the server.
    pub fn relation_only(&self) -> bool {
        self.bytes > INLINE_MAX
    }

    fn to_json(&self) -> Json {
        Json::obj(vec![
            ("title", self.title.as_str().into()),
            ("decks", self.decks.clone().into()),
            ("media", self.media.clone().into()),
            ("bytes", Json::Num(self.bytes as f64)),
            ("at", Json::Num(self.at as f64)),
        ])
    }
}

/// Every source of the profile, in id order.
pub fn load(profile: &Path) -> Vec<Source> {
    let Some(j) = std::fs::read_to_string(profile.join(FILE)).ok().and_then(|t| Json::parse(&t).ok()) else { return Vec::new() };
    let mut out: Vec<Source> = j
        .entries()
        .iter()
        .filter_map(|(k, v)| {
            let id = k.parse::<u32>().ok().filter(|i| *i > 0)?;
            Some(Source {
                id,
                title: v.get("title").str(),
                decks: v.get("decks").strings(),
                media: v.get("media").strings(),
                bytes: v.get("bytes").as_u64().unwrap_or(0),
                at: v.get("at").as_i64().unwrap_or(0),
            })
        })
        .collect();
    out.sort_by_key(|s| s.id);
    out
}

fn save(profile: &Path, all: &[Source]) {
    let j = Json::Obj(all.iter().map(|s| (s.id.to_string(), s.to_json())).collect());
    let p = profile.join(FILE);
    if let Some(d) = p.parent() {
        let _ = std::fs::create_dir_all(d);
    }
    let tmp = p.with_extension("json.tmp");
    if std::fs::write(&tmp, j.pretty()).is_ok() {
        let _ = std::fs::rename(&tmp, &p);
    }
}

/// Remembers a shared deck just added: `media` as (name, bytes), `decks` the deck names it brought.
/// Adding the same deck again joins the lists.
pub fn record(profile: &Path, id: u32, title: &str, decks: &[String], media: &[(String, u64)], now: i64) {
    if id == 0 {
        return;
    }
    let mut all = load(profile);
    let mut tops: Vec<String> = Vec::new();
    for d in decks {
        let top = d.split("::").next().unwrap_or("").trim().to_string();
        if !top.is_empty() && !tops.contains(&top) {
            tops.push(top);
        }
    }
    let i = match all.iter().position(|s| s.id == id) {
        Some(i) => i,
        None => {
            all.push(Source { id, at: now, ..Default::default() });
            all.len() - 1
        }
    };
    let s = &mut all[i];
    if !title.is_empty() {
        s.title = title.to_string();
    }
    for t in tops {
        if !s.decks.contains(&t) {
            s.decks.push(t);
        }
    }
    let have: HashSet<String> = s.media.iter().cloned().collect();
    for (n, b) in media {
        if !have.contains(n) {
            s.media.push(n.clone());
            s.bytes += b;
        }
    }
    all.sort_by_key(|s| s.id);
    save(profile, &all);
}

/// The media names that stay off the server (they belong to heavy AnkiWeb decks).
pub fn relation_only_media(all: &[Source]) -> HashSet<String> {
    all.iter().filter(|s| s.relation_only()).flat_map(|s| s.media.iter().cloned()).collect()
}

/// The sources whose deck is still in the collection (`deck_names`: every deck name) and that miss media in
/// `media_dir`, with the names missing. Sources in `skip` (tried already) are left out.
pub fn needing_media(all: &[Source], deck_names: &[String], media_dir: &Path, skip: &HashSet<u32>) -> Vec<(Source, HashSet<String>)> {
    let present = |top: &str| deck_names.iter().any(|d| d == top || d.starts_with(&format!("{}::", top)));
    all.iter()
        .filter(|s| !skip.contains(&s.id) && !s.media.is_empty() && s.decks.iter().any(|t| present(t)))
        .filter_map(|s| {
            let missing: HashSet<String> = s.media.iter().filter(|n| crate::util::safe_media_name(n) && !media_dir.join(n.as_str()).is_file()).cloned().collect();
            (!missing.is_empty()).then(|| (s.clone(), missing))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(name: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("rh-decksource-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(d.join("study/media")).unwrap();
        d
    }

    #[test]
    fn records_and_joins_a_deck_added_twice() {
        let p = tmp("record");
        record(&p, 42, "Kaishi", &["Kaishi 1.5k".into(), "Kaishi 1.5k::Audio".into()], &[("a.mp3".into(), 10), ("b.jpg".into(), 5)], 100);
        record(&p, 42, "Kaishi 1.5k", &["Kaishi 1.5k".into()], &[("a.mp3".into(), 10), ("c.mp3".into(), 7)], 200);
        let all = load(&p);
        assert_eq!(all.len(), 1);
        let s = &all[0];
        assert_eq!((s.id, s.title.as_str(), s.at, s.bytes), (42, "Kaishi 1.5k", 100, 22));
        assert_eq!(s.decks, vec!["Kaishi 1.5k".to_string()]);
        assert_eq!(s.media, vec!["a.mp3".to_string(), "b.jpg".into(), "c.mp3".into()]);
        assert!(!s.relation_only());
        assert!(relation_only_media(&all).is_empty());
        let _ = std::fs::remove_dir_all(&p);
    }

    #[test]
    fn heavy_decks_travel_as_relation_only() {
        let p = tmp("heavy");
        record(&p, 1, "Light", &["Light".into()], &[("l.mp3".into(), 1000)], 1);
        record(&p, 2, "Heavy", &["Heavy".into()], &[("h1.mp3".into(), INLINE_MAX), ("h2.mp3".into(), 1)], 1);
        let all = load(&p);
        let off = relation_only_media(&all);
        assert!(off.contains("h1.mp3") && off.contains("h2.mp3") && !off.contains("l.mp3"));
        let _ = std::fs::remove_dir_all(&p);
    }

    #[test]
    fn missing_media_of_present_decks_only() {
        let p = tmp("missing");
        let md = p.join("study/media");
        std::fs::write(md.join("have.mp3"), b"x").unwrap();
        record(&p, 7, "Core", &["Core 2k".into()], &[("have.mp3".into(), 1), ("gone.mp3".into(), 1), ("../bad".into(), 1)], 1);
        record(&p, 8, "Deleted", &["Old deck".into()], &[("x.mp3".into(), 1)], 1);
        let all = load(&p);
        let decks = vec!["Default".to_string(), "Core 2k::Vocab".to_string()];
        let need = needing_media(&all, &decks, &md, &HashSet::new());
        assert_eq!(need.len(), 1);
        assert_eq!(need[0].0.id, 7);
        assert_eq!(need[0].1, ["gone.mp3".to_string()].into_iter().collect());
        let skip: HashSet<u32> = [7].into_iter().collect();
        assert!(needing_media(&all, &decks, &md, &skip).is_empty());
        let _ = std::fs::remove_dir_all(&p);
    }
}
