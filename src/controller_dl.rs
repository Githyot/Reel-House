//! Torrents kept on disk: choosing one, downloading it in the background, marking the episodes,
//! and the list on the Torrents page. This file is part of `controller` (it needs the private parts of `Core`).
use super::*;
use crate::downloads::{self, DlFile, Download, EpState};
use std::collections::HashSet;
use std::sync::Mutex;

/// Marks an error of `dl_begin` that only means "every episode of this torrent was already watched".
const SKIPPED_ALL: &str = "\u{1}skipped:";

/// Episodes added to a running torrent (another season ticked while it downloads): hash -> (file index, size).
/// The monitor of the torrent counts them too.
fn added() -> &'static Mutex<HashMap<String, Vec<(usize, u64)>>> {
    static A: std::sync::OnceLock<Mutex<HashMap<String, Vec<(usize, u64)>>>> = std::sync::OnceLock::new();
    A.get_or_init(Default::default)
}

/// Episodes cancelled one by one from the progress panel while their torrent goes on: torrent hash -> file indexes.
/// The monitor of the torrent stops counting them.
/// Kept torrents whose files on disk the engine is checking now (`dl_find_on_disk`): info hashes.
fn checking() -> &'static Mutex<HashSet<String>> {
    static C: std::sync::OnceLock<Mutex<HashSet<String>>> = std::sync::OnceLock::new();
    C.get_or_init(Default::default)
}

fn dropped() -> &'static Mutex<HashMap<String, HashSet<usize>>> {
    static D: std::sync::OnceLock<Mutex<HashMap<String, HashSet<usize>>>> = std::sync::OnceLock::new();
    D.get_or_init(Default::default)
}
use crate::model::Video;

/// The "Keep downloaded" window: the torrents found for the first episode of a season.
pub struct DlPick {
    pub gen: u64,
    pub season: i64,
    pub seasons: Vec<i64>,
    pub loading: bool,
    pub list: Vec<Stream>,
    pub errors: Vec<String>,
}

#[derive(Clone, Debug)]
pub struct TorrentRow {
    /// Hash of the torrent, or "folder:NAME" for a folder the app has no record of.
    pub key: String,
    pub title: String,
    pub detail: String,
    pub poster: Option<String>,
    pub bytes: u64,
    pub saved: bool,
    pub percent: f64,
    pub downloading: bool,
}

/// Torrents of the same content, shown together with its cover.
#[derive(Clone, Debug, Default)]
pub struct TorrentGroup {
    pub key: String,
    pub title: String,
    pub poster: Option<String>,
    pub bytes: u64,
    pub saved_bytes: u64,
    pub rows: Vec<TorrentRow>,
}

#[derive(Clone, Debug, Default)]
pub struct Overview {
    pub total: u64,
    pub saved: u64,
    pub cache: u64,
    pub groups: Vec<TorrentGroup>,
}

pub fn load_covers(dir: &std::path::Path) -> HashMap<String, (String, String)> {
    let Ok(text) = std::fs::read_to_string(dir.join("covers.json")) else { return HashMap::new() };
    let Ok(j) = crate::json::Json::parse(&text) else { return HashMap::new() };
    j.entries().iter().map(|(k, v)| (k.clone(), (v.get("name").str(), v.get("poster").str()))).collect()
}

fn save_covers(dir: &std::path::Path, covers: &HashMap<String, (String, String)>) {
    let pairs: Vec<(String, crate::json::Json)> = covers
        .iter()
        .map(|(k, (n, p))| (k.clone(), crate::json::Json::obj(vec![("name", crate::json::Json::Str(n.clone())), ("poster", crate::json::Json::Str(p.clone()))])))
        .collect();
    let _ = std::fs::write(dir.join("covers.json"), crate::json::Json::Obj(pairs).dump());
}

/// Looks a title up in the catalog to get its cover: series first, then movies.
fn find_cover(http: &dyn Http, title: &str) -> Option<(String, String)> {
    let words: Vec<&str> = title.split_whitespace().collect();
    let mut tries = vec![title.to_string()];
    if words.len() > 2 {
        tries.push(words[..2].join(" "));
    }
    for q in tries {
        for kind in ["series", "movie"] {
            let url = format!("https://v3-cinemeta.strem.io/catalog/{}/top/search={}.json", kind, crate::util::url_encode(&q));
            if let Ok(j) = crate::http::get_json(http, &url, 15) {
                if let Some(m) = j.get("metas").items().iter().find(|m| !m.get("poster").str().is_empty()) {
                    return Some((m.get("name").str(), m.get("poster").str()));
                }
            }
        }
    }
    None
}

/// Follows a download in the engine until it finishes, reporting progress.
fn monitor(tx: &Sender<Msg>, http: &dyn Http, base: &str, id: u64, hash: &str, files: &[(usize, u64)]) {
    let rq = Rqbit { http, base: base.to_string() };
    let mut misses = 0;
    loop {
        match rq.stats(id) {
            Some(st) => {
                misses = 0;
                let (mut got, mut total) = (0u64, 0u64);
                let mut done = Vec::new();
                let gone = dropped().lock().ok().and_then(|g| g.get(hash).cloned()).unwrap_or_default();
                let more = added().lock().ok().and_then(|g| g.get(hash).cloned()).unwrap_or_default();
                let files: Vec<&(usize, u64)> = files.iter().chain(more.iter().filter(|(i, _)| !files.iter().any(|(j, _)| j == i))).filter(|(i, _)| !gone.contains(i)).collect();
                for (idx, len) in files.iter().copied() {
                    let p = st.file_progress.get(*idx).copied().unwrap_or(0).min(*len);
                    got += p;
                    total += *len;
                    if *len > 0 && p >= *len {
                        done.push(*idx);
                    }
                }
                let complete = st.finished || (!files.is_empty() && done.len() == files.len());
                let percent = if total > 0 { got as f64 * 100.0 / total as f64 } else { st.percent() };
                if tx.send(Msg::DlProgress(hash.to_string(), percent, done, complete)).is_err() || complete {
                    return;
                }
            }
            None => {
                misses += 1;
                if misses > 20 {
                    return;
                }
            }
        }
        std::thread::sleep(Duration::from_secs(3));
    }
}

impl Core {
    // ----- what the episode rows show -----

    pub(super) fn season_episode_of(&self, video_id: &str) -> Option<(i64, i64)> {
        let d = self.detail.as_ref()?;
        let (s, e) = match d.meta.videos.iter().find(|v| v.id == video_id) {
            Some(v) if v.season.is_some() || v.episode.is_some() => (v.season, v.episode),
            _ => parse_episode_id(video_id),
        };
        Some((s.unwrap_or(1), e?))
    }

    /// Saved on disk, being downloaded, or only online.
    pub fn episode_state(&self, v: &Video) -> EpState {
        let Some(d) = self.detail.as_ref() else { return EpState::Online };
        let (Some(e), s) = (v.episode, v.season.unwrap_or(1)) else { return EpState::Online };
        downloads::episode_state(&self.downloads, &self.torrents_dir(), &d.meta.id, s, e)
    }

    /// The copy on disk of an episode, as a stream that goes first in the list.
    pub(super) fn local_stream_for(&self, video_id: &str) -> Option<Stream> {
        let d = self.detail.as_ref()?;
        let (s, e) = self.season_episode_of(video_id)?;
        let (dl, f, path) = downloads::saved_for(&self.downloads, &self.torrents_dir(), &d.meta.id, s, e)?;
        Some(Stream {
            addon: "Saved on disk".to_string(),
            name: if dl.headline.is_empty() { streams::res_label(dl.res) } else { dl.headline.clone() },
            desc: dl.lines.join("\n"),
            local: Some(path.to_string_lossy().into_owned()),
            info_hash: Some(dl.hash.clone()),
            filename: f.path.rsplit('/').next().map(|n| n.to_string()),
            res: dl.res,
            seeders: dl.seeders,
            size_mb: dl.size_mb,
            ..Default::default()
        })
    }

    // ----- choosing what to keep -----

    /// Opens the "Keep downloaded" window for the season on screen.
    pub fn dl_open(&mut self) {
        let Some(d) = self.detail.as_ref() else { return };
        let seasons: Vec<i64> = d.meta.seasons().into_iter().filter(|s| *s >= 1).collect();
        let season = if seasons.contains(&d.season) { d.season } else { seasons.first().copied().unwrap_or(1) };
        self.dl_gen += 1;
        self.dl_pick = Some(DlPick { gen: self.dl_gen, season, seasons, loading: false, list: vec![], errors: vec![] });
        self.dl_load_streams(season);
    }

    pub fn dl_close(&mut self) {
        self.dl_pick = None;
        self.dl_gen += 1;
    }

    /// Looks for torrents of the first episode of a season (season packs are listed there too).
    pub fn dl_load_streams(&mut self, season: i64) {
        let Some(d) = self.detail.as_ref() else { return };
        let Some(first) = d.meta.episodes(season).first().map(|v| v.id.clone()) else { return };
        let kind = d.meta.kind.clone();
        self.dl_gen += 1;
        let gen = self.dl_gen;
        if let Some(p) = self.dl_pick.as_mut() {
            p.gen = gen;
            p.season = season;
            p.loading = true;
            p.list.clear();
            p.errors.clear();
        }
        self.events.push(Event::DlPick);
        let (entries, preferred) = (self.settings.addons.clone(), self.settings.general.preferred_height);
        self.spawn(move |tx, http| {
            let found = addons::fetch_streams(&*http, &entries, &kind, &first);
            let mut seen: Vec<String> = Vec::new();
            let mut list: Vec<Stream> = found
                .items
                .into_iter()
                .filter(|s| s.is_torrent())
                .filter(|s| {
                    let key = s.info_hash.clone().unwrap_or_default();
                    !seen.contains(&key) && {
                        seen.push(key);
                        true
                    }
                })
                .collect();
            streams::rank(&mut list, preferred);
            send(tx, Msg::DlStreams(gen, list, found.errors));
        });
    }

    pub(super) fn on_dl_streams(&mut self, gen: u64, list: Vec<Stream>, errors: Vec<String>) {
        if let Some(p) = self.dl_pick.as_mut().filter(|p| p.gen == gen) {
            p.loading = false;
            p.list = list;
            p.errors = errors;
            self.events.push(Event::DlPick);
        }
    }

    /// Starts keeping the chosen torrent: every episode of the ticked seasons that it holds. Episodes it does
    /// not hold are looked for in other torrents of the same release family (same group, quality, source).
    ///
    /// `next_only` (HP, 2026-11-29): only the episodes after the furthest one the user watched in each season, and
    /// never one marked watched; otherwise every episode.
    pub fn dl_start(&mut self, idx: usize, seasons: Vec<i64>, next_only: bool) {
        let Some(p) = self.dl_pick.as_ref() else { return };
        let Some(stream) = p.list.get(idx).cloned() else { return };
        let Some(d) = self.detail.as_ref() else { return };
        let reference = d.meta.episodes(p.season).first().and_then(|v| v.episode).map(|e| (p.season, e));
        let meta = d.meta.clone();
        let skip = if next_only { self.dl_watched_skip(&meta, &seasons) } else { HashSet::new() };
        let wanted: usize = seasons.iter().map(|s| meta.episodes(*s).len()).sum();
        self.dl_pick = None;
        self.events.push(Event::DlPick);
        if next_only && wanted > 0 && skip.len() >= wanted {
            self.toast("You already watched every episode of the chosen seasons.");
            return;
        }
        self.toast("Looking for the files in this torrent…");
        self.dl_begin(stream, seasons, reference, meta, None, true, skip);
    }

    /// The torrent of this title being kept (the newest), if any: ticking another season adds to it.
    pub fn dl_keeping(&self, meta_id: &str) -> Option<&Download> {
        self.downloads.iter().filter(|d| d.saved && d.meta_id == meta_id && !d.magnet.is_empty()).max_by_key(|d| d.added)
    }

    /// "Also season N" ticked while this title is already being kept (HP, 2026-11-29): the season starts at once,
    /// from the same torrent when it holds it, else from torrents of the same release family.
    pub fn dl_add_season(&mut self, season: i64, next_only: bool) {
        let Some(d) = self.detail.as_ref() else { return };
        let meta = d.meta.clone();
        let Some(cur) = self.dl_keeping(&meta.id).cloned() else { return };
        let skip = if next_only { self.dl_watched_skip(&meta, &[season]) } else { HashSet::new() };
        let eps = meta.episodes(season);
        if eps.is_empty() {
            return;
        }
        if next_only && skip.len() >= eps.len() {
            self.toast("You already watched every episode of the chosen seasons.");
            return;
        }
        let reference = Stream {
            name: cur.headline.clone(),
            desc: cur.lines.join("\n"),
            info_hash: Some(cur.hash.clone()),
            res: cur.res,
            seeders: cur.seeders,
            size_mb: cur.size_mb,
            ..Default::default()
        };
        let running = self.dl_running.contains(&cur.hash);
        self.dl_running.insert(cur.hash.clone());
        self.toast(&format!("Adding season {} to the download…", season));
        let (engine, exe, rt_dir, dl_dir) = (self.engine.clone(), self.rt.rqbit.clone(), self.rt.dir.clone(), self.torrents_dir());
        let abs = {
            let before: usize = meta.seasons().into_iter().filter(|x| *x >= 1 && *x < season).map(|x| meta.episodes(x).len()).sum();
            (before > 0).then_some((eps.len(), before as i64))
        };
        self.spawn(move |tx, http| {
            let got = (|| -> Result<(String, u64, Vec<DlFile>), String> {
                let base = ensure_engine(&*http, &engine, exe.as_deref(), &rt_dir, &dl_dir, &|_| {})?;
                let rq = Rqbit { http: &*http, base: base.clone() };
                let (_, files) = rq.list_files(&cur.magnet)?;
                let mut plan = downloads::plan_for(&files, &[season], None, None, abs);
                plan.retain(|f| !skip.contains(&(f.season.unwrap_or(season), f.episode.unwrap_or(0))));
                plan.retain(|f| !cur.files.iter().any(|g| g.idx == f.idx));
                if plan.is_empty() {
                    return Ok((base, 0, plan));
                }
                let only: Vec<usize> = cur.files.iter().filter(|f| !f.done).map(|f| f.idx).chain(plan.iter().map(|f| f.idx)).collect();
                let (id, _, _) = rq.add_only(&cur.magnet, &only)?;
                Ok((base, id, plan))
            })();
            let (base, id, plan) = match got {
                Ok(x) => x,
                Err(e) => {
                    send(tx, Msg::DlAdded(Err(e), if running { String::new() } else { cur.hash.clone() }));
                    return;
                }
            };
            // the episodes of the season this torrent does not hold: the same release family
            let missing: Vec<(i64, i64, String)> = meta
                .episodes(season)
                .iter()
                .filter_map(|v| v.episode.map(|e| (e, v.id.clone())))
                .filter(|(e, _)| !skip.contains(&(season, *e)) && !plan.iter().any(|f| f.episode == Some(*e)))
                .map(|(e, id)| (season, e, id))
                .collect();
            if !missing.is_empty() {
                send(tx, Msg::DlMissing(Box::new(meta.clone()), Box::new(reference.clone()), missing));
            }
            if plan.is_empty() {
                if !running {
                    send(tx, Msg::DlAdded(Err(String::new()), cur.hash.clone()));
                }
                return;
            }
            let more: Vec<(usize, u64)> = plan.iter().map(|f| (f.idx, f.len)).collect();
            if let Ok(mut g) = added().lock() {
                g.entry(cur.hash.clone()).or_default().extend(more.iter().copied());
            }
            send(tx, Msg::DlExtended(cur.hash.clone(), plan));
            if !running {
                // the torrent had finished (or was not running): follow it again
                let mut all: Vec<(usize, u64)> = cur.files.iter().map(|f| (f.idx, f.len)).collect();
                all.extend(more);
                monitor(tx, &*http, &base, id, &cur.hash, &all);
            }
        });
    }

    pub(super) fn on_dl_extended(&mut self, hash: String, files: Vec<DlFile>) {
        let Some(d) = self.downloads.iter_mut().find(|d| d.hash == hash) else { return };
        let n = files.len();
        for f in files {
            if !d.files.iter().any(|g| g.idx == f.idx) {
                d.files.push(f);
            }
        }
        d.complete = false;
        let title = d.title.clone();
        downloads::save(&self.data_dir, &self.downloads);
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
        self.toast(&format!("{}: {} more episodes downloading.", title, n));
    }

    /// Episodes "only the next ones" leaves out: in each season, every episode up to the furthest one watched,
    /// and any other episode marked watched.
    pub(super) fn dl_watched_skip(&self, meta: &MetaItem, seasons: &[i64]) -> HashSet<(i64, i64)> {
        let mut skip = HashSet::new();
        for s in seasons {
            let eps: Vec<(i64, bool)> = meta.episodes(*s).iter().filter_map(|v| v.episode.map(|e| (e, self.is_watched(&v.id)))).collect();
            let furthest = eps.iter().filter(|(_, w)| *w).map(|(e, _)| *e).max();
            for (e, w) in eps {
                if w || furthest.map(|f| e <= f).unwrap_or(false) {
                    skip.insert((*s, e));
                }
            }
        }
        skip
    }

    #[allow(clippy::too_many_arguments)]
    fn dl_begin(&mut self, stream: Stream, seasons: Vec<i64>, reference: Option<(i64, i64)>, meta: MetaItem, only: Option<(i64, i64)>, find_rest: bool, skip: HashSet<(i64, i64)>) {
        let Some(hash) = stream.info_hash.clone() else { return };
        let Some(magnet) = streams::magnet(&stream) else { return };
        // the page of the title is kept with its episodes, so they open and play offline (controller.rs open_detail)
        if !meta.videos.is_empty() {
            crate::settings::save_detail(&self.data_dir, &meta);
        }
        let mut dl = Download {
            hash: hash.clone(),
            magnet: magnet.clone(),
            saved: true,
            meta_id: meta.id.clone(),
            kind: meta.kind.clone(),
            title: meta.name.clone(),
            poster: self.poster_for(&meta),
            added: util::now_unix(),
            headline: stream.headline(),
            lines: stream.detail_lines().into_iter().take(4).collect(),
            res: stream.res,
            seeders: stream.seeders,
            size_mb: stream.size_mb,
            ..Default::default()
        };
        if self.dl_running.contains(&hash) {
            if find_rest {
                self.toast("This torrent is already downloading.");
            }
            return;
        }
        self.dl_running.insert(hash);
        let (engine, exe, rt_dir, dl_dir) = (self.engine.clone(), self.rt.rqbit.clone(), self.rt.dir.clone(), self.torrents_dir());
        // For torrents that number episodes over all seasons.
        let abs = seasons.first().and_then(|s| {
            let before: usize = meta.seasons().into_iter().filter(|x| *x >= 1 && x < s).map(|x| meta.episodes(x).len()).sum();
            let len = meta.episodes(*s).len();
            (before > 0 && len > 0).then_some((len, before as i64))
        });
        self.spawn(move |tx, http| {
            let wanted = |s: i64, e: i64| !skip.contains(&(s, e));
            // Episodes of the wanted seasons that a torrent with these files does not hold.
            let missing_from = |files: &[DlFile]| -> Vec<(i64, i64, String)> {
                let mut missing = Vec::new();
                for s in &seasons {
                    for v in meta.episodes(*s) {
                        let e = v.episode.unwrap_or(0);
                        if wanted(*s, e) && !files.iter().any(|f| f.season.unwrap_or(1) == *s && f.episode == Some(e)) {
                            missing.push((*s, e, v.id.clone()));
                        }
                    }
                }
                missing
            };
            let prepared = (|| -> Result<(String, u64, Vec<(usize, u64)>, Download), String> {
                let base = ensure_engine(&*http, &engine, exe.as_deref(), &rt_dir, &dl_dir, &|_| {})?;
                let rq = Rqbit { http: &*http, base: base.clone() };
                let (name, files) = rq.list_files(&magnet)?;
                let mut plan = downloads::plan_for(&files, &seasons, reference, only, abs);
                if plan.is_empty() {
                    return Err("No episodes of the chosen seasons were found in this torrent. Try another one.".to_string());
                }
                let held = plan.clone();
                plan.retain(|f| wanted(f.season.unwrap_or(1), f.episode.unwrap_or(0)));
                if plan.is_empty() {
                    // Everything this torrent holds was already watched: only the rest is looked for elsewhere.
                    return Err(format!("{SKIPPED_ALL}{}", held.len()));
                }
                let only_idx: Vec<usize> = plan.iter().map(|f| f.idx).collect();
                let (id, name2, _) = rq.add_only(&magnet, &only_idx)?;
                dl.name = if name.is_empty() { name2 } else { name };
                dl.files = plan;
                let included = dl.files.iter().map(|f| (f.idx, f.len)).collect();
                Ok((base, id, included, dl))
            })();
            match prepared {
                Err(e) if e.starts_with(SKIPPED_ALL) => {
                    if find_rest {
                        let missing = missing_from(&[]);
                        if !missing.is_empty() {
                            send(tx, Msg::DlMissing(Box::new(meta.clone()), Box::new(stream.clone()), missing));
                        }
                    }
                    send(tx, Msg::DlAdded(Err(String::new()), stream.info_hash.clone().unwrap_or_default()));
                }
                Err(e) => send(tx, Msg::DlAdded(if find_rest { Err(e) } else { Err(String::new()) }, stream.info_hash.clone().unwrap_or_default())),
                Ok((base, id, included, dl)) => {
                    let hash = dl.hash.clone();
                    if find_rest {
                        let missing = missing_from(&dl.files);
                        if !missing.is_empty() {
                            send(tx, Msg::DlMissing(Box::new(meta.clone()), Box::new(stream.clone()), missing));
                        }
                    }
                    send(tx, Msg::DlAdded(Ok(dl), hash.clone()));
                    monitor(tx, &*http, &base, id, &hash, &included);
                }
            }
        });
    }

    /// The rest of a season: for each episode the first torrent did not hold, find the torrent of the same family.
    pub(super) fn on_dl_missing(&mut self, meta: MetaItem, reference: Stream, missing: Vec<(i64, i64, String)>) {
        let jobs: Vec<(i64, i64, String)> = missing
            .into_iter()
            .filter(|(s, e, _)| matches!(self.episode_state_of(&meta.id, *s, *e), EpState::Online))
            .collect();
        if jobs.is_empty() {
            return;
        }
        let (entries, kind) = (self.settings.addons.clone(), meta.kind.clone());
        let total = jobs.len();
        let cancel = Arc::new(AtomicBool::new(false));
        self.finding = Some(Finding { title: meta.name.clone(), total, done: 0, cancel: cancel.clone() });
        self.spawn(move |tx, http| {
            let found = std::sync::atomic::AtomicUsize::new(0);
            let per = jobs.len().div_ceil(3).max(1);
            std::thread::scope(|sc| {
                for chunk in jobs.chunks(per) {
                    let (http, tx, entries, kind, meta, reference, found, cancel) = (&http, tx, &entries, &kind, &meta, &reference, &found, &cancel);
                    sc.spawn(move || {
                        for (s, e, vid) in chunk {
                            if cancel.load(std::sync::atomic::Ordering::SeqCst) {
                                return;
                            }
                            let got = addons::fetch_streams(&**http, entries, kind, vid);
                            let pick = downloads::pick_family(reference, &got.items).map(|i| got.items[i].clone());
                            if pick.is_some() {
                                found.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                            }
                            send(tx, Msg::DlSibling(Box::new(meta.clone()), *s, *e, pick.map(Box::new)));
                        }
                    });
                }
            });
            send(tx, Msg::DlSiblingsDone(found.load(std::sync::atomic::Ordering::SeqCst), total));
        });
    }

    fn episode_state_of(&self, meta_id: &str, season: i64, episode: i64) -> EpState {
        downloads::episode_state(&self.downloads, &self.torrents_dir(), meta_id, season, episode)
    }

    pub(super) fn on_dl_sibling(&mut self, meta: MetaItem, season: i64, episode: i64, stream: Option<Stream>) {
        // Cancelled from the panel: late answers are ignored.
        let Some(f) = self.finding.as_mut() else { return };
        f.done += 1;
        let Some(stream) = stream else { return };
        if !matches!(self.episode_state_of(&meta.id, season, episode), EpState::Online) {
            return;
        }
        self.dl_begin(stream, vec![season], Some((season, episode)), meta, Some((season, episode)), false, HashSet::new());
    }

    pub(super) fn on_dl_siblings_done(&mut self, found: usize, total: usize) {
        // Cancelled from the panel: the search was already dropped.
        if self.finding.take().is_none() {
            return;
        }
        let text = if found == total {
            format!("Found all {} episodes in the same release family. They download in the background.", total)
        } else if found == 0 {
            "No other episodes from the same release were found. Try keeping another torrent.".to_string()
        } else {
            format!("Found {} of {} more episodes in the same release family.", found, total)
        };
        self.toast(&text);
    }

    pub(super) fn on_dl_added(&mut self, r: Result<Download, String>, hash: String) {
        match r {
            Err(e) => {
                self.dl_running.remove(&hash);
                // An empty message is a resume that has to wait for the next start.
                if !e.is_empty() {
                    self.toast(&e);
                }
            }
            Ok(d) => {
                let title = d.title.clone();
                match self.downloads.iter_mut().find(|x| x.hash == d.hash) {
                    // the same torrent kept again for another season: the episodes it already had stay listed
                    Some(old) => *old = downloads::merge_records(old, d),
                    None => self.downloads.push(d),
                }
                downloads::save(&self.data_dir, &self.downloads);
                self.toast(&format!("Downloading {} to disk.", title));
            }
        }
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
    }

    pub(super) fn on_dl_progress(&mut self, hash: String, percent: f64, done: Vec<usize>, complete: bool) {
        let Some(d) = self.downloads.iter_mut().find(|d| d.hash == hash) else { return };
        let before = (d.percent as u32, d.files.iter().filter(|f| f.done).count(), d.complete);
        d.percent = percent;
        for f in d.files.iter_mut() {
            if complete || done.contains(&f.idx) {
                f.done = true;
            }
        }
        d.complete = complete || d.files.iter().all(|f| f.done);
        let after = (d.percent as u32, d.files.iter().filter(|f| f.done).count(), d.complete);
        let (finished, title) = (d.complete, d.title.clone());
        if after != before {
            if after.1 != before.1 || after.2 != before.2 {
                downloads::save(&self.data_dir, &self.downloads);
                self.events.push(Event::Detail);
            }
            self.events.push(Event::Downloads);
        }
        if finished && !before.2 {
            self.dl_running.remove(&hash);
            self.toast(&format!("{} is saved on disk.", title));
            self.dl_enforce_limit();
        }
    }

    /// Continues the downloads that were not finished when the app closed.
    pub fn dl_resume_all(&mut self) {
        // A record whose episodes are all on disk is finished: resuming it with no file chosen would make the engine
        // download the whole torrent (a full series pack).
        let mut fixed = false;
        for d in self.downloads.iter_mut().filter(|d| d.saved && !d.complete && !d.files.is_empty() && d.files.iter().all(|f| f.done)) {
            d.complete = true;
            fixed = true;
        }
        if fixed {
            downloads::save(&self.data_dir, &self.downloads);
        }
        let todo: Vec<Download> = self.downloads.iter().filter(|d| d.saved && !d.complete && !d.magnet.is_empty() && !self.dl_running.contains(&d.hash) && d.files.iter().any(|f| !f.done)).cloned().collect();
        self.dl_find_on_disk();
        for d in todo {
            self.dl_running.insert(d.hash.clone());
            let (engine, exe, rt_dir, dl_dir) = (self.engine.clone(), self.rt.rqbit.clone(), self.rt.dir.clone(), self.torrents_dir());
            self.spawn(move |tx, http| {
                let only: Vec<usize> = d.files.iter().filter(|f| !f.done).map(|f| f.idx).collect();
                let started = ensure_engine(&*http, &engine, exe.as_deref(), &rt_dir, &dl_dir, &|_| {}).and_then(|base| {
                    let rq = Rqbit { http: &*http, base: base.clone() };
                    rq.add_only(&d.magnet, &only).map(|(id, _, _)| (base, id))
                });
                match started {
                    Ok((base, id)) => {
                        let included: Vec<(usize, u64)> = d.files.iter().map(|f| (f.idx, f.len)).collect();
                        monitor(tx, &*http, &base, id, &d.hash, &included);
                    }
                    Err(_) => {
                        // Not now (no engine, no internet). It is tried again the next time the app starts.
                        send(tx, Msg::DlAdded(Err(String::new()), d.hash.clone()));
                    }
                }
            });
        }
    }

    /// Episodes of a kept torrent that are on disk but not in its record (an older version replaced the record of a
    /// pack kept for S01 when S02 was asked, or the engine downloaded the whole pack): the engine checks the pieces
    /// on disk, and every episode found complete is listed as saved, in its season (HP, 2026-11-30, Gintama).
    pub(super) fn dl_find_on_disk(&mut self) {
        let dl_dir = self.torrents_dir();
        let todo: Vec<(Download, Option<MetaItem>)> = self
            .downloads
            .iter()
            .filter(|d| d.saved && !d.magnet.is_empty() && !checking().lock().map(|c| c.contains(&d.hash)).unwrap_or(true) && !downloads::unlisted_videos(&dl_dir, d).is_empty())
            .map(|d| (d.clone(), crate::settings::load_detail(&self.data_dir, &d.meta_id)))
            .collect();
        for (d, meta) in todo {
            crate::debug::log("downloads", &format!("{}: episodes on disk not in the list, checking them", d.title));
            if let Ok(mut c) = checking().lock() {
                c.insert(d.hash.clone());
            }
            let (engine, exe, rt_dir, dl_dir) = (self.engine.clone(), self.rt.rqbit.clone(), self.rt.dir.clone(), dl_dir.clone());
            self.spawn(move |tx, http| {
                let found = (|| -> Result<Vec<DlFile>, String> {
                    let base = ensure_engine(&*http, &engine, exe.as_deref(), &rt_dir, &dl_dir, &|_| {})?;
                    let rq = Rqbit { http: &*http, base };
                    // added paused: nothing is downloaded, the engine only checks what is on disk
                    let (id, _, files) = rq.add_paused_within(&d.magnet, 150)?;
                    let started = std::time::Instant::now();
                    let st = loop {
                        let st = rq.stats(id);
                        let checking = st.as_ref().map(|s| s.state == "initializing" || s.file_progress.len() < files.len()).unwrap_or(true);
                        if !checking {
                            break st.unwrap_or_default();
                        }
                        // a whole series is hundreds of GB to check
                        if started.elapsed().as_secs() > 40 * 60 {
                            return Err("the engine took too long to check the files".to_string());
                        }
                        std::thread::sleep(Duration::from_secs(3));
                    };
                    // added here only for the check (not being downloaded): out of the engine again
                    if st.state == "paused" {
                        rq.forget(id);
                    }
                    let abs_of = |s: i64| {
                        let m = meta.as_ref()?;
                        let before: usize = m.seasons().into_iter().filter(|x| *x >= 1 && *x < s).map(|x| m.episodes(x).len()).sum();
                        let len = m.episodes(s).len();
                        (before > 0 && len > 0).then_some((len, before as i64))
                    };
                    Ok(downloads::plan_all(&files, &abs_of).into_iter().filter(|f| f.len > 0 && st.file_progress.get(f.idx).copied().unwrap_or(0) >= f.len).collect())
                })();
                if let Err(e) = &found {
                    crate::debug::log("downloads", &format!("could not check the episodes on disk: {}", e));
                }
                send(tx, Msg::DlFound(d.hash.clone(), found.unwrap_or_default()));
            });
        }
    }

    pub(super) fn on_dl_found(&mut self, hash: String, found: Vec<DlFile>) {
        if let Ok(mut c) = checking().lock() {
            c.remove(&hash);
        }
        let Some(d) = self.downloads.iter_mut().find(|d| d.hash == hash) else { return };
        let n = downloads::add_found(d, found);
        crate::debug::log("downloads", &format!("{}: {} more episodes found on disk", d.title, n));
        if n == 0 {
            return;
        }
        d.complete = d.files.iter().all(|f| f.done);
        let title = d.title.clone();
        downloads::save(&self.data_dir, &self.downloads);
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
        self.toast(&format!("{}: {} more episodes found on disk.", title, n));
    }

    // ----- the Torrents page -----

    pub fn torrent_overview(&mut self) -> Overview {
        let dl_dir = self.torrents_dir();
        let on_disk = downloads::folder_entries(&dl_dir);
        let total: u64 = on_disk.iter().map(|(_, s)| *s).sum();
        let mut rows: Vec<(String, TorrentRow)> = Vec::new();
        let mut known: Vec<String> = Vec::new();
        for d in &self.downloads {
            known.push(d.root());
            known.push(d.name.clone());
            let bytes = downloads::disk_bytes(&dl_dir, d);
            if !d.saved && bytes == 0 {
                continue;
            }
            let eps = d.files.iter().filter(|f| f.episode.is_some()).count();
            let done = d.files.iter().filter(|f| f.done).count();
            let detail = if d.saved {
                if d.complete { format!("Saved on disk · {} episodes", eps) } else { format!("Downloading · {} of {} episodes · {:.0}%", done, eps, d.percent) }
            } else {
                "Streaming cache".to_string()
            };
            let title = if d.title.is_empty() { d.name.clone() } else { d.title.clone() };
            rows.push((
                downloads::series_key(&title),
                TorrentRow { key: d.hash.clone(), title: d.name.clone(), detail, poster: d.poster.clone(), bytes, saved: d.saved, percent: d.percent, downloading: d.saved && !d.complete },
            ));
        }
        for (name, bytes) in on_disk {
            if !known.contains(&name) {
                rows.push((downloads::series_key(&name), TorrentRow { key: format!("folder:{}", name), title: name, detail: "Streaming cache".to_string(), poster: None, bytes, saved: false, percent: 0.0, downloading: false }));
            }
        }
        // Torrents of the same content go together.
        let mut groups: Vec<TorrentGroup> = Vec::new();
        for (key, row) in rows {
            let clean = downloads::clean_title(&row.title);
            let shown = self.downloads.iter().find(|d| d.hash == row.key && !d.title.is_empty()).map(|d| d.title.clone()).unwrap_or(clean);
            match groups.iter_mut().find(|g| g.key == key) {
                Some(g) => {
                    // A real title (from a record) beats a cleaned file name.
                    if self.downloads.iter().any(|d| d.hash == row.key && !d.title.is_empty()) {
                        g.title = shown;
                    }
                    if g.poster.is_none() {
                        g.poster = row.poster.clone();
                    }
                    g.bytes += row.bytes;
                    if row.saved {
                        g.saved_bytes += row.bytes;
                    }
                    g.rows.push(row);
                }
                None => groups.push(TorrentGroup {
                    key,
                    title: shown,
                    poster: row.poster.clone(),
                    bytes: row.bytes,
                    saved_bytes: if row.saved { row.bytes } else { 0 },
                    rows: vec![row],
                }),
            }
        }
        for g in groups.iter_mut() {
            if let Some((name, poster)) = self.covers.get(&g.key) {
                if g.poster.is_none() && !poster.is_empty() {
                    g.poster = Some(poster.clone());
                }
                if !name.is_empty() && !self.downloads.iter().any(|d| !d.title.is_empty() && downloads::series_key(&d.title) == g.key) {
                    g.title = name.clone();
                }
            } else if g.poster.is_none() && self.cover_asked.insert(g.key.clone()) {
                let (key, title) = (g.key.clone(), g.title.clone());
                self.spawn(move |tx, http| send(tx, Msg::Cover(key, find_cover(&*http, &title))));
            }
            g.rows.sort_by(|a, b| b.saved.cmp(&a.saved).then(b.bytes.cmp(&a.bytes)));
        }
        groups.sort_by(|a, b| (b.saved_bytes > 0).cmp(&(a.saved_bytes > 0)).then(b.bytes.cmp(&a.bytes)));
        let saved: u64 = groups.iter().map(|g| g.saved_bytes).sum();
        Overview { total, saved, cache: total.saturating_sub(saved), groups }
    }

    pub(super) fn on_cover(&mut self, key: String, found: Option<(String, String)>) {
        if let Some(f) = found {
            self.covers.insert(key, f);
            save_covers(&self.data_dir, &self.covers);
            self.events.push(Event::Downloads);
        }
    }

    /// Deletes one torrent from the disk.
    pub fn remove_torrent(&mut self, key: &str) {
        let dl_dir = self.torrents_dir();
        let playing = self.session.as_ref().and_then(|s| s.torrent.as_ref()).map(|t| t.2.clone());
        let engine = self.engine.clone();
        if let Some(name) = key.strip_prefix("folder:") {
            if name.contains('/') || name.contains('\\') || name == ".." {
                return;
            }
            if self.session.is_some() {
                self.toast("Stop the video first.");
                return;
            }
            let path = dl_dir.join(name);
            std::thread::spawn(move || {
                // The engine may still hold the files open.
                if let Ok(mut g) = engine.lock() {
                    g.take();
                }
                let _ = if path.is_dir() { std::fs::remove_dir_all(&path) } else { std::fs::remove_file(&path) };
            });
            self.dl_running_reset();
            self.events.push(Event::Downloads);
            return;
        }
        if playing.as_deref() == Some(key) {
            self.toast("Stop the video first.");
            return;
        }
        let Some(i) = self.downloads.iter().position(|d| d.hash == key) else { return };
        let d = self.downloads.remove(i);
        self.dl_running.remove(&d.hash);
        downloads::save(&self.data_dir, &self.downloads);
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
        self.spawn(move |tx, http| {
            let base = engine.lock().ok().and_then(|g| g.as_ref().map(|p| p.base()));
            if let Some(b) = base {
                Rqbit { http: &*http, base: b }.delete(&d.hash);
                std::thread::sleep(Duration::from_millis(700));
            }
            let mut freed = downloads::remove_files(&dl_dir, &d);
            let left = d.files.iter().any(|f| downloads::locate(&dl_dir, &d.name, &f.path).is_some());
            let mut restart = false;
            if left {
                // Windows keeps files locked while the engine has them open: stop it and try again.
                if let Ok(mut g) = engine.lock() {
                    g.take();
                }
                std::thread::sleep(Duration::from_millis(500));
                freed += downloads::remove_files(&dl_dir, &d);
                restart = true;
            }
            send(tx, Msg::DlRemoved(format!("Freed {}.", torrent::human_bytes(freed)), restart));
        });
    }

    /// Cancels one episode of a torrent being kept, from the progress panel; the others go on (HP, 2026-11-29).
    pub fn dl_cancel_file(&mut self, hash: &str, idx: usize) {
        let Some(d) = self.downloads.iter_mut().find(|d| d.hash == hash) else { return };
        if !d.files.iter().any(|f| f.idx == idx && !f.done) {
            return;
        }
        if d.files.iter().filter(|f| !f.done).count() <= 1 && !d.files.iter().any(|f| f.done) {
            // the last episode of the torrent: the same as cancelling the whole download
            self.remove_torrent(hash);
            return;
        }
        d.files.retain(|f| f.idx != idx);
        let only: Vec<usize> = d.files.iter().filter(|f| !f.done).map(|f| f.idx).collect();
        if let Ok(mut g) = dropped().lock() {
            g.entry(hash.to_string()).or_default().insert(idx);
        }
        let finished = only.is_empty();
        if finished {
            d.complete = true;
            d.percent = 100.0;
        }
        let title = d.title.clone();
        downloads::save(&self.data_dir, &self.downloads);
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
        if finished {
            self.dl_running.remove(hash);
            self.toast(&format!("{} is saved on disk.", title));
        }
        let (engine, hash) = (self.engine.clone(), hash.to_string());
        self.spawn(move |_tx, http| {
            let base = engine.lock().ok().and_then(|g| g.as_ref().map(|p| p.base()));
            if let Some(b) = base {
                let rq = Rqbit { http: &*http, base: b };
                if only.is_empty() {
                    // the episodes already downloaded stay on disk: only stop the torrent
                    let _ = http.send(&crate::http::Request::post(&format!("{}/torrents/{}/pause", rq.base, hash)).timeout(20));
                } else {
                    let _ = rq.update_only(&hash, &only);
                }
            }
        });
    }

    /// Where torrents are saved: the folder chosen in Preferences > Torrents, or `<data>/torrents`.
    pub fn torrents_dir(&self) -> PathBuf {
        let d = self.settings.general.torrent_dir.trim();
        if !d.is_empty() && Path::new(d).is_absolute() {
            PathBuf::from(d)
        } else {
            self.data_dir.join("torrents")
        }
    }

    /// Saves torrents in another folder (an external drive, say; empty = the default one). The engine is stopped,
    /// what was in the old folder is moved there, and the downloads that were running go on from the new place.
    pub fn set_torrent_dir(&mut self, path: &str) {
        let old = self.torrents_dir();
        let before = self.settings.general.torrent_dir.clone();
        self.settings.general.torrent_dir = path.trim().to_string();
        let new = self.torrents_dir();
        if new == old {
            self.save_settings();
            return;
        }
        let refuse = |c: &mut Core, msg: &str| {
            c.settings.general.torrent_dir = before.clone();
            c.toast(msg);
        };
        if self.session.as_ref().and_then(|s| s.torrent.as_ref()).is_some() {
            return refuse(self, "Stop the video first.");
        }
        if new.starts_with(&old) {
            return refuse(self, "Choose a folder outside the current torrents folder.");
        }
        if std::fs::create_dir_all(&new).is_err() || std::fs::metadata(&new).map(|m| m.permissions().readonly()).unwrap_or(true) {
            return refuse(self, "This folder cannot be written to. Choose another one.");
        }
        self.save_settings();
        // the engine holds the old folder (and its open files): stop it; it starts again in the new one
        if let Ok(mut g) = self.engine.lock() {
            g.take();
        }
        self.dl_running_reset();
        self.events.push(Event::Downloads);
        self.toast("Moving your downloads to the new folder…");
        self.spawn(move |tx, _http| {
            std::thread::sleep(Duration::from_millis(500));
            let (mut moved, mut left) = (0usize, 0usize);
            if let Ok(rd) = std::fs::read_dir(&old) {
                for e in rd.flatten() {
                    let to = new.join(e.file_name());
                    if to.exists() {
                        left += 1;
                        continue;
                    }
                    if move_path(&e.path(), &to) {
                        moved += 1;
                    } else {
                        left += 1;
                    }
                }
            }
            let text = if left == 0 {
                format!("Downloads now go to {}.", new.display())
            } else {
                format!("Downloads now go to {}. {} items could not be moved and stay in {}.", new.display(), left, old.display())
            };
            let _ = moved;
            send(tx, Msg::DlMoved(text));
        });
    }

    pub(super) fn on_dl_moved(&mut self, text: String) {
        self.toast(&text);
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
        self.dl_resume_all();
    }

    /// Forget which downloads were running, after the engine was stopped.
    fn dl_running_reset(&mut self) {
        self.dl_running.clear();
    }

    /// Keeps a record of a torrent the engine streams, so the Torrents page can show it with its cover.
    pub(super) fn note_cache_entry(&mut self, res: &Resolved) {
        let Some((_, _, hash)) = res.torrent.as_ref() else { return };
        if hash.is_empty() || res.torrent_files.is_empty() || self.downloads.iter().any(|d| &d.hash == hash) {
            return;
        }
        let Some(meta) = self.session.as_ref().and_then(|s| s.meta.clone()) else { return };
        let files = res
            .torrent_files
            .iter()
            .enumerate()
            .map(|(idx, (path, len))| {
                let (s, e) = downloads::parse_episode(path);
                downloads::DlFile { idx, path: path.clone(), len: *len, season: s, episode: e, done: false }
            })
            .collect();
        let poster = self.poster_for(&meta);
        self.downloads.push(Download { hash: hash.clone(), saved: false, meta_id: meta.id.clone(), kind: meta.kind.clone(), title: meta.name.clone(), poster, name: res.torrent_name.clone(), files, added: util::now_unix(), ..Default::default() });
        downloads::save(&self.data_dir, &self.downloads);
    }
}

/// The file of an episode watched to the end. It is deleted once the player lets go of it.
#[derive(Clone, Debug)]
pub struct Finished {
    /// Info hash of the torrent it belongs to (empty when the registry has no record of it).
    pub hash: String,
    pub path: PathBuf,
}

/// Files still to delete (a player or the engine held them open): `purge.json` in the data folder.
fn pending_path(data_dir: &Path) -> PathBuf {
    data_dir.join("purge.json")
}

fn pending_load(data_dir: &Path) -> Vec<String> {
    std::fs::read_to_string(pending_path(data_dir))
        .ok()
        .and_then(|t| crate::json::Json::parse(&t).ok())
        .map(|j| j.items().iter().map(|x| x.str()).filter(|x| !x.is_empty()).collect())
        .unwrap_or_default()
}

fn pending_edit(data_dir: &Path, f: impl FnOnce(&mut Vec<String>)) {
    // Threads of the GUI and of the deleters both write it; one at a time.
    static LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _g = LOCK.lock();
    let mut v = pending_load(data_dir);
    f(&mut v);
    v.dedup();
    let p = pending_path(data_dir);
    if v.is_empty() {
        let _ = std::fs::remove_file(p);
    } else {
        let _ = std::fs::write(p, crate::json::Json::Arr(v.into_iter().map(crate::json::Json::Str).collect()).pretty());
    }
}

/// Deletes one file inside the torrents folder, and the folders it leaves empty. Tries for a while:
/// the player and the engine may still hold it. True when it is gone.
fn delete_in(dl_dir: &Path, path: &Path, tries: &[u64]) -> bool {
    if !path.starts_with(dl_dir) || path == dl_dir {
        return false;
    }
    for wait in tries {
        std::thread::sleep(Duration::from_millis(*wait));
        if !path.exists() || std::fs::remove_file(path).is_ok() {
            let mut cur = path.parent().map(|p| p.to_path_buf());
            while let Some(c) = cur {
                if c == dl_dir || !c.starts_with(dl_dir) || std::fs::remove_dir(&c).is_err() {
                    break;
                }
                cur = c.parent().map(|p| p.to_path_buf());
            }
            return true;
        }
    }
    false
}

impl Core {
    /// The torrent the player is streaming now, if any.
    fn playing_hash(&self) -> Option<String> {
        let s = self.session.as_ref()?;
        s.resolved.as_ref().and_then(|r| r.torrent.as_ref()).map(|t| t.2.clone()).or_else(|| s.torrent.as_ref().map(|t| t.2.clone()))
    }

    /// The episode playing was watched to the end: note its file in the torrents folder, to delete it when the player
    /// lets go of it (Preferences > Torrents > "Delete episodes once watched"). Files outside that folder (the user's own) are never touched.
    pub(super) fn dl_note_finished(&mut self) {
        if !self.settings.general.delete_watched {
            return;
        }
        let dl_dir = self.torrents_dir();
        let Some(res) = self.session.as_ref().and_then(|s| s.resolved.as_ref()) else { return };
        let found: Option<(String, PathBuf)> = match res.torrent.as_ref() {
            Some((_, _, hash)) => {
                // streamed: the address ends with the index of the file in the torrent
                let idx = res.url.rsplit('/').next().and_then(|n| n.parse::<usize>().ok());
                idx.and_then(|i| {
                    let from_record = self.downloads.iter().find(|d| &d.hash == hash).and_then(|d| {
                        let f = d.files.iter().find(|f| f.idx == i)?;
                        downloads::locate(&dl_dir, &d.name, &f.path).or_else(|| Some(dl_dir.join(&d.name).join(&f.path)))
                    });
                    let from_resolved = || res.torrent_files.get(i).map(|(p, _)| downloads::locate(&dl_dir, &res.torrent_name, p).unwrap_or_else(|| dl_dir.join(&res.torrent_name).join(p)));
                    from_record.or_else(from_resolved).map(|p| (hash.clone(), p))
                })
            }
            None => {
                // a copy kept on disk ("Keep downloaded"), played as a file
                let p = PathBuf::from(&res.url);
                if !p.starts_with(&dl_dir) {
                    return;
                }
                let hash = self.downloads.iter().find(|d| d.files.iter().any(|f| downloads::locate(&dl_dir, &d.name, &f.path).as_deref() == Some(p.as_path()))).map(|d| d.hash.clone()).unwrap_or_default();
                Some((hash, p))
            }
        };
        let Some((hash, path)) = found else { return };
        if !path.starts_with(&dl_dir) || path == dl_dir {
            return;
        }
        crate::debug::log("downloads", &format!("watched to the end, to delete: {}", path.display()));
        // noted on disk too, so it goes even if the app is closed while the video is still open
        let s = path.to_string_lossy().into_owned();
        pending_edit(&self.data_dir, |v| v.push(s));
        if let Some(sess) = self.session.as_mut() {
            sess.finished = Some(Finished { hash, path });
        }
    }

    /// Deletes the file of an episode watched to the end (the player has stopped it).
    pub(super) fn dl_purge(&mut self, f: Finished) {
        if !self.settings.general.delete_watched {
            let s = f.path.to_string_lossy().into_owned();
            pending_edit(&self.data_dir, |v| v.retain(|x| x != &s));
            return;
        }
        let dl_dir = self.torrents_dir();
        // a copy kept on purpose must not be downloaded again
        if let Some(d) = self.downloads.iter_mut().find(|d| d.hash == f.hash) {
            for file in d.files.iter_mut() {
                if downloads::locate(&dl_dir, &d.name, &file.path).as_deref() == Some(f.path.as_path()) {
                    file.done = true;
                }
            }
            downloads::save(&self.data_dir, &self.downloads);
        }
        let data_dir = self.data_dir.clone();
        self.spawn(move |tx, _http| {
            let gone = delete_in(&dl_dir, &f.path, &[300, 1000, 2000, 4000, 8000]);
            crate::debug::log("downloads", &format!("{} {}", if gone { "deleted the watched episode" } else { "could not delete yet (in use), later:" }, f.path.display()));
            if gone {
                let s = f.path.to_string_lossy().into_owned();
                pending_edit(&data_dir, |v| v.retain(|x| x != &s));
            }
            send(tx, Msg::DlPurged(f.hash));
        });
    }

    /// After a watched episode was deleted: a record with nothing left on disk goes, and so does its torrent in the engine.
    pub(super) fn on_dl_purged(&mut self, hash: String) {
        let dl_dir = self.torrents_dir();
        let playing = self.playing_hash();
        if !hash.is_empty() && playing.as_deref() != Some(hash.as_str()) && !self.dl_running.contains(&hash) {
            if let Some(i) = self.downloads.iter().position(|d| d.hash == hash) {
                let d = &self.downloads[i];
                let empty = downloads::disk_bytes(&dl_dir, d) == 0;
                if empty && (!d.saved || d.files.iter().all(|f| f.done)) {
                    let d = self.downloads.remove(i);
                    downloads::save(&self.data_dir, &self.downloads);
                    let engine = self.engine.clone();
                    self.spawn(move |_tx, http| {
                        let base = engine.lock().ok().and_then(|g| g.as_ref().map(|p| p.base()));
                        if let Some(b) = base {
                            Rqbit { http: &*http, base: b }.delete(&d.hash);
                        }
                    });
                }
            }
        }
        self.events.push(Event::Downloads);
        self.events.push(Event::Detail);
    }

    /// When the app opens: files of watched episodes left behind last time, then the cache limit.
    pub(super) fn dl_startup_cleanup(&mut self) {
        let pending = pending_load(&self.data_dir);
        if !pending.is_empty() {
            let dl_dir = self.torrents_dir();
            if self.settings.general.delete_watched {
                for d in self.downloads.iter_mut() {
                    for file in d.files.iter_mut() {
                        if let Some(p) = downloads::locate(&dl_dir, &d.name, &file.path) {
                            if pending.iter().any(|x| Path::new(x) == p.as_path()) {
                                file.done = true;
                            }
                        }
                    }
                }
                downloads::save(&self.data_dir, &self.downloads);
            }
            let (data_dir, on) = (self.data_dir.clone(), self.settings.general.delete_watched);
            self.spawn(move |tx, _http| {
                let mut gone: Vec<String> = Vec::new();
                if on {
                    for p in &pending {
                        if delete_in(&dl_dir, Path::new(p), &[0]) {
                            gone.push(p.clone());
                        }
                    }
                } else {
                    gone = pending.clone();
                }
                pending_edit(&data_dir, |v| v.retain(|x| !gone.contains(x)));
                send(tx, Msg::DlPurged(String::new()));
            });
        }
        self.dl_enforce_limit();
    }

    /// Keeps the torrents folder under the limit chosen in Preferences > Torrents. The streaming cache goes first
    /// (oldest first), then folders the app has no record of, then copies kept on purpose (oldest first). Never what is
    /// playing, being downloaded, or the newest copy kept on purpose.
    pub fn dl_enforce_limit(&mut self) {
        let gb = self.settings.general.cache_limit_gb as u64;
        if gb == 0 {
            return;
        }
        let limit = gb * 1024 * 1024 * 1024;
        let dl_dir = self.torrents_dir();
        let on_disk = downloads::folder_entries(&dl_dir);
        let mut total: u64 = on_disk.iter().map(|(_, s)| *s).sum();
        if total <= limit {
            return;
        }
        let playing = self.playing_hash();
        let playing_file = self.session.as_ref().and_then(|s| s.resolved.as_ref()).map(|r| PathBuf::from(&r.url));
        let newest_saved = self.downloads.iter().filter(|d| d.saved).max_by_key(|d| d.added).map(|d| d.hash.clone());
        // (rank, age, what): rank 0 = streaming cache, 1 = unknown folder, 2 = kept on purpose
        enum Victim {
            Record(String),
            Folder(String),
        }
        let mut cands: Vec<(u8, u64, u64, Victim)> = Vec::new();
        let mut known: Vec<String> = Vec::new();
        for d in &self.downloads {
            known.push(d.root());
            known.push(d.name.clone());
            if Some(&d.hash) == playing.as_ref() || self.dl_running.contains(&d.hash) || (d.saved && Some(&d.hash) == newest_saved.as_ref()) {
                continue;
            }
            if let Some(pf) = &playing_file {
                if d.files.iter().any(|f| downloads::locate(&dl_dir, &d.name, &f.path).as_deref() == Some(pf.as_path())) {
                    continue;
                }
            }
            let bytes = downloads::disk_bytes(&dl_dir, d);
            if bytes > 0 {
                cands.push((if d.saved { 2 } else { 0 }, d.added, bytes, Victim::Record(d.hash.clone())));
            }
        }
        // a folder with no record may be what the engine streams right now
        if self.session.is_none() {
            for (name, bytes) in &on_disk {
                if known.contains(name) || *bytes == 0 {
                    continue;
                }
                let age = std::fs::metadata(dl_dir.join(name)).and_then(|m| m.modified()).ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs()).unwrap_or(0);
                cands.push((1, age, *bytes, Victim::Folder(name.clone())));
            }
        }
        cands.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
        let mut records: Vec<Download> = Vec::new();
        let mut folders: Vec<String> = Vec::new();
        for (_, _, bytes, v) in cands {
            if total <= limit {
                break;
            }
            total = total.saturating_sub(bytes);
            match v {
                Victim::Record(h) => {
                    if let Some(i) = self.downloads.iter().position(|d| d.hash == h) {
                        records.push(self.downloads.remove(i));
                    }
                }
                Victim::Folder(n) => folders.push(n),
            }
        }
        if records.is_empty() && folders.is_empty() {
            return;
        }
        crate::debug::log("downloads", &format!("cache limit {} GB: deleting {} torrents and {} folders", gb, records.len(), folders.len()));
        downloads::save(&self.data_dir, &self.downloads);
        let engine = self.engine.clone();
        self.spawn(move |tx, http| {
            let base = engine.lock().ok().and_then(|g| g.as_ref().map(|p| p.base()));
            let mut freed = 0u64;
            for d in &records {
                if let Some(b) = &base {
                    Rqbit { http: &*http, base: b.clone() }.delete(&d.hash);
                }
            }
            if base.is_some() && !records.is_empty() {
                std::thread::sleep(Duration::from_millis(700));
            }
            for d in &records {
                freed += downloads::remove_files(&dl_dir, d);
            }
            for n in &folders {
                let p = dl_dir.join(n);
                let size = if p.is_dir() { downloads::dir_bytes(&p) } else { std::fs::metadata(&p).map(|m| m.len()).unwrap_or(0) };
                let ok = if p.is_dir() { std::fs::remove_dir_all(&p).is_ok() } else { std::fs::remove_file(&p).is_ok() };
                if ok {
                    freed += size;
                }
            }
            send(tx, Msg::DlEvicted(freed));
        });
    }
}

/// Moves a file or folder; across drives (rename fails there) it is copied and the original deleted.
fn move_path(from: &Path, to: &Path) -> bool {
    if std::fs::rename(from, to).is_ok() {
        return true;
    }
    fn copy(from: &Path, to: &Path) -> std::io::Result<()> {
        if from.is_dir() {
            std::fs::create_dir_all(to)?;
            for e in std::fs::read_dir(from)? {
                let e = e?;
                copy(&e.path(), &to.join(e.file_name()))?;
            }
            Ok(())
        } else {
            std::fs::copy(from, to).map(|_| ())
        }
    }
    match copy(from, to) {
        Ok(()) => {
            let _ = if from.is_dir() { std::fs::remove_dir_all(from) } else { std::fs::remove_file(from) };
            true
        }
        Err(_) => {
            // half a copy is worse than none: the original stays
            let _ = if to.is_dir() { std::fs::remove_dir_all(to) } else { std::fs::remove_file(to) };
            false
        }
    }
}
