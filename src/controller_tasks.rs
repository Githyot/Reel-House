//! Work running in the background, listed for the progress panel (bottom left of the window), each with
//! a way to cancel it. This file is part of `controller` (it needs the private parts of `Core`).
use super::*;

/// One line of the progress panel.
#[derive(Clone, Debug, PartialEq)]
pub struct Task {
    /// Stable id: "dl:<hash>", "translate" or "find".
    pub key: String,
    /// What it is about: the title of the show.
    pub title: String,
    /// What is being done, as a fixed sentence ("Downloading", "Translating subtitle"): the interface translates it.
    pub what: &'static str,
    /// Numbers that go after it ("3 of 12 files · 41%").
    pub detail: String,
    /// 0 to 1; `None` when the end cannot be told.
    pub fraction: Option<f64>,
    /// The episodes of a download, each cancellable on its own (HP, 2026-11-29). Empty for other tasks.
    pub files: Vec<TaskFile>,
}

/// One episode of a download in the progress panel.
#[derive(Clone, Debug, PartialEq)]
pub struct TaskFile {
    /// "dlfile:<hash>:<index in the torrent>", for `cancel_task`.
    pub key: String,
    pub season: Option<i64>,
    pub episode: Option<i64>,
    /// File name, for files without an episode number.
    pub name: String,
    pub done: bool,
}

/// A title kept on disk, for the download history.
#[derive(Clone, Debug, PartialEq)]
pub struct HistoryEntry {
    pub meta_id: String,
    pub kind: String,
    pub title: String,
    pub poster: Option<String>,
    /// Episodes already on disk.
    pub episodes: usize,
    pub added: u64,
    /// Every chosen episode is on disk.
    pub complete: bool,
}

/// A subtitle translation in progress.
pub struct TransJob {
    pub lang: String,
    pub pct: u8,
    pub cancel: Arc<AtomicBool>,
}

/// The search for the other episodes of a season.
pub struct Finding {
    pub title: String,
    pub total: usize,
    pub done: usize,
    pub cancel: Arc<AtomicBool>,
}

impl Core {
    /// Everything running right now.
    pub fn tasks(&self) -> Vec<Task> {
        let mut v = Vec::new();
        if let Some(f) = &self.finding {
            v.push(Task {
                key: "find".into(),
                title: f.title.clone(),
                what: "Finding episodes",
                detail: format!("{} of {}", f.done.min(f.total), f.total),
                fraction: Some(if f.total == 0 { 0.0 } else { f.done as f64 / f.total as f64 }),
                files: vec![],
            });
        }
        for d in self.downloads.iter().filter(|d| d.saved && !d.complete && self.dl_running.contains(&d.hash)) {
            let total = d.files.len();
            let got = d.files.iter().filter(|f| f.done).count();
            v.push(Task {
                key: format!("dl:{}", d.hash),
                title: d.title.clone(),
                what: "Downloading",
                detail: if total > 1 { format!("{} of {} files · {:.0}%", got, total, d.percent) } else { format!("{:.0}%", d.percent) },
                fraction: if d.percent > 0.0 { Some((d.percent / 100.0).clamp(0.0, 1.0)) } else { None },
                files: {
                    let mut f: Vec<TaskFile> = d
                        .files
                        .iter()
                        .map(|f| TaskFile {
                            key: format!("dlfile:{}:{}", d.hash, f.idx),
                            season: f.season,
                            episode: f.episode,
                            name: f.path.rsplit('/').next().unwrap_or(&f.path).to_string(),
                            done: f.done,
                        })
                        .collect();
                    f.sort_by_key(|x| (x.season.unwrap_or(0), x.episode.unwrap_or(i64::MAX)));
                    f
                },
            });
        }
        if let Some(t) = &self.translating {
            v.push(Task {
                key: "translate".into(),
                title: util::lang_name(&t.lang),
                what: "Translating subtitle",
                detail: format!("{}%", t.pct),
                fraction: Some(t.pct as f64 / 100.0),
                files: vec![],
            });
        }
        v
    }

    /// What was kept on disk before, newest first, one entry per title (the downloads button of the sidebar shows
    /// it under the running tasks; HP, 2026-11-29).
    pub fn download_history(&self) -> Vec<HistoryEntry> {
        let mut out: Vec<HistoryEntry> = Vec::new();
        let mut list: Vec<&crate::downloads::Download> = self.downloads.iter().filter(|d| d.saved && !d.meta_id.is_empty()).collect();
        list.sort_by_key(|d| std::cmp::Reverse(d.added));
        for d in list {
            let done = d.files.iter().filter(|f| f.done).count();
            match out.iter_mut().find(|h| h.meta_id == d.meta_id) {
                Some(h) => {
                    h.episodes += done;
                    h.complete &= d.complete;
                }
                None => out.push(HistoryEntry {
                    meta_id: d.meta_id.clone(),
                    kind: d.kind.clone(),
                    title: d.title.clone(),
                    poster: d.poster.clone(),
                    episodes: done,
                    added: d.added,
                    complete: d.complete,
                }),
            }
        }
        out.truncate(30);
        out
    }

    /// Stops a task from the panel.
    pub fn cancel_task(&mut self, key: &str) {
        match key {
            "find" => {
                if let Some(f) = self.finding.take() {
                    f.cancel.store(true, Ordering::SeqCst);
                }
            }
            "translate" => self.cancel_translation(),
            k => {
                if let Some(rest) = k.strip_prefix("dlfile:") {
                    // One episode of a download: the others go on.
                    if let Some((hash, idx)) = rest.rsplit_once(':') {
                        if let Ok(idx) = idx.parse::<usize>() {
                            let hash = hash.to_string();
                            self.dl_cancel_file(&hash, idx);
                        }
                    }
                } else if let Some(hash) = k.strip_prefix("dl:") {
                    // Stops the download and frees what was already downloaded.
                    self.remove_torrent(hash);
                }
            }
        }
    }
}
