//! Sync between devices through the person's own Supabase project (free plan is enough).
//!
//! What follows the person: the library, favourites, watched episodes, "continue watching", the audio/subtitle choice
//! per show, the Images and Text shelves (library, chapters read, history), highlights, the study collection, Learn's
//! progress, study time, Jlab and knowledge.md, plus the study cards' media. Settings, logins, addons, extensions and
//! anything about torrents stay on each device.
//!
//! How it is kept on the server (docs/supabase-sync.sql makes it):
//! - table `rh_sync` (one row per file per account: `path`, `rev`, `blob`, `size`, `changed_at`, `device`), row level security
//!   so each account only sees its own rows; the function `rh_sync_commit` writes a row only when its `rev` is still
//!   the one this device last saw (otherwise another device wrote first, and this device merges and tries again);
//! - private Storage bucket `rh-sync`: `<user id>/d/<sha256>.gz` holds a file's content (gzip), `<user id>/m/<hex of
//!   the name>` a study media file.
//!
//! Each device keeps, per profile, `<data>/sync/<profile>/state.json` (the `rev` and hash of each file as last synced)
//! and `base/<path>` (that content), so a file changed on two devices is merged three ways: what both sides added is
//! kept, what one side deleted goes, and when both changed the same thing the newer one wins (an item's own
//! `updated`/`at` time first, else the newer file). The account and server live in `<data>/sync/` too, outside every
//! backup (backup.rs skips that folder).
use crate::http::{Http, Request, Response};
use crate::json::Json;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

pub const TABLE: &str = "rh_sync";
pub const BUCKET: &str = "rh-sync";

/// Files of a profile folder that are synced.
pub const DOCS: &[&str] = &[
    "library.json",
    "favorites.json",
    "watched.json",
    "progress.json",
    "resume.json",
    "manga.json",
    "novels.json",
    "marks.json",
    "study/collection.json",
    "study/learn.json",
    "study/time.json",
    "study/jlab.json",
    "study/knowledge.md",
    "study/sources.json",
];
/// Study media (pictures, sounds and clips of the cards), relative to the profile folder.
pub const MEDIA_DIR: &str = "study/media";
/// A media file bigger than this stays on its device (the free plan takes at most 50 MB per file).
pub const MAX_MEDIA: u64 = 45 * 1024 * 1024;
/// Media sent or fetched in one run at most (the rest goes on the next run).
const MEDIA_PER_RUN: usize = 200;

/// Interface words (English, Portuguese (Brazil), Spanish), chained into `i18n`.
pub const I18N: &[(&str, &str, &str)] = &[
    ("Sync between devices", "Sincronizar entre aparelhos", "Sincronizar entre dispositivos"),
    ("Your library, progress, shelves, highlights and study collection follow you on every device signed in to the same account. Settings, addons and logins stay on each device.", "Sua biblioteca, progresso, estantes, destaques e coleção de estudo seguem você em todo aparelho conectado à mesma conta. Ajustes, addons e logins ficam em cada aparelho.", "Tu biblioteca, progreso, estanterías, destacados y colección de estudio te siguen en cada dispositivo conectado a la misma cuenta. Ajustes, addons e inicios de sesión se quedan en cada dispositivo."),
    ("Server (Supabase)", "Servidor (Supabase)", "Servidor (Supabase)"),
    ("Your own free Supabase project. In supabase.com make a project, run the SQL from the guide once, then copy the Project URL and the publishable (anon) key from Project Settings > API.", "Seu próprio projeto gratuito do Supabase. Em supabase.com crie um projeto, rode o SQL do guia uma vez e copie a Project URL e a chave publishable (anon) em Project Settings > API.", "Tu propio proyecto gratuito de Supabase. En supabase.com crea un proyecto, ejecuta el SQL de la guía una vez y copia la Project URL y la clave publishable (anon) en Project Settings > API."),
    ("Project URL", "URL do projeto", "URL del proyecto"),
    ("Publishable (anon) key", "Chave publishable (anon)", "Clave publishable (anon)"),
    ("Save server", "Salvar servidor", "Guardar servidor"),
    ("Guide", "Guia", "Guía"),
    ("E-mail", "E-mail", "Correo"),
    ("Password", "Senha", "Contraseña"),
    ("Sign in", "Entrar", "Iniciar sesión"),
    ("Create account", "Criar conta", "Crear cuenta"),
    ("Sign out", "Sair", "Cerrar sesión"),
    ("Sync now", "Sincronizar agora", "Sincronizar ahora"),
    ("Sync by itself", "Sincronizar sozinho", "Sincronizar solo"),
    ("Every few minutes while the app is open, and when something changes.", "A cada poucos minutos com o app aberto, e quando algo muda.", "Cada pocos minutos con la app abierta, y cuando algo cambia."),
    ("Signed in as %1", "Conectado como %1", "Conectado como %1"),
    ("Not signed in", "Não conectado", "Sin conectar"),
    ("Last sync", "Última sincronização", "Última sincronización"),
    ("Syncing…", "Sincronizando…", "Sincronizando…"),
    ("Signing in…", "Entrando…", "Iniciando sesión…"),
    ("Synced.", "Sincronizado.", "Sincronizado."),
    ("Downloading again from AnkiWeb the sounds and pictures of %1…", "Baixando de novo do AnkiWeb os sons e imagens de %1…", "Descargando de nuevo de AnkiWeb los sonidos e imágenes de %1…"),
    ("Sounds and pictures of %1 downloaded again from AnkiWeb.", "Sons e imagens de %1 baixados de novo do AnkiWeb.", "Sonidos e imágenes de %1 descargados de nuevo de AnkiWeb."),
    ("Could not download again from AnkiWeb the sounds and pictures of %1: %2", "Não deu para baixar de novo do AnkiWeb os sons e imagens de %1: %2", "No se pudieron descargar de nuevo de AnkiWeb los sonidos e imágenes de %1: %2"),
    ("Account created. Open the e-mail Supabase sent you to confirm it, then sign in here.", "Conta criada. Abra o e-mail que o Supabase enviou para confirmar e depois entre aqui.", "Cuenta creada. Abre el correo que Supabase te envió para confirmarla y luego inicia sesión aquí."),
    ("Set the server first.", "Configure o servidor primeiro.", "Configura el servidor primero."),
    ("Type the e-mail and the password.", "Digite o e-mail e a senha.", "Escribe el correo y la contraseña."),
    ("The password needs at least 6 characters.", "A senha precisa de pelo menos 6 caracteres.", "La contraseña necesita al menos 6 caracteres."),
    ("The address must look like https://xxxx.supabase.co", "O endereço deve ser como https://xxxx.supabase.co", "La dirección debe ser como https://xxxx.supabase.co"),
    ("Paste the publishable (anon) key.", "Cole a chave publishable (anon).", "Pega la clave publishable (anon)."),
    ("Each profile signs in to its own account.", "Cada perfil entra na sua própria conta.", "Cada perfil inicia sesión en su propia cuenta."),
    ("All profiles go with this account: sign in on another device and the same people appear there, each with their own library, progress and study.", "Todos os perfis ficam ligados a esta conta: entre em outro aparelho e as mesmas pessoas aparecem lá, cada uma com sua biblioteca, progresso e estudo.", "Todos los perfiles van con esta cuenta: inicia sesión en otro dispositivo y aparecen las mismas personas, cada una con su biblioteca, progreso y estudio."),
    ("Account: %1", "Conta: %1", "Cuenta: %1"),
    ("Sign in to sync to keep the profiles on every device.", "Entre na sincronização para ter os perfis em todos os aparelhos.", "Inicia sesión en la sincronización para tener los perfiles en todos los dispositivos."),
    ("Waiting to apply what came from your other devices (close the video, the reader or the review).", "Esperando para aplicar o que veio dos outros aparelhos (feche o vídeo, o leitor ou a revisão).", "Esperando para aplicar lo que llegó de tus otros dispositivos (cierra el video, el lector o el repaso)."),
    ("The session ended. Sign in again.", "A sessão terminou. Entre de novo.", "La sesión terminó. Inicia sesión de nuevo."),
    ("The server has no sync table yet. Run the SQL from the guide in Supabase (SQL Editor).", "O servidor ainda não tem a tabela de sincronização. Rode o SQL do guia no Supabase (SQL Editor).", "El servidor aún no tiene la tabla de sincronización. Ejecuta el SQL de la guía en Supabase (SQL Editor)."),
    ("Sent %1, received %2.", "Enviados %1, recebidos %2.", "Enviados %1, recibidos %2."),
    ("Nothing new.", "Nada novo.", "Nada nuevo."),
    ("Change", "Alterar", "Cambiar"),
    ("Study media", "Mídia de estudo", "Multimedia de estudio"),
    ("Also sync the pictures, sounds and clips of the study cards (uses the 1 GB of the free plan).", "Também sincronizar imagens, sons e clipes das cartas de estudo (usa o 1 GB do plano grátis).", "También sincronizar imágenes, sonidos y clips de las tarjetas de estudio (usa el 1 GB del plan gratis)."),
];

// ---------------------------------------------------------------- settings kept on the device

/// The Supabase project, shared by every profile of the device: `<data>/sync/server.json`.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Server {
    pub url: String,
    pub key: String,
}

impl Server {
    pub fn path(data: &Path) -> PathBuf {
        data.join("sync").join("server.json")
    }
    pub fn load(data: &Path) -> Server {
        let j = read_json(&Server::path(data));
        Server { url: j.get("url").str(), key: j.get("key").str() }
    }
    pub fn save(&self, data: &Path) -> Result<(), String> {
        write_atomic(&Server::path(data), Json::obj(vec![("url", self.url.as_str().into()), ("key", self.key.as_str().into())]).pretty().as_bytes())
    }
    pub fn ready(&self) -> bool {
        !self.url.is_empty() && !self.key.is_empty()
    }
    /// Checks and tidies what the person pasted: the project address (any path after the host is dropped) and the key.
    pub fn from_input(url: &str, key: &str) -> Result<Server, String> {
        let mut u = url.trim().trim_end_matches('/').to_string();
        if !u.is_empty() && !u.contains("://") {
            u = format!("https://{}", u);
        }
        let host_ok = u.starts_with("https://") || u.starts_with("http://");
        let host = u.split('/').nth(2).unwrap_or("").to_string();
        if !host_ok || host.is_empty() || !host.contains('.') && !host.starts_with("localhost") && !host.starts_with("127.") {
            return Err("The address must look like https://xxxx.supabase.co".into());
        }
        let base = format!("{}//{}", u.split('/').next().unwrap_or("https:"), host);
        let k = key.trim().to_string();
        if k.len() < 20 || k.contains(char::is_whitespace) {
            return Err("Paste the publishable (anon) key.".into());
        }
        Ok(Server { url: base, key: k })
    }
}

/// The one account the app is signed in to: `<data>/sync/account.json`. Every profile of the app goes with it: the list
/// of profiles is kept on the account, and each profile's library, progress and study under its own place there
/// (`remote_prefix`), so signing in on another device brings the same people with their own things.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Account {
    pub email: String,
    pub user_id: String,
    pub access: String,
    pub refresh: String,
    /// Unix time when `access` stops working.
    pub expires_at: u64,
    pub auto: bool,
    pub media: bool,
    /// The Study cards go to the tables Claude reads in the chat (src/tutor.rs).
    pub tutor: bool,
    /// Unix time of the last run that ended well, and the last error ("" when it went well).
    pub last_ok: u64,
    pub last_error: String,
    /// What the last run did ("Sent 2, received 1.").
    pub last_note: String,
}

/// The folder of what was last synced for the account itself (the list of profiles), beside the profiles' own.
pub const SHARED: &str = "_shared";

impl Account {
    /// The folder of what was last synced for one profile (`SHARED` for the account's own documents).
    pub fn dir(data: &Path, profile: &str) -> PathBuf {
        let safe: String = profile.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' { c } else { '_' }).collect();
        data.join("sync").join(if safe.is_empty() { "main".to_string() } else { safe })
    }
    pub fn path(data: &Path) -> PathBuf {
        data.join("sync").join("account.json")
    }
    fn read(p: &Path) -> Option<Account> {
        let j = read_json(p);
        let a = Account {
            email: j.get("email").str(),
            user_id: j.get("user_id").str(),
            access: j.get("access").str(),
            refresh: j.get("refresh").str(),
            expires_at: j.get("expires_at").as_u64().unwrap_or(0),
            auto: j.get("auto").as_bool().unwrap_or(true),
            media: j.get("media").as_bool().unwrap_or(true),
            tutor: j.get("tutor").as_bool().unwrap_or(false),
            last_ok: j.get("last_ok").as_u64().unwrap_or(0),
            last_error: j.get("last_error").str(),
            last_note: j.get("last_note").str(),
        };
        if a.refresh.is_empty() || a.user_id.is_empty() {
            None
        } else {
            Some(a)
        }
    }
    /// The app's account. Versions before 2026-12-20 kept one account per profile (`<data>/sync/<profile>/account.json`):
    /// the main profile's (or else the first one found) becomes the app's. The main profile keeps what it synced (its
    /// place on the server did not move); the others merge everything again under their own place.
    pub fn load(data: &Path) -> Option<Account> {
        if let Some(a) = Account::read(&Account::path(data)) {
            return Some(a);
        }
        let mut olds: Vec<(String, Account)> = Vec::new();
        if let Ok(rd) = std::fs::read_dir(data.join("sync")) {
            for e in rd.flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                if let Some(a) = Account::read(&e.path().join("account.json")) {
                    olds.push((name, a));
                }
            }
        }
        olds.sort_by_key(|(n, _)| (n != crate::profiles::MAIN, n.clone()));
        let (_, chosen) = olds.first().cloned()?;
        if chosen.save(data).is_err() {
            return Some(chosen);
        }
        for (name, a) in &olds {
            let dir = data.join("sync").join(name);
            let mut l = Ledger::load(&dir);
            l.user = if name == crate::profiles::MAIN && a.user_id == chosen.user_id { chosen.user_id.clone() } else { String::new() };
            let _ = l.save(&dir);
            let _ = std::fs::remove_file(dir.join("account.json"));
        }
        crate::debug::log("sync", &format!("the profiles now share one account ({} found)", olds.len()));
        Some(chosen)
    }
    pub fn save(&self, data: &Path) -> Result<(), String> {
        let j = Json::obj(vec![
            ("email", self.email.as_str().into()),
            ("user_id", self.user_id.as_str().into()),
            ("access", self.access.as_str().into()),
            ("refresh", self.refresh.as_str().into()),
            ("expires_at", (self.expires_at as f64).into()),
            ("auto", Json::Bool(self.auto)),
            ("media", Json::Bool(self.media)),
            ("tutor", Json::Bool(self.tutor)),
            ("last_ok", (self.last_ok as f64).into()),
            ("last_error", self.last_error.as_str().into()),
            ("last_note", self.last_note.as_str().into()),
        ]);
        write_atomic(&Account::path(data), j.pretty().as_bytes())
    }
    /// Forgets the account and what every profile synced (a new sign-in merges everything again). The server stays.
    pub fn remove(data: &Path) {
        if let Ok(rd) = std::fs::read_dir(data.join("sync")) {
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    let _ = std::fs::remove_dir_all(&p);
                } else if p != Server::path(data) {
                    let _ = std::fs::remove_file(&p);
                }
            }
        }
    }
    pub fn session(&self) -> Session {
        Session { access: self.access.clone(), refresh: self.refresh.clone(), expires_at: self.expires_at, user_id: self.user_id.clone(), email: self.email.clone() }
    }
    pub fn take_session(&mut self, s: &Session) {
        self.access = s.access.clone();
        self.refresh = s.refresh.clone();
        self.expires_at = s.expires_at;
        if !s.user_id.is_empty() {
            self.user_id = s.user_id.clone();
        }
        if !s.email.is_empty() {
            self.email = s.email.clone();
        }
    }
}

/// What was last synced for each file: the server's `rev` and the hash of the content (also kept in `base/`).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Ledger {
    pub files: HashMap<String, (i64, String)>,
    /// The account these were synced with ("" before 2026-12-20): with another account nothing counts as synced.
    pub user: String,
}

impl Ledger {
    pub fn load(dir: &Path) -> Ledger {
        let j = read_json(&dir.join("state.json"));
        let mut files = HashMap::new();
        for (k, v) in j.get("files").entries() {
            files.insert(k.clone(), (v.get("rev").as_i64().unwrap_or(0), v.get("hash").str()));
        }
        Ledger { files, user: j.get("user").str() }
    }
    /// What was synced for `dir` with the account `user`: nothing when it was with another account.
    pub fn load_for(dir: &Path, user: &str) -> Ledger {
        let l = Ledger::load(dir);
        if l.user == user {
            l
        } else {
            Ledger { files: HashMap::new(), user: user.to_string() }
        }
    }
    pub fn save(&self, dir: &Path) -> Result<(), String> {
        let mut keys: Vec<&String> = self.files.keys().collect();
        keys.sort();
        let files = keys.into_iter().map(|k| {
            let (rev, hash) = &self.files[k];
            (k.as_str(), Json::obj(vec![("rev", (*rev as f64).into()), ("hash", hash.as_str().into())]))
        });
        let j = Json::Obj(vec![("user".to_string(), Json::Str(self.user.clone())), ("files".to_string(), Json::Obj(files.map(|(k, v)| (k.to_string(), v)).collect()))]);
        write_atomic(&dir.join("state.json"), j.pretty().as_bytes())
    }
}

pub fn base_path(dir: &Path, rel: &str) -> PathBuf {
    dir.join("base").join(rel)
}

fn read_json(p: &Path) -> Json {
    std::fs::read_to_string(p).ok().and_then(|t| Json::parse(&t).ok()).unwrap_or(Json::Null)
}

/// Writes through a temporary file, so a cut-off write never leaves half a file.
pub fn write_atomic(p: &Path, data: &[u8]) -> Result<(), String> {
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    let tmp = p.with_extension(format!("{}.sync-tmp", p.extension().and_then(|e| e.to_str()).unwrap_or("")));
    std::fs::write(&tmp, data).map_err(|e| e.to_string())?;
    std::fs::rename(&tmp, p).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        e.to_string()
    })
}

// ---------------------------------------------------------------- content: hashes and merging

fn sha256_hex(data: &[u8]) -> String {
    use sha2::Digest;
    let d = sha2::Sha256::digest(data);
    d.iter().map(|b| format!("{:02x}", b)).collect()
}

fn is_json(rel: &str) -> bool {
    rel.ends_with(".json")
}

/// The hash of what a file says: JSON is compared by its value (the same list written pretty or compact is the same),
/// anything else byte by byte.
pub fn content_hash(rel: &str, data: &[u8]) -> String {
    if is_json(rel) {
        if let Ok(j) = Json::parse(&String::from_utf8_lossy(data)) {
            return sha256_hex(j.dump().as_bytes());
        }
    }
    sha256_hex(data)
}

/// How a file is written on disk: the study collection compact (it is big), other JSON pretty, like the app does.
pub fn render(rel: &str, j: &Json) -> Vec<u8> {
    if rel == "study/collection.json" {
        j.dump().into_bytes()
    } else {
        j.pretty().into_bytes()
    }
}

/// Merges two versions of a file that both changed since `base` (None: never synced, so nothing counts as deleted).
/// `prefer_local` decides a change made on both sides that no item time can decide.
pub fn merge_files(rel: &str, base: Option<&[u8]>, local: &[u8], remote: &[u8], prefer_local: bool) -> Vec<u8> {
    if is_json(rel) {
        let p = |b: &[u8]| Json::parse(&String::from_utf8_lossy(b)).ok();
        if let (Some(l), Some(r)) = (p(local), p(remote)) {
            let b = base.and_then(p);
            let rules = Rules { tuple_rank: if rel == "study/collection.json" { Some(8) } else { None } };
            return render(rel, &merge(b.as_ref(), &l, &r, prefer_local, &rules));
        }
    }
    // text (knowledge.md) or broken JSON: the side that changed, else the newer one
    match base {
        Some(b) if b == local => remote.to_vec(),
        Some(b) if b == remote => local.to_vec(),
        _ if prefer_local => local.to_vec(),
        _ => remote.to_vec(),
    }
}

/// File-specific hints for `merge`.
#[derive(Clone, Debug, Default)]
pub struct Rules {
    /// Rows stored as arrays of numbers (study cards: [id, note, deck, ord, kind, due, ivl, ease, reps, …]) changed on
    /// both sides: the one with the larger value at this place wins (more reviews), else the newer file.
    pub tuple_rank: Option<usize>,
}

/// Three-way merge of JSON values.
pub fn merge(base: Option<&Json>, l: &Json, r: &Json, pl: bool, rules: &Rules) -> Json {
    if l == r {
        return l.clone();
    }
    if let Some(b) = base {
        if l == b {
            return r.clone();
        }
        if r == b {
            return l.clone();
        }
    }
    match (l, r) {
        (Json::Obj(lo), Json::Obj(ro)) => {
            let bo = match base {
                Some(Json::Obj(b)) => Some(b),
                _ => None,
            };
            merge_obj(bo, lo, ro, pl, rules)
        }
        (Json::Arr(la), Json::Arr(ra)) if !is_tuple(la) && !is_tuple(ra) => {
            let ba = match base {
                Some(Json::Arr(b)) if !is_tuple(b) => Some(b.as_slice()),
                _ => None,
            };
            merge_arr(ba, la, ra, pl, rules)
        }
        (Json::Arr(la), Json::Arr(ra)) => pick_tuple(la, ra, pl, rules),
        _ => {
            if pl {
                l.clone()
            } else {
                r.clone()
            }
        }
    }
}

fn get<'a>(o: &'a [(String, Json)], k: &str) -> Option<&'a Json> {
    o.iter().find(|(x, _)| x == k).map(|(_, v)| v)
}

fn merge_obj(base: Option<&Vec<(String, Json)>>, lo: &[(String, Json)], ro: &[(String, Json)], pl: bool, rules: &Rules) -> Json {
    let mut out: Vec<(String, Json)> = Vec::new();
    let bget = |k: &str| base.and_then(|b| get(b, k));
    for (k, lv) in lo {
        match get(ro, k) {
            Some(rv) => out.push((k.clone(), merge(bget(k), lv, rv, pl, rules))),
            // gone on the other side: deleted there, unless this side changed it since
            None => match bget(k) {
                Some(bv) if bv == lv => {}
                _ => out.push((k.clone(), lv.clone())),
            },
        }
    }
    for (k, rv) in ro {
        if get(lo, k).is_some() {
            continue;
        }
        match bget(k) {
            Some(bv) if bv == rv => {}
            _ => out.push((k.clone(), rv.clone())),
        }
    }
    Json::Obj(out)
}

/// Positional rows: a non-empty array of numbers only.
fn is_tuple(a: &[Json]) -> bool {
    !a.is_empty() && a.iter().all(|x| matches!(x, Json::Num(_)))
}

fn pick_tuple(la: &[Json], ra: &[Json], pl: bool, rules: &Rules) -> Json {
    if let Some(i) = rules.tuple_rank {
        let (a, b) = (la.get(i).and_then(|x| x.as_f64()), ra.get(i).and_then(|x| x.as_f64()));
        if let (Some(a), Some(b)) = (a, b) {
            if a > b {
                return Json::Arr(la.to_vec());
            }
            if b > a {
                return Json::Arr(ra.to_vec());
            }
        }
    }
    Json::Arr(if pl { la.to_vec() } else { ra.to_vec() })
}

/// The identity of an item of a list: plain values by themselves, rows by their first value, objects by an id field
/// (`id`, `key`, `series_id`, `seriesId`, `video_id`, `url`, or `meta.id`), anything else by its whole content.
fn item_key(x: &Json) -> String {
    match x {
        Json::Str(_) | Json::Num(_) | Json::Bool(_) | Json::Null => format!("v:{}", x.dump()),
        Json::Arr(a) => match a.first() {
            Some(f @ (Json::Num(_) | Json::Str(_))) => format!("a:{}", f.dump()),
            _ => format!("d:{}", x.dump()),
        },
        Json::Obj(o) => {
            for f in ["id", "key", "series_id", "seriesId", "video_id", "url"] {
                if let Some(v) = get(o, f) {
                    let ok = match v {
                        Json::Str(s) => !s.is_empty(),
                        Json::Num(_) => true,
                        _ => false,
                    };
                    if ok {
                        return format!("o:{}:{}", f, v.dump());
                    }
                }
            }
            if let Some(Json::Obj(m)) = get(o, "meta") {
                if let Some(Json::Str(id)) = get(m, "id") {
                    if !id.is_empty() {
                        return format!("m:{}", id);
                    }
                }
            }
            format!("d:{}", x.dump())
        }
    }
}

/// Keys for a list, or whole-content keys when two items share a key (the list is then merged as a set of values).
fn keys_of(items: &[Json], exact: bool) -> Vec<String> {
    if exact {
        return items.iter().map(|x| format!("d:{}", x.dump())).collect();
    }
    items.iter().map(item_key).collect()
}

fn has_dupes(keys: &[String]) -> bool {
    let mut seen = HashSet::new();
    keys.iter().any(|k| !seen.insert(k.as_str()))
}

/// An item's own time (`updated`, `at`, `mod`, `time`, `modified`), when it has one.
fn item_time(x: &Json) -> Option<f64> {
    if let Json::Obj(o) = x {
        for f in ["updated", "at", "mod", "time", "modified"] {
            if let Some(t) = get(o, f).and_then(|v| v.as_f64()) {
                return Some(t);
            }
        }
    }
    None
}

fn merge_item(b: Option<&Json>, l: &Json, r: &Json, pl: bool, rules: &Rules) -> Json {
    if l != r {
        if let (Some(a), Some(c)) = (item_time(l), item_time(r)) {
            if a != c && b.map(|b| b != l && b != r).unwrap_or(true) {
                return if a > c { l.clone() } else { r.clone() };
            }
        }
    }
    merge(b, l, r, pl, rules)
}

fn merge_arr(base: Option<&[Json]>, la: &[Json], ra: &[Json], pl: bool, rules: &Rules) -> Json {
    let empty: [Json; 0] = [];
    let ba = base.unwrap_or(&empty);
    let mut exact = false;
    let (mut lk, mut rk, mut bk) = (keys_of(la, false), keys_of(ra, false), keys_of(ba, false));
    if has_dupes(&lk) || has_dupes(&rk) || has_dupes(&bk) {
        exact = true;
        lk = keys_of(la, exact);
        rk = keys_of(ra, exact);
        bk = keys_of(ba, exact);
    }
    let bmap: HashMap<&str, &Json> = bk.iter().map(|k| k.as_str()).zip(ba.iter()).collect();
    let rmap: HashMap<&str, &Json> = rk.iter().map(|k| k.as_str()).zip(ra.iter()).collect();
    let lset: HashSet<&str> = lk.iter().map(|k| k.as_str()).collect();
    let mut out: Vec<Json> = Vec::with_capacity(la.len().max(ra.len()));
    for (k, lv) in lk.iter().zip(la.iter()) {
        match rmap.get(k.as_str()) {
            Some(rv) => out.push(merge_item(bmap.get(k.as_str()).copied(), lv, rv, pl, rules)),
            None => match bmap.get(k.as_str()) {
                // deleted on the other side, and not changed here
                Some(bv) if *bv == lv || exact => {}
                _ => out.push(lv.clone()),
            },
        }
    }
    // the other side's new items: those before its first shared item go first (newest-first lists), the rest last
    let mut front: Vec<Json> = Vec::new();
    let mut back: Vec<Json> = Vec::new();
    let mut seen_shared = false;
    for (k, rv) in rk.iter().zip(ra.iter()) {
        if lset.contains(k.as_str()) {
            seen_shared = true;
            continue;
        }
        let keep = match bmap.get(k.as_str()) {
            Some(bv) => !(exact || *bv == rv),
            None => true,
        };
        if keep {
            if seen_shared {
                back.push(rv.clone());
            } else {
                front.push(rv.clone());
            }
        }
    }
    front.extend(out);
    front.extend(back);
    Json::Arr(front)
}

// ---------------------------------------------------------------- Supabase: sign-in

/// A signed-in session of Supabase Auth.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Session {
    pub access: String,
    pub refresh: String,
    pub expires_at: u64,
    pub user_id: String,
    pub email: String,
}

fn auth_req(s: &Server, path: &str) -> Request {
    Request::post(&format!("{}/auth/v1/{}", s.url, path)).header("apikey", &s.key).header("Accept", "application/json").timeout(30)
}

/// The words of a Supabase error answer.
fn why(r: &Response) -> String {
    let j = r.json().unwrap_or(Json::Null);
    for k in ["msg", "error_description", "message", "error", "hint"] {
        let v = j.get(k).str();
        if !v.is_empty() {
            return v;
        }
    }
    let t = r.text();
    if t.trim().is_empty() {
        format!("the server answered {}", r.status)
    } else {
        format!("the server answered {}: {}", r.status, t.chars().take(200).collect::<String>())
    }
}

fn session_of(j: &Json, now: u64) -> Option<Session> {
    let access = j.get("access_token").str();
    if access.is_empty() {
        return None;
    }
    let exp = j.get("expires_at").as_u64().unwrap_or_else(|| now + j.get("expires_in").as_u64().unwrap_or(3600));
    Some(Session { access, refresh: j.get("refresh_token").str(), expires_at: exp, user_id: j.path("user.id").str(), email: j.path("user.email").str() })
}

fn check_login(email: &str, password: &str) -> Result<(), String> {
    if email.trim().is_empty() || password.is_empty() {
        return Err("Type the e-mail and the password.".into());
    }
    if password.chars().count() < 6 {
        return Err("The password needs at least 6 characters.".into());
    }
    Ok(())
}

pub fn sign_in(http: &dyn Http, s: &Server, email: &str, password: &str, now: u64) -> Result<Session, String> {
    check_login(email, password)?;
    let body = Json::obj(vec![("email", email.trim().into()), ("password", password.into())]).dump();
    let r = http.send(&auth_req(s, "token?grant_type=password").json_body(body))?;
    if !r.ok() {
        return Err(why(&r));
    }
    session_of(&r.json()?, now).ok_or_else(|| "The server did not send a session.".to_string())
}

/// A new account. `Ok(None)` when Supabase asks the person to confirm the e-mail first.
pub fn sign_up(http: &dyn Http, s: &Server, email: &str, password: &str, now: u64) -> Result<Option<Session>, String> {
    check_login(email, password)?;
    let body = Json::obj(vec![("email", email.trim().into()), ("password", password.into())]).dump();
    let r = http.send(&auth_req(s, "signup").json_body(body))?;
    if !r.ok() {
        return Err(why(&r));
    }
    Ok(session_of(&r.json()?, now))
}

pub fn refresh(http: &dyn Http, s: &Server, refresh_token: &str, now: u64) -> Result<Session, String> {
    let body = Json::obj(vec![("refresh_token", refresh_token.into())]).dump();
    let r = http.send(&auth_req(s, "token?grant_type=refresh_token").json_body(body))?;
    if r.status == 400 || r.status == 401 || r.status == 403 {
        return Err(EXPIRED.to_string());
    }
    if !r.ok() {
        return Err(why(&r));
    }
    session_of(&r.json()?, now).ok_or_else(|| "The server did not send a session.".to_string())
}

/// Ends the session on the server too (best effort).
pub fn sign_out(http: &dyn Http, s: &Server, access: &str) {
    let _ = http.send(&auth_req(s, "logout").header("Authorization", &format!("Bearer {}", access)).json_body("{}".into()));
}

pub const EXPIRED: &str = crate::translate::chat::EXPIRED;

/// The session as the translator "Claude in the chat" keeps it (translate::chat).
pub fn cred_of(s: &Server, x: &Session) -> crate::translate::chat::Cred {
    crate::translate::chat::Cred { url: s.url.clone(), key: s.key.clone(), access: x.access.clone(), refresh: x.refresh.clone(), expires_at: x.expires_at, user_id: x.user_id.clone() }
}
pub const NO_TABLE: &str = "The server has no sync table yet. Run the SQL from the guide in Supabase (SQL Editor).";

// ---------------------------------------------------------------- Supabase: data

struct Api<'a> {
    http: &'a dyn Http,
    s: &'a Server,
    token: String,
    uid: String,
}

/// One row of `rh_sync`.
#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    pub rev: i64,
    pub blob: String,
    pub at: u64,
}

impl Api<'_> {
    fn req(&self, method: &'static str, url: String) -> Request {
        let mut r = match method {
            "GET" => Request::get(&url),
            _ => Request::post(&url),
        };
        r.method = method;
        r.header("apikey", &self.s.key).header("Authorization", &format!("Bearer {}", self.token)).timeout(120)
    }

    fn fail(&self, r: &Response) -> String {
        if r.status == 401 {
            return EXPIRED.to_string();
        }
        let w = why(r);
        if w.contains("rh_sync") && (w.contains("does not exist") || w.contains("schema cache") || w.contains("Could not find")) || r.status == 404 && w.contains("relation") {
            return NO_TABLE.to_string();
        }
        w
    }

    fn rows(&self) -> Result<HashMap<String, Row>, String> {
        let r = self.http.send(&self.req("GET", format!("{}/rest/v1/{}?select=path,rev,blob,changed_at", self.s.url, TABLE)).header("Accept", "application/json"))?;
        if !r.ok() {
            return Err(self.fail(&r));
        }
        let j = r.json()?;
        let mut out = HashMap::new();
        for x in j.items() {
            out.insert(x.get("path").str(), Row { rev: x.get("rev").as_i64().unwrap_or(0), blob: x.get("blob").str(), at: x.get("changed_at").as_u64().unwrap_or(0) });
        }
        Ok(out)
    }

    fn row(&self, path: &str) -> Result<Option<Row>, String> {
        let url = format!("{}/rest/v1/{}?select=path,rev,blob,changed_at&path=eq.{}", self.s.url, TABLE, crate::util::url_encode(path));
        let r = self.http.send(&self.req("GET", url).header("Accept", "application/json"))?;
        if !r.ok() {
            return Err(self.fail(&r));
        }
        let j = r.json()?;
        Ok(j.items().first().map(|x| Row { rev: x.get("rev").as_i64().unwrap_or(0), blob: x.get("blob").str(), at: x.get("changed_at").as_u64().unwrap_or(0) }))
    }

    /// Writes the row when its rev on the server is still `base` (0: no row yet). The new rev, or None when another
    /// device wrote first.
    fn commit(&self, path: &str, blob: &str, size: usize, at: u64, device: &str, base: i64) -> Result<Option<i64>, String> {
        let body = Json::obj(vec![
            ("p_path", path.into()),
            ("p_blob", blob.into()),
            ("p_size", (size as f64).into()),
            ("p_changed_at", (at as f64).into()),
            ("p_device", device.into()),
            ("p_base", (base as f64).into()),
        ])
        .dump();
        let r = self.http.send(&self.req("POST", format!("{}/rest/v1/rpc/rh_sync_commit", self.s.url)).header("Accept", "application/json").json_body(body))?;
        if !r.ok() {
            return Err(self.fail(&r));
        }
        let rev = r.json().ok().and_then(|j| j.as_i64()).unwrap_or(-1);
        Ok(if rev > 0 { Some(rev) } else { None })
    }

    fn object_url(&self, name: &str) -> String {
        format!("{}/storage/v1/object/{}/{}", self.s.url, BUCKET, name)
    }

    fn put(&self, name: &str, data: Vec<u8>, kind: &str) -> Result<(), String> {
        let mut req = self.req("POST", self.object_url(name)).header("x-upsert", "true").header("cache-control", "no-cache");
        req.body = Some((kind.to_string(), data));
        let r = self.http.send(&req.timeout(600))?;
        if !r.ok() {
            return Err(format!("upload failed: {}", self.fail(&r)));
        }
        Ok(())
    }

    fn fetch(&self, name: &str) -> Result<Vec<u8>, String> {
        let r = self.http.send(&self.req("GET", format!("{}/storage/v1/object/authenticated/{}/{}", self.s.url, BUCKET, name)).timeout(600))?;
        if !r.ok() {
            return Err(format!("download failed: {}", self.fail(&r)));
        }
        Ok(r.body)
    }

    fn delete(&self, name: &str) {
        let _ = self.http.send(&self.req("DELETE", self.object_url(name)));
    }

    /// Names (after the prefix) and sizes of the objects under `<uid>/<folder>/`.
    fn list(&self, folder: &str) -> Result<Vec<(String, u64)>, String> {
        let mut out = Vec::new();
        let mut offset = 0usize;
        loop {
            let body = Json::obj(vec![
                ("prefix", format!("{}/{}", self.uid, folder).into()),
                ("limit", 1000.0.into()),
                ("offset", (offset as f64).into()),
                ("sortBy", Json::obj(vec![("column", "name".into()), ("order", "asc".into())])),
            ])
            .dump();
            let r = self.http.send(&self.req("POST", format!("{}/storage/v1/object/list/{}", self.s.url, BUCKET)).json_body(body))?;
            if !r.ok() {
                return Err(self.fail(&r));
            }
            let j = r.json()?;
            let n = j.items().len();
            for x in j.items() {
                let name = x.get("name").str();
                // folders come back without an id
                if !name.is_empty() && !x.get("id").is_null() {
                    out.push((name, x.path("metadata.size").as_u64().unwrap_or(0)));
                }
            }
            if n < 1000 {
                break;
            }
            offset += n;
        }
        Ok(out)
    }
}

fn hex(s: &str) -> String {
    s.bytes().map(|b| format!("{:02x}", b)).collect()
}

fn unhex(s: &str) -> Option<String> {
    if !s.len().is_multiple_of(2) {
        return None;
    }
    let bytes: Option<Vec<u8>> = (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok()).collect();
    String::from_utf8(bytes?).ok()
}

/// A media file name that is safe to keep (no folders, nothing hidden).
fn media_name_ok(n: &str) -> bool {
    !n.is_empty() && !n.starts_with('.') && !n.contains(['/', '\\', ':', '\0']) && n != ".."
}

// ---------------------------------------------------------------- one run

/// A synced file as read on the device when the run started.
#[derive(Clone, Debug)]
pub struct Local {
    pub rel: String,
    pub data: Option<Vec<u8>>,
    /// Unix time the file was last written.
    pub mtime: u64,
}

/// The account's own document with the list of profiles (names and pictures; which one is in use stays on each device).
/// A `rel` that starts with "@" belongs to the account, not to a profile.
pub const PROFILES_DOC: &str = "@profiles.json";

/// Where a profile's things are on the server: the main profile at the top (where they were before profiles went with
/// the account), every other one under "p/<id>/".
pub fn remote_prefix(profile: &str) -> String {
    if profile == crate::profiles::MAIN || profile.is_empty() {
        String::new()
    } else {
        format!("p/{}/", profile)
    }
}

/// The row of a file on the server: the account's own documents under "a/", a profile's under its prefix.
pub fn remote_path(prefix: &str, rel: &str) -> String {
    match rel.strip_prefix('@') {
        Some(r) => format!("a/{}", r),
        None => format!("{}{}", prefix, rel),
    }
}

/// Everything a run needs, collected on the app's thread.
pub struct Job {
    /// The data folder (the profiles' photos are kept in their folders, `profiles::home_of`).
    pub data: PathBuf,
    /// `remote_prefix` of the profile in use.
    pub prefix: String,
    pub server: Server,
    pub session: Session,
    pub device: String,
    pub files: Vec<Local>,
    pub ledger: Ledger,
    /// The content of each file as last synced (the base of a three-way merge).
    pub bases: HashMap<String, Vec<u8>>,
    pub media: bool,
    /// The profile's media folder and the files in it (name, size).
    pub media_dir: PathBuf,
    pub media_local: Vec<(String, u64)>,
    pub now: u64,
}

/// What to do with one file after a run.
#[derive(Clone, Debug, PartialEq)]
pub struct Done {
    pub rel: String,
    /// The hash of the device's file when the run read it (the result is only written if it is still the same).
    pub read_hash: Option<String>,
    /// New content for the device's file (None: the file stays as it is).
    pub write: Option<Vec<u8>>,
    /// The new last-synced state: rev, hash and content.
    pub rev: i64,
    pub hash: String,
    pub base: Vec<u8>,
}

#[derive(Clone, Debug, Default)]
pub struct Outcome {
    pub session: Session,
    pub files: Vec<Done>,
    pub sent: usize,
    pub received: usize,
    pub media_sent: usize,
    pub media_received: usize,
    /// Errors of single files (the others went through).
    pub errors: Vec<String>,
}

fn gz_name(uid: &str, data: &[u8]) -> String {
    format!("{}/d/{}.gz", uid, sha256_hex(data))
}

/// Runs a sync: refreshes the session when needed, then for each file sends what changed here, fetches what changed
/// elsewhere and merges what changed on both sides; then the study media.
pub fn run(http: &dyn Http, job: &Job) -> Result<Outcome, String> {
    let mut session = job.session.clone();
    if session.access.is_empty() || session.expires_at <= job.now + 120 {
        // through the lock shared with the translator "Claude in the chat" (it may have renewed it already)
        let c = crate::translate::chat::renew(http, &cred_of(&job.server, &session), job.now)?;
        session = Session { access: c.access, refresh: c.refresh, expires_at: c.expires_at, user_id: c.user_id, email: session.email.clone() };
        if session.user_id.is_empty() {
            session.user_id = job.session.user_id.clone();
        }
    }
    let api = Api { http, s: &job.server, token: session.access.clone(), uid: session.user_id.clone() };
    let mut rows = api.rows()?;
    let mut out = Outcome { session: session.clone(), ..Default::default() };
    for f in &job.files {
        match sync_file(&api, job, f, rows.remove(&remote_path(&job.prefix, &f.rel))) {
            Ok(Some((d, sent, got))) => {
                out.sent += sent as usize;
                out.received += got as usize;
                out.files.push(d);
            }
            Ok(None) => {}
            Err(e) if e == EXPIRED || e == NO_TABLE => return Err(e),
            Err(e) => out.errors.push(format!("{}: {}", f.rel, e)),
        }
    }
    if job.media {
        if let Err(e) = sync_media(&api, job, &mut out) {
            out.errors.push(format!("media: {}", e));
        }
    }
    if let Err(e) = sync_photos(&api, job, &out) {
        out.errors.push(format!("profile pictures: {}", e));
    }
    Ok(out)
}

/// The photos of the profiles (id, file name) a list of profiles names.
pub fn photos_of(doc: &[u8]) -> Vec<(String, String)> {
    let j = Json::parse(&String::from_utf8_lossy(doc)).unwrap_or(Json::Null);
    j.get("profiles")
        .items()
        .iter()
        .map(crate::profiles::Profile::from_json)
        .filter(|p| crate::profiles::valid_id(&p.id))
        .filter_map(|p| p.photo_name().map(|n| (p.id.clone(), n.to_string())))
        .collect()
}

/// The profiles' own photos: sent when only this device has one, fetched when only the server has it.
fn sync_photos(api: &Api, job: &Job, out: &Outcome) -> Result<(), String> {
    let doc = out
        .files
        .iter()
        .find(|d| d.rel == PROFILES_DOC)
        .map(|d| d.base.clone())
        .or_else(|| job.files.iter().find(|f| f.rel == PROFILES_DOC).and_then(|f| f.data.clone()))
        .unwrap_or_default();
    let photos = photos_of(&doc);
    if photos.is_empty() {
        return Ok(());
    }
    let remote: HashSet<String> = api.list("a")?.into_iter().map(|(n, _)| n).collect();
    for (id, name) in photos {
        let leaf = format!("{}-{}", id, name);
        let local = crate::profiles::home_of(&job.data, &id).join(&name);
        let object = format!("{}/a/{}", api.uid, leaf);
        if local.is_file() {
            if !remote.contains(&leaf) {
                let data = std::fs::read(&local).map_err(|e| e.to_string())?;
                api.put(&object, data, "image/png")?;
            }
        } else if remote.contains(&leaf) {
            write_atomic(&local, &api.fetch(&object)?)?;
        }
    }
    Ok(())
}

/// One file. Returns what to keep (None: nothing to do) and whether it was sent / received.
fn sync_file(api: &Api, job: &Job, f: &Local, mut remote: Option<Row>) -> Result<Option<(Done, bool, bool)>, String> {
    let rel = f.rel.as_str();
    let seen = job.ledger.files.get(rel).cloned();
    let local_hash = f.data.as_ref().map(|d| content_hash(rel, d));
    let base = job.bases.get(rel).map(|b| b.as_slice());
    for _attempt in 0..4 {
        let local_changed = match (&local_hash, &seen) {
            (Some(h), Some((_, sh))) => h != sh,
            (Some(_), None) => true,
            (None, _) => false,
        };
        let remote_changed = match (&remote, &seen) {
            (Some(r), Some((rev, _))) => r.rev != *rev,
            (Some(_), None) => true,
            (None, Some(_)) => false,
            (None, None) => false,
        };
        // the server lost the row (a reset): this device sends its copy again
        let local_changed = local_changed || (remote.is_none() && seen.is_some() && f.data.is_some());
        let base_rev = remote.as_ref().map(|r| r.rev).unwrap_or(0);
        let (content, received) = match (local_changed, remote_changed) {
            (false, false) => return Ok(None),
            (false, true) => {
                let r = remote.as_ref().expect("remote changed");
                let data = crate::gzip::gunzip(&api.fetch(&r.blob)?)?;
                let hash = content_hash(rel, &data);
                let write = if local_hash.as_deref() == Some(hash.as_str()) { None } else { Some(data.clone()) };
                return Ok(Some((Done { rel: rel.to_string(), read_hash: local_hash.clone(), write, rev: r.rev, hash, base: data }, false, true)));
            }
            (true, false) => (f.data.clone().unwrap_or_default(), false),
            (true, true) => {
                let r = remote.as_ref().expect("remote changed");
                let theirs = crate::gzip::gunzip(&api.fetch(&r.blob)?)?;
                let mine = f.data.clone().unwrap_or_default();
                (merge_files(rel, base, &mine, &theirs, f.mtime >= r.at), true)
            }
        };
        let gz = crate::gzip::gzip(&content);
        let name = gz_name(&api.uid, &gz);
        api.put(&name, gz, "application/gzip")?;
        match api.commit(&remote_path(&job.prefix, rel), &name, content.len(), f.mtime.max(1), &job.device, base_rev)? {
            Some(rev) => {
                if let Some(old) = remote.as_ref().map(|r| r.blob.clone()).filter(|b| b != &name) {
                    api.delete(&old);
                }
                let hash = content_hash(rel, &content);
                let write = if local_hash.as_deref() == Some(hash.as_str()) { None } else { Some(content.clone()) };
                return Ok(Some((Done { rel: rel.to_string(), read_hash: local_hash.clone(), write, rev, hash, base: content }, true, received)));
            }
            None => {
                // another device wrote first: merge with what it wrote, and try again
                if !remote.as_ref().map(|r| r.blob == name).unwrap_or(false) {
                    api.delete(&name);
                }
                remote = api.row(&remote_path(&job.prefix, rel))?;
            }
        }
    }
    Err("other devices kept changing it; trying again later".into())
}

fn sync_media(api: &Api, job: &Job, out: &mut Outcome) -> Result<(), String> {
    let folder = format!("{}m", job.prefix);
    let remote: HashMap<String, u64> = api.list(&folder)?.into_iter().filter_map(|(n, s)| unhex(&n).filter(|n| media_name_ok(n)).map(|n| (n, s))).collect();
    let local: HashSet<&str> = job.media_local.iter().map(|(n, _)| n.as_str()).collect();
    let mut budget = MEDIA_PER_RUN;
    for (name, size) in &job.media_local {
        if budget == 0 {
            break;
        }
        if remote.contains_key(name) || *size > MAX_MEDIA || !media_name_ok(name) {
            continue;
        }
        let Ok(data) = std::fs::read(job.media_dir.join(name)) else { continue };
        api.put(&format!("{}/{}/{}", api.uid, folder, hex(name)), data, "application/octet-stream")?;
        out.media_sent += 1;
        budget -= 1;
    }
    let mut names: Vec<&String> = remote.keys().filter(|n| !local.contains(n.as_str())).collect();
    names.sort();
    for name in names {
        if budget == 0 {
            break;
        }
        let data = api.fetch(&format!("{}/{}/{}", api.uid, folder, hex(name)))?;
        write_atomic(&job.media_dir.join(name), &data)?;
        out.media_received += 1;
        budget -= 1;
    }
    Ok(())
}

/// The device's name on the server (shown nowhere yet; helps reading the table).
pub fn device_name() -> String {
    let os = if cfg!(target_os = "windows") {
        "Windows"
    } else if cfg!(target_os = "android") {
        "Android"
    } else if cfg!(target_os = "ios") {
        "iPhone"
    } else if cfg!(target_os = "macos") {
        "Mac"
    } else {
        "Linux"
    };
    os.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::fake::Fake;

    fn j(s: &str) -> Json {
        Json::parse(s).unwrap()
    }

    fn m(b: Option<&str>, l: &str, r: &str, pl: bool) -> Json {
        let b = b.map(j);
        merge(b.as_ref(), &j(l), &j(r), pl, &Rules::default())
    }

    #[test]
    fn sets_keep_both_sides_additions_and_deletions() {
        // watched.json: one device watched 3, the other unmarked 1
        let out = m(Some(r#"["a:1","a:2"]"#), r#"["a:1","a:2","a:3"]"#, r#"["a:2"]"#, true);
        assert_eq!(out, j(r#"["a:2","a:3"]"#));
        // first link of a second device: no base, nothing is deleted
        let out = m(None, r#"["x"]"#, r#"["y"]"#, true);
        assert_eq!(out, j(r#"["y","x"]"#));
    }

    #[test]
    fn lists_of_items_merge_by_id_and_newer_time_wins() {
        let base = r#"[{"meta":{"id":"tt1"},"position":10,"updated":100}]"#;
        let l = r#"[{"meta":{"id":"tt1"},"position":50,"updated":300},{"meta":{"id":"tt2"},"position":1,"updated":250}]"#;
        let r = r#"[{"meta":{"id":"tt3"},"position":5,"updated":400},{"meta":{"id":"tt1"},"position":20,"updated":200}]"#;
        let out = m(Some(base), l, r, false);
        let ids: Vec<String> = out.items().iter().map(|x| x.path("meta.id").str()).collect();
        assert_eq!(ids, vec!["tt3", "tt1", "tt2"], "the other side's newest goes first");
        assert_eq!(out.at(1).get("position").as_f64(), Some(50.0), "the newer update wins even when the remote side is preferred");
    }

    #[test]
    fn objects_merge_key_by_key() {
        // manga.json progress: chapters read on both devices are all kept; the page of the newer side wins
        let base = r#"{"progress":{"s1":{"read":["c1"],"chapter":"c1","page":3}}}"#;
        let l = r#"{"progress":{"s1":{"read":["c1","c2"],"chapter":"c2","page":5}}}"#;
        let r = r#"{"progress":{"s1":{"read":["c1","c9"],"chapter":"c9","page":1},"s2":{"read":["x"],"chapter":"x","page":0}}}"#;
        let out = m(Some(base), l, r, true);
        let p = out.get("progress").get("s1");
        let mut read = p.get("read").strings();
        read.sort();
        assert_eq!(read, vec!["c1", "c2", "c9"]);
        assert_eq!(p.get("chapter").str(), "c2");
        assert!(!out.get("progress").get("s2").is_null(), "a series added elsewhere arrives");
        // a key deleted on one side, untouched on the other, goes
        let out = m(Some(r#"{"a":1,"b":2}"#), r#"{"a":1,"b":2}"#, r#"{"a":1}"#, true);
        assert_eq!(out, j(r#"{"a":1}"#));
    }

    #[test]
    fn study_cards_keep_the_side_with_more_reviews() {
        let rules = Rules { tuple_rank: Some(8) };
        let base = j(r#"{"cards":[[1,1,1,0,2,10,1,2500,1,0],[2,2,1,0,0,0,0,2500,0,0]]}"#);
        let l = j(r#"{"cards":[[1,1,1,0,2,12,3,2500,2,0],[2,2,1,0,0,0,0,2500,0,0]]}"#);
        let r = j(r#"{"cards":[[1,1,1,0,2,20,9,2600,4,0],[2,2,1,0,2,5,1,2500,1,0],[3,3,1,0,0,0,0,2500,0,0]]}"#);
        let out = merge(Some(&base), &l, &r, true, &rules);
        let cards = out.get("cards").items();
        assert_eq!(cards.len(), 3);
        assert_eq!(cards[0].at(8).as_f64(), Some(4.0), "card 1: 4 reviews beat 2");
        assert_eq!(cards[1].at(8).as_f64(), Some(1.0), "card 2: only the remote side reviewed it");
        assert_eq!(cards[2].at(0).as_f64(), Some(3.0));
    }

    #[test]
    fn duplicate_keys_fall_back_to_exact_values() {
        let out = m(Some(r#"[{"id":1,"v":"a"},{"id":1,"v":"b"}]"#), r#"[{"id":1,"v":"a"},{"id":1,"v":"b"},{"id":1,"v":"c"}]"#, r#"[{"id":1,"v":"b"}]"#, true);
        assert_eq!(out, j(r#"[{"id":1,"v":"b"},{"id":1,"v":"c"}]"#));
    }

    #[test]
    fn text_files_take_the_changed_side() {
        assert_eq!(merge_files("study/knowledge.md", Some(b"a"), b"a", b"b", true), b"b".to_vec());
        assert_eq!(merge_files("study/knowledge.md", Some(b"a"), b"c", b"b", true), b"c".to_vec());
        assert_eq!(merge_files("study/knowledge.md", Some(b"a"), b"c", b"b", false), b"b".to_vec());
    }

    #[test]
    fn json_hash_ignores_layout() {
        assert_eq!(content_hash("a.json", b"[1, 2]"), content_hash("a.json", b"[\n  1,\n  2\n]"));
        assert_ne!(content_hash("a.md", b"x "), content_hash("a.md", b"x"));
    }

    #[test]
    fn server_input_is_tidied() {
        let s = Server::from_input("abcd.supabase.co/rest/v1/", " sb_publishable_0123456789abcdef ").unwrap();
        assert_eq!(s.url, "https://abcd.supabase.co");
        assert_eq!(s.key, "sb_publishable_0123456789abcdef");
        assert!(Server::from_input("nope", "sb_publishable_0123456789abcdef").is_err());
        assert!(Server::from_input("https://abcd.supabase.co", "short").is_err());
    }

    #[test]
    fn media_names_round_trip() {
        assert_eq!(unhex(&hex("clip 漢字.mp3")).as_deref(), Some("clip 漢字.mp3"));
        assert!(!media_name_ok("../x"));
        assert!(!media_name_ok("a/b"));
    }

    fn server() -> Server {
        Server { url: "https://p.supabase.co".into(), key: "sb_publishable_test_key_0000".into() }
    }

    fn session() -> Session {
        Session { access: "tok".into(), refresh: "ref".into(), expires_at: 10_000, user_id: "u1".into(), email: "a@b.c".into() }
    }

    fn job(files: Vec<Local>, ledger: Ledger, bases: HashMap<String, Vec<u8>>) -> Job {
        Job { data: PathBuf::new(), prefix: String::new(), server: server(), session: session(), device: "Linux".into(), files, ledger, bases, media: false, media_dir: PathBuf::new(), media_local: vec![], now: 1000 }
    }

    #[test]
    fn sign_in_reads_the_session() {
        let http = Fake::new().route(
            "POST https://p.supabase.co/auth/v1/token?grant_type=password",
            200,
            r#"{"access_token":"A","refresh_token":"R","expires_in":3600,"user":{"id":"u9","email":"x@y.z"}}"#,
        );
        let s = sign_in(&http, &server(), "x@y.z", "secret1", 50).unwrap();
        assert_eq!((s.access.as_str(), s.refresh.as_str(), s.expires_at, s.user_id.as_str()), ("A", "R", 3650, "u9"));
        let req = &http.requests()[0];
        assert!(req.headers.iter().any(|(k, v)| k == "apikey" && v == "sb_publishable_test_key_0000"));
        let bad = Fake::new().route("POST https://p.supabase.co/auth/v1/token", 400, r#"{"error_code":"invalid_credentials","msg":"Invalid login credentials"}"#);
        assert_eq!(sign_in(&bad, &server(), "x@y.z", "secret1", 0).unwrap_err(), "Invalid login credentials");
        assert!(sign_in(&bad, &server(), "x@y.z", "123", 0).is_err());
    }

    #[test]
    fn a_new_file_is_sent_and_a_remote_one_received() {
        let gz = crate::gzip::gzip(br#"["tt1:1:1"]"#);
        let http = Fake::new()
            .route("GET https://p.supabase.co/rest/v1/rh_sync", 200, r#"[{"path":"watched.json","rev":4,"blob":"u1/d/w.gz","changed_at":5}]"#)
            .route("GET https://p.supabase.co/storage/v1/object/authenticated/rh-sync/u1/d/w.gz", 200, "")
            .route("POST https://p.supabase.co/storage/v1/object/rh-sync/u1/d/", 200, "{}")
            .route("POST https://p.supabase.co/rest/v1/rpc/rh_sync_commit", 200, "1");
        // the fake serves text bodies: put the gzip bytes in by hand
        let http = FakeBin { inner: http, bin: vec![("u1/d/w.gz".into(), gz)] };
        let files = vec![
            Local { rel: "watched.json".into(), data: None, mtime: 0 },
            Local { rel: "library.json".into(), data: Some(br#"[{"id":"tt9"}]"#.to_vec()), mtime: 10 },
        ];
        let out = run(&http, &job(files, Ledger::default(), HashMap::new())).unwrap();
        assert_eq!((out.sent, out.received), (1, 1));
        let w = out.files.iter().find(|d| d.rel == "watched.json").unwrap();
        assert_eq!(w.write.as_deref(), Some(&br#"["tt1:1:1"]"#[..]));
        assert_eq!(w.rev, 4);
        let l = out.files.iter().find(|d| d.rel == "library.json").unwrap();
        assert_eq!((l.write.clone(), l.rev), (None, 1));
        let commit = http.inner.requests().into_iter().find(|r| r.url.ends_with("rh_sync_commit")).unwrap();
        let body = Json::parse(&String::from_utf8_lossy(&commit.body.unwrap().1)).unwrap();
        assert_eq!(body.get("p_base").as_i64(), Some(0));
        assert_eq!(body.get("p_path").str(), "library.json");
    }

    #[test]
    fn a_lost_race_merges_and_tries_again() {
        let theirs = crate::gzip::gzip(br#"["b"]"#);
        let http = Fake::new()
            .route("GET https://p.supabase.co/rest/v1/rh_sync?select=path,rev,blob,changed_at&path=eq.", 200, r#"[{"path":"watched.json","rev":3,"blob":"u1/d/t.gz","changed_at":5}]"#)
            .route("GET https://p.supabase.co/rest/v1/rh_sync", 200, r#"[{"path":"watched.json","rev":2,"blob":"u1/d/base.gz","changed_at":5}]"#)
            .route("POST https://p.supabase.co/storage/v1/object/rh-sync/u1/d/", 200, "{}")
            .route("DELETE https://p.supabase.co/storage/v1/object/rh-sync/", 200, "{}")
            .route("POST https://p.supabase.co/rest/v1/rpc/rh_sync_commit", 200, "-1")
            .route("POST https://p.supabase.co/rest/v1/rpc/rh_sync_commit", 200, "4");
        let http = FakeBin { inner: http, bin: vec![("u1/d/t.gz".into(), theirs)] };
        let mut ledger = Ledger::default();
        ledger.files.insert("watched.json".into(), (2, content_hash("watched.json", b"[]")));
        let mut bases = HashMap::new();
        bases.insert("watched.json".to_string(), b"[]".to_vec());
        let files = vec![Local { rel: "watched.json".into(), data: Some(br#"["a"]"#.to_vec()), mtime: 9 }];
        let out = run(&http, &job(files, ledger, bases)).unwrap();
        let d = &out.files[0];
        assert_eq!(d.rev, 4);
        let v = Json::parse(&String::from_utf8_lossy(d.write.as_ref().unwrap())).unwrap();
        let mut got = v.strings();
        got.sort();
        assert_eq!(got, vec!["a", "b"]);
    }

    /// A profile other than the main one keeps its things under "p/<id>/"; the list of profiles under "a/".
    #[test]
    fn profiles_have_their_own_place_on_the_account() {
        assert_eq!(remote_prefix("main"), "");
        assert_eq!(remote_path(&remote_prefix("pabc"), "study/learn.json"), "p/pabc/study/learn.json");
        assert_eq!(remote_path(&remote_prefix("pabc"), PROFILES_DOC), "a/profiles.json");
        let http = Fake::new()
            .route("GET https://p.supabase.co/rest/v1/rh_sync", 200, r#"[{"path":"library.json","rev":7,"blob":"u1/d/main.gz","changed_at":5}]"#)
            .route("POST https://p.supabase.co/storage/v1/object/rh-sync/u1/d/", 200, "{}")
            .route("POST https://p.supabase.co/rest/v1/rpc/rh_sync_commit", 200, "1")
            .route("POST https://p.supabase.co/rest/v1/rpc/rh_sync_commit", 200, "1");
        let files = vec![
            Local { rel: "library.json".into(), data: Some(br#"[{"id":"tt9"}]"#.to_vec()), mtime: 10 },
            Local { rel: PROFILES_DOC.into(), data: Some(br#"{"profiles":[{"id":"main","name":"HP"},{"id":"pabc","name":"Ana"}]}"#.to_vec()), mtime: 10 },
        ];
        let mut j = job(files, Ledger::default(), HashMap::new());
        j.prefix = remote_prefix("pabc");
        let out = run(&http, &j).unwrap();
        // the main profile's library.json on the server is not this profile's: nothing was fetched
        assert_eq!((out.sent, out.received), (2, 0));
        let paths: Vec<String> = http
            .requests()
            .into_iter()
            .filter(|r| r.url.ends_with("rh_sync_commit"))
            .map(|r| Json::parse(&String::from_utf8_lossy(&r.body.unwrap().1)).unwrap().get("p_path").str())
            .collect();
        assert_eq!(paths, vec!["p/pabc/library.json", "a/profiles.json"]);
        assert_eq!(photos_of(br#"{"profiles":[{"id":"pabc","avatar":"file:avatar-1.png"},{"id":"main","avatar":"preset:2"},{"id":"../x","avatar":"file:avatar-2.png"}]}"#), vec![("pabc".to_string(), "avatar-1.png".to_string())]);
    }

    /// Accounts kept per profile before become the app's one account: the main profile's, keeping what it synced.
    #[test]
    fn old_per_profile_accounts_become_one() {
        let d = std::env::temp_dir().join(format!("rh_sync_acc_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        let acc = |u: &str| Account { email: format!("{}@x.y", u), user_id: u.into(), refresh: "r".into(), ..Default::default() };
        for (p, u) in [("main", "u1"), ("pabc", "u2")] {
            let dir = Account::dir(&d, p);
            write_atomic(&dir.join("account.json"), Json::obj(vec![("email", acc(u).email.as_str().into()), ("user_id", u.into()), ("refresh", "r".into())]).pretty().as_bytes()).unwrap();
            let mut l = Ledger::default();
            l.files.insert("library.json".into(), (3, "h".into()));
            l.save(&dir).unwrap();
        }
        let a = Account::load(&d).unwrap();
        assert_eq!(a.user_id, "u1");
        assert!(Account::path(&d).is_file());
        assert!(!Account::dir(&d, "main").join("account.json").exists());
        assert_eq!(Ledger::load_for(&Account::dir(&d, "main"), "u1").files.len(), 1);
        assert!(Ledger::load_for(&Account::dir(&d, "pabc"), "u1").files.is_empty());
        Account::remove(&d);
        assert!(Account::load(&d).is_none());
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn missing_table_is_explained() {
        let http = Fake::new().route("GET https://p.supabase.co/rest/v1/rh_sync", 404, r#"{"code":"PGRST205","message":"Could not find the table 'public.rh_sync' in the schema cache"}"#);
        assert_eq!(run(&http, &job(vec![], Ledger::default(), HashMap::new())).unwrap_err(), NO_TABLE);
    }

    /// The text fake with some binary answers (gzip) for storage downloads.
    struct FakeBin {
        inner: Fake,
        bin: Vec<(String, Vec<u8>)>,
    }

    impl Http for FakeBin {
        fn send(&self, req: &Request) -> Result<Response, String> {
            if req.method == "GET" {
                for (name, data) in &self.bin {
                    if req.url.ends_with(&format!("/authenticated/rh-sync/{}", name)) {
                        self.inner.log.lock().unwrap().push(req.clone());
                        return Ok(Response { status: 200, body: data.clone(), location: String::new() });
                    }
                }
            }
            self.inner.send(req)
        }
    }
}
