//! Age ratings in the app: what is known of each title (see `agerating`), the 18 badge, and the "block 18+" setting
//! (`general.block_adult`), which hides adult titles and sources everywhere and refuses to load their streams,
//! chapters and pages.
use super::*;
use crate::agerating::{self, Rating};

/// The toast when something rated 18 is refused.
pub const BLOCKED: &str = "Content rated 18+ is blocked in Preferences";

impl Core {
    /// The "block 18+" setting is on.
    pub fn blocks_adult(&self) -> bool {
        self.settings.general.block_adult
    }

    /// A manga source or a novel plugin for adults that the title (by its id) comes from.
    pub fn source_adult(&self, id: &str) -> bool {
        self.manga_sources.iter().any(|s| s.nsfw && !s.id.is_empty() && id.contains(&s.id))
            || self.novel_installed.iter().any(|p| id.starts_with(&format!("{}:", p.id)) && crate::suwayomi::looks_adult(&p.name))
    }

    /// The highest rating known for a title: the one learned before, its genres, its source.
    pub fn age_of(&self, id: &str, tags: &[String]) -> Option<Rating> {
        let stored = self.ages.get(id).cloned();
        let tagged = agerating::of_tags(tags).map(|age| Rating { age, raw: String::new() });
        let source = self.source_adult(id).then(|| Rating { age: agerating::ADULT, raw: "NSFW".into() });
        [stored, tagged, source].into_iter().flatten().max_by_key(|r| (r.age, !r.raw.is_empty()))
    }

    /// The title is rated 18 and the setting blocks such titles.
    pub fn is_blocked(&self, id: &str, tags: &[String]) -> bool {
        self.blocks_adult() && self.age_of(id, tags).map(|r| r.adult()).unwrap_or(false)
    }

    /// The title page that is open is blocked.
    pub fn detail_blocked(&self) -> bool {
        self.detail.as_ref().map(|d| self.is_blocked(&d.meta.id, &d.meta.genres)).unwrap_or(false)
    }

    /// The rating of the title page from everything loaded for it (MyAnimeList / TMDB, IMDb's certificate, genres),
    /// kept for its covers; a blocked title loses its streams.
    pub(super) fn learn_detail_age(&mut self) {
        let Some(d) = self.detail.as_ref() else { return };
        let mut found: Vec<Rating> = Vec::new();
        if let Some(r) = d.mal.info.as_ref().and_then(|i| agerating::rating_of(&i.rating)) {
            found.push(r);
        }
        if let Some(r) = agerating::rating_of(&d.mal.cert) {
            found.push(r);
        }
        if let Some(age) = agerating::of_tags(&d.meta.genres) {
            found.push(Rating { age, raw: String::new() });
        }
        let Some(best) = found.into_iter().max_by_key(|r| (r.age, !r.raw.is_empty())) else { return };
        let id = d.meta.id.clone();
        self.ages.learn(&id, best);
        if self.detail_blocked() {
            self.stream_gen += 1;
            if let Some(d) = self.detail.as_mut() {
                d.streams = None;
                d.autoplay = false;
            }
            self.events.push(Event::Streams);
        }
        self.events.push(Event::Detail);
    }

    /// Keeps what the genres (and MangaDex's content rating, which comes as a tag) say of a manga or novel.
    pub(super) fn learn_series_age(&mut self, id: &str, tags: &[String]) {
        if let Some(age) = agerating::of_tags(tags) {
            let raw = if age >= agerating::ADULT { "18+".to_string() } else { String::new() };
            if self.ages.get(id).map(|r| r.age < age).unwrap_or(true) {
                self.ages.learn(id, Rating { age, raw });
            }
        } else if self.source_adult(id) && self.ages.get(id).is_none() {
            self.ages.learn(id, Rating { age: agerating::ADULT, raw: "NSFW".into() });
        }
    }

    /// The "block 18+" setting changed: every list, page and source list is drawn again; a blocked page loses its streams.
    pub fn age_block_changed(&mut self) {
        if self.detail_blocked() {
            self.stream_gen += 1;
            if let Some(d) = self.detail.as_mut() {
                d.streams = None;
            }
        }
        for e in [Event::Home, Event::Search, Event::Library, Event::Detail, Event::Streams, Event::Mal, Event::Genre, Event::MangaList, Event::MangaLibrary, Event::MangaView, Event::MangaSources, Event::NovelList, Event::NovelLibrary, Event::NovelView, Event::NovelPlugins] {
            self.events.push(e);
        }
    }

    /// The rating for a page or a cover, as JSON (`null` when unknown).
    pub fn age_json(&self, id: &str, tags: &[String]) -> crate::json::Json {
        agerating::json_of(self.age_of(id, tags).as_ref())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn core() -> Core {
        let dir = std::env::temp_dir().join(format!("rh-agecore-{}-{}", std::process::id(), rand_tag()));
        Core::new_in(dir)
    }

    fn rand_tag() -> u128 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0)
    }

    #[test]
    fn blocks_adult_titles_only_when_asked() {
        let mut c = core();
        let tags = vec!["Hentai".to_string()];
        assert!(c.age_of("x:1", &tags).unwrap().adult());
        assert!(!c.is_blocked("x:1", &tags));
        c.settings.general.block_adult = true;
        assert!(c.is_blocked("x:1", &tags));
        assert!(!c.is_blocked("x:2", &["Comedy".to_string()]));
        c.ages.learn("tt9", agerating::rating_of("NC-17").unwrap());
        assert!(c.is_blocked("tt9:1:2", &[]));
    }

    #[test]
    fn adult_sources_mark_their_titles() {
        let mut c = core();
        c.manga_sources = vec![crate::suwayomi::Source { id: "777".into(), name: "Site".into(), nsfw: true, ..Default::default() }];
        assert!(c.source_adult("suwayomi:777:/manga/1"));
        assert!(!c.source_adult("suwayomi:778:/manga/1"));
        c.learn_series_age("suwayomi:777:/manga/1", &[]);
        assert_eq!(c.ages.get("suwayomi:777:/manga/1").unwrap().age, 18);
    }
}
