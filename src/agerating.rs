//! Age ratings of videos, manga and novels, shown the Brazilian way (ClassInd: L, 10, 12, 14, 16, 18).
//!
//! Every source says it differently: TMDB and IMDb give a country's certificate ("R", "TV-MA", "16"), MyAnimeList a
//! line ("R+ - Mild Nudity", "Rx - Hentai"), AniList a flag (isAdult), MangaDex a word (safe, suggestive, erotica,
//! pornographic), the extensions of manga and novels mark the source NSFW and the titles carry genres ("Hentai",
//! "Smut"). All of it is turned into one age here. What was learned about a title is kept in `<data>/age-ratings.json`,
//! so its cover shows the 18 badge (and the "block 18+" setting hides it) in every list afterwards.
use crate::json::Json;
use std::collections::HashMap;
use std::path::PathBuf;

/// The age from which a title counts as adult content.
pub const ADULT: u8 = 18;

/// The minimum age of a certificate or rating line, or None when the text is not one.
pub fn parse(raw: &str) -> Option<u8> {
    let t = raw.trim();
    if t.is_empty() {
        return None;
    }
    let low = t.to_lowercase();
    // MyAnimeList: "G - All Ages", "PG - Children", "PG-13 - Teens 13 or older", "R - 17+ (violence & profanity)",
    // "R+ - Mild Nudity", "Rx - Hentai" (the code is before " - ").
    let code = low.split(" - ").next().unwrap_or(&low).trim().to_string();
    let code = code.trim_start_matches("rated ").trim().to_string();
    let age = match code.as_str() {
        "rx" | "r18" | "r-18" | "r18+" | "x" | "xxx" | "nc-17" | "nc17" | "a" | "adult" | "adults only" | "ao" | "hentai" | "pornographic" | "erotica18" => 18,
        "r+" => 16,
        "r" => 16,
        "tv-ma" | "tvma" | "ma" | "ma15+" | "m18" => 16,
        "tv-14" | "tv14" | "14a" | "14+" => 14,
        "pg-13" | "pg13" => 12,
        "tv-pg" | "pg" | "tv-y7" | "tv-y7-fv" => 10,
        "g" | "tv-g" | "tv-y" | "u" | "e" | "l" | "al" | "livre" | "all ages" | "safe" | "0" => 0,
        "suggestive" => 14,
        "erotica" => 18,
        _ => {
            // "18", "16+", "+18", "A16", "12A", "K-18" (Finland), "FSK 16", "PEGI 18", "R15+", "M"...
            let digits: String = code.chars().filter(|c| c.is_ascii_digit()).collect();
            match digits.parse::<u32>() {
                Ok(n) if (1..=21).contains(&n) => n.min(18) as u8,
                _ => return None,
            }
        }
    };
    Some(br_age(age))
}

/// The nearest Brazilian band at or above an age (17 counts as 18 only when it was said as adults: MPA's "R" is 16 here).
pub fn br_age(age: u8) -> u8 {
    match age {
        0 => 0,
        1..=10 => 10,
        11..=12 => 12,
        13..=14 => 14,
        15..=16 => 16,
        17 => 16,
        _ => 18,
    }
}

/// "L" (livre) or the age as the Brazilian rating writes it.
pub fn label(age: u8) -> String {
    if age == 0 {
        "L".into()
    } else {
        age.to_string()
    }
}

/// Genres and tags that only adult titles carry.
const ADULT_TAGS: &[&str] = &["hentai", "smut", "adult", "adults", "pornographic", "porn", "erotica", "erotic", "erótico", "erotico", "+18", "18+", "r18", "r-18", "xxx", "sexual content", "nsfw", "adulto", "adultos", "conteúdo adulto"];

/// Tags that point to a high rating without making a title adult on their own.
const MATURE_TAGS: &[&str] = &["mature", "ecchi", "gore", "maduro"];

/// The age the genres of a title point to (only when they say something).
pub fn of_tags(tags: &[String]) -> Option<u8> {
    let mut best: Option<u8> = None;
    for t in tags {
        let low = t.trim().to_lowercase();
        if ADULT_TAGS.contains(&low.as_str()) {
            return Some(ADULT);
        }
        if MATURE_TAGS.contains(&low.as_str()) {
            best = Some(best.unwrap_or(0).max(16));
        }
    }
    best
}

/// What the app knows about the rating of one title.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Rating {
    /// Brazilian age band (0 = livre).
    pub age: u8,
    /// The text as the source gave it ("R", "Rx - Hentai", "erotica"), for the info page.
    pub raw: String,
}

impl Rating {
    pub fn adult(&self) -> bool {
        self.age >= ADULT
    }
    pub fn json(&self) -> Json {
        Json::obj(vec![("age", (self.age as f64).into()), ("label", label(self.age).into()), ("raw", self.raw.as_str().into()), ("adult", self.adult().into())])
    }
}

/// The JSON of an optional rating for the pages: `null` when nothing is known.
pub fn json_of(r: Option<&Rating>) -> Json {
    r.map(|r| r.json()).unwrap_or(Json::Null)
}

/// Ratings learned per title id (video ids such as "tt0111161", "mangadex:…", "<plugin>:<path>"), kept on disk.
#[derive(Clone, Debug, Default)]
pub struct Store {
    pub map: HashMap<String, Rating>,
    path: Option<PathBuf>,
}

impl Store {
    pub fn load(path: PathBuf) -> Store {
        let mut map = HashMap::new();
        if let Some(j) = std::fs::read_to_string(&path).ok().and_then(|t| Json::parse(&t).ok()) {
            if let Json::Obj(fields) = &j {
                for (k, v) in fields {
                    let age = v.get("age").as_u64().unwrap_or(0).min(18) as u8;
                    map.insert(k.clone(), Rating { age, raw: v.get("raw").str() });
                }
            }
        }
        Store { map, path: Some(path) }
    }

    pub fn get(&self, id: &str) -> Option<&Rating> {
        self.map.get(key(id))
    }

    /// Keeps the rating of a title (a known one is replaced only by a different one). True when it changed.
    pub fn learn(&mut self, id: &str, r: Rating) -> bool {
        let k = key(id).to_string();
        if k.is_empty() || self.map.get(&k) == Some(&r) {
            return false;
        }
        self.map.insert(k, r);
        self.save();
        true
    }

    fn save(&self) {
        let Some(p) = self.path.as_ref() else { return };
        let mut keys: Vec<&String> = self.map.keys().collect();
        keys.sort();
        let fields: Vec<(String, Json)> = keys
            .into_iter()
            .map(|k| {
                let r = &self.map[k];
                (k.clone(), Json::obj(vec![("age", (r.age as f64).into()), ("raw", r.raw.as_str().into())]))
            })
            .collect();
        let _ = std::fs::write(p, Json::Obj(fields).dump());
    }
}

/// The title an id belongs to: an episode id "tt123:1:2" is the series "tt123".
fn key(id: &str) -> &str {
    let id = id.trim();
    if id.starts_with("tt") {
        id.split(':').next().unwrap_or(id)
    } else {
        id
    }
}

/// The rating of a raw text, or None.
pub fn rating_of(raw: &str) -> Option<Rating> {
    parse(raw).map(|age| Rating { age, raw: raw.trim().to_string() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_usual_certificates() {
        assert_eq!(parse("R"), Some(16));
        assert_eq!(parse("NC-17"), Some(18));
        assert_eq!(parse("PG-13"), Some(12));
        assert_eq!(parse("TV-MA"), Some(16));
        assert_eq!(parse("TV-14"), Some(14));
        assert_eq!(parse("G"), Some(0));
        assert_eq!(parse("L"), Some(0));
        assert_eq!(parse("16"), Some(16));
        assert_eq!(parse("18"), Some(18));
        assert_eq!(parse("A12"), Some(12));
        assert_eq!(parse("+18"), Some(18));
        assert_eq!(parse("Rx - Hentai"), Some(18));
        assert_eq!(parse("R+ - Mild Nudity"), Some(16));
        assert_eq!(parse("R - 17+ (violence & profanity)"), Some(16));
        assert_eq!(parse("PG-13 - Teens 13 or older"), Some(12));
        assert_eq!(parse("G - All Ages"), Some(0));
        assert_eq!(parse("pornographic"), Some(18));
        assert_eq!(parse("Not Rated"), None);
        assert_eq!(parse(""), None);
    }

    #[test]
    fn genres_mark_adult_titles() {
        let v = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert_eq!(of_tags(&v(&["Action", "Hentai"])), Some(18));
        assert_eq!(of_tags(&v(&["Romance", "Smut"])), Some(18));
        assert_eq!(of_tags(&v(&["Ecchi", "Comedy"])), Some(16));
        assert_eq!(of_tags(&v(&["Comedy"])), None);
    }

    #[test]
    fn store_keeps_ratings_per_title() {
        let dir = std::env::temp_dir().join(format!("rh-age-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("age-ratings.json");
        let mut s = Store::load(p.clone());
        assert!(s.learn("tt42:1:3", rating_of("NC-17").unwrap()));
        assert!(!s.learn("tt42", rating_of("NC-17").unwrap()));
        let back = Store::load(p);
        assert!(back.get("tt42").unwrap().adult());
        assert_eq!(back.get("tt42:2:1").unwrap().raw, "NC-17");
        let _ = std::fs::remove_dir_all(dir);
    }
}
