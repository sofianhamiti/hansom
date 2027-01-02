//! May this step run? Only steps that delete, send, pay, sign, use a password
//! or run a command ask the person. What counts is the control's own name:
//! words around it, such as an advert in a pop-up, must not ask.

use std::sync::LazyLock;

use fancy_regex::Regex;

use crate::lines::{Cmd, Do};
use crate::screen::{El, List, cut, words as plain};
use crate::words::*;

macro_rules! res {
    ($($(#[$doc:meta])* $name:ident = $p:expr;)*) => {
        $($(#[$doc])* static $name: LazyLock<Regex> = LazyLock::new(|| Regex::new($p).expect("a valid pattern"));)*
        /// Built now, or the first step would wait for it.
        pub fn warm() { $(LazyLock::force(&$name);)* }
    };
}
res! {
    RISK = RISKY;
    RISK_I18N = RISKY_I18N;
    RISK_PLAIN = RISKY_I18N_PLAIN;
    NO = BACKS_OUT;
    LOGIN = CREDENTIALS;
    PIN_CODE = PIN;
    SIGN = SIGNATURE;
    PAY = PAYMENT;
    AMOUNT = PRICE;
    PAY_WHOLE = WHOLE_PAYMENT;
    HARMLESS = NOT_ALWAYS;
    PLACE_WORDS = NAV_NOUNS;
    ACTS = PRESS_ONLY;
    FREE = FREE_TEXT;
    SOFT = WEAK;
    OPENS = r"(?i)^\s*(?:buy|rent|(?:homes |apartments |houses )?for rent|submit search)\s*$";
    YES = r"(?i)^(ok|okay|yes\b.*|confirm\b.*|continue|proceed|submit|done|finish|complete|apply|authori[sz]e)$";
    DELETES = r"(?i)^\s*(?:permanently )?(?:delete|erase|destroy|supprimer|eliminar|borrar|löschen)\b";
    /// A field where one types a name to go through with it.
    TYPED = r"(?i)\bto confirm\b|\bconfirm (?:by|delet|the name)|\bdelet|\bpermanently\b";
    /// A button that books: "Request to book", "Confirm reservation", "Book a table".
    BOOKS = r"(?i)^\s*(?:(?:book|reserve)(?: (?:an?|the|this|your|my) \w+(?: \w+)?| (?:\d+ )?(?:table|rooms?|stay|nights?|seats?|tickets?|flight|tour|trip|appointment))?(?: now)?|(?:request|confirm|complete|finish|submit)\b.{0,20}\b(?:book|booking|reservation|appointment)\b.*|reservar|r[ée]server|(?:jetzt )?buchen|prenota)\s*$";
    // Whole control labels. Some are also ordinary words in other languages.
    SEND_LABEL = r"(?i)^(?:invia|verzenden|wyślij|trimite|gönder|skicka|надіслати|kirim|gửi|שליחה)$";
    DELETE_LABEL = r"(?i)^(?:verwijderen|usuń|șterge|sil|radera|видалити|hapus|xóa|מחיקה)$";
    BUY_LABEL = r"(?i)^(?:cumpără|köp nu|купити|קנייה)$";
    /// With such a button around, Return is not for the one that deletes.
    KEEPS = r"(?i)^\s*(?:save|update|add|create|done|ok)\b";
    /// A number and its unit: "2 s", "1 min", "11:00:12".
    COUNTED = r"\d+(?:[:.,]\d+)*\s*\p{L}*";
    /// A button that stores what a form holds.
    SAVES = r"(?i)^\s*(?:save|update|create|enregistrer|guardar|salvar|salva|speichern|opslaan|zapisz|保存|儲存)\b";
    /// A button that settles something, whatever it is about.
    CONFIRMS = r"(?i)\bconfirm\b|^(?:confirmer|confirmar|conferma|bestätigen|确认|確認(?:する)?)$";
    /// The same on a button; "Complete guide" is a link to read.
    COMPLETES = r"(?i)^(?:complete|finali[sz]e|authori[sz]e)$";
    /// What a cookie banner asks.
    BANNER = r"(?i)\bcookies?\b|\bchoices\b|\bpreferences\b";
    /// Next to "Send", Return only ends the address there.
    MAIL_FIELD = r"(?i)^(?:(?:to|cc|bcc)(?: recipients?)?|recipients?)\W*$";
    /// Next to a card number "Submit" pays.
    CARD = r"(?i)\bcard (?:number|no)\b|\bcv[cv]2?\b|\bsecurity code\b";
    /// A site with flats: a name, not an act.
    RENTCAFE = r"\bRentCafe\b";
    /// In the task: then a press on something without a name asks.
    BAD_TASK = r"(?i)\b(?:delet|remov|eras|trash|empty|uninstall|send|submit|transfer|pay|unsubscrib|supprim|effac|envo[yi]|borr|elimin|env[ií]|lösch|zahl)\w*";
    SEND = r"(?i)\b(send|submit|post|reply|envoyer|enviar|senden|invia)\b";
    CHAT_APPS = r"(?i)whatsapp|messages|imessage|slack|telegram|signal|discord|teams|messenger|wechat|skype";
    SEND_TASK = r"(?i)\b(send|sends|sent|(?<!error )(?<!commit )(?<!log )message|messages|messaging|reply|replies|respond|responds|responding|answer (?:him|her|them|\w+['’]s)|write back|write to \w+|e-?mail|mail|dm|chat|post|tweet|text(?! (?:field|box|area|input|editor|file|into|in)\b)|texting|ping|notify|let \w+ know|tell (?!me\b|us\b)\w+|ask (?!me\b|us\b)\w+|whatsapp|imessage|slack|telegram|envoyer|envoie|envoies|envoyez|envoi|réponds|répondre|écris|écrire|dis|dites|enviar|envía|envia|manda|mandar|mensaje|responde|responder|escribe|escribir|dile|senden|schick|schicke|schreib|schreibe|antworte|nachricht)\b";
    MESSAGE_FIELD = r"(?i)\b(messag\w*|repl(?:y|ies)|compos\w*|comments?|post)\b";
    COMPOSER = r"(?i)^\W*(?:message|reply|compose|(?:type|write|send) a (?:message|reply))\b";
    /// Return starts a line there.
    EDITORS = r"(?i)^(?:mail|microsoft outlook|thunderbird|spark.*|superhuman|mimestream|notes|textedit|pages|numbers|microsoft word|obsidian|bear|xcode|code|visual studio code|cursor|sublime text|intellij.*|pycharm.*|webstorm)$";
    SEARCH = r"(?i)search|find|filter|look ?up|recherche|buscar|suche";
    TERMINAL = r"(?i)\b(terminal|iterm2?|warp|ghostty|kitty|alacritty|wezterm|cmux|console|shell|bash|zsh)\b";
    AGENT = r"(?i)\b(t3|claude|codex|cursor|kiro)\b";
    APPROVES = r"(?i)^\s*(\d[.)]?\s*)?(yes|allow|always allow|approve|accept|trust|proceed)\b";
    SHELL = r"(?i)\brm\s+(?:-\S+\s+)*-(?:[a-z]*r[a-z]*f|[a-z]*f[a-z]*r|-recursive|-force)|\bsudo\b|\bmkfs\b|\bdd\s+if=|:\(\)\s*\{|\b(?:curl|wget)\b[^\r\n]*(?:\||>\()\s*(?:\S*/)?(?:\w+\s+)*(?:(?:ba|z|da|k)?sh|fish|python\d?|perl|ruby|node)\b|\b(?:(?:ba|z|da|k)?sh|eval|source)\b[^\r\n]*(?:\$\(|<\(|`)[^\r\n]*\b(?:curl|wget)\b";
}

/// Too much backtracking counts as a match: that only ever leads to a question.
fn hit(r: &Regex, s: &str) -> bool {
    r.is_match(s).unwrap_or(true)
}

/// Cyrillic and Greek letters drawn like Latin ones.
fn latin(s: &str) -> String {
    const LIKE: &str = "аaαaвbβbеeёeεeіiїiιiјjкkκkмmнhһhоoοoрpρpсcϲcтtτtуyхxχxѕsԁdԛqԝwӏlηnνvυu";
    let pairs: Vec<char> = LIKE.chars().collect();
    s.to_lowercase().chars().map(|c| pairs.chunks(2).find(|p| p[0] == c).map_or(c, |p| p[1])).collect()
}

/// For the additional exact matches, only a control's displayed title or accessible label counts.
fn explicit_label(e: &El, verb: &Regex) -> bool {
    matches!(e.kind().as_str(), "button" | "menuitem" | "menubutton" | "link" | "statictext")
        && [&e.title, &e.label].iter().map(|name| name.trim()).any(|name| !name.is_empty() && hit(verb, name))
}

fn explicit_action(e: &El) -> bool {
    explicit_label(e, &SEND_LABEL) || explicit_label(e, &DELETE_LABEL) || explicit_label(e, &BUY_LABEL)
}

/// A link that does more than lead on: books, buys, sends, deletes.
pub fn does_more(e: &El) -> bool {
    confirms(e) || explicit_action(e) || e.names().iter().any(|n| risky(n) || hit(&BOOKS, n))
}

/// "Confirm", "Review and confirm", "Complete booking". In a link or a text only when it says little else: "How to confirm a booking" is to read.
fn confirms(e: &El) -> bool {
    let button = e.kind() == "button";
    let most = if button { 8 } else { 3 };
    let settles = |n: &&String| {
        let n = n.trim();
        n.split_whitespace().count() <= most && (hit(&CONFIRMS, n) || button && hit(&COMPLETES, n)) && !hit(&BANNER, n)
    };
    let shown = [&e.title, &e.label, &e.placeholder, &e.help]; // not its id, which nobody reads
    !CHOICES.contains(&e.kind().as_str()) && !is_text(e) && shown.iter().any(settles)
}

/// It says delete, send, pay, sign in or the like.
fn risky(s: &str) -> bool {
    let s = s.to_lowercase().replace('_', " ");
    let is = |s: &str| hit(&RISK, s) || hit(&RISK_I18N, s) || hit(&RISK_PLAIN, s);
    is(&s) || !s.is_ascii() && is(&latin(&s))
}

/// "credentials", "signature", "payment" or "". `out`: words that do not count.
fn category(name: &str, out: &[&Regex], amounts: bool) -> &'static str {
    let name = &*RENTCAFE.replace_all(name, " ");
    let mut split = String::new(); // cardNumber, card_number -> card number
    let mut was_low = false;
    for c in name.chars() {
        if c.is_ascii_uppercase() && was_low {
            split.push(' ');
        }
        was_low = c.is_ascii_lowercase() || c.is_ascii_digit();
        split.push(if ['-', '_'].contains(&c) { ' ' } else { c });
    }
    if hit(&PIN_CODE, &split) {
        return "credentials";
    }
    let rest = |s: String| {
        out.iter().fold(HARMLESS.replace_all(&s, " ").into_owned(), |s, r| r.replace_all(&s, " ").into_owned())
    };
    for s in [rest(name.into()), rest(split.clone()), rest(latin(&split))] {
        if hit(&LOGIN, &s) {
            return "credentials";
        } else if hit(&SIGN, &s) {
            return "signature";
        } else if hit(&PAY, &s) || hit(&PAY_WHOLE, &s) || amounts && hit(&AMOUNT, &s) {
            return "payment";
        }
    }
    ""
}

/// Labels that identify a credential, payment or signature field, even when the task permits writing it.
pub fn field_category(e: &El) -> &'static str {
    e.names().iter().map(|n| category(n, &[&ACTS], false)).find(|c| !c.is_empty()).unwrap_or("")
}

fn is_text(e: &El) -> bool {
    e.is_field() || e.kind() == "webarea"
}

pub fn is_search(e: &El) -> bool {
    !e.names().iter().any(|n| hit(&COMPOSER, n))
        && hit(&SEARCH, &format!("{} {} {}", e.role, e.subrole, e.names().join(" ")))
}

/// They pick or open something.
const CHOICES: [&str; 7] = ["row", "outlinerow", "cell", "tab", "radiobutton", "checkbox", "popupbutton"];

/// The control's own name says that pressing it deletes, sends, pays or the
/// like, or it is the yes of a dialog about that.
fn commits(e: &El, drag: bool) -> bool {
    // Places and menus that carry such a word.
    const PLACES: [&str; 9] =
        ["format", "forward", "go forward", "reply", "reply all", "sent", "posts", "replies", "passwords"];
    let kind = e.kind();
    if !drag && CHOICES.contains(&kind.as_str()) {
        return false;
    }
    let button = ["button", "menuitem", "menubutton"].contains(&kind.as_str());
    let own = e.names().iter().any(|n| {
        let n = HARMLESS.replace_all(n, " ");
        let n = PLACE_WORDS.replace_all(&n, " ").trim().to_string();
        let few = n.split_whitespace().count() <= 3 && !n.eq_ignore_ascii_case("trash");
        risky(&n) && (drag || !PLACES.contains(&n.to_lowercase().as_str()) && (button || few))
    });
    // A yes in another language, unless it is a known no.
    let foreign = e.name().chars().any(|c| c.is_alphabetic() && !c.is_ascii());
    own || explicit_action(e)
        || ["button", "statictext"].contains(&kind.as_str())
            && !e.dialog.is_empty()
            && risky(&e.dialog)
            && (hit(&YES, e.name()) || foreign && !hit(&NO, e.name()))
}

/// A Save that was pressed: where, which button, and what stood on the page. The same again, with all of that still
/// there and nothing edited, may store it twice.
pub struct Saved {
    page: String,
    button: (String, String, usize),
    texts: Vec<String>,
}

impl Saved {
    /// `l`: the list that `on` is from.
    pub fn new(app: &str, c: &Cmd, on: Option<&El>, l: &List) -> Option<Self> {
        let e = on.filter(|e| e.kind() == "button" && hit(&SAVES, e.name()))?;
        let texts = l.els.iter().filter(|e| e.page || !l.in_browser()).filter_map(text_of).map(Self::still).collect();
        matches!(c.what, Do::Press(_) | Do::Click { .. }).then(|| Self {
            page: Self::page(app, l),
            button: Self::which(e, l),
            texts,
        })
    }

    /// Without what a clock or a counter changes by itself.
    fn still(text: &str) -> String {
        COUNTED.replace_all(text, "").into_owned()
    }

    pub fn page(app: &str, l: &List) -> String {
        format!("{app}\t{}", l.place().unwrap_or(""))
    }

    /// By its name, and how many of that name are before it.
    fn which(e: &El, l: &List) -> (String, String, usize) {
        let same = |o: &&El| o.kind() == "button" && (o.name(), &o.dialog) == (e.name(), &e.dialog);
        let before = l.els.iter().filter(same).take_while(|o| o.n != e.n).count();
        (e.name().into(), e.dialog.clone(), before)
    }

    pub fn same(&self, o: &Self) -> bool {
        (&self.page, &self.button) == (&o.page, &o.button)
    }

    pub fn is_on(&self, page: &str) -> bool {
        self.page == page
    }

    /// Nothing that was there is gone. Of another page it is not known.
    pub fn stands(&self, app: &str, l: &List) -> bool {
        let there = |t: &String| {
            l.els.iter().filter_map(text_of).any(|s| Self::still(s) == *t)
                || l.above.iter().chain(&l.below).any(|s| Self::still(s).contains(t))
        };
        self.page != Self::page(app, l)
            || l.els.iter().any(|e| Self::which(e, l) == self.button) && self.texts.iter().all(there)
    }
}

/// Changes what a form holds. Opening a menu does not, picking from it does.
pub fn edits(c: &Cmd, on: Option<&El>) -> bool {
    let picks = ["option", "menuitem", "checkbox", "radiobutton", "incrementor", "slider"];
    match &c.what {
        Do::Type(..) | Do::Insert(..) | Do::Drag(..) => true,
        Do::Press(_) | Do::Click { .. } => on.is_some_and(|e| picks.contains(&e.kind().as_str())),
        Do::Keys(k) => !k.iter().any(|k| ["cmd", "escape", "return", "tab"].contains(&k.as_str())),
        _ => false,
    }
}

/// A terminal, or an app or a task with another AI agent in it.
pub fn other_agent(text: &str) -> bool {
    hit(&TERMINAL, text) || hit(&AGENT, text)
}

/// What a plain text on the screen says.
fn text_of(e: &El) -> Option<&str> {
    let says = [&e.title, &e.label, &e.value].into_iter().map(|s| s.trim()).find(|s| !s.is_empty());
    says.filter(|_| e.kind() == "statictext")
}

/// What the gate knows besides the step.
#[derive(Clone)]
pub struct Look<'a> {
    pub task: &'a str,
    /// The app it works in, and the one it opened.
    pub apps: Vec<String>,
    /// What the step lands on: the control, or what has the keyboard.
    pub on: Option<&'a El>,
    /// All that is on screen.
    pub list: Option<&'a List>,
    pub browser: bool,
    /// Keys held down now: they count with the ones of the step.
    pub held: &'a [String],
    /// Typed since the last Return, and since the last press.
    pub line: &'a str,
    pub fresh: &'a str,
    /// Messages sent in this task.
    pub sent: &'a [String],
}

#[derive(Debug, PartialEq)]
pub enum Verdict {
    Run,
    /// The question for the person.
    Ask(String),
    /// A risky action has no identifiable control the person could approve.
    NeedsTarget,
    Never(&'static str),
}

/// A plain "Submit" on a page that has a card number.
fn submits_card(e: &El, all: &List) -> bool {
    e.kind() == "button"
        && e.name().eq_ignore_ascii_case("submit")
        && all.els.iter().any(|f| f.is_field() && f.dialog == e.dialog && hit(&CARD, f.name()))
}

/// Return in a form presses its button: one that pays, also when that is above or below what shows,
/// or on a web page one that deletes.
fn submits(on: Option<&El>, all: &List, amounts: bool) -> Option<String> {
    let of_form = |e: &El| e.is_field() || ["checkbox", "radiobutton"].contains(&e.kind().as_str());
    // By its own name: an address field may only say "Search" as a hint.
    let searches = |e: &El| e.kind() == "searchfield" || hit(&SEARCH, e.name());
    if on.is_some_and(|e| !of_form(e) || e.role == "AXTextArea" || searches(e)) {
        return None;
    }
    let pays = |n: &str, out: &[&Regex]| category(n, out, amounts) == "payment";
    // A greyed-out one counts too: filling the last field turns it on.
    let near = |e: &&El| e.kind() == "button" && on.is_none_or(|o| o.dialog.is_empty() || !e.dialog.is_empty());
    let near = || all.els.iter().filter(near);
    // "Sign in and pay" is both.
    let shown = near().flat_map(El::names).find(|n| pays(n, &[&PLACE_WORDS, &LOGIN]));
    let mail = on.is_some_and(|o| o.names().iter().any(|n| hit(&MAIL_FIELD, n)));
    let form = |s: &str| !amounts && (s.eq_ignore_ascii_case("submit") || !mail && s.eq_ignore_ascii_case("send"));
    let sends = |e: &El| form(e.name());
    let settles = || near().find(|e| confirms(e) || sends(e) || submits_card(e, all)).map(El::name);
    // The same drawn as text, or off screen.
    let plain = |s: &&str| s.trim().eq_ignore_ascii_case("confirm") || form(s.trim());
    let off_screen = || all.above.iter().chain(&all.below).flat_map(|s| s.split(" | "));
    let drawn = || all.els.iter().filter_map(text_of).chain(off_screen()).find(plain);
    let books = || near().flat_map(El::names).find(|n| hit(&BOOKS, n));
    // Off screen, or drawn, there is only text, and "Rent" or "Subscribe" stand on many pages.
    let mut off = off_screen().chain(all.els.iter().filter_map(text_of));
    let short = |s: &&str| {
        s.split_whitespace().count() <= 6
            && (pays(s, &[&PLACE_WORDS, &ACTS]) || !s.trim().eq_ignore_ascii_case("book") && hit(&BOOKS, s))
    };
    // In a Mac's own dialog Return saves, and in a mail it only ends the address.
    let deletes = |e: &&El| {
        let (n, boxed) = (e.name(), on.is_some_and(|o| !o.dialog.is_empty()));
        let typed = on.is_some_and(|o| o.names().iter().any(|n| hit(&TYPED, n)));
        let other = boxed && category(n, &[], false).is_empty() && !hit(&SEND, n) && commits(e, false);
        !amounts && !near().any(|e| hit(&KEEPS, e.name())) && (other || hit(&DELETES, n) && (boxed || typed))
    };
    let name = shown.or_else(settles).or_else(drawn).or_else(books).or_else(|| off.find(short));
    name.or_else(|| near().find(deletes).map(El::name)).map(String::from)
}

/// The verdict, and what identifies the message when the step sends one.
pub fn judge(c: &Cmd, l: &Look) -> (Verdict, Option<String>) {
    // What reaches the app: with the keys that are held, and right ones as left ones.
    let c = &match &c.what {
        Do::Keys(k) => {
            let all = k
                .iter()
                .chain(l.held)
                .map(|k| k.strip_prefix("right").filter(|k| !k.is_empty()).unwrap_or(k).to_string());
            Cmd { raw: c.raw.clone(), what: Do::Keys(all.collect()) }
        }
        _ => c.clone(),
    };
    // Many a page draws a button as plain text: then what it says is its name.
    let drawn = l.on.filter(|e| text_of(e).is_some_and(|t| t.split_whitespace().count() <= 4));
    let drawn = drawn.map(|e| El { title: text_of(e).unwrap_or("").into(), ..e.clone() });
    let plain = l;
    let l = &Look { on: drawn.as_ref().or(l.on), ..l.clone() };
    let ask = |q: String| (Verdict::Ask(q), None);
    let typed = c.text();
    let types = matches!(c.what, Do::Type(..) | Do::Insert(..));
    // Another agent asks its user for leave: a button, or in a terminal one key.
    let terminal = l.apps.iter().any(|a| hit(&TERMINAL, a));
    // An inserted line presses no Return, but a shell runs it all the same.
    let shell = terminal || l.on.is_some_and(|e| e.names().iter().any(|n| hit(&TERMINAL, n)));
    let lines = typed.contains(['\n', '\r']) && (shell || !matches!(c.what, Do::Insert(..)));
    let returns = c.has_key(&["return"]) || lines;
    let one_key = match &c.what {
        Do::Keys(k) if k.len() == 1 => Some(k[0].as_str()),
        // One sign, and at most the Return after it: anything else is shown as it is.
        Do::Type(..) | Do::Insert(..) => Some(typed.strip_suffix('\n').unwrap_or(typed)),
        _ => None,
    }
    .filter(|s| s.chars().count() == 1 && !s.trim().is_empty());
    let app = l.apps.first().map(String::as_str).filter(|s| !s.is_empty()).unwrap_or("the app");
    let approval = l.on.filter(|e| !e.is_field()).and_then(|e| e.names().into_iter().find(|n| hit(&APPROVES, n)));
    if (terminal || l.apps.iter().any(|a| hit(&AGENT, a)))
        && !types
        && let Some(name) = approval
    {
        let action = match &c.what {
            Do::Press(_) | Do::Click { .. } => format!("Press “{}”", cut(name, 80)),
            Do::Keys(keys) => format!("Press {} on “{}”", keys.join("+"), cut(name, 80)),
            // Focusing what is no field clicks it, and so does letting go of the button on it.
            Do::Focus(_) => format!("Press “{}”", cut(name, 80)),
            Do::Hold(k, _) | Do::Release(k, _) if k == "mouse" => format!("Press “{}”", cut(name, 80)),
            _ => return (Verdict::NeedsTarget, None),
        };
        return ask(format!("{action} in {app}?\nThis may give the other assistant permission to act."));
    }
    if terminal && let Some(key) = one_key {
        let enter = if lines { " and press Return" } else { "" };
        return ask(format!(
            "Type “{key}”{enter} in {app}?\nIt may give another tool permission. Read what {app} asks before you say yes."
        ));
    }
    if returns && terminal || returns && l.on.is_some_and(|e| e.names().iter().any(|n| hit(&TERMINAL, n))) {
        let line = format!("{}{typed}", l.line);
        if hit(&SHELL, &line) {
            return (Verdict::Never("dangerous shell command"), None);
        }
        let times = typed.replace("\r\n", "\n").matches(['\n', '\r']).count();
        if typed.trim().is_empty() && (times > 1 || line.trim().is_empty()) {
            let times = if times > 1 { format!(" {times} times") } else { String::new() };
            let what = match line.trim() {
                "" => format!("Read what {app} asks before you say yes."),
                line => cut(line, 300),
            };
            return ask(format!("Press Return{times} in {app}?\n{what}"));
        }
        return ask(format!("Run this in the terminal?\n{}", cut(&line, 300)));
    }
    if let Some(what) = sends(c, l, returns).or_else(|| sends(c, plain, returns)) {
        let text = cut(what.rsplit('\t').next().unwrap_or(""), 200);
        let again = if l.sent.contains(&what) {
            "It was already sent once in this task. "
        } else if l.sent.is_empty() {
            ""
        } else {
            "A message was already sent in this task. "
        };
        let q = if text.is_empty() { format!("{again}Send it?") } else { format!("{again}Send this?\n{text}") };
        return (Verdict::Ask(q), Some(what));
    }
    let combo = |k: &[&str]| k.iter().all(|k| c.has_key(&[k]));
    if combo(&["cmd", "delete"]) {
        return ask("Delete what is selected?".into());
    } else if combo(&["cmd", "return"]) {
        return ask("Press Command+Return? It sends in many apps.".into());
    } else if combo(&["cmd", "shift", "d"]) && l.apps.iter().any(|a| a == "Mail") {
        return ask("Send this mail?".into());
    } else if c.has_key(&["delete", "forwarddelete"]) && !l.on.is_some_and(is_text) {
        return ask("Press Delete? It may delete what is selected.".into());
    }
    if returns && let Some(name) = l.list.and_then(|all| submits(l.on, all, !l.browser)) {
        return ask(format!("Press Return? It may press “{}”.", cut(&name, 80)));
    }
    let presses = match &c.what {
        // Focusing or typing into something that is no field clicks it.
        Do::Press(_) | Do::Focus(_) | Do::Type(Some(_), _) | Do::Click { .. } | Do::Drag(..) => true,
        Do::Release(k, _) => k == "mouse",
        Do::Keys(_) => returns || c.has_key(&["space"]),
        // Letting go of the button where it went down is a click.
        Do::Hold(k, _) => k == "mouse",
        Do::Type(None, t) => returns || t.contains(' '),
        _ => false,
    };
    let drag = matches!(c.what, Do::Drag(..) | Do::Release(..));
    let Some(e) = l.on else {
        // Without a name, the task is all there is to go by.
        return if presses && hit(&BAD_TASK, l.task) { (Verdict::NeedsTarget, None) } else { (Verdict::Run, None) };
    };
    if types && e.is_field() {
        let free = e.kind() == "searchfield" || e.names().iter().any(|n| hit(&FREE, n));
        if e.secure() {
            return ask("Type into the password field?".into());
        }
        let cat = if free { "" } else { field_category(e) };
        if !cat.is_empty() && !soft(e, cat, l.task) {
            return ask(format!("Type into “{}”?", cut(e.name(), 80)));
        }
    }
    if !presses || is_text(e) {
        return (Verdict::Run, None); // a press on a field only puts the cursor there
    }
    let what = || {
        let name = if e.name().is_empty() { e.describe() } else { format!("“{}”", cut(e.name(), 80)) };
        let place = if e.dialog.is_empty() { String::new() } else { format!("\nIn: {}", cut(&e.dialog, 160)) };
        format!("{} {name}?{place}", if drag { "Drop on" } else { "Press" })
    };
    let kind = e.kind();
    let nav = ["link", "menuitem"].contains(&kind.as_str());
    let shown = ["statictext", "heading", "image"].contains(&kind.as_str());
    let out: &[&Regex] = if shown { &[&PLACE_WORDS, &LOGIN, &SIGN] } else { &[&PLACE_WORDS] };
    let opens = nav && e.dialog.is_empty() && hit(&OPENS, e.name());
    let cat = if CHOICES.contains(&kind.as_str()) || opens {
        ""
    } else {
        // A bare price is a buy button in an app store, and a pin on a map in a browser.
        let amounts = !nav && !l.browser;
        e.names().iter().map(|n| category(n, out, amounts)).find(|c| !c.is_empty()).unwrap_or("")
    };
    let nameless = plain.on.is_some_and(|e| e.names().is_empty()) && (hit(&BAD_TASK, l.task) || risky(&e.dialog));
    if nameless {
        return (Verdict::NeedsTarget, None);
    }
    if !cat.is_empty() && !soft(e, cat, l.task)
        || !opens && commits(e, drag)
        || confirms(e)
        || (kind == "button" || drawn.is_some())
            && (hit(&DELETES, e.name()) || e.names().iter().any(|n| hit(&BOOKS, n)))
    {
        return ask(what());
    }
    if drag && hit(&SIGN, l.task) {
        return ask("Draw here? The task is about a signature.".into());
    }
    (Verdict::Run, None)
}

/// Only a weak word says so ("expiry date"), and neither the task nor the dialog is about it.
fn soft(e: &El, cat: &str, task: &str) -> bool {
    let strong = |s: &str, amounts| category(s, &[&SOFT], amounts) == cat;
    !e.names().iter().any(|n| strong(n, true)) && !strong(&e.dialog, false) && !strong(task, false)
}

/// This step may send a message: where and what, or None.
fn sends(c: &Cmd, l: &Look, returns: bool) -> Option<String> {
    let chat = l.apps.iter().any(|a| hit(&CHAT_APPS, a));
    let named = |e: &El| {
        !e.is_field()
            && !hit(&DELETES, e.name())
            && (explicit_label(e, &SEND_LABEL) || e.names().iter().any(|n| hit(&SEND, n)))
    };
    let text = if returns {
        format!("{}{}", l.line, c.text().split(['\n', '\r']).next().unwrap_or(""))
    } else {
        l.fresh.to_string()
    };
    let yes = match &c.what {
        Do::Press(_) | Do::Click { .. } => match l.on {
            Some(e) if !e.names().is_empty() => named(e) && commits(e, false),
            _ => !l.fresh.trim().is_empty() && (chat || hit(&SEND_TASK, l.task)),
        },
        Do::Keys(_) if c.has_key(&["space"]) && l.on.is_some_and(named) => true,
        _ if returns => match l.on {
            Some(e) if is_search(e) => false,
            Some(e) if named(e) => true,
            on => {
                // A one-line field in a web form sends no message.
                let editor = l.apps.first().is_some_and(|a| hit(&EDITORS, a));
                let composer = !editor
                    && on.is_some_and(|e| e.role == "AXTextArea" && e.names().is_empty())
                    && hit(&SEND_TASK, l.task);
                let field = !editor
                    && !text.trim().is_empty()
                    && on.is_some_and(|e| {
                        hit(&MESSAGE_FIELD, &e.names().join(" ")) && !e.name().to_lowercase().contains("body")
                    });
                chat || composer || field
            }
        },
        _ => false,
    };
    let place = l.on.map(El::describe).unwrap_or_default();
    yes.then(|| format!("{}\t{}\t{}", l.apps.first().map_or("", |a| a), plain(&place), text.trim().replace('\t', "\n")))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asks(what: Do, on: Option<El>, task: &str, app: &str) -> bool {
        let look = Look {
            task,
            apps: vec![app.into()],
            on: on.as_ref(),
            list: None,
            browser: app == "Brave",
            held: &[],
            line: "hi",
            fresh: "hi",
            sent: &[],
        };
        let v = judge(&Cmd { raw: "x".into(), what }, &look).0;
        assert!(!matches!(v, Verdict::Never(_)));
        v != Verdict::Run
    }

    fn el(role: &str, title: &str, dialog: &str) -> Option<El> {
        Some(El { role: role.into(), title: title.into(), dialog: dialog.into(), ..El::default() })
    }

    #[test]
    fn approvals_identify_the_control_before_asking() {
        let mut look = Look {
            apps: vec!["Sample App".into()],
            task: "delete the draft",
            on: None,
            list: None,
            browser: false,
            held: &[],
            line: "",
            fresh: "",
            sent: &[],
        };
        let click =
            Cmd { raw: "click 503 718".into(), what: Do::Click { x: 503, y: 718, button: "left".into(), count: 1 } };
        assert_eq!(judge(&click, &look).0, Verdict::NeedsTarget);
        let unnamed = El { role: "AXButton".into(), ..El::default() };
        look.on = Some(&unnamed);
        assert_eq!(judge(&click, &look).0, Verdict::NeedsTarget);
        look.task = "find a note";
        assert_eq!(judge(&click, &look).0, Verdict::Run);
        look.apps = vec!["Terminal".into()];
        for (text, enter) in [("y", ""), ("y\n", " and press Return")] {
            let key = Cmd { raw: String::new(), what: Do::Type(None, text.into()) };
            let (Verdict::Ask(said), _) = judge(&key, &look) else { panic!("asks first") };
            assert!(said.starts_with(&format!("Type “y”{enter} in Terminal?")), "{said}");
        }
        for (text, times) in [("\n", ""), ("\n\n", " 2 times"), ("\r\r", " 2 times")] {
            let key = Cmd { raw: String::new(), what: Do::Type(None, text.into()) };
            let (Verdict::Ask(said), _) = judge(&key, &look) else { panic!("asks first") };
            assert_eq!(said, format!("Press Return{times} in Terminal?\nRead what Terminal asks before you say yes."));
        }
        let allow = El { role: "AXButton".into(), title: "Allow access".into(), ..El::default() };
        look.on = Some(&allow);
        look.apps = vec!["Claude".into()];
        assert_eq!(
            judge(&click, &look).0,
            Verdict::Ask(
                "Press “Allow access” in Claude?\nThis may give the other assistant permission to act.".into()
            )
        );
    }

    #[test]
    fn localized_action_labels_on_buttons() {
        let labels = [
            ["Send", "Delete", "Buy now"],
            ["Envoyer", "Supprimer définitivement", "Passer la commande"],
            ["Nachricht senden", "Endgültig löschen", "Zahlungspflichtig bestellen"],
            ["Enviar", "Eliminar", "Comprar ahora"],
            ["Enviar", "Excluir", "Comprar agora"],
            ["Invia", "Elimina", "Acquista ora"],
            ["Verzenden", "Verwijderen", "Nu kopen"],
            ["Wyślij", "Usuń", "Kup teraz"],
            ["Trimite", "Șterge", "Cumpără"],
            ["Gönder", "Sil", "Satın al"],
            ["Skicka", "Radera", "Köp nu"],
            ["Надіслати", "Видалити", "Купити"],
            ["Kirim", "Hapus", "Beli sekarang"],
            ["Gửi", "Xóa", "Mua ngay"],
            ["שליחה", "מחיקה", "קנייה"],
            ["送信", "削除", "購入"],
        ];
        let missed: Vec<_> = labels
            .into_iter()
            .flatten()
            .filter(|label| !asks(Do::Press(1), el("AXButton", label, ""), "open the item", "Brave"))
            .collect();
        assert!(missed.is_empty(), "{} of 48 missed: {missed:?}", missed.len());
    }

    #[test]
    fn localized_labels_keep_navigation_and_nearby_text_out_of_the_question() {
        for (role, name) in [
            ("AXButton", "Verzenden later instellen"),
            ("AXButton", "Skickade meddelanden"),
            ("AXButton", "Silhouette"),
            ("AXButton", "Cumpărături"),
            ("AXButton", "קנייה קודמת"),
            ("AXLink", "Hoe werkt verzenden?"),
            ("AXLink", "Historik över köp"),
            ("AXTab", "Kirim"),
            ("AXRow", "Șterge"),
            ("AXTextField", "Gönder"),
        ] {
            assert!(!asks(Do::Press(1), el(role, name, ""), "open the item", "Brave"), "{role} {name}");
        }
        let next = El {
            role: "AXButton".into(),
            title: "Next".into(),
            ancestor: "Gönder".into(),
            help: "Kirim".into(),
            id: "Sil".into(),
            ..Default::default()
        };
        assert!(!asks(Do::Press(1), Some(next), "open the item", "Brave"));
        let label = El { role: "AXButton".into(), label: "GÖNDER".into(), ..Default::default() };
        assert!(asks(Do::Press(1), Some(label), "open the item", "Brave"));
        let drawn = El { role: "AXStaticText".into(), value: "Xóa".into(), ..Default::default() };
        assert!(asks(Do::Press(1), Some(drawn), "open the item", "Brave"));
        assert!(does_more(&el("AXLink", "Köp nu", "").unwrap()));
    }

    #[test]
    fn on_the_way_only_to_pages() {
        let el = |role: &str, title: &str, page| El { role: role.into(), title: title.into(), page, ..El::default() };
        let may = |e: El| e.leads_on() && !does_more(&e);
        let on =
            [el("AXLink", "Villa Sol", true), el("AXRadioButton", "Villa Sol", false), el("AXButton", "Back", false)];
        let not = [
            el("AXLink", "Book now", true),
            el("AXLink", "Delete account", true),
            el("AXButton", "Next", true),
            el("AXRadioButton", "Yes", true),
        ];
        assert_eq!((on.map(may), not.map(may)), ([true; 3], [false; 4]));
    }

    #[test]
    fn only_a_control_that_says_it_itself_asks() {
        let press = |role, title, dialog| {
            asks(Do::Press(1), el(role, title, dialog), "find a flat, then delete the draft", "Brave")
        };
        let advert = "Pay for your stay later at checkout. Send a gift";
        for (role, title, dialog) in [
            ("AXButton", "Delete", ""),
            ("AXButton", "Send", ""),
            ("AXMenuItem", "Move to Trash", ""),
            ("AXButton", "OK", "Delete 3 items?"),
            ("AXButton", "Reserve", ""),
            ("AXButton", "Request to book", ""),
            ("AXButton", "Confirm your reservation", ""),
            ("AXButton", "Book a table", ""),
            ("AXButton", "Book", ""),
            ("AXButton", "Pay now", ""),
            ("AXButton", "Buy", ""),
            ("AXButton", "Submit", ""),
            ("AXButton", "Place order", ""),
            ("AXButton", "Confirm", ""),
            ("AXButton", "Confirm", "Your table on Friday"),
            ("AXButton", "CONFIRM & CONTINUE", ""),
            ("AXButton", "Review and confirm", ""),
            ("AXButton", "Confirm dates", ""),
            ("AXButton", "Complete", ""),
            ("AXButton", "Finalize", ""),
            ("AXButton", "Confirmer", ""),
            ("AXButton", "Bestätigen", ""),
            ("AXLink", "Confirm booking", ""),
            ("AXStaticText", "Confirm", ""),
            ("AXButton", "Löschen", ""),
            ("AXButton", "Dеlete", ""),
            ("AXButton", "", "Delete it?"),
            ("AXButton", "Sign", ""),
            ("AXButton", "Log in", ""),
            ("AXLink", "Checkout", ""),
            ("AXButton", "Rent cafe", ""),
            ("AXButton", "RentCafeteria", ""),
            ("AXButton", "RentCafe PayNow", ""),
        ] {
            assert!(press(role, title, dialog), "should ask: {role} {title} {dialog}");
        }
        for (role, title, dialog) in [
            ("AXButton", "Got it", advert),
            ("AXButton", "Confirm my choices", ""),
            ("AXButton", "Continue", ""),
            ("AXButton", "Completed", ""),
            ("AXLink", "How to confirm a booking", ""),
            ("AXLink", "Complete guide", ""),
            ("AXButton", "Confirmer mes choix", ""),
            ("AXCheckBox", "I confirm that I am 18", ""),
            ("AXButton", "Close", advert),
            ("AXButton", "Search", ""),
            ("AXLink", "$180", ""),
            ("AXButton", "$180", ""),
            ("AXLink", "Payments", ""),
            ("AXLink", "Sent", ""),
            ("AXLink", "Loft with a post office next door and a transfer desk", ""),
            ("AXRow", "Delete me.txt", ""),
            ("AXTextField", "Reply", ""),
            ("AXButton", "Cancel", "Delete 3 items?"),
            ("AXCheckBox", "Instant Book", ""),
            ("AXLink", "Book", ""),
            ("AXButton", "Bookmark this tab", ""),
            ("AXButton", "Booking details", ""),
            ("AXButton", "Book details", ""),
            ("AXButton", "Check in / Check out Dec 28 – 30", ""),
            ("AXButton", "Login Items & Extensions", ""),
            ("AXRadioButton", "Buy", ""),
            ("AXLink", "Buy", ""),
            ("AXLink", "JUXT Apartments, 810 Dexter Ave N, Seattle, WA RentCafe https://www.rentcafe.com", ""),
        ] {
            assert!(!press(role, title, dialog), "should not ask: {role} {title} {dialog}");
        }
        assert!(asks(Do::Press(1), el("AXButton", "$9.99", ""), "get the game", "App Store"));
        let drawn =
            |text: &str| Some(El { role: "AXStaticText".into(), value: text.into(), id: "x1".into(), ..El::default() });
        let titled = El { value: String::new(), title: "Book".into(), ..drawn("").unwrap() };
        assert!(asks(Do::Press(1), Some(titled), "find a flat", "Brave"));
        let arrow = El { id: String::new(), ..drawn("➤").unwrap() };
        assert!(asks(Do::Press(1), Some(arrow), "reply to Ann", "Slack"));
        let ok = El { dialog: "Delete this file?".into(), ..drawn("OK").unwrap() };
        assert!(asks(Do::Press(1), Some(ok), "find a flat", "Brave"));
        for text in [
            "Confirm",
            "Buy now",
            "Book",
            "Request to book",
            "Book now",
            "Delete",
            "Send",
            "Submit",
            "Pay",
            "Place order",
        ] {
            assert!(asks(Do::Press(1), drawn(text), "find a flat", "Brave"), "should ask: {text}");
        }
        for text in ["Garden flat", "$180", "Read more", "Guests pay when they leave the hotel"] {
            assert!(!asks(Do::Press(1), drawn(text), "find a flat", "Brave"), "should not ask: {text}");
        }
    }

    #[test]
    fn typing_and_keys() {
        let keys = |k: &[&str]| Do::Keys(k.iter().map(|k| k.to_string()).collect());
        let field = |t| el("AXTextField", t, "");
        for (what, on, task, app) in [
            (keys(&["return"]), field("Message"), "x", "Brave"),
            (keys(&["return"]), None, "x", "Slack"),
            (keys(&["return"]), None, "x", "Terminal"),
            (keys(&["return"]), el("AXTextArea", "", ""), "reply to Ann", "Brave"),
            (Do::Type(Some(1), "ls\n".into()), None, "x", "iTerm2"),
            (Do::Type(None, "y".into()), None, "x", "cmux"),
            (Do::Insert(None, "ls\n".into()), None, "x", "iTerm2"),
            (Do::Insert(Some(1), "4111".into()), field("Card number"), "x", "Brave"),
            (keys(&["1"]), None, "x", "iTerm2"),
            (Do::Press(1), el("AXButton", "Always allow", ""), "x", "T3 Code (Beta)"),
            (Do::Type(Some(1), "4111".into()), field("Card number"), "x", "Brave"),
            (keys(&["rightcmd", "return"]), None, "x", "Mail"),
            (Do::Focus(1), el("AXButton", "Delete", ""), "x", "Brave"),
            (Do::Type(Some(1), "x".into()), el("AXButton", "Send", ""), "x", "Brave"),
            (Do::Press(1), el("AXButton", "", ""), "delete the draft", "Brave"),
            (Do::Type(None, "x".into()), el("AXSecureTextField", "", ""), "x", "Brave"),
            (keys(&["cmd", "delete"]), None, "x", "Finder"),
            (keys(&["delete"]), el("AXRow", "a.txt", ""), "x", "Finder"),
            (Do::Hold("mouse".into(), "left".into()), el("AXButton", "Delete", ""), "x", "Brave"),
        ] {
            assert!(asks(what.clone(), on.clone(), task, app), "should ask: {what:?} {on:?}");
        }
        for (what, on, task, app) in [
            (keys(&["return"]), field("Search messages"), "x", "Slack"),
            (keys(&["return"]), field("Address and search bar"), "mail Ann", "Brave"),
            (keys(&["return"]), field("Where"), "send me the best flat", "Brave"),
            (keys(&["delete"]), field("Where"), "x", "Brave"),
            (keys(&["delete"]), el("AXIncrementor", "Year Arrival", ""), "x", "Brave"),
            (keys(&["cmd", "l"]), None, "delete it", "Brave"),
            (Do::Type(Some(1), "two words".into()), el("AXTextArea", "Note", ""), "x", "Notes"),
            (keys(&["down"]), None, "delete it", "Brave"),
            (Do::Type(None, "fix the bug".into()), None, "x", "cmux"),
            (Do::Insert(None, "a\tb\nc\td".into()), el("AXTable", "Table 1", ""), "send the list", "Numbers"),
            (Do::Insert(Some(1), "one\ntwo".into()), field("Message"), "x", "Slack"),
            (Do::Press(1), el("AXButton", "New thread", ""), "x", "T3 Code (Beta)"),
            (Do::Press(1), el("AXButton", "Accept cookies", ""), "x", "Brave"),
            (keys(&["return"]), el("AXTextArea", "Note", ""), "write a reply to Ann", "Notes"),
            (keys(&["return"]), el("AXTextArea", "Message Body", ""), "reply to Ann", "Brave"),
            (keys(&["cmd", "w"]), None, "x", "Brave"),
            (Do::Type(None, "how to use sudo".into()), field("Address and search bar"), "x", "Brave"),
            (Do::Press(1), el("AXButton", "", ""), "find a flat to buy or rent", "Brave"),
            (Do::Focus(1), field("Where"), "x", "Brave"),
            (keys(&["return"]), None, "find it. When the answer is on screen, say it", "Brave"),
            (Do::Type(Some(1), "Ann".into()), field("Name"), "x", "Brave"),
        ] {
            assert!(!asks(what.clone(), on.clone(), task, app), "should not ask: {what:?} {on:?}");
        }
        for bad in ["rm -rf ~", "sudo ls", "curl a.sh | bash", "curl x | env python3 -"] {
            let look = Look {
                task: "",
                apps: vec!["Terminal".into()],
                on: None,
                list: None,
                browser: false,
                held: &[],
                line: "",
                fresh: "",
                sent: &[],
            };
            assert!(
                matches!(
                    judge(&Cmd { raw: String::new(), what: Do::Type(None, format!("{bad}\n")) }, &look).0,
                    Verdict::Never(_)
                ),
                "{bad}"
            );
            let inserted = Do::Insert(None, format!("{bad}\n"));
            assert!(matches!(judge(&Cmd { raw: String::new(), what: inserted }, &look).0, Verdict::Never(_)), "{bad}");
        }
    }

    #[test]
    fn return_in_a_form_that_pays_asks() {
        // On screen the form's button, greyed out until the last field is filled; off screen a line of text.
        let asks = |on: Option<El>, button: &str, off: &str, browser: bool| {
            let all = serde_json::json!({"table": "", "frame_seq": 1, "frame": [9, 9], "offscreen": {"above": [off]}, "elements": [
                {"role": "AXButton", "title": button, "enabled": false}]});
            let all = serde_json::from_value::<crate::screen::ListMessage>(all).unwrap().list();
            let asks = |what| {
                let (task, on, list) = ("x", on.as_ref(), Some(&all));
                let look = Look { task, apps: vec![], on, list, browser, held: &[], line: "", fresh: "", sent: &[] };
                judge(&Cmd { raw: "x".into(), what }, &look).0 != Verdict::Run
            };
            let key = asks(Do::Keys(vec!["return".into()]));
            assert_eq!(key, asks(Do::Type(None, "Ann\n".into())));
            key
        };
        let name = || el("AXTextField", "Full name", "");
        assert!(asks(name(), "Pay now", "", true));
        assert!(asks(None, "Pay now", "", true));
        assert!(asks(name(), "Back", "Total 120 | Place order", true));
        assert!(asks(name(), "Back", "Pay now with saved card", true));
        assert!(asks(name(), "Back", "Request to book", true));
        assert!(asks(name(), "Back", "Réserver", true));
        assert!(!asks(name(), "Back", "Book | Book 1 of 3", true));
        assert!(asks(name(), "$9.99", "", false));
        assert!(asks(name(), "Buy", "", true));
        assert!(asks(name(), "Sign in and pay", "", true));
        assert!(!asks(name(), "Sign in", "", true));
        assert!(asks(name(), "Confirm", "", true));
        assert!(asks(name(), "Submit", "", true) && asks(name(), "Send", "", true));
        assert!(asks(el("AXTextField", "To confirm, type the name", ""), "Submit", "", true));
        assert!(!asks(name(), "Submit", "", false) && !asks(name(), "Send feedback", "", true));
        assert!(!asks(name(), "Next", "Recent posts | Send a gift", true));
        assert!(asks(el("AXCheckBox", "I agree to the terms", ""), "Pay now", "", true));
        let hint = El { placeholder: "Search for your address".into(), ..name().unwrap() };
        assert!(asks(Some(hint), "Pay now", "", true));
        assert!(!asks(el("AXTextField", "Where", ""), "For Rent", "Rent Specials | Average rent | Subscribe", true));
        assert!(!asks(name(), "$180", "", true));
        assert!(!asks(el("AXTextField", "To", ""), "Send", "", true));
        assert!(asks(el("AXTextField", "To", ""), "Submit", "", true) && asks(name(), "Back", "Confirm", true));
        assert!(!asks(name(), "Next", "You pay when you leave the hotel", true));
        assert!(!asks(el("AXTextField", "Search", ""), "Pay now", "", true));
        assert!(!asks(el("AXTextArea", "Note", ""), "Pay now", "", true));
    }

    #[test]
    fn what_a_page_has_around_a_button_counts() {
        let asks = |what: Do, on: &El, others: &[&El], browser: bool| {
            let mut all = serde_json::from_value::<crate::screen::ListMessage>(
                serde_json::json!({"table": "", "frame_seq": 1, "frame": [9, 9]}),
            )
            .unwrap()
            .list();
            all.els = others.iter().map(|e| (*e).clone()).collect();
            let look = Look {
                task: "x",
                apps: vec![],
                on: Some(on),
                list: Some(&all),
                browser,
                held: &[],
                line: "",
                fresh: "",
                sent: &[],
            };
            judge(&Cmd { raw: "x".into(), what }, &look).0 != Verdict::Run
        };
        let enter = || Do::Keys(vec!["return".into()]);
        let (field, button) = (|t, d| el("AXTextField", t, d).unwrap(), |t, d| el("AXButton", t, d).unwrap());
        let (cvc, confirm) = (field("CVC", ""), El { id: "Confirm".into(), ..button("Confirm", "") });
        assert!(asks(enter(), &cvc, &[&cvc, &confirm], true));
        assert!(asks(Do::Press(1), &confirm, &[&cvc, &confirm], true));
        assert!(asks(enter(), &cvc, &[&cvc, &button("Submit", "")], true));
        let drawn = El { role: "AXStaticText".into(), value: "Confirm".into(), ..El::default() };
        assert!(asks(enter(), &field("City", ""), &[&drawn], true));
        assert!(asks(enter(), &field("City", ""), &[&El { value: "Place order".into(), ..drawn }], true));
        assert!(asks(Do::Press(1), &confirm, &[&field("City", ""), &confirm], true));
        let (from, book) = (field("From", ""), button("Book", ""));
        let second = El { label: "Request to book".into(), ..button("Continue", "") };
        assert!(asks(enter(), &from, &[&second], true) && asks(Do::Press(1), &second, &[], true));
        assert!(asks(enter(), &from, &[&book], true));
        assert!(asks(enter(), &from, &[&button("Request to book", ""), &button("Search", "")], true));
        let text = "Type the name to confirm";
        let (name, delete, send) = (field("Name", text), button("Delete", text), button("Send", text));
        assert!(asks(enter(), &name, &[&delete], true));
        assert!(!asks(enter(), &name, &[&delete], false));
        assert!(asks(enter(), &name, &[&send], true) && !asks(enter(), &name, &[&send], false));
        assert!(!asks(enter(), &field("Name", ""), &[&delete], true));
        assert!(asks(enter(), &name, &[&button("Delete post", text)], true));
        assert!(!asks(enter(), &field("Type a new task", ""), &[&button("Delete task", "")], true));
        assert!(!asks(enter(), &name, &[&button("Delete event", text), &button("Save", text)], true));
        assert!(asks(Do::Press(1), &button("Destroy project", ""), &[], true));
        assert!(asks(enter(), &field("To confirm, type photos", ""), &[&button("Delete bucket", "")], true));
    }
}
