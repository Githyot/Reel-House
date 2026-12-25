//! "Claude in the chat": translation through the person's own Supabase project (the one of the sync between devices).
//! Part of `translate`.
//!
//! The app does not call any AI here. It writes the texts to the table `rh_translate` (docs/sync-supabase.sql makes
//! it) as a request with `status = 'pending'`; Claude, in a chat that can reach the project (the Supabase connector of
//! claude.ai), reads the pending requests, translates them and writes `result` with `status = 'done'`; the app waits
//! for that and shows the translation. The same texts in the same languages are one request (`hash`), so asking
//! again after a wait that ran out finds the answer that arrived meanwhile.
//!
//! The account is the sync's (src/sync.rs, app only): the controller shares its session here (`set_cred`), and both
//! renew it through `renew`, under one lock, because Supabase gives a new refresh token at each renewal and the old
//! one stops working.
use crate::http::{Http, Request, Response};
use crate::json::Json;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub const TABLE: &str = "rh_translate";
/// The same words as `sync::EXPIRED` (the sync looks for them).
pub const EXPIRED: &str = "The session ended. Sign in again.";
pub const NO_TABLE: &str = "The server has no translation table yet. Run the SQL of the sync guide again in Supabase (SQL Editor).";
pub const NOT_SIGNED: &str = "Claude in the chat uses the account of the sync between devices. Sign in to it in Preferences first.";
/// How long a translation waits for Claude before it gives up (the request stays: the next try finds the answer).
pub const WAIT_SECS: u64 = 20 * 60;
pub const WAITED: &str = "Claude has not translated yet: ask in the chat to translate the pending requests. The request stays saved.";
pub const FAILED: &str = "Claude could not translate this.";

/// Interface words (English, Portuguese (Brazil), Spanish), chained into `i18n`.
pub const I18N: &[(&str, &str, &str)] = &[
    ("Claude in the chat (Supabase)", "Claude no chat (Supabase)", "Claude en el chat (Supabase)"),
    (
        "The texts go to your sync project in Supabase and Claude translates them when you ask in the chat; no key, but not instant",
        "Os textos vão para o seu projeto de sincronização no Supabase e o Claude traduz quando você pede no chat; sem chave, mas não é na hora",
        "Los textos van a tu proyecto de sincronización en Supabase y Claude los traduce cuando lo pides en el chat; sin clave, pero no al instante",
    ),
    (
        "Claude in the chat uses the account of the sync between devices. Sign in to it in Preferences first.",
        "O Claude no chat usa a conta da sincronização entre aparelhos. Entre nela primeiro nas Preferências.",
        "Claude en el chat usa la cuenta de la sincronización entre dispositivos. Inicia sesión en ella primero en Preferencias.",
    ),
    (
        "The server has no translation table yet. Run the SQL of the sync guide again in Supabase (SQL Editor).",
        "O servidor ainda não tem a tabela de traduções. Rode de novo o SQL do guia da sincronização no Supabase (SQL Editor).",
        "El servidor aún no tiene la tabla de traducciones. Ejecuta otra vez el SQL de la guía de sincronización en Supabase (SQL Editor).",
    ),
    (
        "Claude has not translated yet: ask in the chat to translate the pending requests. The request stays saved.",
        "O Claude ainda não traduziu: peça no chat para traduzir os pedidos pendentes. O pedido fica guardado.",
        "Claude aún no tradujo: pide en el chat que traduzca las solicitudes pendientes. La solicitud queda guardada.",
    ),
    ("Claude could not translate this.", "O Claude não conseguiu traduzir isto.", "Claude no pudo traducir esto."),
    ("Translate with Claude in the chat", "Traduzir com o Claude no chat", "Traducir con Claude en el chat"),
    ("Waiting for Claude in the chat…", "Esperando o Claude no chat…", "Esperando a Claude en el chat…"),
    (
        "Ask in the chat to translate the pending requests, or translate now with an automatic translator.",
        "Peça no chat para traduzir os pedidos pendentes, ou traduza agora com um tradutor automático.",
        "Pide en el chat que traduzca las solicitudes pendientes, o traduce ahora con un traductor automático.",
    ),
    ("Translate now", "Traduzir agora", "Traducir ahora"),
    // the status of a chapter's translation (iPhone text reader, Qt novel reader)
    ("Translation is off.", "Tradução desligada.", "Traducción apagada."),
    ("Translation failed", "A tradução falhou", "La traducción falló"),
    ("Translated", "Traduzido", "Traducido"),
    ("Translating", "Traduzindo", "Traduciendo"),
    ("Not started yet.", "Ainda não começou.", "Aún no empezó."),
    ("%1 min", "%1 min", "%1 min"),
    ("the translator gave back the original text", "o tradutor devolveu o texto original", "el traductor devolvió el texto original"),
    (
        "Subtitles, novels and the text read on manga pages go to this Supabase project; ask Claude in the chat to translate the pending requests and they appear here.",
        "Legendas, novels e o texto lido nas páginas de mangá vão para este projeto do Supabase; peça ao Claude no chat para traduzir os pedidos pendentes e eles aparecem aqui.",
        "Subtítulos, novelas y el texto leído en las páginas de manga van a este proyecto de Supabase; pide a Claude en el chat que traduzca las solicitudes pendientes y aparecen aquí.",
    ),
];

/// Texts in one request at most (more go as several requests).
pub const MAX_ITEMS: usize = 200;

/// The signed-in account of the sync, as the translator needs it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Cred {
    pub url: String,
    pub key: String,
    pub access: String,
    pub refresh: String,
    /// Unix time when `access` stops working.
    pub expires_at: u64,
    pub user_id: String,
}

impl Cred {
    fn same_account(&self, o: &Cred) -> bool {
        self.url == o.url && self.user_id == o.user_id
    }
}

// One per process in the app. In the tests one per thread, so the controller's tests (which share an account) do
// not change what the translator's tests see.
#[cfg(not(test))]
static CRED: Mutex<Option<Cred>> = Mutex::new(None);
#[cfg(test)]
thread_local! {
    static CRED_T: &'static Mutex<Option<Cred>> = Box::leak(Box::new(Mutex::new(None)));
}

fn slot() -> &'static Mutex<Option<Cred>> {
    #[cfg(not(test))]
    return &CRED;
    #[cfg(test)]
    return CRED_T.with(|c| *c);
}
/// Bumped when the waits in course are no longer wanted (a reader left its chapter).
static EPOCH: AtomicU64 = AtomicU64::new(0);

/// The controller shares the account of the profile in use (None: nobody signed in).
pub fn set_cred(c: Option<Cred>) {
    *slot().lock().unwrap_or_else(|e| e.into_inner()) = c;
}

pub fn cred() -> Option<Cred> {
    slot().lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Whether someone is signed in to the sync (the translator can work).
pub fn ready() -> bool {
    cred().is_some()
}

/// The waits in course give up (their requests stay on the server).
pub fn cancel_waits() {
    EPOCH.fetch_add(1, Ordering::SeqCst);
}

fn why(r: &Response) -> String {
    let j = r.json().unwrap_or(Json::Null);
    for k in ["msg", "error_description", "message", "error", "hint"] {
        let v = j.get(k).str();
        if !v.is_empty() {
            return v;
        }
    }
    format!("the server answered {}", r.status)
}

/// A session that works for two more minutes at least: the one shared when it is newer than `base` and still good,
/// else `base` (or the shared one) renewed with its refresh token. The renewed session is shared at once. Used by the
/// sync's run and by the translator, so only one of them renews at a time.
pub fn renew(http: &dyn Http, base: &Cred, now: u64) -> Result<Cred, String> {
    let mut g = slot().lock().unwrap_or_else(|e| e.into_inner());
    let mut cur = base.clone();
    if let Some(s) = g.as_ref().filter(|s| s.same_account(base) && s.expires_at >= base.expires_at) {
        cur = s.clone();
    }
    if !cur.access.is_empty() && cur.expires_at > now + 120 {
        return Ok(cur);
    }
    let body = Json::obj(vec![("refresh_token", cur.refresh.as_str().into())]).dump();
    let req = Request::post(&format!("{}/auth/v1/token?grant_type=refresh_token", cur.url)).header("apikey", &cur.key).header("Accept", "application/json").json_body(body).timeout(30);
    let r = http.send(&req)?;
    if r.status == 400 || r.status == 401 || r.status == 403 {
        return Err(EXPIRED.to_string());
    }
    if !r.ok() {
        return Err(why(&r));
    }
    let j = r.json()?;
    let access = j.get("access_token").str();
    if access.is_empty() {
        return Err("The server did not send a session.".into());
    }
    let user = j.path("user.id").str();
    let next = Cred {
        access,
        refresh: j.get("refresh_token").str(),
        expires_at: j.get("expires_at").as_u64().unwrap_or_else(|| now + j.get("expires_in").as_u64().unwrap_or(3600)),
        user_id: if user.is_empty() { cur.user_id.clone() } else { user },
        ..cur
    };
    *g = Some(next.clone());
    Ok(next)
}

/// The key of a request: the same texts in the same languages are the same request.
pub fn request_hash(kind: &str, source: &str, target: &str, texts: &[String]) -> String {
    // two FNV-1a passes with other starts (128 bits; no crypto needed, and sha2 only builds with the app)
    let mut out = String::new();
    for seed in [0xcbf29ce484222325u64, 0x84222325cbf29ce4u64] {
        let mut h = seed;
        let mut eat = |b: &[u8]| {
            for x in b {
                h ^= *x as u64;
                h = h.wrapping_mul(0x100000001b3);
            }
            h ^= 0xff;
            h = h.wrapping_mul(0x100000001b3);
        };
        eat(kind.as_bytes());
        eat(source.as_bytes());
        eat(target.as_bytes());
        for t in texts {
            eat(t.as_bytes());
        }
        out.push_str(&format!("{:016x}", h));
    }
    out
}

/// One request as the server has it.
#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    pub status: String,
    pub result: Vec<String>,
    pub note: String,
}

/// The translator. `wait` and `poll` are fields so the tests do not sleep.
pub struct Chat<'a> {
    pub http: &'a dyn Http,
    pub wait: Duration,
    pub poll: Duration,
    /// The name of the device, kept with the request (Claude may say where it came from).
    pub device: String,
}

impl<'a> Chat<'a> {
    pub fn new(http: &'a dyn Http) -> Chat<'a> {
        Chat { http, wait: Duration::from_secs(WAIT_SECS), poll: Duration::from_secs(3), device: device_name() }
    }

    fn session(&self) -> Result<Cred, String> {
        let c = cred().ok_or_else(|| NOT_SIGNED.to_string())?;
        renew(self.http, &c, crate::util::now_unix())
    }

    fn req(c: &Cred, method: &'static str, url: String) -> Request {
        let mut r = Request::get(&url);
        r.method = method;
        r.header("apikey", &c.key).header("Authorization", &format!("Bearer {}", c.access)).header("Accept", "application/json").timeout(30)
    }

    fn fail(r: &Response) -> String {
        if r.status == 401 {
            return EXPIRED.to_string();
        }
        let w = why(r);
        if w.contains(TABLE) && (w.contains("does not exist") || w.contains("schema cache") || w.contains("Could not find")) {
            return NO_TABLE.to_string();
        }
        w
    }

    /// The request with this hash, if the server has it.
    pub fn find(&self, c: &Cred, hash: &str) -> Result<Option<Row>, String> {
        let url = format!("{}/rest/v1/{}?select=status,result,note&hash=eq.{}", c.url, TABLE, hash);
        let r = self.http.send(&Self::req(c, "GET", url))?;
        if !r.ok() {
            return Err(Self::fail(&r));
        }
        let j = r.json()?;
        Ok(j.items().first().map(|x| Row {
            status: x.get("status").str(),
            result: x.get("result").items().iter().map(|t| t.str()).collect(),
            note: x.get("note").str(),
        }))
    }

    /// Writes a new request (one that is already there stays as it is).
    pub fn submit(&self, c: &Cred, kind: &str, source: &str, target: &str, hash: &str, texts: &[String]) -> Result<(), String> {
        let body = Json::obj(vec![
            ("kind", kind.into()),
            ("source", source.into()),
            ("target", target.into()),
            ("hash", hash.into()),
            ("items", Json::Arr(texts.iter().map(|t| t.as_str().into()).collect())),
            ("device", self.device.as_str().into()),
        ])
        .dump();
        let url = format!("{}/rest/v1/{}?on_conflict=user_id,hash", c.url, TABLE);
        let r = self.http.send(&Self::req(c, "POST", url).header("Prefer", "resolution=ignore-duplicates,return=minimal").json_body(body))?;
        if !r.ok() && r.status != 409 {
            return Err(Self::fail(&r));
        }
        Ok(())
    }

    /// A request that ended in an error goes back to the queue.
    fn retry(&self, c: &Cred, hash: &str) -> Result<(), String> {
        let url = format!("{}/rest/v1/{}?hash=eq.{}", c.url, TABLE, hash);
        let body = Json::obj(vec![("status", "pending".into()), ("note", "".into())]).dump();
        let r = self.http.send(&Self::req(c, "PATCH", url).header("Prefer", "return=minimal").json_body(body))?;
        if !r.ok() {
            return Err(Self::fail(&r));
        }
        Ok(())
    }

    /// Sends one batch and waits for Claude's answer.
    fn one(&self, texts: &[String], source: &str, target: &str, kind: &str) -> Result<Vec<String>, String> {
        let epoch = EPOCH.load(Ordering::SeqCst);
        let hash = request_hash(kind, source, target, texts);
        let mut c = self.session()?;
        match self.find(&c, &hash)? {
            Some(row) if row.status == "done" && row.result.len() == texts.len() => return Ok(row.result),
            // an error or an answer that does not fit: asked again
            Some(row) if row.status != "pending" => self.retry(&c, &hash)?,
            Some(_) => {}
            None => self.submit(&c, kind, source, target, &hash, texts)?,
        }
        crate::debug::log("translate", &format!("asked Claude in the chat: {} {} text(s) {} -> {}", kind, texts.len(), source, target));
        let start = Instant::now();
        loop {
            if EPOCH.load(Ordering::SeqCst) != epoch {
                return Err("Cancelled.".into());
            }
            if start.elapsed() >= self.wait {
                return Err(WAITED.to_string());
            }
            // a few seconds at first, then less often
            let step = if start.elapsed() < Duration::from_secs(120) { self.poll } else { self.poll * 3 };
            std::thread::sleep(step);
            if c.expires_at <= crate::util::now_unix() + 120 {
                c = self.session()?;
            }
            match self.find(&c, &hash)? {
                Some(row) if row.status == "done" => {
                    if row.result.len() == texts.len() {
                        return Ok(row.result);
                    }
                    self.retry(&c, &hash)?;
                }
                Some(row) if row.status == "error" => return Err(if row.note.is_empty() { FAILED.into() } else { row.note }),
                Some(_) => {}
                // deleted on the server meanwhile: asked again
                None => self.submit(&c, kind, source, target, &hash, texts)?,
            }
        }
    }
}

impl super::Translator for Chat<'_> {
    fn name(&self) -> String {
        "Claude (chat)".to_string()
    }

    fn translate(&self, texts: &[String], source: &str, target: &str) -> Result<Vec<String>, String> {
        self.translate_hinted(texts, source, target, "subtitle")
    }

    fn translate_hinted(&self, texts: &[String], source: &str, target: &str, hint: &str) -> Result<Vec<String>, String> {
        if texts.is_empty() {
            return Ok(vec![]);
        }
        // the reader says the language it reads pages in (Japanese by default); an English page would go as Japanese
        let source = fix_source(source, texts);
        let source = source.as_str();
        let kind = match hint {
            "manga" | "novel" | "subtitle" => hint,
            "" => "subtitle",
            _ => "other",
        };
        // every piece goes to the queue first, so one message in the chat translates them all
        if texts.len() > MAX_ITEMS {
            let c = self.session()?;
            for chunk in texts.chunks(MAX_ITEMS) {
                let h = request_hash(kind, source, target, chunk);
                if self.find(&c, &h)?.is_none() {
                    self.submit(&c, kind, source, target, &h, chunk)?;
                }
            }
        }
        let mut out = Vec::with_capacity(texts.len());
        for chunk in texts.chunks(MAX_ITEMS) {
            out.extend(self.one(chunk, source, target, kind)?);
        }
        Ok(out)
    }

    fn one_call(&self) -> bool {
        true
    }
}

/// The source language as Claude should see it: a CJK language with no CJK letter in the texts (an English scan
/// read with the Japanese setting) becomes "auto", so the request does not claim the wrong language.
pub fn fix_source(source: &str, texts: &[String]) -> String {
    let base = source.split(['-', '_']).next().unwrap_or("").to_ascii_lowercase();
    if !matches!(base.as_str(), "ja" | "zh" | "ko") {
        return source.to_string();
    }
    let cjk = |c: char| matches!(c as u32, 0x3040..=0x30ff | 0x3400..=0x4dbf | 0x4e00..=0x9fff | 0xac00..=0xd7af | 0xff66..=0xff9f);
    if texts.iter().any(|t| t.chars().any(cjk)) {
        source.to_string()
    } else {
        "auto".to_string()
    }
}

/// A short name for this device (kept with each request).
fn device_name() -> String {
    let os = std::env::consts::OS;
    let host = std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_default();
    if host.is_empty() {
        os.to_string()
    } else {
        format!("{} ({})", host, os)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::fake::Fake;
    use crate::translate::Translator;

    fn signed() -> Cred {
        Cred { url: "https://x.supabase.co".into(), key: "k".into(), access: "a1".into(), refresh: "r1".into(), expires_at: crate::util::now_unix() + 3600, user_id: "u1".into() }
    }

    fn chat(f: &Fake) -> Chat<'_> {
        Chat { http: f, wait: Duration::from_millis(200), poll: Duration::from_millis(1), device: "test".into() }
    }

    #[test]
    fn a_request_is_written_and_the_answer_comes_back() {
        set_cred(Some(signed()));
        let f = Fake::new()
            .route("GET https://x.supabase.co/rest/v1/rh_translate?select=status,result,note&hash=eq.", 200, "[]")
            .route("GET https://x.supabase.co/rest/v1/rh_translate?select=status,result,note&hash=eq.", 200, r#"[{"status":"pending","result":null,"note":""}]"#)
            .route("GET https://x.supabase.co/rest/v1/rh_translate?select=status,result,note&hash=eq.", 200, r#"[{"status":"done","result":["Olá","Tchau"],"note":""}]"#)
            .route("POST https://x.supabase.co/rest/v1/rh_translate", 201, "");
        let texts = vec!["こんにちは".to_string(), "さようなら".to_string()];
        let out = chat(&f).translate_hinted(&texts, "ja", "pt", "manga").unwrap();
        assert_eq!(out, vec!["Olá", "Tchau"]);
        let post = f.requests().into_iter().find(|r| r.method == "POST").unwrap();
        let body = Json::parse(&String::from_utf8_lossy(&post.body.unwrap().1)).unwrap();
        assert_eq!(body.get("kind").str(), "manga");
        assert_eq!(body.get("items").items().len(), 2);
        assert_eq!(body.get("hash").str(), request_hash("manga", "ja", "pt", &texts));
        assert!(post.headers.iter().any(|(k, v)| k == "Authorization" && v == "Bearer a1"));
        set_cred(None);
    }

    #[test]
    fn an_answer_already_there_is_used_without_a_new_request() {
        set_cred(Some(signed()));
        let f = Fake::new().route("GET https://x.supabase.co/rest/v1/rh_translate", 200, r#"[{"status":"done","result":["Oi"],"note":""}]"#);
        assert_eq!(chat(&f).translate(&["やあ".to_string()], "ja", "pt").unwrap(), vec!["Oi"]);
        assert!(f.requests().iter().all(|r| r.method == "GET"));
        set_cred(None);
    }

    #[test]
    fn the_wait_runs_out_with_a_clear_message_and_nobody_signed_in_is_told() {
        set_cred(None);
        let f = Fake::new();
        assert_eq!(chat(&f).translate(&["a".to_string()], "ja", "pt").unwrap_err(), NOT_SIGNED);
        set_cred(Some(signed()));
        let f = Fake::new().route("GET https://x.supabase.co/rest/v1/rh_translate", 200, r#"[{"status":"pending","result":null,"note":""}]"#);
        let e = chat(&f).translate(&["a".to_string()], "ja", "pt").unwrap_err();
        assert!(e.starts_with("Claude has not translated yet"), "{}", e);
        set_cred(None);
    }

    #[test]
    fn an_ending_session_is_renewed_once_and_shared() {
        let old = Cred { expires_at: 10, ..signed() };
        set_cred(Some(old.clone()));
        let f = Fake::new().route("POST https://x.supabase.co/auth/v1/token?grant_type=refresh_token", 200, r#"{"access_token":"a2","refresh_token":"r2","expires_in":3600,"user":{"id":"u1"}}"#);
        let now = crate::util::now_unix();
        let a = renew(&f, &old, now).unwrap();
        assert_eq!((a.access.as_str(), a.refresh.as_str()), ("a2", "r2"));
        // the sync asks with its older copy: it gets the shared one, no second renewal
        let b = renew(&f, &old, now).unwrap();
        assert_eq!(b.refresh, "r2");
        assert_eq!(f.requests().len(), 1);
        assert_eq!(cred().unwrap().refresh, "r2");
        set_cred(None);
    }

    #[test]
    fn an_english_page_read_as_japanese_goes_as_auto() {
        assert_eq!(fix_source("ja", &["WITH THIS YOU ARE MINE NOW.".to_string()]), "auto");
        assert_eq!(fix_source("ja", &["これで".to_string()]), "ja");
        assert_eq!(fix_source("en", &["hello".to_string()]), "en");
        assert_eq!(fix_source("ko", &["안녕".to_string()]), "ko");
    }

    #[test]
    fn the_hash_follows_the_texts_and_languages() {
        let t = vec!["a".to_string()];
        assert_eq!(request_hash("novel", "ja", "pt", &t), request_hash("novel", "ja", "pt", &t));
        assert_ne!(request_hash("novel", "ja", "pt", &t), request_hash("novel", "ja", "en", &t));
        assert_ne!(request_hash("novel", "ja", "pt", &["ab".to_string()]), request_hash("novel", "ja", "pt", &["a".to_string(), "b".to_string()]));
        assert_eq!(request_hash("x", "y", "z", &t).len(), 32);
    }
}
