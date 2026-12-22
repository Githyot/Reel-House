//! "Claude in the chat" for the Study cards (the Anki decks of the app): the bridge through the person's own
//! Supabase project (the one of the sync between devices, docs/sync-supabase.sql makes the tables).
//!
//! - The app keeps a readable copy of its cards in `rh_cards` (one row per card: deck, front, back, fields, state,
//!   due day, interval, lapses, last answer), so Claude, in a chat that reaches the project (the Supabase connector
//!   of claude.ai), can see what is studied, quiz the person on it and pull context of a word.
//! - Claude writes how the person did on a card into `rh_card_answers` (1 again, 2 hard, 3 good, 4 easy); the app
//!   takes each one once (`claimed` by one device), answers the card with its own scheduler, like a review in the
//!   app, and marks it `applied`.
//! - Claude writes the words it taught into `rh_card_inbox`; the app makes Basic notes of them in a deck (default
//!   "Claude::Conversa") and marks them `added` (or `duplicate` when a note with the same front already exists).
//!
//! The rows only change by diff: a hash per card is kept in `<data>/sync/<profile>/tutor.json`, so only the cards
//! that changed (answered, edited, added, removed) travel. Nothing here runs on the GUI thread but `snapshot` (cheap)
//! and `apply_*` (the collection is the controller's).
use crate::http::{Http, Request, Response};
use crate::json::Json;
use crate::study::{self, Collection};
use crate::translate::chat::{self, Cred};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

pub const CARDS: &str = "rh_cards";
pub const ANSWERS: &str = "rh_card_answers";
pub const INBOX: &str = "rh_card_inbox";
/// Where the words Claude sends go when it names no deck.
pub const DEFAULT_DECK: &str = "Claude::Conversa";
pub const NO_TABLE: &str = "The server has no tables for Claude and the Study cards yet. Run the SQL of the sync guide again in Supabase (SQL Editor).";
/// Rows per request.
const BATCH: usize = 500;
const MAX_FRONT: usize = 400;
const MAX_BACK: usize = 800;
const MAX_FIELD: usize = 300;

/// Interface words (English, Portuguese (Brazil), Spanish), chained into `i18n`.
pub const I18N: &[(&str, &str, &str)] = &[
    ("Claude in the chat", "Claude no chat", "Claude en el chat"),
    ("Study with Claude in the chat", "Estudar com o Claude no chat", "Estudiar con Claude en el chat"),
    (
        "Your Study cards go to this Supabase project so Claude, in the chat, can read them, quiz you in conversation, mark what you got right or wrong and add the words it teaches to the deck Claude::Conversa.",
        "Seus cards do Estudo vão para este projeto do Supabase para o Claude, no chat, ler, te testar na conversa, marcar o que você acertou ou errou e pôr as palavras que ele ensina no baralho Claude::Conversa.",
        "Tus tarjetas de Estudio van a este proyecto de Supabase para que Claude, en el chat, las lea, te pregunte en la conversación, marque lo que acertaste o fallaste y añada las palabras que enseña al mazo Claude::Conversa.",
    ),
    (
        "The server has no tables for Claude and the Study cards yet. Run the SQL of the sync guide again in Supabase (SQL Editor).",
        "O servidor ainda não tem as tabelas do Claude com os cards do Estudo. Rode de novo o SQL do guia da sincronização no Supabase (SQL Editor).",
        "El servidor aún no tiene las tablas de Claude con las tarjetas de Estudio. Ejecuta otra vez el SQL de la guía de sincronización en Supabase (SQL Editor).",
    ),
];

// ---------- the readable copy of the cards ----------

/// One card as `rh_cards` has it.
#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    pub card_id: i64,
    pub note_id: i64,
    pub deck: String,
    pub front: String,
    pub back: String,
    /// (field name, plain text), the empty ones left out
    pub fields: Vec<(String, String)>,
    pub tags: String,
    /// new, learning, review, relearning or suspended
    pub state: &'static str,
    /// The day it is due (days since 1970-01-01, the app's day starts at 04:00); None for new cards.
    pub due_day: Option<i64>,
    pub ivl: i64,
    pub ease: i64,
    pub reps: u32,
    pub lapses: u32,
}

impl Row {
    pub fn hash(&self) -> String {
        let mut h = 0xcbf29ce484222325u64;
        let mut eat = |b: &[u8]| {
            for x in b {
                h ^= *x as u64;
                h = h.wrapping_mul(0x100000001b3);
            }
            h ^= 0xff;
            h = h.wrapping_mul(0x100000001b3);
        };
        eat(&self.note_id.to_le_bytes());
        eat(self.deck.as_bytes());
        eat(self.front.as_bytes());
        eat(self.back.as_bytes());
        for (k, v) in &self.fields {
            eat(k.as_bytes());
            eat(v.as_bytes());
        }
        eat(self.tags.as_bytes());
        eat(self.state.as_bytes());
        eat(&self.due_day.unwrap_or(i64::MIN).to_le_bytes());
        eat(&self.ivl.to_le_bytes());
        eat(&self.ease.to_le_bytes());
        eat(&self.reps.to_le_bytes());
        eat(&self.lapses.to_le_bytes());
        format!("{:016x}", h)
    }
}

/// Text a person reads: no styles or scripts, no [sound:…], no tags, spaces folded, cut to `max` characters.
pub fn plain(html: &str, max: usize) -> String {
    let mut s = html.to_string();
    for tag in ["style", "script"] {
        while let Some(a) = s.to_ascii_lowercase().find(&format!("<{}", tag)) {
            let end = s.to_ascii_lowercase()[a..].find(&format!("</{}>", tag)).map(|e| a + e + tag.len() + 3).unwrap_or(s.len());
            s.replace_range(a..end, " ");
        }
    }
    while let Some(a) = s.find("[sound:") {
        let end = s[a..].find(']').map(|e| a + e + 1).unwrap_or(s.len());
        s.replace_range(a..end, " ");
    }
    let s = s.replace("<br>", " ").replace("<br/>", " ").replace("<br />", " ").replace("<div>", " ").replace("</div>", " ");
    let t = study::strip_html(&s);
    let t: String = t.split_whitespace().collect::<Vec<_>>().join(" ");
    if t.chars().count() > max {
        let mut c: String = t.chars().take(max).collect();
        c.push('…');
        c
    } else {
        t
    }
}

fn refers(tmpl: &str, field: &str) -> bool {
    tmpl.contains(&format!("{{{{{}}}}}", field)) || tmpl.contains(&format!(":{}}}}}", field))
}

/// The cards of a collection as rows (in one pass: no lookups per card).
pub fn rows(col: &Collection, _now: i64) -> Vec<Row> {
    let notes: HashMap<i64, &study::Note> = col.notes.iter().map(|n| (n.id, n)).collect();
    let models: HashMap<i64, &study::Model> = col.models.iter().map(|m| (m.id, m)).collect();
    let decks: HashMap<i64, &str> = col.decks.iter().map(|d| (d.id, d.name.as_str())).collect();
    let mut out = Vec::with_capacity(col.cards.len());
    for c in &col.cards {
        let Some(n) = notes.get(&c.nid) else { continue };
        let m = models.get(&n.mid);
        let names: Vec<String> = match m {
            Some(m) => m.fields.clone(),
            None => (1..=n.fields.len()).map(|i| format!("Field {}", i)).collect(),
        };
        let fields: Vec<(String, String)> = names.iter().zip(n.fields.iter()).map(|(k, v)| (k.clone(), plain(v, MAX_FIELD))).filter(|(_, v)| !v.is_empty()).collect();
        let (front, back) = match m {
            Some(m) if m.cloze => {
                let text = n.fields.first().cloned().unwrap_or_default();
                let extra = n.fields.get(1).map(|x| plain(x, MAX_BACK)).unwrap_or_default();
                let a = plain(&study::cloze(&text, c.ord + 1, true), MAX_BACK);
                (plain(&study::cloze(&text, c.ord + 1, false), MAX_FRONT), if extra.is_empty() { a } else { format!("{} — {}", a, extra) })
            }
            Some(m) => {
                let q = m.tmpls.get(c.ord).or_else(|| m.tmpls.first()).map(|t| t.q.clone()).unwrap_or_default();
                let mut f = Vec::new();
                let mut b = Vec::new();
                for (i, name) in m.fields.iter().enumerate() {
                    let v = plain(n.fields.get(i).map(|s| s.as_str()).unwrap_or(""), MAX_FIELD);
                    if v.is_empty() {
                        continue;
                    }
                    if refers(&q, name) {
                        f.push(v);
                    } else {
                        b.push(v);
                    }
                }
                if f.is_empty() && !b.is_empty() {
                    f.push(b.remove(0));
                }
                (cut(&f.join(" · "), MAX_FRONT), cut(&b.join(" · "), MAX_BACK))
            }
            None => (fields.first().map(|x| x.1.clone()).unwrap_or_default(), fields.iter().skip(1).map(|x| x.1.clone()).collect::<Vec<_>>().join(" · ")),
        };
        let state = if c.susp {
            "suspended"
        } else {
            match c.kind {
                0 => "new",
                1 => "learning",
                3 => "relearning",
                _ => "review",
            }
        };
        let due_day = match c.kind {
            0 => None,
            2 => Some(c.due),
            _ => Some(study::today(c.due)),
        };
        out.push(Row {
            card_id: c.id,
            note_id: n.id,
            deck: decks.get(&c.did).map(|s| s.to_string()).unwrap_or_default(),
            front,
            back,
            fields,
            tags: n.tags.trim().to_string(),
            state,
            due_day,
            ivl: c.ivl,
            ease: c.ease,
            reps: c.reps,
            lapses: c.lapses,
        });
    }
    out
}

fn cut(s: &str, max: usize) -> String {
    if s.chars().count() > max {
        let mut c: String = s.chars().take(max).collect();
        c.push('…');
        c
    } else {
        s.to_string()
    }
}

/// "YYYY-MM-DD" of a day number (days since 1970-01-01).
pub fn day_str(day: i64) -> String {
    // civil from days (Howard Hinnant)
    let z = day + 719468;
    let era = z.div_euclid(146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    format!("{:04}-{:02}-{:02}", if m <= 2 { y + 1 } else { y }, m, d)
}

/// "2026-12-22T15:04:05Z" of a unix time.
pub fn time_str(t: i64) -> String {
    let s = t.rem_euclid(86400);
    format!("{}T{:02}:{:02}:{:02}Z", day_str(t.div_euclid(86400)), s / 3600, s / 60 % 60, s % 60)
}

/// What was sent last time, per card: (hash, reps, unix time of the last answer seen, 0 = unknown).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct State {
    pub user: String,
    pub sent: HashMap<i64, (String, u32, i64)>,
    /// Answers and words taken from the server and applied here, not yet marked on the server: (table, id, status, result, card_id).
    pub unmarked: Vec<Mark>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Mark {
    pub table: &'static str,
    pub id: i64,
    pub status: String,
    pub result: String,
    pub card_id: i64,
}

impl State {
    pub fn path(dir: &Path) -> PathBuf {
        dir.join("tutor.json")
    }
    pub fn load(dir: &Path, user: &str) -> State {
        let j = std::fs::read_to_string(State::path(dir)).ok().and_then(|t| Json::parse(&t).ok()).unwrap_or(Json::Null);
        if j.get("user").str() != user {
            return State { user: user.to_string(), ..State::default() };
        }
        let mut sent = HashMap::new();
        for e in j.get("sent").items() {
            let id = e.at(0).as_i64().unwrap_or(0);
            if id != 0 {
                sent.insert(id, (e.at(1).str(), e.at(2).as_u64().unwrap_or(0) as u32, e.at(3).as_i64().unwrap_or(0)));
            }
        }
        let unmarked = j
            .get("unmarked")
            .items()
            .iter()
            .map(|m| Mark {
                table: if m.get("table").str() == INBOX { INBOX } else { ANSWERS },
                id: m.get("id").as_i64().unwrap_or(0),
                status: m.get("status").str(),
                result: m.get("result").str(),
                card_id: m.get("card_id").as_i64().unwrap_or(0),
            })
            .filter(|m| m.id != 0)
            .collect();
        State { user: user.to_string(), sent, unmarked }
    }
    pub fn save(&self, dir: &Path) -> Result<(), String> {
        let mut ids: Vec<&i64> = self.sent.keys().collect();
        ids.sort();
        let sent = Json::Arr(
            ids.into_iter()
                .map(|id| {
                    let (h, reps, at) = &self.sent[id];
                    Json::Arr(vec![Json::Num(*id as f64), h.as_str().into(), Json::Num(*reps as f64), Json::Num(*at as f64)])
                })
                .collect(),
        );
        let unmarked = Json::Arr(
            self.unmarked
                .iter()
                .map(|m| Json::obj(vec![("table", m.table.into()), ("id", Json::Num(m.id as f64)), ("status", m.status.as_str().into()), ("result", m.result.as_str().into()), ("card_id", Json::Num(m.card_id as f64))]))
                .collect(),
        );
        let j = Json::obj(vec![("user", self.user.as_str().into()), ("sent", sent), ("unmarked", unmarked)]);
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let tmp = dir.join("tutor.json.tmp");
        std::fs::write(&tmp, j.dump()).map_err(|e| e.to_string())?;
        std::fs::rename(&tmp, State::path(dir)).map_err(|e| e.to_string())
    }
}

/// What has to travel: rows to write (with the time of the last answer to keep), and cards gone.
#[derive(Clone, Debug, Default)]
pub struct Diff {
    pub upsert: Vec<(Row, String, i64)>,
    pub delete: Vec<i64>,
    /// Nothing was sent for this account yet: the server's rows of the profile are cleared first.
    pub fresh: bool,
}

pub fn diff(rows: &[Row], st: &State, now: i64) -> Diff {
    let mut d = Diff { fresh: st.sent.is_empty(), ..Diff::default() };
    let mut seen = HashSet::with_capacity(rows.len());
    for r in rows {
        seen.insert(r.card_id);
        let h = r.hash();
        match st.sent.get(&r.card_id) {
            Some((old, _, _)) if *old == h => {}
            Some((_, reps, at)) => {
                let at = if r.reps > *reps { now } else { *at };
                d.upsert.push((r.clone(), h, at));
            }
            None => {
                // first time: the last answer of a review card was about `ivl` days before it is due
                let at = match (r.state, r.due_day) {
                    ("review", Some(day)) if r.reps > 0 => (day - r.ivl.max(0)) * 86400 + 12 * 3600,
                    _ => 0,
                };
                d.upsert.push((r.clone(), h, at));
            }
        }
    }
    let mut gone: Vec<i64> = st.sent.keys().filter(|id| !seen.contains(id)).copied().collect();
    gone.sort();
    d.delete = gone;
    d
}

fn row_json(r: &Row, profile: &str, at: i64, h: &str) -> Json {
    Json::obj(vec![
        ("profile", profile.into()),
        ("card_id", Json::Num(r.card_id as f64)),
        ("note_id", Json::Num(r.note_id as f64)),
        ("deck", r.deck.as_str().into()),
        ("front", r.front.as_str().into()),
        ("back", r.back.as_str().into()),
        ("fields", Json::obj(r.fields.iter().map(|(k, v)| (k.as_str(), Json::from(v.as_str()))).collect())),
        ("tags", r.tags.as_str().into()),
        ("state", r.state.into()),
        ("due_on", r.due_day.map(|d| Json::from(day_str(d).as_str())).unwrap_or(Json::Null)),
        ("interval_days", Json::Num(r.ivl as f64)),
        ("ease", Json::Num(r.ease as f64 / 1000.0)),
        ("reps", Json::Num(r.reps as f64)),
        ("lapses", Json::Num(r.lapses as f64)),
        ("last_answer", if at > 0 { Json::from(time_str(at).as_str()) } else { Json::Null }),
        ("hash", h.into()),
    ])
}

// ---------- what Claude sent ----------

/// "How the person did" on a card, from the chat.
#[derive(Clone, Debug, PartialEq)]
pub struct Answer {
    pub id: i64,
    pub card_id: i64,
    pub ease: u8,
}

/// A word Claude taught, to become a card.
#[derive(Clone, Debug, PartialEq)]
pub struct Word {
    pub id: i64,
    pub deck: String,
    pub front: String,
    pub back: String,
    pub reading: String,
    pub example: String,
    pub context: String,
    pub tags: String,
}

/// One run: what it sent and what it brought.
#[derive(Clone, Debug, Default)]
pub struct Outcome {
    pub state: State,
    pub sent: usize,
    pub removed: usize,
    pub answers: Vec<Answer>,
    pub words: Vec<Word>,
    pub errors: Vec<String>,
    /// The collection's fingerprint the cards were read at (set by the controller).
    pub fingerprint: u64,
}

/// A job for a background thread.
pub struct Job {
    pub cred: Cred,
    pub profile: String,
    pub device: String,
    pub state: State,
    /// None: the cards did not change since the last run (only the queue is read).
    pub rows: Option<Vec<Row>>,
    pub now: i64,
}

fn req(c: &Cred, method: &'static str, url: String) -> Request {
    let mut r = Request::get(&url);
    r.method = method;
    r.header("apikey", &c.key).header("Authorization", &format!("Bearer {}", c.access)).header("Accept", "application/json").timeout(60)
}

fn why(r: &Response) -> String {
    if r.status == 401 {
        return chat::EXPIRED.to_string();
    }
    let j = r.json().unwrap_or(Json::Null);
    for k in ["message", "msg", "error_description", "error", "hint"] {
        let v = j.get(k).str();
        if !v.is_empty() {
            if (v.contains("does not exist") || v.contains("schema cache") || v.contains("Could not find")) && v.contains("rh_card") {
                return NO_TABLE.to_string();
            }
            return v;
        }
    }
    format!("the server answered {}", r.status)
}

fn enc(s: &str) -> String {
    let mut o = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            o.push(b as char);
        } else {
            o.push_str(&format!("%{:02X}", b));
        }
    }
    o
}

fn send_ok(http: &dyn Http, r: Request) -> Result<Response, String> {
    let resp = http.send(&r)?;
    if !resp.ok() {
        return Err(why(&resp));
    }
    Ok(resp)
}

/// Marks what was applied here on the server; the marks that could not be written stay in the state.
pub fn mark(http: &dyn Http, c: &Cred, st: &mut State, now: i64) -> Vec<String> {
    let mut errors = Vec::new();
    let mut left = Vec::new();
    for m in std::mem::take(&mut st.unmarked) {
        let mut body = vec![("status", Json::from(m.status.as_str())), ("result", m.result.as_str().into())];
        let stamp = if m.table == ANSWERS { "applied_at" } else { "added_at" };
        body.push((stamp, time_str(now).as_str().into()));
        if m.card_id != 0 {
            body.push(("card_id", Json::Num(m.card_id as f64)));
        }
        let url = format!("{}/rest/v1/{}?id=eq.{}", c.url, m.table, m.id);
        match send_ok(http, req(c, "PATCH", url).header("Prefer", "return=minimal").json_body(Json::obj(body).dump())) {
            Ok(_) => {}
            Err(e) => {
                errors.push(e);
                left.push(m);
            }
        }
    }
    st.unmarked = left;
    errors
}

/// Takes the rows of a queue meant for this profile: the pending ones (claimed here, so one device applies each) and
/// the ones this device claimed before and did not apply (the app closed meanwhile).
fn take(http: &dyn Http, c: &Cred, table: &str, profile: &str, device: &str, select: &str, skip: &HashSet<i64>) -> Result<Vec<Json>, String> {
    let body = Json::obj(vec![("status", "claimed".into()), ("device", device.into())]).dump();
    let url = format!("{}/rest/v1/{}?profile=eq.{}&status=eq.pending&select={}&order=id", c.url, table, enc(profile), select);
    let r = send_ok(http, req(c, "PATCH", url).header("Prefer", "return=representation").json_body(body))?;
    let mut out: Vec<Json> = r.json()?.items().to_vec();
    let url = format!("{}/rest/v1/{}?profile=eq.{}&status=eq.claimed&device=eq.{}&select={}&order=id", c.url, table, enc(profile), enc(device), select);
    let r = send_ok(http, req(c, "GET", url))?;
    for x in r.json()?.items() {
        let id = x.get("id").as_i64().unwrap_or(0);
        if !out.iter().any(|o| o.get("id").as_i64() == Some(id)) {
            out.push(x.clone());
        }
    }
    out.retain(|x| !skip.contains(&x.get("id").as_i64().unwrap_or(0)));
    out.sort_by_key(|x| x.get("id").as_i64().unwrap_or(0));
    Ok(out)
}

/// One run: marks what waits, sends the cards that changed, takes Claude's answers and words.
pub fn run(http: &dyn Http, job: Job) -> Result<Outcome, String> {
    let mut c = chat::renew(http, &job.cred, job.now.max(0) as u64)?;
    let mut st = job.state;
    let mut out = Outcome::default();
    out.errors.extend(mark(http, &c, &mut st, job.now));
    if let Some(rows) = &job.rows {
        let d = diff(rows, &st, job.now);
        if d.fresh {
            let url = format!("{}/rest/v1/{}?profile=eq.{}", c.url, CARDS, enc(&job.profile));
            send_ok(http, req(&c, "DELETE", url).header("Prefer", "return=minimal"))?;
        }
        for chunk in d.upsert.chunks(BATCH) {
            if c.expires_at <= crate::util::now_unix() + 120 {
                c = chat::renew(http, &c, crate::util::now_unix())?;
            }
            let body = Json::Arr(chunk.iter().map(|(r, h, at)| row_json(r, &job.profile, *at, h)).collect()).dump();
            let url = format!("{}/rest/v1/{}?on_conflict=user_id,profile,card_id", c.url, CARDS);
            send_ok(http, req(&c, "POST", url).header("Prefer", "resolution=merge-duplicates,return=minimal").json_body(body))?;
            for (r, h, at) in chunk {
                st.sent.insert(r.card_id, (h.clone(), r.reps, *at));
            }
            out.sent += chunk.len();
        }
        for chunk in d.delete.chunks(200) {
            let ids: Vec<String> = chunk.iter().map(|i| i.to_string()).collect();
            let url = format!("{}/rest/v1/{}?profile=eq.{}&card_id=in.({})", c.url, CARDS, enc(&job.profile), ids.join(","));
            send_ok(http, req(&c, "DELETE", url).header("Prefer", "return=minimal"))?;
            for i in chunk {
                st.sent.remove(i);
            }
            out.removed += chunk.len();
        }
    }
    let waiting = |t: &str| -> HashSet<i64> { st.unmarked.iter().filter(|m| m.table == t).map(|m| m.id).collect() };
    let (wa, wi) = (waiting(ANSWERS), waiting(INBOX));
    for x in take(http, &c, ANSWERS, &job.profile, &job.device, "id,card_id,ease", &wa)? {
        out.answers.push(Answer { id: x.get("id").as_i64().unwrap_or(0), card_id: x.get("card_id").as_i64().unwrap_or(0), ease: x.get("ease").as_i64().unwrap_or(0).clamp(0, 4) as u8 });
    }
    for x in take(http, &c, INBOX, &job.profile, &job.device, "id,deck,front,back,reading,example,context,tags", &wi)? {
        out.words.push(Word {
            id: x.get("id").as_i64().unwrap_or(0),
            deck: x.get("deck").str(),
            front: x.get("front").str(),
            back: x.get("back").str(),
            reading: x.get("reading").str(),
            example: x.get("example").str(),
            context: x.get("context").str(),
            tags: x.get("tags").str(),
        });
    }
    out.state = st;
    Ok(out)
}

// ---------- applying it to the collection ----------

fn esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('\n', "<br>")
}

/// Answers the cards Claude graded, in order. Each one becomes a mark for the server.
pub fn apply_answers(col: &mut Collection, answers: &[Answer], now: i64) -> Vec<Mark> {
    let index: HashMap<i64, usize> = col.cards.iter().enumerate().map(|(i, c)| (c.id, i)).collect();
    let mut marks = Vec::new();
    for a in answers {
        let (status, result) = match index.get(&a.card_id) {
            None => ("error", "This card is not in the collection (removed, or another profile).".to_string()),
            Some(_) if !(1..=4).contains(&a.ease) => ("error", "ease must be 1 (again), 2 (hard), 3 (good) or 4 (easy).".to_string()),
            Some(&i) => {
                col.answer(i, a.ease, now);
                let c = &col.cards[i];
                let next = match c.kind {
                    2 => format!("next review {}", day_str(c.due)),
                    1 | 3 => format!("again at {}", time_str(c.due)),
                    _ => "new".to_string(),
                };
                ("applied", format!("{} ({} days)", next, c.ivl))
            }
        };
        marks.push(Mark { table: ANSWERS, id: a.id, status: status.into(), result, card_id: a.card_id });
    }
    // the undo of the last review in the app does not take back an answer from the chat
    if !answers.is_empty() {
        col.undo = None;
    }
    marks
}

/// Makes Basic notes of the words Claude sent: Front = the word, Back = reading, meaning, example and where it came
/// up. A word whose front is already the first field of a note (in any deck) is not added again.
pub fn apply_words(col: &mut Collection, words: &[Word], now: i64) -> Vec<Mark> {
    col.ensure_builtin();
    let mut fronts: HashMap<String, i64> = HashMap::new();
    {
        let first_card: HashMap<i64, i64> = col.cards.iter().rev().map(|c| (c.nid, c.id)).collect();
        for n in &col.notes {
            if let Some(f) = n.fields.first() {
                fronts.entry(plain(f, 200)).or_insert_with(|| first_card.get(&n.id).copied().unwrap_or(0));
            }
        }
    }
    let mut marks = Vec::new();
    for w in words {
        let front = w.front.trim();
        let deck = if w.deck.trim().is_empty() { DEFAULT_DECK } else { w.deck.trim() };
        let mark = |status: &str, result: String, card_id: i64| Mark { table: INBOX, id: w.id, status: status.into(), result, card_id };
        if front.is_empty() {
            marks.push(mark("error", "front is empty".into(), 0));
            continue;
        }
        if let Some(&cid) = fronts.get(&plain(&esc(front), 200)) {
            marks.push(mark("duplicate", "a note with this front already exists".into(), cid));
            continue;
        }
        let did = match col.decks.iter().find(|d| d.name == deck) {
            Some(d) => d.id,
            None => match col.create_deck(deck) {
                Some(id) => id,
                None => {
                    marks.push(mark("error", format!("could not make the deck {}", deck), 0));
                    continue;
                }
            },
        };
        let mut back = Vec::new();
        if !w.reading.trim().is_empty() {
            back.push(format!("<b>{}</b>", esc(w.reading.trim())));
        }
        if !w.back.trim().is_empty() {
            back.push(esc(w.back.trim()));
        }
        if !w.example.trim().is_empty() {
            back.push(format!("<i>{}</i>", esc(w.example.trim())));
        }
        if !w.context.trim().is_empty() {
            back.push(format!("<small>{}</small>", esc(w.context.trim())));
        }
        match col.add_note(did, study::BASIC, vec![esc(front), back.join("<br>")], now) {
            Ok(_) => {
                let nid = col.notes.last().map(|n| n.id).unwrap_or(0);
                if let Some(n) = col.notes.last_mut() {
                    let tags = if w.tags.trim().is_empty() { "claude-chat".to_string() } else { w.tags.trim().to_string() };
                    n.tags = format!(" {} ", tags);
                }
                let cid = col.cards.iter().find(|c| c.nid == nid).map(|c| c.id).unwrap_or(0);
                fronts.insert(plain(&esc(front), 200), cid);
                marks.push(mark("added", format!("added to {}", deck), cid));
            }
            Err(e) => marks.push(mark("error", e, 0)),
        }
    }
    marks
}

/// A cheap fingerprint of the collection: when it is the same, the cards are not looked at again.
pub fn fingerprint(col: &Collection, file: &Path) -> u64 {
    let mut h = 0xcbf29ce484222325u64;
    let mut eat = |v: i64| {
        h ^= v as u64;
        h = h.wrapping_mul(0x100000001b3);
    };
    eat(col.cards.len() as i64);
    eat(col.notes.len() as i64);
    eat(col.decks.len() as i64);
    for c in &col.cards {
        eat(c.due ^ (c.reps as i64) << 40 ^ (c.did << 8) ^ c.susp as i64);
    }
    if let Ok(t) = std::fs::metadata(file).and_then(|m| m.modified()) {
        eat(t.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0));
    }
    h | 1
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::fake::Fake;

    fn col() -> Collection {
        let mut c = Collection::default();
        c.ensure_builtin();
        let did = c.create_deck("日本語::N5").unwrap();
        c.add_note(did, study::BASIC, vec!["<b>猫</b>[sound:neko.mp3]".into(), "ねこ — gato".into()], 1_000).unwrap();
        c.add_note(did, study::CLOZE, vec!["{{c1::犬}}が好き".into(), "dog".into()], 1_001).unwrap();
        c
    }

    fn cred() -> Cred {
        Cred { url: "https://x.supabase.co".into(), key: "k".into(), access: "a1".into(), refresh: "r1".into(), expires_at: crate::util::now_unix() + 3600, user_id: "u1".into() }
    }

    #[test]
    fn rows_are_readable_text() {
        let c = col();
        let r = rows(&c, 2_000);
        assert_eq!(r.len(), 2);
        assert_eq!(r[0].front, "猫");
        assert_eq!(r[0].back, "ねこ — gato");
        assert_eq!(r[0].deck, "日本語::N5");
        assert_eq!(r[0].state, "new");
        assert!(r[1].front.contains("[...]") || !r[1].front.contains("犬"), "{}", r[1].front);
        assert!(r[1].back.starts_with("犬が好き"), "{}", r[1].back);
        assert_eq!(plain("<style>.a{}</style>x <br> y", 10), "x y");
        assert_eq!(day_str(0), "1970-01-01");
        assert_eq!(day_str(20444), "2025-12-22");
        assert_eq!(time_str(86400 + 3661), "1970-01-02T01:01:01Z");
    }

    #[test]
    fn only_what_changed_travels() {
        let mut c = col();
        let r = rows(&c, 2_000);
        let st = State::default();
        let d = diff(&r, &st, 2_000);
        assert!(d.fresh);
        assert_eq!(d.upsert.len(), 2);
        let mut st = State { user: "u1".into(), ..State::default() };
        for (r, h, at) in &d.upsert {
            st.sent.insert(r.card_id, (h.clone(), r.reps, *at));
        }
        assert!(diff(&rows(&c, 2_000), &st, 2_000).upsert.is_empty());
        c.answer(0, 3, 50_000);
        let d = diff(&rows(&c, 50_000), &st, 50_000);
        assert_eq!(d.upsert.len(), 1);
        assert_eq!(d.upsert[0].2, 50_000);
        let gone = c.cards[1].nid;
        c.purge_note(gone);
        let d = diff(&rows(&c, 50_000), &st, 50_000);
        assert_eq!(d.delete.len(), 1);
    }

    #[test]
    fn the_state_survives_a_save() {
        let dir = std::env::temp_dir().join(format!("rh-tutor-{}", std::process::id()));
        let mut st = State { user: "u1".into(), ..State::default() };
        st.sent.insert(1_700_000_000_123, ("abc".into(), 3, 99));
        st.unmarked.push(Mark { table: INBOX, id: 7, status: "added".into(), result: "ok".into(), card_id: 5 });
        st.save(&dir).unwrap();
        assert_eq!(State::load(&dir, "u1"), st);
        assert!(State::load(&dir, "u2").sent.is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn answers_and_words_change_the_collection() {
        let mut c = col();
        let id = c.cards[0].id;
        let m = apply_answers(&mut c, &[Answer { id: 1, card_id: id, ease: 3 }, Answer { id: 2, card_id: 42, ease: 3 }], 100_000);
        assert_eq!(m[0].status, "applied");
        assert_eq!(m[1].status, "error");
        assert_eq!(c.cards[0].reps, 1);
        let w = |id, front: &str| Word { id, deck: String::new(), front: front.into(), back: "manhã".into(), reading: "あさ".into(), example: "朝ご飯を食べた".into(), context: "conversa".into(), tags: String::new() };
        let m = apply_words(&mut c, &[w(10, "朝"), w(11, "猫"), w(12, "朝")], 100_000);
        assert_eq!(m.iter().map(|x| x.status.as_str()).collect::<Vec<_>>(), vec!["added", "duplicate", "duplicate"]);
        assert!(c.decks.iter().any(|d| d.name == DEFAULT_DECK));
        let n = c.notes.last().unwrap();
        assert_eq!(n.fields[0], "朝");
        assert!(n.fields[1].contains("<b>あさ</b>") && n.fields[1].contains("<i>朝ご飯を食べた</i>"));
        assert!(n.tags.contains("claude-chat"));
    }

    #[test]
    fn a_run_sends_cards_and_takes_the_queue() {
        let f = Fake::new()
            .route("DELETE https://x.supabase.co/rest/v1/rh_cards?profile=eq.main", 204, "")
            .route("POST https://x.supabase.co/rest/v1/rh_cards", 201, "")
            .route("PATCH https://x.supabase.co/rest/v1/rh_card_answers?profile=eq.main&status=eq.pending", 200, r#"[{"id":5,"card_id":9,"ease":1}]"#)
            .route("GET https://x.supabase.co/rest/v1/rh_card_answers", 200, r#"[{"id":5,"card_id":9,"ease":1},{"id":4,"card_id":8,"ease":4}]"#)
            .route("PATCH https://x.supabase.co/rest/v1/rh_card_inbox?profile=eq.main&status=eq.pending", 200, r#"[{"id":3,"deck":"","front":"朝","back":"manhã","reading":"あさ","example":"","context":"","tags":""}]"#)
            .route("GET https://x.supabase.co/rest/v1/rh_card_inbox", 200, "[]");
        let c = col();
        let job = Job { cred: cred(), profile: "main".into(), device: "pc".into(), state: State { user: "u1".into(), ..State::default() }, rows: Some(rows(&c, 2_000)), now: 2_000 };
        let out = run(&f, job).unwrap();
        assert_eq!(out.sent, 2);
        assert_eq!(out.state.sent.len(), 2);
        assert_eq!(out.answers.iter().map(|a| a.id).collect::<Vec<_>>(), vec![4, 5]);
        assert_eq!(out.words.len(), 1);
        let post = f.requests().into_iter().find(|r| r.method == "POST").unwrap();
        let body = Json::parse(&String::from_utf8_lossy(&post.body.unwrap().1)).unwrap();
        assert_eq!(body.items().len(), 2);
        assert_eq!(body.at(0).get("front").str(), "猫");
        assert_eq!(body.at(0).get("profile").str(), "main");
        assert!(body.at(0).get("due_on").is_null());
    }

    #[test]
    fn marks_that_fail_wait_for_the_next_run() {
        let f = Fake::new().route("PATCH https://x.supabase.co/rest/v1/rh_card_answers?id=eq.1", 204, "").route("PATCH https://x.supabase.co/rest/v1/rh_card_inbox?id=eq.2", 500, r#"{"message":"boom"}"#);
        let mut st = State::default();
        st.unmarked.push(Mark { table: ANSWERS, id: 1, status: "applied".into(), result: String::new(), card_id: 0 });
        st.unmarked.push(Mark { table: INBOX, id: 2, status: "added".into(), result: String::new(), card_id: 3 });
        let e = mark(&f, &cred(), &mut st, 0);
        assert_eq!(e, vec!["boom".to_string()]);
        assert_eq!(st.unmarked.len(), 1);
        assert_eq!(st.unmarked[0].id, 2);
    }
}
