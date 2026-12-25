//! User reviews of a film or series on IMDb, shown on the title page beside the MyAnimeList / TMDB ones.
//!
//! IMDb has no open API for reviews. The app asks the GraphQL service that imdb.com itself uses; if that refuses,
//! it reads the reviews page and takes the data the page carries (`__NEXT_DATA__`). Both answers are walked the same
//! way, by the names of the fields, so a small change in either shape does not empty the list.
use crate::http::{Http, Request};
use crate::json::Json;
use crate::mal::Review;

const GRAPHQL: &str = "https://caching.graphql.imdb.com/";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
/// The most reviews shown on the page (the button opens the rest on IMDb).
pub const MAX: usize = 10;

/// The page of all the reviews of a title on IMDb.
pub fn reviews_url(imdb: &str) -> String {
    format!("https://www.imdb.com/title/{}/reviews/", imdb)
}

/// The IMDb id ("tt…") of a title, from its metadata or its own id ("tt123:1:2" for an episode).
pub fn title_id(imdb_id: &str, id: &str) -> Option<String> {
    let pick = if imdb_id.trim().starts_with("tt") { imdb_id.trim() } else { id.trim() };
    let tt = pick.split(':').next().unwrap_or("");
    (tt.len() > 2 && tt.starts_with("tt") && tt[2..].chars().all(|c| c.is_ascii_digit())).then(|| tt.to_string())
}

/// The most helpful reviews of the title. Tries GraphQL first, then the reviews page.
pub fn reviews(http: &dyn Http, imdb: &str) -> Result<Vec<Review>, String> {
    let first = match graphql(http, imdb, true) {
        Ok(v) if !v.is_empty() => return Ok(v),
        Ok(_) => None,
        Err(e) => Some(e),
    };
    // Without the sort, in case the service no longer knows it.
    if let Ok(v) = graphql(http, imdb, false) {
        if !v.is_empty() {
            return Ok(v);
        }
    }
    match page(http, imdb) {
        Ok(v) => Ok(v),
        Err(e) => Err(first.unwrap_or(e)),
    }
}

fn graphql(http: &dyn Http, imdb: &str, sorted: bool) -> Result<Vec<Review>, String> {
    let args = if sorted { format!("first: {}, sort: {{by: HELPFULNESS_SCORE, order: DESC}}", MAX * 2) } else { format!("first: {}", MAX * 2) };
    let query = format!(
        "query {{ title(id: \"{}\") {{ reviews({}) {{ total edges {{ node {{ id author {{ nickName }} authorRating summary {{ originalText }} text {{ originalText {{ plainText }} }} submissionDate spoiler helpfulness {{ upVotes downVotes }} }} }} }} }} }}",
        imdb, args
    );
    let body = Json::obj(vec![("query", Json::Str(query))]).dump();
    let req = Request::post(GRAPHQL)
        .header("Accept", "application/json")
        .header("User-Agent", UA)
        .header("Origin", "https://www.imdb.com")
        .header("Referer", "https://www.imdb.com/")
        .header("x-imdb-client-name", "imdb-web-next-localized")
        .header("x-imdb-user-language", "en-US")
        .header("x-imdb-user-country", "US")
        .json_body(body)
        .timeout(20);
    let r = http.send(&req)?;
    if !r.ok() {
        return Err(format!("IMDb answered {}", r.status));
    }
    let j = r.json().map_err(|e| format!("IMDb did not return valid JSON ({})", e))?;
    Ok(collect(j.get("data"), imdb))
}

fn page(http: &dyn Http, imdb: &str) -> Result<Vec<Review>, String> {
    let req = Request::get(&reviews_url(imdb))
        .header("User-Agent", UA)
        .header("Accept", "text/html,application/xhtml+xml")
        .header("Accept-Language", "en-US,en;q=0.9")
        .timeout(20);
    let r = http.send(&req)?;
    if !r.ok() {
        return Err(format!("IMDb answered {}", r.status));
    }
    let html = r.text();
    let Some(data) = next_data(&html) else { return Err("IMDb sent a page without the reviews".into()) };
    Ok(collect(&data, imdb))
}

/// The age certificate of a title: the Brazilian one when IMDb has it, else the one IMDb shows ("R", "TV-MA", "16").
/// None when IMDb does not answer or the title has none. Tries GraphQL, then the `contentRating` of the title page.
pub fn certificate(http: &dyn Http, imdb: &str) -> Option<String> {
    let full = format!("query {{ title(id: \"{}\") {{ certificate {{ rating }} certificates(first: 250) {{ edges {{ node {{ rating country {{ id }} }} }} }} }} }}", imdb);
    let short = format!("query {{ title(id: \"{}\") {{ certificate {{ rating }} }} }}", imdb);
    for q in [full, short] {
        let body = Json::obj(vec![("query", Json::Str(q))]).dump();
        let req = Request::post(GRAPHQL)
            .header("Accept", "application/json")
            .header("User-Agent", UA)
            .header("Origin", "https://www.imdb.com")
            .header("Referer", "https://www.imdb.com/")
            .header("x-imdb-client-name", "imdb-web-next-localized")
            .header("x-imdb-user-language", "pt-BR")
            .header("x-imdb-user-country", "BR")
            .json_body(body)
            .timeout(15);
        let Ok(r) = http.send(&req) else { break };
        if !r.ok() {
            continue;
        }
        let Ok(j) = r.json() else { continue };
        let t = j.path("data.title");
        if t.is_null() {
            continue;
        }
        if let Some(c) = cert_of(t) {
            return Some(c);
        }
        return None;
    }
    // The title page carries the certificate in its JSON-LD ("contentRating").
    let req = Request::get(&format!("https://www.imdb.com/title/{}/", imdb)).header("User-Agent", UA).header("Accept", "text/html").header("Accept-Language", "pt-BR,en;q=0.8").timeout(15);
    let r = http.send(&req).ok().filter(|r| r.ok())?;
    content_rating(&r.text())
}

/// The certificate in a GraphQL `title`: Brazil's first, then the one for the asking country.
pub fn cert_of(title: &Json) -> Option<String> {
    let edges = title.path("certificates.edges").items();
    let br = edges.iter().map(|e| e.get("node")).find(|n| n.path("country.id").str() == "BR" && !n.get("rating").str().trim().is_empty());
    if let Some(n) = br {
        return Some(n.get("rating").str().trim().to_string());
    }
    let c = title.path("certificate.rating").str();
    (!c.trim().is_empty()).then(|| c.trim().to_string())
}

/// `"contentRating":"R"` of a page.
fn content_rating(html: &str) -> Option<String> {
    let at = html.find("\"contentRating\"")?;
    let rest = &html[at + "\"contentRating\"".len()..];
    let rest = rest.trim_start().strip_prefix(':')?.trim_start().strip_prefix('"')?;
    let v = &rest[..rest.find('"')?];
    (!v.trim().is_empty()).then(|| v.trim().to_string())
}

/// The JSON of `<script id="__NEXT_DATA__" …>…</script>`.
fn next_data(html: &str) -> Option<Json> {
    let at = html.find("id=\"__NEXT_DATA__\"")?;
    let start = at + html[at..].find('>')? + 1;
    let end = start + html[start..].find("</script>")?;
    Json::parse(&html[start..end]).ok()
}

/// Every review found anywhere in the answer, most helpful first, at most [`MAX`], without repeats.
pub fn collect(root: &Json, imdb: &str) -> Vec<Review> {
    let mut out: Vec<(String, Review)> = vec![];
    walk(root, imdb, &mut out, 0);
    let mut seen = std::collections::HashSet::new();
    out.retain(|(id, r)| seen.insert(if id.is_empty() { r.text.chars().take(80).collect() } else { id.clone() }));
    out.into_iter().map(|(_, r)| r).take(MAX).collect()
}

fn walk(j: &Json, imdb: &str, out: &mut Vec<(String, Review)>, depth: usize) {
    if depth > 40 {
        return;
    }
    match j {
        Json::Arr(items) => items.iter().for_each(|x| walk(x, imdb, out, depth + 1)),
        Json::Obj(pairs) => {
            if let Some(r) = review_of(j, imdb) {
                out.push(r);
                return;
            }
            pairs.iter().for_each(|(_, v)| walk(v, imdb, out, depth + 1));
        }
        _ => {}
    }
}

/// A text that may come as a string or as `{originalText: …}` / `{originalText: {plainText: …}}` / `{plainText: …}`.
fn text_of(j: &Json) -> String {
    match j {
        Json::Str(s) => s.clone(),
        Json::Obj(_) => {
            for k in ["plainText", "originalText", "plaidHtml", "value", "text"] {
                let t = text_of(j.get(k));
                if !t.is_empty() {
                    return t;
                }
            }
            String::new()
        }
        _ => String::new(),
    }
}

/// The review in this object, if it is one: GraphQL (`text`, `author.nickName`) or the page (`reviewText`).
fn review_of(j: &Json, imdb: &str) -> Option<(String, Review)> {
    let body = {
        let t = text_of(j.get("reviewText"));
        if !t.is_empty() { t } else if !j.get("author").is_null() || !j.get("authorRating").is_null() { text_of(j.get("text")) } else { String::new() }
    };
    let body = clean(&body);
    if body.is_empty() {
        return None;
    }
    let summary = {
        let s = text_of(j.get("reviewSummary"));
        clean(&if s.is_empty() { text_of(j.get("summary")) } else { s })
    };
    let author = j.get("author");
    let user = [author.get("nickName").str(), author.get("username").str(), author.get("name").str(), j.get("authorName").str()].into_iter().find(|s| !s.is_empty()).unwrap_or_default();
    let score = j.get("authorRating").as_f64().map(|v| v.round().clamp(0.0, 10.0) as u32).unwrap_or(0);
    let id = [j.get("id").str(), j.get("reviewId").str()].into_iter().find(|s| s.starts_with("rw")).unwrap_or_default();
    let up = [j.path("helpfulness.upVotes"), j.path("helpfulnessVotes.upVotes"), j.get("upVotes")].iter().find_map(|v| v.as_u64()).unwrap_or(0);
    let date = [j.get("submissionDate").str(), j.get("date").str()].into_iter().find(|s| !s.is_empty()).unwrap_or_default();
    let spoiler = j.get("spoiler").as_bool().or(j.get("isSpoiler").as_bool()).unwrap_or(false);
    let text = if summary.is_empty() || body.starts_with(&summary) { body } else { format!("{}\n\n{}", summary, body) };
    Some((
        id.clone(),
        Review {
            user,
            avatar: String::new(),
            date: date.chars().take(10).collect(),
            tag: if score == 0 { String::new() } else if score >= 7 { "Recommended".into() } else if score >= 5 { "Mixed Feelings".into() } else { "Not Recommended".into() },
            score,
            text,
            spoiler,
            url: if id.is_empty() { reviews_url(imdb) } else { format!("https://www.imdb.com/review/{}/", id) },
            reactions: up as u32,
        },
    ))
}

/// Plain text: line breaks for `<br>`, no other tags, the common entities decoded.
fn clean(s: &str) -> String {
    let s = s.replace("<br/>", "\n").replace("<br />", "\n").replace("<br>", "\n");
    let mut out = String::with_capacity(s.len());
    let mut in_tag = false;
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            // only a real tag ("<p", "</b", "<!--"): "<3" or "a < b" in a review is text, and taking it for a tag
            // dropped the rest of the review up to the next ">"
            '<' if !in_tag && chars.peek().is_some_and(|n| n.is_ascii_alphabetic() || *n == '/' || *n == '!') => in_tag = true,
            '>' if in_tag => in_tag = false,
            _ if !in_tag => out.push(c),
            _ => {}
        }
    }
    let out = out.replace("&quot;", "\"").replace("&#39;", "'").replace("&apos;", "'").replace("&lt;", "<").replace("&gt;", ">").replace("&nbsp;", " ").replace("&amp;", "&");
    out.trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::fake::Fake;

    const GQL: &str = r#"{"data":{"title":{"reviews":{"total":2,"edges":[
        {"node":{"id":"rw1","author":{"nickName":"ana"},"authorRating":9,"summary":{"originalText":"Mind-bending"},"text":{"originalText":{"plainText":"Loved it.<br/><br/>Again &amp; again."}},"submissionDate":"2010-07-17","spoiler":false,"helpfulness":{"upVotes":120,"downVotes":3}}},
        {"node":{"id":"rw2","author":{"nickName":"bo"},"authorRating":4,"summary":{"originalText":"Meh"},"text":{"originalText":{"plainText":"Too long."}},"submissionDate":"2011-01-02","spoiler":true,"helpfulness":{"upVotes":5,"downVotes":9}}}]}}}}"#;

    #[test]
    fn reads_graphql_reviews() {
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 200, GQL);
        let v = reviews(&h, "tt1375666").unwrap();
        assert_eq!(v.len(), 2);
        assert_eq!(v[0].user, "ana");
        assert_eq!(v[0].score, 9);
        assert_eq!(v[0].tag, "Recommended");
        assert_eq!(v[0].text, "Mind-bending\n\nLoved it.\n\nAgain & again.");
        assert_eq!(v[0].reactions, 120);
        assert_eq!(v[0].date, "2010-07-17");
        assert_eq!(v[0].url, "https://www.imdb.com/review/rw1/");
        assert_eq!(v[1].tag, "Not Recommended");
        assert!(v[1].spoiler);
    }

    #[test]
    fn falls_back_to_the_reviews_page() {
        let page = r#"<html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"contentData":{"reviews":[{"review":{"reviewId":"rw9","author":{"nickName":"cy"},"authorRating":6,"reviewSummary":"Fine","reviewText":"It was fine.","submissionDate":"2020-05-05","spoiler":false,"helpfulnessVotes":{"upVotes":7}}}]}}}}</script></html>"#;
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 403, "{}").route("GET https://www.imdb.com/title/tt1/reviews/", 200, page);
        let v = reviews(&h, "tt1").unwrap();
        assert_eq!(v.len(), 1);
        assert_eq!(v[0].user, "cy");
        assert_eq!(v[0].tag, "Mixed Feelings");
        assert_eq!(v[0].text, "Fine\n\nIt was fine.");
        assert_eq!(v[0].reactions, 7);
    }

    #[test]
    fn says_why_when_nothing_answers() {
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 403, "{}").route("GET https://www.imdb.com", 503, "");
        assert!(reviews(&h, "tt1").unwrap_err().contains("403"));
    }

    #[test]
    fn a_less_than_sign_is_text() {
        assert_eq!(clean("I <3 this.<br/>Also 2 < 5 and <b>bold</b> &amp; more."), "I <3 this.\nAlso 2 < 5 and bold & more.");
    }

    #[test]
    fn reads_the_certificate() {
        let gql = r#"{"data":{"title":{"certificate":{"rating":"R"},"certificates":{"edges":[{"node":{"rating":"16","country":{"id":"BR"}}},{"node":{"rating":"R","country":{"id":"US"}}}]}}}}"#;
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 200, gql);
        assert_eq!(certificate(&h, "tt1").as_deref(), Some("16"));
        let only = r#"{"data":{"title":{"certificate":{"rating":"TV-MA"},"certificates":{"edges":[]}}}}"#;
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 200, only);
        assert_eq!(certificate(&h, "tt1").as_deref(), Some("TV-MA"));
        let page = r#"<script type="application/ld+json">{"@type":"Movie","contentRating": "NC-17","name":"X"}</script>"#;
        let h = Fake::new().route("POST https://caching.graphql.imdb.com/", 403, "{}").route("GET https://www.imdb.com/title/tt2/", 200, page);
        assert_eq!(certificate(&h, "tt2").as_deref(), Some("NC-17"));
    }

    #[test]
    fn finds_the_title_id() {
        assert_eq!(title_id("tt1375666", "kitsu:1").as_deref(), Some("tt1375666"));
        assert_eq!(title_id("", "tt0903747:2:4").as_deref(), Some("tt0903747"));
        assert_eq!(title_id("", "kitsu:46474"), None);
        assert_eq!(title_id("ttx", "mal:1"), None);
    }
}
