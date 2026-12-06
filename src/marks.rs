//! Highlights (HP 2026-12-06): passages a reader marks in a novel chapter (or a manga page) to find again. Kept in
//! `marks.json` of the profile in use (so backups and profiles carry them); newest first. Each one knows its series,
//! chapter and place (the paragraph of a chapter, or the page), so it opens exactly there.
use crate::json::Json;
use std::path::Path;

const FILE: &str = "marks.json";

pub fn load(profile_dir: &Path) -> Vec<Json> {
    std::fs::read_to_string(profile_dir.join(FILE)).ok().and_then(|t| Json::parse(&t).ok()).map(|j| j.items().to_vec()).unwrap_or_default()
}

fn save(profile_dir: &Path, list: &[Json]) -> Result<(), String> {
    let _ = std::fs::create_dir_all(profile_dir);
    let tmp = profile_dir.join("marks.json.tmp");
    std::fs::write(&tmp, Json::Arr(list.to_vec()).pretty()).and_then(|_| std::fs::rename(&tmp, profile_dir.join(FILE))).map_err(|e| format!("Could not save the highlight: {}", e))
}

/// Adds a highlight: {kind: "novel"|"manga", series: {id, title, cover}, chapterId, chapterLabel, place, text, note?}.
/// The same passage marked twice is kept once. Returns its id.
pub fn add(profile_dir: &Path, m: &Json, now: u64) -> Result<String, String> {
    let series = m.get("series");
    let (sid, cid, text) = (series.get("id").str(), m.get("chapterId").str(), m.get("text").str());
    if sid.is_empty() || text.trim().is_empty() {
        return Err("Nothing to highlight.".to_string());
    }
    let place = m.get("place").as_i64().unwrap_or(0);
    let mut list = load(profile_dir);
    list.retain(|x| !(x.get("seriesId").str() == sid && x.get("chapterId").str() == cid && x.get("place").as_i64() == Some(place) && x.get("text").str() == text));
    let id = format!("m{}{}", now, list.len());
    let kind = if m.get("kind").str() == "manga" { "manga" } else { "novel" };
    list.insert(
        0,
        Json::obj(vec![
            ("id", id.as_str().into()),
            ("kind", kind.into()),
            ("seriesId", sid.as_str().into()),
            ("title", series.get("title").str().into()),
            ("cover", series.get("cover").str().into()),
            ("chapterId", cid.as_str().into()),
            ("chapterLabel", m.get("chapterLabel").str().into()),
            ("place", (place as f64).into()),
            ("text", text.chars().take(4000).collect::<String>().into()),
            ("note", m.get("note").str().into()),
            ("at", (now as f64).into()),
        ]),
    );
    list.truncate(5000);
    save(profile_dir, &list)?;
    Ok(id)
}

pub fn remove(profile_dir: &Path, id: &str) -> Result<(), String> {
    let mut list = load(profile_dir);
    list.retain(|x| x.get("id").str() != id);
    save(profile_dir, &list)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn marks_are_added_once_and_removed() {
        let d = std::env::temp_dir().join(format!("rh-marks-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        let m = Json::parse(r#"{"kind":"novel","series":{"id":"p:1","title":"T","cover":""},"chapterId":"c1","chapterLabel":"Ch. 1","place":3,"text":"hello"}"#).unwrap();
        let id = add(&d, &m, 10).unwrap();
        add(&d, &m, 11).unwrap();
        let l = load(&d);
        assert_eq!(l.len(), 1);
        assert_eq!(l[0].get("place").as_i64(), Some(3));
        assert_ne!(l[0].get("id").str(), id);
        remove(&d, &l[0].get("id").str()).unwrap();
        assert!(load(&d).is_empty());
        assert!(add(&d, &Json::parse(r#"{"series":{"id":""},"text":"x"}"#).unwrap(), 1).is_err());
        let _ = std::fs::remove_dir_all(&d);
    }
}
