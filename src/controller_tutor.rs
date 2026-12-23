//! Claude in the chat with the Study cards (the engine is `tutor.rs`): about once a minute, while the sync account is
//! signed in and "Study with Claude in the chat" is on, the cards that changed go to `rh_cards`, and the answers and
//! words Claude wrote in the chat are taken and applied to the collection. This file is part of `controller`.
//!
//! What Claude sent is applied only while no study review is open (the review keeps its own place in the
//! collection); until then it waits here and is applied at the next minute.
use super::*;
use crate::tutor;

#[derive(Default)]
pub struct TutorLive {
    pub busy: bool,
    /// The collection as it was when its cards were last sent (0: send again).
    pub fingerprint: u64,
    /// What a run brought and could not apply yet: (profile, outcome).
    pub waiting: Option<(String, tutor::Outcome)>,
    /// The last thing to tell the person ("Claude: 2 answers and 1 word applied.", an error).
    pub note: String,
}

impl Core {
    fn tutor_dir(&self) -> std::path::PathBuf {
        crate::sync::Account::dir(&self.data_dir, &self.profiles.active)
    }

    /// Called with the sync's tick (and when the switch is turned on).
    pub fn tutor_tick(&mut self) {
        let Some(a) = self.sync.account.as_ref() else { return };
        if !a.tutor || !self.sync.server.ready() || self.tutor.busy {
            return;
        }
        if self.study_session.is_none() {
            if let Some((p, out)) = self.tutor.waiting.take() {
                self.tutor_apply(&p, out);
            }
        }
        if self.tutor.waiting.is_some() {
            return;
        }
        let Some(cred) = crate::translate::chat::cred() else { return };
        if self.study_dirty > 0 {
            self.save_study();
        }
        let file = crate::study::dir(&self.profile_dir).join("collection.json");
        let fp = tutor::fingerprint(&self.study, &file);
        let now = Self::now_secs();
        let rows = if fp != self.tutor.fingerprint { Some(tutor::rows(&self.study, now)) } else { None };
        let profile = self.profiles.active.clone();
        let state = tutor::State::load(&self.tutor_dir(), &cred.user_id);
        let job = tutor::Job { cred, profile: profile.clone(), device: crate::sync::device_name(), state, rows, now };
        self.tutor.busy = true;
        self.spawn(move |tx, http| {
            let t = std::time::Instant::now();
            let r = tutor::run(&*http, job);
            match &r {
                Ok(o) if o.sent + o.removed + o.answers.len() + o.words.len() > 0 || !o.errors.is_empty() => crate::debug::log(
                    "tutor",
                    &format!("run in {} ms: sent {} cards, removed {}, took {} answers and {} words, {} errors", t.elapsed().as_millis(), o.sent, o.removed, o.answers.len(), o.words.len(), o.errors.len()),
                ),
                Ok(_) => {}
                Err(e) => crate::debug::log("tutor", &format!("run failed: {}", e)),
            }
            send(tx, Msg::TutorRun(profile, r.map(|mut o| {
                o.fingerprint = fp;
                o
            })));
        });
    }

    pub(super) fn on_tutor_run(&mut self, profile: String, r: Result<tutor::Outcome, String>) {
        self.tutor.busy = false;
        match r {
            Err(e) => {
                self.tutor.note = e;
                self.events.push(Event::Sync);
            }
            Ok(out) => {
                if profile != self.profiles.active {
                    return;
                }
                if self.study_session.is_some() && (!out.answers.is_empty() || !out.words.is_empty()) {
                    // kept what was sent; applied once the review closes
                    let _ = out.state.save(&self.tutor_dir());
                    self.tutor.waiting = Some((profile, out));
                    return;
                }
                self.tutor_apply(&profile, out);
            }
        }
    }

    fn tutor_apply(&mut self, profile: &str, mut out: tutor::Outcome) {
        if profile != self.profiles.active {
            return;
        }
        let now = Self::now_secs();
        let mut marks = tutor::apply_answers(&mut self.study, &out.answers, now);
        marks.extend(tutor::apply_words(&mut self.study, &out.words, now));
        let (answered, added) = (marks.iter().filter(|m| m.status == "applied").count(), marks.iter().filter(|m| m.status == "added").count());
        if !marks.is_empty() {
            out.state.unmarked.extend(marks);
            self.save_study();
            self.events.push(Event::Study);
            crate::debug::log("tutor", &format!("applied from the chat: {} answers, {} new cards", answered, added));
        }
        if let Err(e) = out.state.save(&self.tutor_dir()) {
            crate::debug::log("tutor", &format!("could not keep the state: {}", e));
        }
        // the cards sent are the ones of that fingerprint; what was just applied goes next minute
        if out.errors.is_empty() {
            self.tutor.fingerprint = if answered + added > 0 { 0 } else { out.fingerprint };
        }
        let mut note = String::new();
        if answered + added > 0 {
            note = format!("Claude: {} answers and {} new cards applied.", answered, added);
        } else if out.sent > 0 {
            note = format!("{} cards sent to Claude.", out.sent);
        }
        if let Some(e) = out.errors.first() {
            note = e.clone();
        }
        if !note.is_empty() || !self.tutor.note.is_empty() {
            self.tutor.note = note;
            self.events.push(Event::Sync);
        }
        // the marks go with the next run (a minute at most)
    }
}
