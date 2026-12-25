//! The writing practice of Study: drawing hiragana, katakana and kanji stroke by stroke (strokes.rs checks each
//! stroke). Each character practised from memory is an ordinary card of the collection, in decks of its own
//! ("Escrita::Hiragana", "Escrita::Katakana", "Escrita::Kanji"), so the scheduler that exists already says when it
//! comes back, and writing never moves the reading and listening cards. Its answers are kept apart from the daily
//! numbers of Study (history, daily goal, XP): only the card itself changes.
//!
//! The note type "Reelhouse writing" has the fields Character, Reading, Meaning, Example and Mistakes (how many
//! strokes went wrong in all); with "Study with Claude in the chat" on, the cards travel to rh_cards like the others,
//! so Claude sees which characters are missed most. The drawings stay on the device.
use crate::json::Json;
use crate::learn::kana;
use crate::strokes;
use crate::study::{self, Card, Collection};
use std::collections::{HashMap, HashSet};

pub const DECK_ROOT: &str = "Escrita";
pub const DECK_HIRAGANA: &str = "Escrita::Hiragana";
pub const DECK_KATAKANA: &str = "Escrita::Katakana";
pub const DECK_KANJI: &str = "Escrita::Kanji";
/// The note type of the writing cards.
pub const WRITING: i64 = 1_000_000_005;
/// Interface words of the writing practice (English, Portuguese (Brazil), Spanish), chained into `i18n`.
pub const I18N: &[(&str, &str, &str)] = &[
    ("Writing", "Escrita", "Escritura"),
    ("My decks", "Meus baralhos", "Mis mazos"),
    ("Write", "Escrever", "Escribir"),
    ("Review today", "Revisar hoje", "Repasar hoy"),
    ("Basic", "Básicos", "Básicos"),
    ("Small characters", "Caracteres pequenos", "Caracteres pequeños"),
    ("Look-alikes", "Parecidos", "Parecidos"),
    ("Combinations", "Combinações", "Combinaciones"),
    ("New character", "Caractere novo", "Carácter nuevo"),
    ("Write this row", "Escrever esta linha", "Escribir esta fila"),
    ("Trace each stroke in order", "Trace cada traço na ordem", "Traza cada trazo en orden"),
    ("%1 new kanji a day (Preferences > Study), apart from the daily goal.", "%1 kanji novos por dia (Preferências > Estudo), separado da meta diária.", "%1 kanji nuevos al día (Preferencias > Estudio), aparte de la meta diaria."),
    ("Almost there", "Quase lá", "Casi"),
    ("Arara kept %1 characters for you to write today.", "A Arara separou %1 caracteres para você escrever hoje.", "Arara guardó %1 caracteres para que escribas hoy."),
    ("Copy over the grey character", "Copie por cima do caractere cinza", "Copia sobre el carácter gris"),
    ("Draw with your finger, a pen or the mouse; each stroke is checked as you lift it", "Desenhe com o dedo, a caneta ou o mouse; cada traço é corrigido quando você solta", "Dibuja con el dedo, un lápiz o el ratón; cada trazo se corrige al soltarlo"),
    ("From memory", "De memória", "De memoria"),
    ("Good, one stroke missed", "Bom, errou um traço", "Bien, fallaste un trazo"),
    ("Let's see it again soon", "Vamos ver de novo logo", "Lo veremos de nuevo pronto"),
    ("Now from memory", "Agora de memória", "Ahora de memoria"),
    ("Now with only hints", "Agora só com dicas", "Ahora solo con pistas"),
    ("Perfect!", "Perfeito!", "¡Perfecto!"),
    ("Practise %1 kanji", "Treinar %1 kanji", "Practicar %1 kanji"),
    ("Practise this row", "Treinar esta linha", "Practicar esta fila"),
    ("Show the order", "Ver a ordem", "Ver el orden"),
    ("Start from the other end", "Comece pelo outro lado", "Empieza por el otro lado"),
    ("Stroke data: KanjiVG by Ulrich Apel, CC BY-SA 3.0", "Traços: KanjiVG, de Ulrich Apel, CC BY-SA 3.0", "Trazos: KanjiVG, de Ulrich Apel, CC BY-SA 3.0"),
    ("That looks like %1", "Isso parece %1", "Eso parece %1"),
    ("That stroke comes later", "Esse traço vem depois", "Ese trazo va después"),
    ("The kanji of your Study cards show up here.", "Os kanji dos seus cards do Estudo aparecem aqui.", "Los kanji de tus tarjetas de Estudio aparecen aquí."),
    ("Try again, following the line", "Tente de novo, seguindo a linha", "Inténtalo de nuevo, siguiendo la línea"),
    ("Watch again", "Ver de novo", "Ver otra vez"),
    ("Watch how this stroke goes", "Veja como é este traço", "Mira cómo va este trazo"),
    ("Well done! Practice finished.", "Muito bem! Treino concluído.", "¡Muy bien! Práctica terminada."),
    ("With hints: only where each stroke starts", "Com dicas: só onde cada traço começa", "Con pistas: solo dónde empieza cada trazo"),
    ("Writing helps you remember the shape. Pick a row to start.", "Escrever ajuda a fixar a forma. Escolha uma linha para começar.", "Escribir ayuda a recordar la forma. Elige una fila para empezar."),
    ("New kanji to write per day", "Kanji novos para escrever por dia", "Kanji nuevos para escribir al día"),
    ("Writing practice, from the kanji of your decks; apart from the daily goal", "Treino de escrita, com os kanji dos seus baralhos; separado da meta diária", "Práctica de escritura, con los kanji de tus mazos; aparte de la meta diaria"),
    ("KanjiVG by Ulrich Apel (stroke order of the writing practice)", "KanjiVG, de Ulrich Apel (ordem dos traços do treino de escrita)", "KanjiVG, de Ulrich Apel (orden de trazos de la práctica de escritura)"),
    ("Unknown practice.", "Treino desconhecido.", "Práctica desconocida."),
    ("Nothing to write here.", "Nada para escrever aqui.", "Nada que escribir aquí."),
];

pub const FIELDS: [&str; 5] = ["Character", "Reading", "Meaning", "Example", "Mistakes"];

/// The small characters of the chart (っ, ゃ…), as hiragana.
pub const SMALL: [[&str; 5]; 2] = [["ぁ", "ぃ", "ぅ", "ぇ", "ぉ"], ["っ", "ゃ", "ゅ", "ょ", "ゎ"]];

/// A short example word for each basic kana (word, romaji): hiragana words, katakana loanwords.
const EXAMPLES: &[(&str, &str, &str)] = &[
    ("あ", "あめ", "ame"), ("い", "いぬ", "inu"), ("う", "うみ", "umi"), ("え", "えき", "eki"), ("お", "おちゃ", "ocha"),
    ("か", "かさ", "kasa"), ("き", "きって", "kitte"), ("く", "くるま", "kuruma"), ("け", "けむり", "kemuri"), ("こ", "こども", "kodomo"),
    ("さ", "さかな", "sakana"), ("し", "しお", "shio"), ("す", "すし", "sushi"), ("せ", "せかい", "sekai"), ("そ", "そら", "sora"),
    ("た", "たまご", "tamago"), ("ち", "ちず", "chizu"), ("つ", "つき", "tsuki"), ("て", "てがみ", "tegami"), ("と", "とり", "tori"),
    ("な", "なつ", "natsu"), ("に", "にく", "niku"), ("ぬ", "ぬの", "nuno"), ("ね", "ねこ", "neko"), ("の", "のり", "nori"),
    ("は", "はな", "hana"), ("ひ", "ひと", "hito"), ("ふ", "ふね", "fune"), ("へ", "へや", "heya"), ("ほ", "ほし", "hoshi"),
    ("ま", "まど", "mado"), ("み", "みみ", "mimi"), ("む", "むし", "mushi"), ("め", "めがね", "megane"), ("も", "もり", "mori"),
    ("や", "やま", "yama"), ("ゆ", "ゆき", "yuki"), ("よ", "よる", "yoru"),
    ("ら", "らいねん", "rainen"), ("り", "りんご", "ringo"), ("る", "るす", "rusu"), ("れ", "れきし", "rekishi"), ("ろ", "ろうそく", "rousoku"),
    ("わ", "わたし", "watashi"), ("を", "ほんをよむ", "hon wo yomu"), ("ん", "ほん", "hon"),
    ("が", "がっこう", "gakkou"), ("ざ", "ざっし", "zasshi"), ("だ", "だいがく", "daigaku"), ("ば", "ばんごはん", "bangohan"), ("ぱ", "ぱん", "pan"),
    ("っ", "きって", "kitte"), ("ゃ", "おちゃ", "ocha"), ("ゅ", "しゅくだい", "shukudai"), ("ょ", "きょう", "kyou"),
    ("ア", "アイス", "aisu"), ("イ", "イギリス", "igirisu"), ("ウ", "ウール", "uuru"), ("エ", "エアコン", "eakon"), ("オ", "オレンジ", "orenji"),
    ("カ", "カメラ", "kamera"), ("キ", "キス", "kisu"), ("ク", "クラス", "kurasu"), ("ケ", "ケーキ", "keeki"), ("コ", "コーヒー", "koohii"),
    ("サ", "サッカー", "sakkaa"), ("シ", "シャツ", "shatsu"), ("ス", "スープ", "suupu"), ("セ", "セーター", "seetaa"), ("ソ", "ソファ", "sofa"),
    ("タ", "タクシー", "takushii"), ("チ", "チーズ", "chiizu"), ("ツ", "ツアー", "tsuaa"), ("テ", "テレビ", "terebi"), ("ト", "トマト", "tomato"),
    ("ナ", "ナイフ", "naifu"), ("ニ", "ニュース", "nyuusu"), ("ヌ", "カヌー", "kanuu"), ("ネ", "ネクタイ", "nekutai"), ("ノ", "ノート", "nooto"),
    ("ハ", "ハム", "hamu"), ("ヒ", "ヒーター", "hiitaa"), ("フ", "フォーク", "fooku"), ("ヘ", "ヘリコプター", "herikoputaa"), ("ホ", "ホテル", "hoteru"),
    ("マ", "マスク", "masuku"), ("ミ", "ミルク", "miruku"), ("ム", "ゲーム", "geemu"), ("メ", "メニュー", "menyuu"), ("モ", "モデル", "moderu"),
    ("ヤ", "タイヤ", "taiya"), ("ユ", "ユニフォーム", "yunifoomu"), ("ヨ", "ヨーグルト", "yooguruto"),
    ("ラ", "ラジオ", "rajio"), ("リ", "リボン", "ribon"), ("ル", "ルール", "ruuru"), ("レ", "レモン", "remon"), ("ロ", "ロボット", "robotto"),
    ("ワ", "ワイン", "wain"), ("ン", "パン", "pan"),
    ("ガ", "ガム", "gamu"), ("ザ", "ピザ", "piza"), ("ダ", "ダンス", "dansu"), ("バ", "バス", "basu"), ("パ", "パン", "pan"),
    ("ッ", "サッカー", "sakkaa"), ("ャ", "シャツ", "shatsu"), ("ュ", "ニュース", "nyuusu"), ("ョ", "ショー", "shoo"),
];

pub fn is_hiragana(c: char) -> bool {
    ('\u{3041}'..='\u{3096}').contains(&c)
}
pub fn is_katakana(c: char) -> bool {
    ('\u{30A1}'..='\u{30FA}').contains(&c) || c == 'ー'
}

/// The deck a character's card goes to.
pub fn deck_for(c: char) -> &'static str {
    if is_hiragana(c) {
        DECK_HIRAGANA
    } else if is_katakana(c) {
        DECK_KATAKANA
    } else {
        DECK_KANJI
    }
}

/// Is this deck one of the writing decks.
pub fn is_writing_deck(name: &str) -> bool {
    name == DECK_ROOT || name.starts_with("Escrita::")
}

fn ensure_model(col: &mut Collection) {
    if col.models.iter().any(|m| m.id == WRITING) {
        return;
    }
    col.models.push(study::Model {
        id: WRITING,
        name: "Reelhouse writing".into(),
        cloze: false,
        fields: FIELDS.iter().map(|s| s.to_string()).collect(),
        tmpls: vec![study::Tmpl {
            name: "Write".into(),
            q: "✍ {{Reading}}{{#Meaning}}<br><small>{{Meaning}}</small>{{/Meaning}}".into(),
            a: "{{FrontSide}}<hr id=answer><big>{{Character}}</big>{{#Example}}<br>{{Example}}{{/Example}}".into(),
        }],
    });
}

/// The cards of the writing decks by character (first field of the note).
pub fn cards_by_char(col: &Collection) -> HashMap<char, usize> {
    let decks: HashSet<i64> = col.decks.iter().filter(|d| is_writing_deck(&d.name)).map(|d| d.id).collect();
    let notes: HashMap<i64, char> = col
        .notes
        .iter()
        .filter(|n| n.mid == WRITING)
        .filter_map(|n| n.fields.first().and_then(|f| study::strip_html(f).trim().chars().next()).map(|c| (n.id, c)))
        .collect();
    let mut out = HashMap::new();
    for (i, c) in col.cards.iter().enumerate() {
        if !decks.contains(&c.did) {
            continue;
        }
        if let Some(ch) = notes.get(&c.nid) {
            out.entry(*ch).or_insert(i);
        }
    }
    out
}

/// How well a character is known, 0 (never written) to 1, for the colours of the chart.
pub fn strength(card: Option<&Card>) -> f64 {
    match card {
        None => 0.0,
        Some(c) if c.kind == 0 || c.reps == 0 => 0.1,
        Some(c) if c.kind == 2 => (0.35 + (c.ivl as f64 / 30.0).min(1.0) * 0.65).min(1.0),
        Some(_) => 0.25,
    }
}

/// Is the card due now (a review of today or a learning step that has come).
pub fn is_due(c: &Card, now: i64) -> bool {
    let t = study::today(now);
    if c.hidden(t) {
        return false;
    }
    match c.kind {
        2 => c.due <= t,
        1 | 3 => c.due <= now + 1200,
        _ => false,
    }
}

/// The characters to review today, the oldest due first.
pub fn due(col: &Collection, now: i64) -> Vec<char> {
    let mut v: Vec<(i64, char)> = cards_by_char(col)
        .into_iter()
        .filter(|(_, i)| is_due(&col.cards[*i], now))
        .map(|(ch, i)| {
            let c = &col.cards[i];
            (if c.kind == 2 { c.due * 86400 } else { c.due }, ch)
        })
        .collect();
    v.sort();
    v.into_iter().map(|(_, c)| c).collect()
}

/// The kanji of the user's own cards (front and back, no writing deck), without repeats: the ones of cards already
/// studied first, then the most frequent. Only kanji whose strokes are known.
pub fn deck_kanji(col: &Collection) -> Vec<char> {
    let skip: HashSet<i64> = col.decks.iter().filter(|d| is_writing_deck(&d.name)).map(|d| d.id).collect();
    let mut studied: HashSet<i64> = HashSet::new();
    let mut used: HashSet<i64> = HashSet::new();
    for c in &col.cards {
        if skip.contains(&c.did) {
            continue;
        }
        used.insert(c.nid);
        if c.reps > 0 {
            studied.insert(c.nid);
        }
    }
    // (studied, count, first seen)
    let mut stats: HashMap<char, (bool, u32, usize)> = HashMap::new();
    let mut order = 0usize;
    for n in &col.notes {
        if n.mid == WRITING || !used.contains(&n.id) {
            continue;
        }
        let st = studied.contains(&n.id);
        for f in &n.fields {
            // sound and picture tags are not text
            let text = study::strip_html(f);
            let text = text.split("[sound:").next().unwrap_or("");
            for ch in text.chars().filter(|c| crate::kanji::is_kanji(*c)) {
                let e = stats.entry(ch).or_insert_with(|| {
                    order += 1;
                    (false, 0, order)
                });
                e.0 |= st;
                e.1 += 1;
            }
        }
    }
    let mut v: Vec<(char, (bool, u32, usize))> = stats.into_iter().filter(|(c, _)| strokes::has(*c)).collect();
    v.sort_by(|a, b| b.1 .0.cmp(&a.1 .0).then(b.1 .1.cmp(&a.1 .1)).then(a.1 .2.cmp(&b.1 .2)));
    v.into_iter().map(|(c, _)| c).collect()
}

/// New kanji started today (their writing note was made today).
pub fn new_today(col: &Collection, now: i64) -> usize {
    let t = study::today(now);
    let Some(did) = col.decks.iter().find(|d| d.name == DECK_KANJI).map(|d| d.id) else { return 0 };
    let notes: HashSet<i64> = col.cards.iter().filter(|c| c.did == did).map(|c| c.nid).collect();
    col.notes.iter().filter(|n| n.mid == WRITING && notes.contains(&n.id) && study::today(n.id / 1000) == t).count()
}

/// What is shown above the square: (reading, meaning).
pub fn reading_meaning(c: char) -> (String, String) {
    let s = c.to_string();
    if let Some((k, _)) = kana::find(&s) {
        return (k.r.to_string(), String::new());
    }
    if let Some(r) = small_reading(c) {
        return (r.to_string(), String::new());
    }
    if let Some(k) = crate::kanji::info(c) {
        let mut r: Vec<String> = k.kun.iter().take(2).cloned().collect();
        r.extend(k.on.iter().take(2).cloned());
        return (r.join(" · "), k.meanings.iter().take(3).cloned().collect::<Vec<_>>().join(", "));
    }
    (String::new(), String::new())
}

fn small_reading(c: char) -> Option<&'static str> {
    let h = if is_katakana(c) { char::from_u32(c as u32 - 0x60)? } else { c };
    Some(match h {
        'ぁ' => "small a",
        'ぃ' => "small i",
        'ぅ' => "small u",
        'ぇ' => "small e",
        'ぉ' => "small o",
        'っ' => "small tsu",
        'ゃ' => "small ya",
        'ゅ' => "small yu",
        'ょ' => "small yo",
        'ゎ' => "small wa",
        _ => return None,
    })
}

/// A word with the character: from the user's own cards when one is short enough, else the built-in one.
pub fn example(col: &Collection, c: char) -> String {
    for n in &col.notes {
        if n.mid == WRITING {
            continue;
        }
        let Some(f) = n.fields.first() else { continue };
        let t = study::strip_html(f);
        let t = t.split("[sound:").next().unwrap_or("").trim();
        if t.contains(c) && t.chars().count() >= 2 && t.chars().count() <= 6 && !t.contains(' ') {
            let back = n.fields.get(1).map(|b| study::strip_html(b)).unwrap_or_default();
            let back: String = back.split("[sound:").next().unwrap_or("").trim().chars().take(40).collect();
            return if back.is_empty() { t.to_string() } else { format!("{} — {}", t, back) };
        }
    }
    let s = c.to_string();
    EXAMPLES.iter().find(|e| e.0 == s).map(|e| format!("{} ({})", e.1, e.2)).unwrap_or_default()
}

/// The card of a character, made (note and card in its writing deck) when missing. Returns its index.
pub fn ensure_card(col: &mut Collection, c: char, now: i64) -> Option<usize> {
    if let Some(i) = cards_by_char(col).get(&c) {
        return Some(*i);
    }
    ensure_model(col);
    let deck = deck_for(c);
    let did = match col.decks.iter().find(|d| d.name == deck) {
        Some(d) => d.id,
        None => {
            if !col.decks.iter().any(|d| d.name == DECK_ROOT) {
                col.create_deck(DECK_ROOT);
            }
            col.create_deck(deck)?
        }
    };
    let (reading, meaning) = reading_meaning(c);
    let ex = example(col, c);
    col.add_note(did, WRITING, vec![c.to_string(), reading, meaning, ex, "0".into()], now).ok()?;
    cards_by_char(col).get(&c).copied()
}

/// A character written from memory: the card is answered with the usual scheduler (1 again … 4 easy), apart from the
/// daily numbers of Study (no history, no daily counts, no undo), and its Mistakes field grows by `missed` strokes.
pub fn answer(col: &mut Collection, c: char, ease: u8, missed: u32, now: i64) -> Option<usize> {
    let idx = ensure_card(col, c, now)?;
    let t = study::today(now);
    study::schedule(&mut col.cards[idx], ease.clamp(1, 4), now, t);
    if missed > 0 {
        let nid = col.cards[idx].nid;
        if let Some(n) = col.notes.iter_mut().find(|n| n.id == nid) {
            n.fields.resize(FIELDS.len(), String::new());
            let had: u32 = n.fields[4].trim().parse().unwrap_or(0);
            n.fields[4] = (had + missed).to_string();
        }
    }
    Some(idx)
}

fn cell(c: char, by: &HashMap<char, usize>, col: &Collection, now: i64) -> Json {
    let card = by.get(&c).map(|i| &col.cards[*i]);
    let (r, _) = reading_meaning(c);
    Json::obj(vec![
        ("c", Json::Str(c.to_string())),
        ("r", Json::Str(r)),
        ("s", Json::Num(strength(card))),
        ("seen", Json::Bool(card.map(|c| c.reps > 0).unwrap_or(false))),
        ("due", Json::Bool(card.map(|x| is_due(x, now)).unwrap_or(false))),
    ])
}

/// The chart of a script for the choice screen: sections {name, rows: [[cell|null…]…]}; a cell is {c, r, s, seen, due}.
pub fn chart(script: char, col: &Collection, now: i64) -> Json {
    let by = cards_by_char(col);
    let conv = |h: &str| -> Option<char> {
        let s = if script == 'k' { kana::to_katakana(h) } else { h.to_string() };
        s.chars().next()
    };
    let row = |cells: Vec<Option<&str>>| Json::Arr(cells.into_iter().map(|h| h.and_then(conv).map(|c| cell(c, &by, col, now)).unwrap_or(Json::Null)).collect());
    let mut secs = Vec::new();
    let basic: Vec<Json> = kana::GOJUON.iter().map(|r| row(r.iter().map(|k| k.map(|k| k.h)).collect())).collect();
    secs.push(Json::obj(vec![("name", Json::Str("Basic".into())), ("rows", Json::Arr(basic))]));
    let dak: Vec<Json> = kana::DAKUTEN.iter().map(|r| row(r.iter().map(|k| k.map(|k| k.h)).collect())).collect();
    secs.push(Json::obj(vec![("name", Json::Str("Dakuten and handakuten".into())), ("rows", Json::Arr(dak))]));
    let small: Vec<Json> = SMALL.iter().map(|r| row(r.iter().map(|h| Some(*h)).collect())).collect();
    secs.push(Json::obj(vec![("name", Json::Str("Small characters".into())), ("rows", Json::Arr(small))]));
    Json::Arr(secs)
}

/// The characters of one row of a chart ("h:0:3" = hiragana, section 0, row 3).
pub fn chart_row(id: &str) -> Vec<char> {
    let mut p = id.split(':');
    let (Some(script), Some(sec), Some(row)) = (p.next().and_then(|s| s.chars().next()), p.next().and_then(|s| s.parse::<usize>().ok()), p.next().and_then(|s| s.parse::<usize>().ok())) else {
        return vec![];
    };
    let hs: Vec<&str> = match sec {
        0 => kana::GOJUON.get(row).map(|r| r.iter().flatten().map(|k| k.h).collect()).unwrap_or_default(),
        1 => kana::DAKUTEN.get(row).map(|r| r.iter().flatten().map(|k| k.h).collect()).unwrap_or_default(),
        2 => SMALL.get(row).map(|r| r.to_vec()).unwrap_or_default(),
        _ => vec![],
    };
    hs.into_iter().filter_map(|h| if script == 'k' { kana::to_katakana(h).chars().next() } else { h.chars().next() }).collect()
}

/// One character for the drawing screen: {c, reading, meaning, example, audio, strokes: [[x, y…]…] (109 box),
/// count, review (written from memory before: only the last level), similar}.
pub fn item(col: &Collection, c: char, sounds: &HashSet<String>) -> Option<Json> {
    let st = strokes::strokes(c)?;
    let by = cards_by_char(col);
    let card = by.get(&c).map(|i| &col.cards[*i]);
    let (reading, meaning) = reading_meaning(c);
    let audio = match kana::find(&c.to_string()) {
        Some((k, _)) => kana::sound_url(&k, sounds),
        None if crate::kanji::is_kanji(c) => crate::kanji::info(c).and_then(|k| k.kun.first().or(k.on.first()).cloned()).map(|r| format!("tts:ja:{}", r.replace(['.', '-'], ""))).unwrap_or_default(),
        None => String::new(),
    };
    Some(Json::obj(vec![
        ("c", Json::Str(c.to_string())),
        ("reading", Json::Str(reading)),
        ("meaning", Json::Str(meaning)),
        ("example", Json::Str(example(col, c))),
        ("audio", Json::Str(audio)),
        ("count", Json::Num(st.len() as f64)),
        ("strokes", Json::Arr(st.iter().map(|s| strokes::stroke_json(s)).collect())),
        ("review", Json::Bool(card.map(|c| c.reps > 0).unwrap_or(false))),
        ("similar", Json::Arr(strokes::look_alikes(c).into_iter().map(|o| Json::Str(o.to_string())).collect())),
    ]))
}

/// The look-alike groups for the choice screen: [{chars: [..], s}] (s = the weakest of the group).
pub fn look_alike_groups(col: &Collection) -> Json {
    let by = cards_by_char(col);
    Json::Arr(
        strokes::LOOK_ALIKES
            .iter()
            .map(|g| {
                let s = g.iter().filter_map(|x| x.chars().next()).map(|c| strength(by.get(&c).map(|i| &col.cards[*i]))).fold(1.0f64, f64::min);
                Json::obj(vec![("chars", Json::Arr(g.iter().map(|x| Json::Str(x.to_string())).collect())), ("s", Json::Num(s))])
            })
            .collect(),
    )
}

/// The kanji of the user's decks for the choice screen and the next session: the ones already written that are
/// due, then up to `new_left` new ones; and the whole list (at most 120) with strengths.
pub fn kanji_plan(col: &Collection, now: i64, new_left: usize) -> (Vec<char>, Json) {
    let by = cards_by_char(col);
    let all = deck_kanji(col);
    let mut next: Vec<char> = all.iter().copied().filter(|c| by.get(c).map(|i| is_due(&col.cards[*i], now)).unwrap_or(false)).collect();
    next.extend(all.iter().copied().filter(|c| by.get(c).map(|i| col.cards[*i].reps == 0).unwrap_or(true)).take(new_left));
    let list = Json::Arr(all.iter().take(120).map(|c| cell(*c, &by, col, now)).collect());
    (next, list)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn col_with(fronts: &[(&str, &str, u32)]) -> Collection {
        let mut col = Collection::default();
        col.ensure_builtin();
        let did = col.create_deck("Japonês").unwrap();
        for (i, (f, b, reps)) in fronts.iter().enumerate() {
            col.add_note(did, study::BASIC, vec![f.to_string(), b.to_string()], 1_700_000_000 + i as i64).unwrap();
            let n = col.cards.len() - 1;
            col.cards[n].reps = *reps;
        }
        col
    }

    #[test]
    fn kanji_of_decks_in_order() {
        let col = col_with(&[("日本", "Japão", 0), ("本", "livro", 0), ("水", "água", 3), ("x", "日", 0)]);
        let k = deck_kanji(&col);
        // studied first, then the most frequent
        assert_eq!(k[0], '水');
        assert_eq!(k[1], '日');
        assert_eq!(k[2], '本');
        assert_eq!(k.len(), 3);
    }

    #[test]
    fn writing_cards_are_apart() {
        let mut col = col_with(&[("日本", "Japão", 0)]);
        let reading_card = col.cards[0].clone();
        let now = 1_800_000_000;
        assert!(due(&col, now).is_empty());
        let i = answer(&mut col, 'あ', 4, 0, now).unwrap();
        assert_eq!(col.deck_name(col.cards[i].did), DECK_HIRAGANA);
        assert!(col.cards[i].reps == 1);
        // the reading card did not move, and the daily numbers of Study are untouched
        assert_eq!(col.cards[0].due, reading_card.due);
        assert_eq!(col.cards[0].reps, reading_card.reps);
        assert!(col.history.is_empty() && col.done.is_empty());
        // the same card again, mistakes counted
        answer(&mut col, 'あ', 2, 2, now + 60);
        answer(&mut col, 'あ', 3, 1, now + 120);
        assert_eq!(cards_by_char(&col).len(), 1);
        let nid = col.cards[i].nid;
        assert_eq!(col.notes.iter().find(|n| n.id == nid).unwrap().fields[4], "3");
        answer(&mut col, 'カ', 1, 3, now);
        answer(&mut col, '日', 3, 0, now);
        assert_eq!(col.deck_name(col.cards[cards_by_char(&col)[&'カ']].did), DECK_KATAKANA);
        assert_eq!(col.deck_name(col.cards[cards_by_char(&col)[&'日']].did), DECK_KANJI);
        // "again" brings it back soon
        assert!(due(&col, now + 3600).contains(&'カ'));
        // the writing cards are not kanji of the user's decks
        assert_eq!(deck_kanji(&col), vec!['日', '本']);
        assert_eq!(new_today(&col, now), 1);
        let (next, _) = kanji_plan(&col, now, 5);
        assert!(next.contains(&'本'));
    }

    #[test]
    fn rows_and_items() {
        assert_eq!(chart_row("h:0:0"), vec!['あ', 'い', 'う', 'え', 'お']);
        assert_eq!(chart_row("k:0:7"), vec!['ヤ', 'ユ', 'ヨ']);
        assert_eq!(chart_row("h:2:1"), vec!['っ', 'ゃ', 'ゅ', 'ょ', 'ゎ']);
        assert!(chart_row("h:9:0").is_empty());
        let col = Collection::default();
        let it = item(&col, 'ツ', &HashSet::new()).unwrap();
        assert_eq!(it.get("count").as_f64(), Some(3.0));
        assert_eq!(it.get("reading").str(), "tsu");
        assert!(it.get("example").str().starts_with("ツアー"));
        assert_eq!(it.get("similar").at(0).str(), "シ");
        let ch = chart('h', &col, 0);
        assert_eq!(ch.at(0).get("rows").at(0).at(0).get("c").str(), "あ");
        assert_eq!(reading_meaning('っ').0, "small tsu");
    }
}
