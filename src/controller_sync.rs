//! Sync between devices (the engine is `sync.rs`): the app's account (every profile goes with it: the list of profiles
//! is kept on the account, each profile's things under its own place there), the commands of the window, the run every
//! few minutes and applying what came from the other devices. This file is part of `controller`.
//!
//! What came from elsewhere is written only while nothing shows those lists in a way a reload would break (no video,
//! no reader, no study review); until then it waits, and is applied at the next minute when the app is free.
use super::*;
use crate::profiles;
use crate::sync::{self, Account, Job, Ledger, Local, Outcome, Server, Session};

/// The places of Preferences > Translators that "Translate with Claude in the chat" switches together: the
/// subtitles, the Text reader (novels) and the Images reader (the text read on manga pages).
pub const CHAT_PLACES: &[&str] = &["subtitles", "forced", "readers_text", "readers_images", "bubbles"];

/// A run every this many seconds even when nothing changed here (to fetch the other devices' changes).
const POLL_SECS: u64 = 300;

/// The sync state the core keeps.
#[derive(Default)]
pub struct SyncLive {
    pub server: Server,
    pub account: Option<Account>,
    /// The profile the state was read for (None before the first load).
    pub loaded_for: Option<String>,
    /// "" (free), "signin" or "run".
    pub busy: &'static str,
    /// The last thing to tell the person ("Synced.", an error, "Account created…").
    pub status: String,
    /// A run's result that waits for the app to be free: (profile, outcome).
    pub pending: Option<(String, Outcome)>,
    pub last_run: Option<std::time::Instant>,
    /// Sizes and times of the synced files when the last run started.
    pub fingerprint: u64,
}

impl Core {
    fn sync_profile(&self) -> String {
        self.profiles.active.clone()
    }

    /// Reads the server and the account (again after a profile switch: that profile syncs next).
    fn sync_ensure_loaded(&mut self) {
        let p = self.sync_profile();
        if self.sync.loaded_for.as_deref() == Some(p.as_str()) {
            return;
        }
        self.sync.server = Server::load(&self.data_dir);
        self.sync.account = Account::load(&self.data_dir);
        self.sync.loaded_for = Some(p);
        self.sync.last_run = None;
        self.sync.fingerprint = 0;
        self.sync.status.clear();
        self.sync_share();
    }

    /// Keeps the translator "Claude in the chat" (translate::chat) on the app's account, and takes back
    /// a session it renewed (Supabase gives a new refresh token each time; the old one stops working).
    fn sync_share(&mut self) {
        use crate::translate::chat;
        let server = self.sync.server.clone();
        let Some(a) = self.sync.account.as_mut().filter(|_| server.ready()) else {
            chat::set_cred(None);
            return;
        };
        let mine = sync::cred_of(&server, &a.session());
        match chat::cred() {
            Some(c) if c.url == mine.url && c.user_id == mine.user_id && c.expires_at > a.expires_at => {
                a.access = c.access;
                a.refresh = c.refresh;
                a.expires_at = c.expires_at;
                let _ = a.save(&self.data_dir);
            }
            _ => chat::set_cred(Some(mine)),
        }
    }

    pub(super) fn sync_note_pub(&mut self, text: &str) {
        self.sync_note(text);
    }

    fn sync_note(&mut self, text: &str) {
        self.sync.status = text.to_string();
        self.events.push(Event::Sync);
    }

    /// Nothing open that a reload of the lists would disturb.
    fn sync_idle(&self) -> bool {
        self.session.is_none() && self.manga_reader.is_none() && self.novel_reader.is_none() && self.study_session.is_none()
    }

    /// What the app keeps in memory is written to the files first.
    fn sync_flush(&mut self) {
        if self.study_dirty > 0 {
            self.save_study();
        }
        self.time_flush();
        self.save_progress_file();
        self.save_manga();
        self.save_novels();
    }

    fn sync_fingerprint(&self) -> u64 {
        let mut s = String::new();
        for rel in sync::DOCS {
            if let Ok(m) = std::fs::metadata(self.profile_dir.join(rel)) {
                let t = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
                s.push_str(&format!("{}:{}:{};", rel, m.len(), t));
            }
        }
        if let Ok(rd) = std::fs::read_dir(self.profile_dir.join(sync::MEDIA_DIR)) {
            s.push_str(&format!("media:{}", rd.count()));
        }
        // the list of profiles goes with the account: a new name or person is sent soon too
        s.push_str(&self.profiles.shared_doc().dump());
        use std::hash::{Hash, Hasher};
        let mut h = std::collections::hash_map::DefaultHasher::new();
        s.hash(&mut h);
        h.finish() | 1
    }

    /// State "sync": {configured, url, key, signedIn, email, auto, media, busy, status, lastOk, lastError, lastNote,
    /// pending, profileName}.
    pub fn sync_json(&self) -> Json {
        // (read from disk when the profile changed and no tick ran yet)
        let p = self.sync_profile();
        let (server, account) = if self.sync.loaded_for.as_deref() == Some(p.as_str()) {
            (self.sync.server.clone(), self.sync.account.clone())
        } else {
            (Server::load(&self.data_dir), Account::load(&self.data_dir))
        };
        let a = account.clone().unwrap_or_default();
        let signed = account.is_some();
        let profile = self.profiles.get(&self.profiles.active).map(|p| p.name.clone()).unwrap_or_default();
        Json::obj(vec![
            ("configured", Json::Bool(server.ready())),
            ("url", server.url.as_str().into()),
            ("key", server.key.as_str().into()),
            ("signedIn", Json::Bool(signed)),
            ("email", a.email.as_str().into()),
            ("auto", Json::Bool(!signed || a.auto)),
            ("media", Json::Bool(!signed || a.media)),
            ("busy", self.sync.busy.into()),
            ("status", self.sync.status.as_str().into()),
            ("lastOk", (a.last_ok as f64).into()),
            ("lastError", a.last_error.as_str().into()),
            ("lastNote", a.last_note.as_str().into()),
            ("pending", Json::Bool(self.sync.pending.is_some())),
            ("profileName", profile.as_str().into()),
            // every place of CHAT_PLACES translates through Claude in the chat
            ("chat", Json::Bool(CHAT_PLACES.iter().all(|u| self.settings.translate.choice(u) == "chat"))),
            ("profiles", ((self.profiles.list.len()) as f64).into()),
            // Claude in the chat reads the Study cards and sends answers and words (controller_tutor.rs)
            ("tutor", Json::Bool(signed && a.tutor)),
            ("tutorNote", self.tutor.note.as_str().into()),
        ])
    }

    /// Commands "sync_server" {url, key}, "sync_sign_in" / "sync_sign_up" {email, password}, "sync_sign_out",
    /// "sync_now", "sync_auto" {on}, "sync_media" {on}.
    pub fn sync_cmd(&mut self, cmd: &str, j: &Json) -> Result<(), String> {
        self.sync_ensure_loaded();
        let r = match cmd {
            "sync_server" => Server::from_input(&j.get("url").str(), &j.get("key").str()).and_then(|s| {
                s.save(&self.data_dir)?;
                // another project: the accounts of the old one mean nothing there
                if s.url != self.sync.server.url && self.sync.account.is_some() {
                    Account::remove(&self.data_dir);
                    self.sync.account = None;
                    self.events.push(Event::Profiles);
                }
                self.sync.server = s;
                self.sync_share();
                self.sync_note("");
                Ok(())
            }),
            "sync_sign_in" | "sync_sign_up" => self.sync_sign_in(cmd == "sync_sign_up", &j.get("email").str(), &j.get("password").str()),
            "sync_sign_out" => {
                if let Some(a) = self.sync.account.take() {
                    let (server, access) = (self.sync.server.clone(), a.access.clone());
                    self.spawn(move |_, http| sync::sign_out(&*http, &server, &access));
                }
                Account::remove(&self.data_dir);
                self.sync.pending = None;
                self.events.push(Event::Profiles);
                self.sync_share();
                self.sync_note("");
                Ok(())
            }
            "sync_chat" => {
                let on = j.get("on").as_bool().unwrap_or(true);
                let per = &mut self.settings.translate.per_use;
                for u in CHAT_PLACES {
                    per.retain(|(k, _)| k != u);
                    if on {
                        per.push((u.to_string(), "chat".to_string()));
                    }
                }
                self.save_settings();
                Ok(())
            }
            "sync_now" => {
                self.sync_start(true);
                Ok(())
            }
            "sync_tutor" => {
                let on = j.get("on").as_bool().unwrap_or(true);
                let data = self.data_dir.clone();
                match self.sync.account.as_mut() {
                    Some(a) => {
                        a.tutor = on;
                        let r = a.save(&data);
                        self.tutor.note.clear();
                        if on {
                            self.tutor.fingerprint = 0;
                            self.tutor_tick();
                        }
                        r
                    }
                    None => Err("Sign in first.".into()),
                }
            }
            "sync_auto" | "sync_media" => {
                let on = j.get("on").as_bool().unwrap_or(true);
                let data = self.data_dir.clone();
                match self.sync.account.as_mut() {
                    Some(a) => {
                        if cmd == "sync_auto" {
                            a.auto = on;
                        } else {
                            a.media = on;
                        }
                        a.save(&data)
                    }
                    None => Ok(()),
                }
            }
            other => Err(format!("unknown command: {}", other)),
        };
        self.events.push(Event::Sync);
        r
    }

    fn sync_sign_in(&mut self, create: bool, email: &str, password: &str) -> Result<(), String> {
        if !self.sync.server.ready() {
            return Err("Set the server first.".into());
        }
        if !self.sync.busy.is_empty() {
            return Ok(());
        }
        self.sync.busy = "signin";
        self.sync_note("Signing in…");
        let (server, email, password, profile) = (self.sync.server.clone(), email.trim().to_string(), password.to_string(), self.sync_profile());
        self.spawn(move |tx, http| {
            let now = util::now_unix();
            let r = if create { sync::sign_up(&*http, &server, &email, &password, now) } else { sync::sign_in(&*http, &server, &email, &password, now).map(Some) };
            send(tx, Msg::SyncAuth(profile, email, r));
        });
        Ok(())
    }

    pub(super) fn on_sync_auth(&mut self, profile: String, email: String, r: Result<Option<Session>, String>) {
        self.sync.busy = "";
        match r {
            Ok(Some(s)) => {
                let tutor = self.sync.account.as_ref().map(|a| a.tutor).unwrap_or(false);
                let mut a = Account { auto: true, media: true, tutor, ..Default::default() };
                a.take_session(&s);
                if a.email.is_empty() {
                    a.email = email;
                }
                // a new sign-in merges everything again (nothing counts as deleted)
                Account::remove(&self.data_dir);
                if let Err(e) = a.save(&self.data_dir) {
                    self.sync_note(&e);
                    return;
                }
                crate::debug::log("sync", &format!("signed in to {} (from profile {})", self.sync.server.url, profile));
                self.sync.account = Some(a);
                crate::translate::chat::set_cred(None);
                self.sync_share();
                self.sync_note("");
                self.events.push(Event::Profiles);
                self.sync_start(true);
            }
            Ok(None) => self.sync_note("Account created. Open the e-mail Supabase sent you to confirm it, then sign in here."),
            Err(e) => {
                crate::debug::log("sync", &format!("sign-in failed: {}", e));
                self.sync_note(&e);
            }
        }
    }

    /// Called about once a minute: applies what waits, and runs a sync when something changed here or a while passed.
    pub fn sync_tick(&mut self) {
        self.sync_ensure_loaded();
        self.sync_share();
        self.deck_media_tick();
        self.tutor_tick();
        if self.sync.pending.is_some() {
            if self.sync_idle() {
                if let Some((p, out)) = self.sync.pending.take() {
                    self.sync_apply(&p, out);
                }
            }
            return;
        }
        let Some(a) = self.sync.account.as_ref() else { return };
        if !a.auto || !self.sync.busy.is_empty() {
            return;
        }
        let due = self.sync.last_run.map(|t| t.elapsed().as_secs() >= POLL_SECS).unwrap_or(true);
        if due || self.sync_fingerprint() != self.sync.fingerprint {
            self.sync_start(false);
        }
    }

    fn sync_start(&mut self, manual: bool) {
        self.sync_ensure_loaded();
        if !self.sync.server.ready() {
            if manual {
                self.sync_note("Set the server first.");
            }
            return;
        }
        let Some(a) = self.sync.account.clone() else { return };
        if !self.sync.busy.is_empty() {
            return;
        }
        if self.sync.pending.is_some() {
            if self.sync_idle() {
                if let Some((p, out)) = self.sync.pending.take() {
                    self.sync_apply(&p, out);
                }
            } else {
                if manual {
                    self.sync_note("Waiting to apply what came from your other devices (close the video, the reader or the review).");
                }
                return;
            }
        }
        self.sync_flush();
        self.sync.fingerprint = self.sync_fingerprint();
        self.sync.last_run = Some(std::time::Instant::now());
        let profile = self.sync_profile();
        let dir = Account::dir(&self.data_dir, &profile);
        let shared = Account::dir(&self.data_dir, sync::SHARED);
        let mut ledger = Ledger::load_for(&dir, &a.user_id);
        // the account's own documents (the list of profiles) are remembered once for every profile
        ledger.files.retain(|k, _| !k.starts_with('@'));
        ledger.files.extend(Ledger::load_for(&shared, &a.user_id).files.into_iter().filter(|(k, _)| k.starts_with('@')));
        let mut files = Vec::new();
        // a device that never synced the list takes the account's names and pictures where both have one
        let list_mtime = if ledger.files.contains_key(sync::PROFILES_DOC) {
            std::fs::metadata(self.data_dir.join(profiles::FILE)).ok().and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs()).unwrap_or(1)
        } else {
            0
        };
        files.push(Local { rel: sync::PROFILES_DOC.to_string(), data: Some(sync::render(sync::PROFILES_DOC, &self.profiles.shared_doc())), mtime: list_mtime });
        for rel in sync::DOCS {
            let p = self.profile_dir.join(rel);
            let mtime = std::fs::metadata(&p).ok().and_then(|m| m.modified().ok()).and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_secs()).unwrap_or(0);
            files.push(Local { rel: rel.to_string(), data: std::fs::read(&p).ok(), mtime });
        }
        let mut bases = HashMap::new();
        for rel in ledger.files.keys() {
            let from = if rel.starts_with('@') { &shared } else { &dir };
            if let Ok(b) = std::fs::read(sync::base_path(from, rel)) {
                bases.insert(rel.clone(), b);
            }
        }
        let media_dir = self.profile_dir.join(sync::MEDIA_DIR);
        let mut media_local = Vec::new();
        // the media of heavy AnkiWeb decks travel as the relation in study/sources.json (downloaded again from AnkiWeb)
        let relation_only = crate::decksource::relation_only_media(&crate::decksource::load(&self.profile_dir));
        if a.media {
            if let Ok(rd) = std::fs::read_dir(&media_dir) {
                for e in rd.flatten() {
                    if let Ok(m) = e.metadata() {
                        let n = e.file_name().to_string_lossy().into_owned();
                        if m.is_file() && !n.ends_with(".sync-tmp") && !n.ends_with(".tmp") && !relation_only.contains(&n) {
                            media_local.push((n, m.len()));
                        }
                    }
                }
            }
        }
        let _ = std::fs::create_dir_all(&media_dir);
        let job = Job { data: self.data_dir.clone(), prefix: sync::remote_prefix(&profile), server: self.sync.server.clone(), session: a.session(), device: sync::device_name(), files, ledger, bases, media: a.media, media_dir, media_local, now: util::now_unix() };
        self.sync.busy = "run";
        if manual {
            self.sync_note("Syncing…");
        } else {
            self.events.push(Event::Sync);
        }
        self.spawn(move |tx, http| {
            let t = std::time::Instant::now();
            let r = sync::run(&*http, &job);
            crate::debug::log("sync", &format!("run in {} ms: {}", t.elapsed().as_millis(), match &r {
                Ok(o) => format!("sent {}, received {}, media +{}/-{}, {} errors", o.sent, o.received, o.media_sent, o.media_received, o.errors.len()),
                Err(e) => e.clone(),
            }));
            send(tx, Msg::SyncRun(profile, r));
        });
    }

    pub(super) fn on_sync_run(&mut self, profile: String, r: Result<Outcome, String>) {
        self.sync.busy = "";
        // the run was for this profile (the person may have switched meanwhile: then nothing of it is kept but the
        // session, and that profile's next run does it again)
        let mine = profile == self.sync_profile();
        let Some(mut a) = self.sync.account.clone() else { return };
        match r {
            Err(e) => {
                a.last_error = e.clone();
                let _ = a.save(&self.data_dir);
                self.sync.account = Some(a);
                self.sync_note(&e);
            }
            Ok(out) => {
                // the session may have been renewed (Supabase gives a new refresh token each time): kept right away
                a.take_session(&out.session);
                let _ = a.save(&self.data_dir);
                self.sync.account = Some(a);
                self.sync_share();
                if !mine {
                    self.events.push(Event::Sync);
                    return;
                }
                let writes = out.files.iter().any(|d| d.write.is_some());
                if writes && !self.sync_idle() {
                    self.sync.pending = Some((profile, out));
                    self.sync_note("Waiting to apply what came from your other devices (close the video, the reader or the review).");
                    return;
                }
                self.sync_apply(&profile, out);
            }
        }
    }

    /// Takes the list of profiles the account brought: new people appear, names and pictures follow, and a profile
    /// removed on another device is removed here too (its folder goes; the main profile is used if it was in use).
    /// False when it could not be kept (the next run tries again).
    fn sync_take_profiles(&mut self, doc: &[u8]) -> bool {
        let Ok(j) = Json::parse(&String::from_utf8_lossy(doc)) else { return false };
        let mut next = self.profiles.clone();
        let gone = next.adopt(&j);
        if gone.contains(&self.profiles.active) && self.profile_switch(profiles::MAIN).is_err() {
            return false;
        }
        next.active = self.profiles.active.clone();
        let before = std::mem::replace(&mut self.profiles, next);
        if let Err(e) = self.profiles.save(&self.data_dir) {
            crate::debug::log("sync", &format!("could not keep the profiles: {}", e));
            self.profiles = before;
            return false;
        }
        for p in &self.profiles.list {
            let _ = std::fs::create_dir_all(profiles::data_dir_of(&self.data_dir, &p.id));
        }
        for id in &gone {
            let _ = profiles::delete_folder(&self.data_dir, id);
            let _ = std::fs::remove_dir_all(Account::dir(&self.data_dir, id));
        }
        crate::debug::log("sync", &format!("profiles from the account: {} ({} removed)", self.profiles.list.len(), gone.len()));
        self.events.push(Event::Profiles);
        true
    }

    /// Writes what a run brought, keeps the new last-synced state, and shows the lists again when they changed.
    fn sync_apply(&mut self, profile: &str, out: Outcome) {
        if profile != self.sync_profile() {
            return;
        }
        self.sync_flush();
        let user = self.sync.account.as_ref().map(|a| a.user_id.clone()).unwrap_or_default();
        let dir = Account::dir(&self.data_dir, profile);
        let shared = Account::dir(&self.data_dir, sync::SHARED);
        let mut ledger = Ledger::load_for(&dir, &user);
        let mut shared_ledger = Ledger::load_for(&shared, &user);
        let mut wrote = 0usize;
        for d in out.files.iter().filter(|d| d.rel.starts_with('@')) {
            if d.rel == sync::PROFILES_DOC {
                if let Some(w) = &d.write {
                    let now_hash = Some(sync::content_hash(&d.rel, &sync::render(&d.rel, &self.profiles.shared_doc())));
                    if now_hash != d.read_hash || !self.sync_take_profiles(w) {
                        continue;
                    }
                }
            }
            if sync::write_atomic(&sync::base_path(&shared, &d.rel), &d.base).is_ok() {
                shared_ledger.files.insert(d.rel.clone(), (d.rev, d.hash.clone()));
            }
        }
        if let Err(e) = shared_ledger.save(&shared) {
            crate::debug::log("sync", &format!("could not keep the sync state: {}", e));
        }
        if profile != self.sync_profile() {
            // the profile in use was removed on another device: this one is the main profile now
            return;
        }
        for d in out.files.iter().filter(|d| !d.rel.starts_with('@')) {
            let path = self.profile_dir.join(&d.rel);
            if let Some(w) = &d.write {
                let now_hash = std::fs::read(&path).ok().map(|b| sync::content_hash(&d.rel, &b));
                if now_hash != d.read_hash {
                    // changed here while the run went on: the next run merges it
                    continue;
                }
                if let Err(e) = sync::write_atomic(&path, w) {
                    crate::debug::log("sync", &format!("could not write {}: {}", d.rel, e));
                    continue;
                }
                wrote += 1;
            }
            if sync::write_atomic(&sync::base_path(&dir, &d.rel), &d.base).is_ok() {
                ledger.files.insert(d.rel.clone(), (d.rev, d.hash.clone()));
            }
        }
        if let Err(e) = ledger.save(&dir) {
            crate::debug::log("sync", &format!("could not keep the sync state: {}", e));
        }
        if wrote > 0 {
            crate::debug::log("sync", &format!("applied {} files from other devices", wrote));
            self.profile_reload();
        }
        if out.media_received > 0 {
            self.events.push(Event::Study);
        }
        let mut note = if out.sent + out.received + out.media_sent + out.media_received == 0 {
            "Nothing new.".to_string()
        } else {
            format!("Sent {}, received {}.", out.sent + out.media_sent, out.received + out.media_received)
        };
        if !out.errors.is_empty() {
            note = format!("{} {}", note, out.errors.join("; "));
        }
        if let Some(a) = self.sync.account.as_mut() {
            a.last_ok = util::now_unix();
            a.last_error = out.errors.first().cloned().unwrap_or_default();
            a.last_note = note.clone();
            let _ = a.save(&self.data_dir);
        }
        self.sync.fingerprint = self.sync_fingerprint();
        self.sync_note(if out.errors.is_empty() { "Synced." } else { "" });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::Done;

    fn core(name: &str) -> (Core, PathBuf) {
        let dir = std::env::temp_dir().join(format!("rh_sync_core_{}_{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let c = Core::new_in(dir.clone());
        let a = Account { email: "a@b.c".into(), user_id: "u1".into(), access: "old".into(), refresh: "r1".into(), expires_at: 1, auto: true, media: true, ..Default::default() };
        a.save(&dir).unwrap();
        (c, dir)
    }

    fn done(rel: &str, read_hash: Option<String>, data: &[u8], rev: i64) -> Done {
        Done { rel: rel.into(), read_hash, write: Some(data.to_vec()), rev, hash: sync::content_hash(rel, data), base: data.to_vec() }
    }

    /// What another device sent is written, read again by the app, and remembered as the new base; the renewed
    /// session is kept.
    #[test]
    fn a_run_from_elsewhere_is_applied_and_remembered() {
        let (mut c, dir) = core("apply");
        c.sync_ensure_loaded();
        assert!(c.sync_json().get("signedIn").as_bool().unwrap());
        let out = Outcome {
            session: Session { access: "new".into(), refresh: "r2".into(), expires_at: 99, user_id: "u1".into(), email: String::new() },
            files: vec![done("watched.json", None, br#"["tt9:1:2"]"#, 3)],
            received: 1,
            ..Default::default()
        };
        let p = c.profiles.active.clone();
        c.on_sync_run(p.clone(), Ok(out));
        assert!(c.watched.contains("tt9:1:2"), "the list in memory follows the file");
        let acc = Account::load(&dir).unwrap();
        assert_eq!((acc.refresh.as_str(), acc.last_note.as_str()), ("r2", "Sent 0, received 1."));
        let ledger = Ledger::load(&Account::dir(&dir, &p));
        assert_eq!(ledger.files.get("watched.json").map(|x| x.0), Some(3));
        assert_eq!(std::fs::read(sync::base_path(&Account::dir(&dir, &p), "watched.json")).unwrap(), br#"["tt9:1:2"]"#.to_vec());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file changed here while the run went on is left alone (and not marked as synced), so the next run merges it.
    #[test]
    fn a_file_changed_meanwhile_is_not_overwritten() {
        let (mut c, dir) = core("meanwhile");
        c.sync_ensure_loaded();
        std::fs::write(dir.join("watched.json"), br#"["mine"]"#).unwrap();
        let p = c.profiles.active.clone();
        let out = Outcome { files: vec![done("watched.json", Some("stale".into()), br#"["theirs"]"#, 5)], ..Default::default() };
        c.on_sync_run(p.clone(), Ok(out));
        assert_eq!(std::fs::read(dir.join("watched.json")).unwrap(), br#"["mine"]"#.to_vec());
        assert!(Ledger::load(&Account::dir(&dir, &p)).files.get("watched.json").is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The list of profiles the account brought: a new person appears with a folder, a name changed elsewhere follows,
    /// and one removed elsewhere is removed here (while in use: the main profile is used again).
    #[test]
    fn the_account_brings_the_profiles() {
        let (mut c, dir) = core("profiles");
        c.sync_ensure_loaded();
        let gone = c.profile_add("Bia", None, "").unwrap();
        c.profile_switch(&gone).unwrap();
        let read = Some(sync::content_hash(sync::PROFILES_DOC, &sync::render(sync::PROFILES_DOC, &c.profiles.shared_doc())));
        let doc = br#"{"profiles":[{"id":"main","name":"HP","avatar":"preset:3","updated":5},{"id":"pnew","name":"Ana","avatar":"preset:1","created":9}]}"#;
        let p = c.profiles.active.clone();
        let session = Session { access: "a".into(), refresh: "r1".into(), expires_at: 99, user_id: "u1".into(), email: String::new() };
        let out = Outcome { session, files: vec![done(sync::PROFILES_DOC, read, doc, 2)], ..Default::default() };
        c.on_sync_run(p, Ok(out));
        let names: Vec<(String, String)> = c.profiles.list.iter().map(|p| (p.id.clone(), p.name.clone())).collect();
        assert_eq!(names, vec![("main".to_string(), "HP".to_string()), ("pnew".to_string(), "Ana".to_string())]);
        assert_eq!(c.profiles.active, "main");
        assert!(dir.join("profiles").join("pnew").is_dir());
        assert!(!dir.join("profiles").join(&gone).exists());
        assert_eq!(Ledger::load(&Account::dir(&dir, sync::SHARED)).files.get(sync::PROFILES_DOC).map(|x| x.0), Some(2));
        assert_eq!(c.profiles_json().get("account").str(), "a@b.c");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn signing_out_forgets_the_account() {
        let (mut c, dir) = core("signout");
        c.sync_cmd("sync_sign_out", &Json::Null).unwrap();
        assert!(Account::load(&dir).is_none());
        assert!(!c.sync_json().get("signedIn").as_bool().unwrap());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
