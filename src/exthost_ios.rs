//! iPhone: Mihon/Tachiyomi extensions run inside the app, the way Tachimanga does it. An iPhone has no Android
//! runtime and forbids JIT, so the app carries a Java VM that only interprets (Eclipse OpenJ9) and the Oneechan
//! extension host (MPL-2.0, github.com/leros1337/oneechan-runtime) on top of it; both are linked into the app by
//! `.github/workflows/ios-jvm.yml` + `ios.yml`. The host speaks JSON-RPC over JNI (qt/src/ios/extjvm.mm); its HTTP
//! goes through the app's NSURLSession.
//!
//! This module turns that JSON-RPC into the small HTTP protocol of the Android host (docs/android-extensions.md:
//! POST /api and GET /image on 127.0.0.1), so `exthost.rs` and the whole Images mode work on the iPhone unchanged.
//! The translation is plain Rust and tested on any computer with a fake host (`tests` below).
use crate::json::Json;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicI64, AtomicU16, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

/// Hands one request (native id, UTF-8 JSON) to the host. Set once at start: JNI on the iPhone, a fake in tests.
pub type Transport = Box<dyn Fn(i64, &[u8]) + Send + Sync>;

static TRANSPORT: OnceLock<Transport> = OnceLock::new();
static NEXT: AtomicI64 = AtomicI64::new(1);
static PORT: AtomicU16 = AtomicU16::new(0);

fn pending() -> &'static Mutex<HashMap<i64, Sender<Vec<u8>>>> {
    static P: OnceLock<Mutex<HashMap<i64, Sender<Vec<u8>>>>> = OnceLock::new();
    P.get_or_init(|| Mutex::new(HashMap::new()))
}

/// The last word of each extension install job (`ext.progress` DONE or FAILED), by job id.
fn jobs() -> &'static (Mutex<HashMap<String, Json>>, Condvar) {
    static J: OnceLock<(Mutex<HashMap<String, Json>>, Condvar)> = OnceLock::new();
    J.get_or_init(|| (Mutex::new(HashMap::new()), Condvar::new()))
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

/// The host's answer to request `id` (called by the JNI shim on a Java thread).
pub fn on_reply(id: i64, response: &[u8]) {
    if let Some(tx) = lock(pending()).remove(&id) {
        let _ = tx.send(response.to_vec());
    }
}

/// An event of the host (`ext.progress`, `host.toast`, ...).
pub fn on_event(event: &[u8]) {
    let Ok(j) = Json::parse(&String::from_utf8_lossy(event)) else { return };
    let data = j.get("data");
    match j.get("event").str().as_str() {
        "ext.progress" => {
            let phase = data.get("phase").str();
            if phase == "DONE" || phase == "FAILED" {
                let (m, cv) = jobs();
                lock(m).insert(data.get("jobId").str(), data.clone());
                cv.notify_all();
            }
        }
        "host.toast" => crate::debug::log("extensions", &format!("extension says: {}", data.get("text").str())),
        "net.challenge" | "challenge.required" => crate::debug::log("extensions", "a website asked for a Cloudflare check (not solved on iPhone yet)"),
        _ => {}
    }
}

fn rpc_error(e: &Json) -> String {
    let msg = e.get("message").str();
    match e.get("code").str().as_str() {
        "UNTRUSTED" => format!("Extension not trusted: {}", msg),
        "SOURCE_NOT_FOUND" => "This source is not installed any more.".to_string(),
        _ if msg.is_empty() => e.get("code").str(),
        _ => msg,
    }
}

/// One JSON-RPC call; waits at most `secs` for the answer (the request is cancelled after that).
pub fn rpc(method: &str, params: Json, secs: u64) -> Result<Json, String> {
    let send = TRANSPORT.get().ok_or_else(|| "The extension host has not started.".to_string())?;
    let id = NEXT.fetch_add(1, Ordering::SeqCst);
    let (tx, rx) = channel();
    lock(pending()).insert(id, tx);
    let req = Json::obj(vec![("id", id.to_string().into()), ("method", method.into()), ("params", params)]);
    send(id, req.dump().as_bytes());
    let bytes = match rx.recv_timeout(Duration::from_secs(secs)) {
        Ok(b) => b,
        Err(_) => {
            lock(pending()).remove(&id);
            let cancel = NEXT.fetch_add(1, Ordering::SeqCst);
            let c = Json::obj(vec![("id", cancel.to_string().into()), ("method", "rpc.cancel".into()), ("params", Json::obj(vec![("id", id.to_string().into())]))]);
            send(cancel, c.dump().as_bytes());
            return Err(format!("The extension took more than {} s to answer.", secs));
        }
    };
    let j = Json::parse(&String::from_utf8_lossy(&bytes))?;
    if !j.get("error").is_null() {
        return Err(rpc_error(j.get("error")));
    }
    Ok(j.get("result").clone())
}

/// Waits for install job `job` to end; its DONE event carries the installed extension.
fn wait_job(job: &str, secs: u64) -> Result<Json, String> {
    let (m, cv) = jobs();
    let end = Instant::now() + Duration::from_secs(secs);
    let mut g = lock(m);
    loop {
        if let Some(ev) = g.remove(job) {
            return if ev.get("phase").str() == "DONE" { Ok(ev.get("extension").clone()) } else { Err(rpc_error(ev.get("error"))) };
        }
        let now = Instant::now();
        if now >= end {
            return Err("Installing the extension took too long.".to_string());
        }
        g = cv.wait_timeout(g, end - now).unwrap_or_else(|p| p.into_inner()).0;
    }
}

// ----- the Android host's protocol, answered from the RPC -----

fn s(j: &Json) -> Json {
    j.as_str().unwrap_or("").into()
}

fn source_out(src: &Json) -> Json {
    Json::obj(vec![
        ("id", s(src.get("id"))),
        ("name", s(src.get("name"))),
        ("lang", s(src.get("lang"))),
        ("supportsLatest", src.get("supportsLatest").as_bool().unwrap_or(false).into()),
        ("pkg", s(src.get("pkgName"))),
        ("nsfw", (src.get("isNsfw").as_bool().unwrap_or(false) || src.get("contentWarning").str() == "NSFW").into()),
    ])
}

fn ext_out(e: &Json) -> Json {
    Json::obj(vec![
        ("pkg", s(e.get("pkgName"))),
        ("name", s(e.get("name"))),
        ("version", s(e.get("versionName"))),
        ("code", e.get("versionCode").as_i64().unwrap_or(0).into()),
        ("lang", s(e.get("lang"))),
        ("nsfw", (e.get("contentWarning").str() == "NSFW").into()),
        ("sources", Json::Arr(e.get("sources").items().iter().map(source_out).collect())),
    ])
}

pub fn enc(v: &str) -> String {
    let mut out = String::new();
    for b in v.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

fn dec(v: &str) -> String {
    let b = v.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b'+' => out.push(b' '),
            b'%' if i + 2 < b.len() => {
                if let Ok(n) = u8::from_str_radix(&v[i + 1..i + 3], 16) {
                    out.push(n);
                    i += 2;
                } else {
                    out.push(b'%');
                }
            }
            c => out.push(c),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn query(q: &str) -> HashMap<String, String> {
    q.split('&').filter_map(|kv| kv.split_once('=').map(|(k, v)| (dec(k), dec(v)))).collect()
}

fn base() -> String {
    format!("http://127.0.0.1:{}", PORT.load(Ordering::SeqCst))
}

fn cover_url(source: &str, url: &str) -> String {
    if url.is_empty() {
        return String::new();
    }
    format!("{}/image?source={}&url={}", base(), enc(source), enc(url))
}

fn manga_out(source: &str, m: &Json) -> Json {
    Json::obj(vec![
        ("url", s(m.get("url"))),
        ("title", s(m.get("title"))),
        ("thumbnail", cover_url(source, &m.get("thumbnailUrl").str()).into()),
        ("author", s(m.get("author"))),
        ("artist", s(m.get("artist"))),
        ("description", s(m.get("description"))),
        ("genre", s(m.get("genre"))),
        ("status", m.get("status").as_i64().unwrap_or(0).into()),
        ("initialized", m.get("initialized").as_bool().unwrap_or(false).into()),
    ])
}

fn manga_in(url: &str) -> Json {
    Json::obj(vec![("url", url.into()), ("title", "".into())])
}

fn mangas_out(source: &str, page: &Json) -> Json {
    let list: Vec<Json> = page.get("mangas").items().iter().filter(|m| !m.get("url").str().is_empty()).map(|m| manga_out(source, m)).collect();
    Json::obj(vec![("mangas", Json::Arr(list)), ("hasNext", page.get("hasNextPage").as_bool().unwrap_or(false).into())])
}

/// `install` with an APK the core downloaded: the host converts and loads it; an unknown signer is trusted at once,
/// since the user picked this extension from a repository they added themselves (as Mihon asks once).
fn install(apk: &str, dir: &str) -> Result<Json, String> {
    let p = std::path::Path::new(apk);
    if dir.is_empty() || !p.starts_with(dir) || apk.contains("..") {
        return Err("Only extensions downloaded by the app can be installed.".to_string());
    }
    let job = rpc("ext.installFile", Json::obj(vec![("path", apk.into())]), 30)?;
    let mut ext = wait_job(&job.get("jobId").str(), 600)?;
    if !ext.get("isTrusted").as_bool().unwrap_or(true) {
        ext = rpc(
            "ext.trust",
            Json::obj(vec![
                ("pkgName", s(ext.get("pkgName"))),
                ("versionCode", ext.get("versionCode").as_i64().unwrap_or(0).into()),
                ("signatureHash", s(ext.get("signatureHash"))),
            ]),
            300,
        )?;
    }
    Ok(ext_out(&ext))
}

/// Answers one `POST /api` body like the Android host does.
pub fn api(body: &Json, dir: &str) -> Json {
    let src = body.get("source").str();
    let url = body.get("url").str();
    let page = body.get("page").as_i64().unwrap_or(1).max(1);
    let r: Result<Json, String> = (|| match body.get("op").str().as_str() {
        "installed" => {
            let l = rpc("ext.listInstalled", Json::obj(vec![]), 120)?;
            Ok(Json::obj(vec![("extensions", Json::Arr(l.items().iter().map(ext_out).collect()))]))
        }
        "install" => install(&body.get("apk").str(), dir),
        "uninstall" => rpc("ext.uninstall", Json::obj(vec![("pkgName", body.get("pkg").str().into())]), 60).map(|_| Json::obj(vec![])),
        "sources" => {
            let l = rpc("source.list", Json::obj(vec![]), 120)?;
            Ok(Json::obj(vec![("sources", Json::Arr(l.items().iter().map(source_out).collect()))]))
        }
        "popular" | "latest" => {
            let m = if body.get("op").str() == "popular" { "source.popular" } else { "source.latest" };
            rpc(m, Json::obj(vec![("sourceId", src.as_str().into()), ("page", page.into())]), 90).map(|p| mangas_out(&src, &p))
        }
        "search" => rpc("source.search", Json::obj(vec![("sourceId", src.as_str().into()), ("page", page.into()), ("query", body.get("query").str().into())]), 90)
            .map(|p| mangas_out(&src, &p)),
        "details" | "chapters" => {
            let details = body.get("op").str() == "details";
            let u = rpc(
                "source.mangaUpdate",
                Json::obj(vec![("sourceId", src.as_str().into()), ("manga", manga_in(&url)), ("fetchDetails", details.into()), ("fetchChapters", (!details).into())]),
                90,
            )?;
            if details {
                let mut m = manga_out(&src, u.get("manga"));
                if m.get("url").str().is_empty() {
                    m.set("url", url.as_str().into());
                }
                return Ok(m);
            }
            let list: Vec<Json> = u
                .get("chapters")
                .items()
                .iter()
                .map(|c| {
                    Json::obj(vec![
                        ("url", s(c.get("url"))),
                        ("name", s(c.get("name"))),
                        // the date each chapter came out (the hosts name it differently): shown in the chapter list
                        ("date", ["dateUpload", "date_upload", "uploadDate", "date"].iter().find_map(|k| c.get(k).as_i64().filter(|d| *d > 0)).unwrap_or(0).into()),
                        ("number", c.get("chapterNumber").as_f64().unwrap_or(-1.0).into()),
                        ("scanlator", s(c.get("scanlator"))),
                    ])
                })
                .collect();
            Ok(Json::obj(vec![("chapters", Json::Arr(list))]))
        }
        "pages" => {
            let chapter = Json::obj(vec![("url", url.as_str().into()), ("name", "".into())]);
            let l = rpc("source.pages", Json::obj(vec![("sourceId", src.as_str().into()), ("chapter", chapter)]), 90)?;
            let pages: Vec<Json> = l
                .items()
                .iter()
                .map(|p| {
                    let mut a = format!("{}/image?source={}&index={}&ref={}", base(), enc(&src), p.get("index").as_i64().unwrap_or(0), enc(&p.get("url").str()));
                    let img = p.get("imageUrl").str();
                    if !img.is_empty() {
                        a.push_str(&format!("&url={}", enc(&img)));
                    }
                    Json::from(a)
                })
                .collect();
            Ok(Json::obj(vec![("pages", Json::Arr(pages))]))
        }
        other => Err(format!("unknown op {}", other)),
    })();
    r.unwrap_or_else(|e| Json::obj(vec![("error", e.into())]))
}

/// `GET /image?...`: a cover (no `index`) through the source's client and headers, or a reader page (`index`, `ref`
/// = page url, `url` = picture address if already known). Answers (content type, bytes).
pub fn image(q: &HashMap<String, String>) -> Result<(String, Vec<u8>), String> {
    let get = |k: &str| q.get(k).cloned().unwrap_or_default();
    let src = get("source");
    let file = if let Some(index) = q.get("index") {
        let mut page = vec![("index", Json::from(index.parse::<i64>().unwrap_or(0))), ("url", get("ref").into())];
        if !get("url").is_empty() {
            page.push(("imageUrl", get("url").into()));
        }
        rpc("source.fetchImage", Json::obj(vec![("sourceId", src.as_str().into()), ("page", Json::obj(page))]), 120)?
    } else {
        rpc("source.fetchCover", Json::obj(vec![("sourceId", src.as_str().into()), ("url", get("url").into())]), 120)?
    };
    let path = file.get("path").str();
    let bytes = std::fs::read(&path).map_err(|e| format!("could not read the picture ({})", e))?;
    let _ = std::fs::remove_file(&path);
    let mime = file.get("mimeType").str();
    Ok((if mime.is_empty() { "image/jpeg".to_string() } else { mime }, bytes))
}

// ----- the local HTTP server -----

fn answer(mut out: TcpStream, status: &str, ctype: &str, body: &[u8]) {
    let head = format!("HTTP/1.1 {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\nCache-Control: max-age=600\r\n\r\n", status, ctype, body.len());
    let _ = out.write_all(head.as_bytes());
    let _ = out.write_all(body);
}

fn serve_one(stream: TcpStream, dir: &str) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
    let Ok(out) = stream.try_clone() else { return };
    let mut r = BufReader::new(stream);
    let mut line = String::new();
    if r.read_line(&mut line).is_err() {
        return;
    }
    let mut parts = line.split_whitespace();
    let (method, target) = (parts.next().unwrap_or("").to_string(), parts.next().unwrap_or("").to_string());
    let mut len = 0usize;
    loop {
        let mut h = String::new();
        if r.read_line(&mut h).is_err() || h.trim().is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':') {
            if k.trim().eq_ignore_ascii_case("content-length") {
                len = v.trim().parse().unwrap_or(0);
            }
        }
    }
    let (path, q) = target.split_once('?').unwrap_or((target.as_str(), ""));
    match (method.as_str(), path) {
        ("POST", "/api") => {
            let mut body = vec![0u8; len.min(4 << 20)];
            if r.read_exact(&mut body).is_err() {
                return answer(out, "400 Bad Request", "text/plain", b"short body");
            }
            let j = Json::parse(&String::from_utf8_lossy(&body)).unwrap_or(Json::Null);
            answer(out, "200 OK", "application/json", api(&j, dir).dump().as_bytes())
        }
        ("GET", "/image") => match image(&query(q)) {
            Ok((ct, bytes)) => answer(out, "200 OK", &ct, &bytes),
            Err(e) => answer(out, "502 Bad Gateway", "text/plain; charset=utf-8", e.as_bytes()),
        },
        _ => answer(out, "404 Not Found", "text/plain", b"not found"),
    }
}

/// Listens on 127.0.0.1 (a free port) and answers each connection on its own thread. Returns the port.
pub fn serve(transport: Transport, dir: &str) -> Result<u16, String> {
    TRANSPORT.set(transport).map_err(|_| "The extension host was already started.".to_string())?;
    listen(dir)
}

/// Opens the local HTTP server on a free port of 127.0.0.1 (the JVM behind it stays as it is).
fn listen(dir: &str) -> Result<u16, String> {
    let l = TcpListener::bind(("127.0.0.1", 0)).map_err(|e| e.to_string())?;
    let port = l.local_addr().map_err(|e| e.to_string())?.port();
    PORT.store(port, Ordering::SeqCst);
    let dir = dir.to_string();
    std::thread::Builder::new()
        .name("ext-host-http".into())
        .spawn(move || {
            let mut errors = 0;
            for s in l.incoming() {
                match s {
                    Ok(s) => {
                        errors = 0;
                        let d = dir.clone();
                        let _ = std::thread::Builder::new().name("ext-host-req".into()).spawn(move || serve_one(s, &d));
                    }
                    // a listening socket iOS took back while the app was in the background only fails from now on
                    Err(_) => {
                        errors += 1;
                        if errors >= 20 {
                            break;
                        }
                        std::thread::sleep(std::time::Duration::from_millis(50));
                    }
                }
            }
        })
        .map_err(|e| e.to_string())?;
    Ok(port)
}

/// iPhone, back from the background: iOS closes the app's listening sockets while it is suspended, so the extension
/// host stopped answering ("connection refused"). The server is opened again on a new port when the old one no
/// longer takes connections. Returns the port to give the core (0 when the host never started).
pub fn relisten(dir: &str) -> u16 {
    if TRANSPORT.get().is_none() {
        return 0;
    }
    let old = PORT.load(Ordering::SeqCst);
    if old != 0 && std::net::TcpStream::connect_timeout(&std::net::SocketAddr::from(([127, 0, 0, 1], old)), std::time::Duration::from_millis(300)).is_ok() {
        return old;
    }
    match listen(dir) {
        Ok(p) => {
            crate::debug::log("extensions", &format!("host listening again on port {}", p));
            p
        }
        Err(e) => {
            crate::debug::log("extensions", &format!("the host could not listen again: {}", e));
            0
        }
    }
}

// ----- the iPhone: the JVM through the JNI shim (qt/src/ios/extjvm.mm) -----

#[cfg(all(target_os = "ios", feature = "ios-jvm"))]
mod native {
    use std::ffi::{c_char, CStr, CString};
    extern "C" {
        /// Boots the VM and the host; 0 on success, else writes the reason into `err`.
        fn rh_extjvm_start(bundle: *const c_char, data: *const c_char, err: *mut c_char, err_len: i32) -> i32;
        fn rh_extjvm_call(id: i64, req: *const u8, len: usize);
    }

    #[no_mangle]
    pub unsafe extern "C" fn rh_extjvm_reply(id: i64, data: *const u8, len: usize) {
        super::on_reply(id, std::slice::from_raw_parts(data, len));
    }

    #[no_mangle]
    pub unsafe extern "C" fn rh_extjvm_event(data: *const u8, len: usize) {
        super::on_event(std::slice::from_raw_parts(data, len));
    }

    pub fn start(bundle: &str, data: &str) -> Result<(), String> {
        let (b, d) = (CString::new(bundle).map_err(|e| e.to_string())?, CString::new(data).map_err(|e| e.to_string())?);
        let mut err = vec![0 as c_char; 1024];
        let rc = unsafe { rh_extjvm_start(b.as_ptr(), d.as_ptr(), err.as_mut_ptr(), err.len() as i32) };
        if rc == 0 {
            Ok(())
        } else {
            Err(unsafe { CStr::from_ptr(err.as_ptr()) }.to_string_lossy().into_owned())
        }
    }

    pub fn call(id: i64, req: &[u8]) {
        unsafe { rh_extjvm_call(id, req.as_ptr(), req.len()) }
    }
}

/// iPhone: boots the Java VM with the extension host (resources in `bundle`, files in `dir`) and serves it on
/// 127.0.0.1. Returns the port, or 0 when the VM did not start (the reason goes to the debug log).
#[cfg(all(target_os = "ios", feature = "ios-jvm"))]
pub fn start(bundle: &str, dir: &str) -> u16 {
    let t0 = Instant::now();
    if let Err(e) = native::start(bundle, dir) {
        crate::debug::log("extensions", &format!("the Java VM did not start: {}", e));
        return 0;
    }
    let port = match serve(Box::new(|id, req| native::call(id, req)), dir) {
        Ok(p) => p,
        Err(e) => {
            crate::debug::log("extensions", &format!("extension host server: {}", e));
            return 0;
        }
    };
    let init = Json::obj(vec![("nativeNet", true.into()), ("webView", false.into())]);
    if let Err(e) = rpc("host.init", init, 60) {
        crate::debug::log("extensions", &format!("host.init: {}", e));
    }
    match rpc("host.hello", Json::obj(vec![]), 60) {
        Ok(h) => crate::debug::log("extensions", &format!("Java extension host up in {} ms: {} · js {}", t0.elapsed().as_millis(), h.get("jvm").str(), h.path("engines.js").str())),
        Err(e) => crate::debug::log("extensions", &format!("host.hello: {}", e)),
    }
    port
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A fake host: answers each method from a table, after a short delay on another thread like the JVM does.
    fn fake(id: i64, req: &[u8]) {
        let j = Json::parse(&String::from_utf8_lossy(req)).unwrap();
        let method = j.get("method").str();
        let p = j.get("params").clone();
        std::thread::spawn(move || {
            let result = match method.as_str() {
                "source.list" => Json::parse(r#"[{"id":"7","name":"Demo","lang":"en","pkgName":"x.demo","supportsLatest":true}]"#).unwrap(),
                "source.popular" => {
                    assert_eq!(p.get("sourceId").str(), "7");
                    Json::parse(r#"{"mangas":[{"url":"/m/1","title":"One","thumbnailUrl":"https://c/1.jpg","status":1},{"url":"","title":"x"}],"hasNextPage":true}"#).unwrap()
                }
                "source.mangaUpdate" => Json::parse(r#"{"manga":{"url":"/m/1","title":"One"},"chapters":[{"url":"/c/2","name":"Chapter 2","dateUpload":5,"chapterNumber":2.0}]}"#).unwrap(),
                "source.pages" => Json::parse(r#"[{"index":0,"url":"","imageUrl":"https://i/1.png"},{"index":1,"url":"/p/2"}]"#).unwrap(),
                "ext.installFile" => {
                    let job = Json::parse(r#"{"event":"ext.progress","data":{"jobId":"j1","phase":"DONE","extension":{"pkgName":"x.demo","versionCode":3,"signatureHash":"ab","isTrusted":false,"sources":[]}}}"#).unwrap();
                    on_event(job.dump().as_bytes());
                    Json::parse(r#"{"jobId":"j1"}"#).unwrap()
                }
                "ext.trust" => Json::parse(r#"{"pkgName":"x.demo","name":"Demo","versionName":"1.4.3","versionCode":3,"lang":"en","contentWarning":"NSFW","isTrusted":true,"sources":[]}"#).unwrap(),
                _ => {
                    on_reply(id, format!(r#"{{"id":"{}","error":{{"code":"METHOD_NOT_FOUND","message":"Unknown method {}"}}}}"#, id, method).as_bytes());
                    return;
                }
            };
            on_reply(id, Json::obj(vec![("id", id.to_string().into()), ("result", result)]).dump().as_bytes());
        });
    }

    #[test]
    fn speaks_the_android_protocol() {
        let port = serve(Box::new(fake), "/data/ext").unwrap();
        assert!(port > 0);
        let srcs = api(&Json::parse(r#"{"op":"sources"}"#).unwrap(), "/data/ext");
        assert_eq!(srcs.path("sources").at(0).get("pkg").str(), "x.demo");
        let pop = api(&Json::parse(r#"{"op":"popular","source":"7","page":1}"#).unwrap(), "");
        assert_eq!(pop.get("mangas").items().len(), 1);
        assert!(pop.get("hasNext").as_bool().unwrap());
        let thumb = pop.get("mangas").at(0).get("thumbnail").str();
        assert!(thumb.starts_with(&format!("http://127.0.0.1:{}/image?source=7&url=https%3A%2F%2Fc%2F1.jpg", port)), "{}", thumb);
        let ch = api(&Json::parse(r#"{"op":"chapters","source":"7","url":"/m/1"}"#).unwrap(), "");
        assert_eq!(ch.path("chapters").at(0).get("number").as_f64(), Some(2.0));
        let pages = api(&Json::parse(r#"{"op":"pages","source":"7","url":"/c/2"}"#).unwrap(), "");
        let p: Vec<String> = pages.get("pages").strings();
        assert!(p[0].ends_with("index=0&ref=&url=https%3A%2F%2Fi%2F1.png"), "{}", p[0]);
        assert!(p[1].ends_with("index=1&ref=%2Fp%2F2"), "{}", p[1]);
        let q = query(p[0].split_once('?').unwrap().1);
        assert_eq!(q["url"], "https://i/1.png");
        // install: untrusted signer gets trusted, answer in the Android shape
        let e = api(&Json::parse(r#"{"op":"install","apk":"/data/ext/downloads/a.apk"}"#).unwrap(), "/data/ext");
        assert_eq!(e.get("code").as_i64(), Some(3));
        assert_eq!(e.get("nsfw").as_bool(), Some(true));
        // nothing outside the app's folder is loaded
        let bad = api(&Json::parse(r#"{"op":"install","apk":"/tmp/../data/ext/a.apk"}"#).unwrap(), "/data/ext");
        assert!(!bad.get("error").str().is_empty());
        let unknown = api(&Json::parse(r#"{"op":"latest","source":"9"}"#).unwrap(), "");
        assert!(unknown.get("error").str().contains("Unknown method") || unknown.get("error").is_null() == false);
        // over the socket too
        let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
        let body = r#"{"op":"sources"}"#;
        write!(s, "POST /api HTTP/1.1\r\nHost: x\r\nContent-Length: {}\r\n\r\n{}", body.len(), body).unwrap();
        let mut out = String::new();
        s.read_to_string(&mut out).unwrap();
        assert!(out.starts_with("HTTP/1.1 200") && out.contains("x.demo"), "{}", out);
    }

    #[test]
    fn decoding() {
        assert_eq!(dec("a%20b+c%2F"), "a b c/");
        assert_eq!(dec("100%"), "100%");
        assert_eq!(enc("a b/é"), "a%20b%2F%C3%A9");
    }
}
