//! What the app sends about the screen: pictures, and the list of controls.

use std::collections::BTreeSet;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::rc::Rc;
use std::time::Instant;

use serde::Deserialize;

const FIELDS: [&str; 5] = ["textfield", "textarea", "searchfield", "combobox", "incrementor"];
/// And the fields.
const PRESSABLE: [&str; 11] = [
    "button",
    "checkbox",
    "radiobutton",
    "menubutton",
    "popupbutton",
    "link",
    "disclosuretriangle",
    "tab",
    "securetextfield",
    "cell",
    "row",
];

pub struct Frame {
    pub seq: i64,
    /// On the desktop clock, comparable to the time a step was posted.
    pub captured: f64,
    pub jpeg: Vec<u8>,
    pub w: i64,
    pub h: i64,
    /// Its pixels, once someone asked.
    pub open: std::cell::OnceCell<Option<image::DynamicImage>>,
}

impl Frame {
    /// The pixels of a part of it.
    pub fn crop(&self, x: i64, y: i64, r: i64, b: i64) -> Option<image::DynamicImage> {
        let (x, y, r, b) = (x.max(0), y.max(0), r.min(self.w), b.min(self.h));
        if r <= x || b <= y {
            return None;
        }
        let open = || image::load_from_memory_with_format(&self.jpeg, image::ImageFormat::Jpeg).ok();
        Some(self.open.get_or_init(open).as_ref()?.crop_imm(x as u32, y as u32, (r - x) as u32, (b - y) as u32))
    }
}

/// Width and height from a JPEG's header.
pub fn jpeg_size(b: &[u8]) -> Option<(i64, i64)> {
    let jpeg = image::ImageReader::with_format(std::io::Cursor::new(b), image::ImageFormat::Jpeg);
    jpeg.into_dimensions().ok().map(|(w, h)| (w.into(), h.into()))
}

/// One control. Its text comes from the app on screen and is not trusted.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct El {
    pub n: i64,
    pub role: String,
    pub subrole: String,
    pub x: i64,
    pub y: i64,
    pub w: i64,
    pub h: i64,
    pub title: String,
    pub label: String,
    pub placeholder: String,
    pub id: String,
    pub value: String,
    pub help: String,
    /// The nearest named thing around it.
    pub ancestor: String,
    /// The words of the dialog it is in.
    pub dialog: String,
    /// The open menu, popover, sheet or dialog it is in.
    pub layer: String,
    pub enabled: Option<bool>,
    /// On a web page, not one of the browser's own controls.
    pub page: bool,
}

/// The role and name of each control.
pub type Names = BTreeSet<(String, String)>;

/// One line of printable text, so "Se\u{200b}nd" reads as Send.
pub fn clean(s: &str, max: usize) -> String {
    let shown = s.chars().filter(|c| !unseen(*c)).map(|c| if c.is_control() { ' ' } else { c }).collect::<String>();
    cut(&shown.split_whitespace().collect::<Vec<_>>().join(" "), max)
}

/// Characters a page can hide inside a word.
fn unseen(c: char) -> bool {
    matches!(c, '\u{ad}' | '\u{34f}' | '\u{61c}' | '\u{180b}'..='\u{180f}' | '\u{200b}'..='\u{200f}'
        | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{3164}' | '\u{fe00}'..='\u{fe0f}' | '\u{feff}' | '\u{ffa0}')
}

pub fn cut(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

pub fn quote(s: &str) -> String {
    let s = s.replace('\\', "\\\\").replace('"', "\\\"").replace('\n', "\\n").replace('\t', "\\t");
    format!("\"{s}\"")
}

impl El {
    /// A link, a tab of the browser or Back: pressing it leads to a page and does no more.
    pub fn leads_on(&self) -> bool {
        let tab = ["tab", "radiobutton"].contains(&self.kind().as_str()) && !self.page;
        tab || self.kind() == "link" || !self.page && ["Back", "Go back"].contains(&self.name())
    }

    fn tidy(mut self) -> El {
        if self.secure() {
            // Named by role and place only.
            let (n, x, y, w, h) = (self.n, self.x, self.y, self.w, self.h);
            return El { n, x, y, w, h, role: "AXSecureTextField".into(), ..El::default() };
        }
        let long = if self.role == "AXTextArea" || is_address(self.name()) {
            2000
        } else if self.role == "AXStaticText" {
            400
        } else {
            200
        };
        self.value = clean(&self.value, long);
        for t in [
            &mut self.title,
            &mut self.label,
            &mut self.placeholder,
            &mut self.id,
            &mut self.help,
            &mut self.ancestor,
            &mut self.dialog,
        ] {
            *t = clean(t, 200);
        }
        // Chromium adds what a tab uses, and that changes all the time.
        let tab = !self.page && self.role == "AXRadioButton";
        for t in [&mut self.title, &mut self.label].into_iter().filter(|_| tab) {
            if let Some((name, _)) = t.split_once(" - Memory usage - ") {
                *t = name.into();
            }
        }
        self
    }

    pub fn secure(&self) -> bool {
        let r = format!("{}{}", self.role, self.subrole).to_lowercase();
        r.contains("secure") || r.contains("password")
    }

    /// AXTextField -> textfield
    pub fn kind(&self) -> String {
        let r = self.role.strip_prefix("AX").unwrap_or(&self.role).to_lowercase();
        if r.is_empty() { "element".into() } else { r }
    }

    fn own_names(&self) -> impl Iterator<Item = &str> {
        [&self.title, &self.label, &self.placeholder, &self.help, &self.id]
            .into_iter()
            .map(|s| s.trim())
            .filter(|s| !s.is_empty())
    }

    pub fn name(&self) -> &str {
        self.own_names().next().unwrap_or("")
    }

    /// All its names, or what it sits in when it has none.
    pub fn names(&self) -> Vec<&str> {
        let own: Vec<&str> = self.own_names().collect();
        if own.is_empty() && !self.ancestor.is_empty() { vec![&self.ancestor] } else { own }
    }

    pub fn describe(&self) -> String {
        match (self.name(), self.ancestor.as_str()) {
            ("", "") => self.kind(),
            ("", a) => format!("{} in {}", self.kind(), quote(&cut(a, 80))),
            (n, _) => format!("{} {}", self.kind(), quote(&cut(n, 80))),
        }
    }

    /// Text that is only to read.
    fn is_text(&self) -> bool {
        self.role == "AXStaticText"
    }

    fn text(&self) -> &str {
        if self.value.is_empty() { self.name() } else { &self.value }
    }

    fn named(&self) -> String {
        cut(self.name(), 100)
    }

    /// `#2 button "Search"`, and what it holds.
    fn shown(&self) -> String {
        let name = self.name();
        let mut s = format!("#{} {}", self.n, self.kind());
        if !name.is_empty() {
            s += &format!(" {}", quote(&self.named()));
        }
        if !self.value.is_empty() && self.value != name {
            let most = if is_address(name) {
                400
            } else if ["AXStaticText", "AXTextArea"].contains(&self.role.as_str()) {
                2000
            } else {
                60
            };
            let more = if self.value.chars().count() > most && most == 400 { "…" } else { "" };
            s += &format!(" = {}", quote(&format!("{}{more}", cut(&self.value, most))));
        }
        if self.enabled == Some(false) {
            s += " (disabled)";
        }
        s
    }

    pub fn center(&self) -> (i64, i64) {
        (self.x + self.w / 2, self.y + self.h / 2)
    }

    pub fn is_field(&self) -> bool {
        FIELDS.contains(&self.kind().as_str()) || self.secure()
    }

    /// The same control, wherever it is and whatever it holds.
    pub fn same(&self, o: &El) -> bool {
        (&self.role, self.names(), &self.dialog) == (&o.role, o.names(), &o.dialog)
    }

    pub fn near(&self, o: &El, dy: i64) -> bool {
        self.role == o.role && (self.x - o.x).abs() < 40 && (self.y - o.y).abs() < dy
    }
}

pub fn is_address(name: &str) -> bool {
    let name = name.to_lowercase();
    // Chromium's, Safari's and Firefox's.
    ["address and search", "smart search field", "or enter address"].iter().any(|n| name.contains(n))
}

#[derive(Debug, Clone)]
pub struct List {
    pub window_token: Option<u64>,
    pub pointed: Option<i64>,
    pub table: String,
    pub frame_seq: i64,
    pub w: i64,
    pub h: i64,
    pub els: Vec<El>,
    pub truncated: bool,
    /// Text of the page above and below what shows.
    pub above: Vec<String>,
    pub below: Vec<String>,
    /// When it came, and when the app last said that it still holds.
    pub t: Instant,
    pub read: Instant,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Offscreen {
    above: Vec<String>,
    below: Vec<String>,
}

#[derive(Deserialize)]
pub struct ListMessage {
    #[serde(default)]
    pub window_token: Option<u64>,
    #[serde(default)]
    pub pointed: Option<i64>,
    pub table: String,
    pub frame_seq: i64,
    pub frame: (i64, i64),
    #[serde(default)]
    pub unchanged: bool,
    #[serde(default)]
    truncated: bool,
    #[serde(default)]
    offscreen: Offscreen,
    #[serde(default)]
    elements: Vec<El>,
}

impl ListMessage {
    pub fn list(self) -> List {
        let (w, h) = self.frame;
        let text = |lines: Vec<String>| lines.iter().map(|l| clean(l, 6000)).filter(|l| !l.is_empty()).collect();
        List {
            window_token: self.window_token,
            pointed: self.pointed,
            table: self.table,
            frame_seq: self.frame_seq,
            w,
            h,
            truncated: self.truncated,
            els: self.elements.into_iter().map(El::tidy).collect(),
            above: text(self.offscreen.above),
            below: text(self.offscreen.below),
            t: Instant::now(),
            read: Instant::now(),
        }
    }
}

impl List {
    pub fn get(&self, n: i64) -> Option<&El> {
        self.els.iter().find(|e| e.n == n)
    }

    /// The smallest control under a point.
    pub fn at(&self, x: i64, y: i64) -> Option<&El> {
        let inside = |e: &&El| (e.x..e.x + e.w).contains(&x) && (e.y..e.y + e.h).contains(&y);
        self.els.iter().filter(inside).min_by_key(|e| (e.w * e.h, e.n))
    }

    /// The browser's own buttons and bookmarks, on every screen: the model gets those it needs, those
    /// that the task names, and what came up since, such as a question of the browser.
    fn aside(&self, e: &El, task: &str, before: Option<&Names>) -> bool {
        let name = words(e.name());
        let button = ["button", "popupbutton", "menubutton"].contains(&e.kind().as_str());
        // As Chromium, Safari and Firefox call them.
        let needed = "back|go back|forward|go forward|reload|stop|close|new tab|open a new tab|tab search|tab overview|list all tabs|allow|block|keep|discard|restore|dismiss|cancel|ok|not now";
        let needed = needed
            .split('|')
            .any(|n| name.strip_prefix(n).is_some_and(|more| more.is_empty() || more.starts_with(' ')));
        let new = before.is_some_and(|b| !b.contains(&(e.role.clone(), e.name().into())));
        !e.page && e.layer.is_empty() && button && !needed && !new && !says(task, &name)
    }

    fn shown(&self, task: &str, before: Option<&Names>) -> Vec<&El> {
        // Without a page all of it may be the browser's own, such as its settings.
        let web = self.in_browser() && self.els.iter().any(|e| e.page) && !says(task, "bookmark");
        let shown = |e: &&El| e.name() != "WindowSharingSessionButton" && !(web && self.aside(e, task, before));
        self.els.iter().filter(shown).collect()
    }

    /// For the model, with a picture: `#2 button "Search" @734,144`.
    pub fn lines(&self, task: &str, before: Option<&Names>) -> Vec<String> {
        let line = |e: &El| {
            let layer = if e.layer.is_empty() { String::new() } else { format!(" (in open {})", e.layer) };
            let ((x, y), text) = (e.center(), e.shown());
            format!("{text}{layer} @{x},{y}")
        };
        self.shown(task, before).into_iter().map(line).collect()
    }

    fn visual_rows(&self, task: &str, before: Option<&Names>) -> Vec<Vec<&El>> {
        let mut els = self.shown(task, before);
        let inside = |t: &El, e: &El| {
            let (x, y) = t.center();
            (e.x..=e.x + e.w).contains(&x) && (e.y..=e.y + e.h).contains(&y)
        };
        // The text on a button or link stands in its name already.
        let named: Vec<(&El, String)> = els.iter().filter(|e| !e.is_text()).map(|e| (*e, words(&e.named()))).collect();
        let twice = |t: &El| t.is_text() && named.iter().any(|(e, name)| inside(t, e) && says(name, t.text()));
        els.retain(|e| !twice(e));
        els.sort_by_key(|e| (e.layer.is_empty(), e.center().1));
        let mut rows: Vec<Vec<&El>> = vec![];
        for e in els {
            match rows.last_mut() {
                Some(r) if r[0].layer == e.layer && e.center().1 - r[0].center().1 <= 8 => r.push(e),
                _ => rows.push(vec![e]),
            }
        }
        for r in &mut rows {
            r.sort_by_key(|e| e.center().0);
        }
        rows
    }

    /// For the model, without a picture: as it stands on the screen.
    pub fn rows(&self, task: &str, before: Option<&Names>) -> Vec<String> {
        let row = |r: Vec<&El>| {
            let layer = if r[0].layer.is_empty() { String::new() } else { format!("(in open {}) ", r[0].layer) };
            // In quotes, so that a text of the app does not pass for a line of ours.
            // Where it is across: without that a table with empty cells cannot be read.
            let one = |e: &&El| {
                let text = if e.is_text() { quote(e.text()) } else { e.shown() };
                format!("{text} @{}", e.center().0)
            };
            layer + &r.iter().map(one).collect::<Vec<_>>().join(" | ")
        };
        self.visual_rows(task, before).into_iter().map(row).collect()
    }

    /// The one control `name` means, or why there is none. `how`: press, fill or pick.
    pub fn find(&self, how: &str, name: &str) -> Result<i64, String> {
        let want = words(name);
        let mut hits = vec![];
        for e in self.els.iter().filter(|e| !want.is_empty() && e.enabled != Some(false)) {
            let kind = e.kind();
            let fits = match how {
                "pick" => ["menu", "popover"].contains(&e.layer.as_str()) || kind == "option",
                "fill" => FIELDS.contains(&kind.as_str()),
                _ => PRESSABLE.contains(&kind.as_str()) || FIELDS.contains(&kind.as_str()),
            };
            let mut label = words(e.name());
            // A web list shows an option twice: the page's own copy has only a value.
            let bare = label.is_empty();
            if bare && how == "pick" {
                label = words(&e.value);
            }
            // A button must have exactly this name ("Delete" is not "Delete all"); an option may say more.
            if fits && label == want {
                hits.push(((0, bare), e.n));
            } else if fits && how == "pick" && says(&label, name) {
                hits.push(((1, bare), e.n));
            }
        }
        let best = hits.iter().map(|h| h.0).min().ok_or("not found")?;
        let same: Vec<i64> = hits.iter().filter(|h| h.0 == best).map(|h| h.1).collect();
        match same[..] {
            [n] => Ok(n),
            _ => Err(format!("{} controls match", same.len())),
        }
    }

    /// What is there, not what fields hold.
    pub fn names(&self) -> Names {
        let name =
            |e: &El| if e.name().is_empty() && e.kind() == "statictext" { e.value.clone() } else { e.name().into() };
        self.els.iter().map(|e| (e.role.clone(), name(e))).collect()
    }

    /// All text of the page itself, without the browser around it and what fields hold.
    pub fn page(&self) -> Vec<&str> {
        let els = self.els.iter().filter(|e| e.page && !e.is_field()).flat_map(|e| [e.name(), &e.value]);
        els.chain(self.above.iter().chain(&self.below).map(String::as_str)).collect()
    }

    /// Where the page has a line that is just `name`: -1 above what shows, 1 below, 0 nowhere.
    pub fn side(&self, name: &str) -> i64 {
        let want = words(name);
        let has = |lines: &[String]| {
            !want.is_empty() && lines.iter().any(|l| words(l) == want || l.split(" | ").any(|p| words(p) == want))
        };
        if has(&self.below) {
            1
        } else if has(&self.above) {
            -1
        } else {
            0
        }
    }

    /// `text` as it stands on the page, on or off the screen, sign for sign. Not in a field: that may be typed by us.
    pub fn stands(&self, text: &str) -> Option<String> {
        // Sign for sign the same length, so that a place in one is the place in the other.
        let plain = |s: &str| s.replace(['“', '”', '„'], "\"").replace(['‘', '’'], "'");
        let text = clean(text, usize::MAX);
        let want = plain(&text);
        // The first letter may be large at the start of a quote.
        let mut rest = want.chars();
        let first = rest.next()?;
        let first: String =
            if first.is_uppercase() { first.to_lowercase().collect() } else { first.to_uppercase().collect() };
        let wants = [want.clone(), first + rest.as_str()];
        let ends = |c: Option<char>| c.is_none_or(|c| !c.is_alphanumeric());
        let find = |s: &str| {
            let whole = clean(s, usize::MAX);
            let s = plain(&whole);
            let mut at = wants.iter().flat_map(|w| s.match_indices(w));
            at.find(|(i, w)| ends(s[..*i].chars().next_back()) && ends(s[i + w.len()..].chars().next()))
                .map(|(i, w)| whole.chars().skip(s[..i].chars().count()).take(w.chars().count()).collect())
        };
        if want.chars().filter(|c| c.is_alphanumeric()).count() < 2 {
            return None;
        }
        let web = self.in_browser();
        let mut els = self.els.iter().filter(|e| !e.is_field() && (e.page || !web));
        els.find_map(|e| find(e.name()).or_else(|| find(&e.value)))
            .or_else(|| self.above.iter().chain(&self.below).find_map(|l| find(l)))
    }

    /// A source excerpt, or whole cells selected left to right from one observed row.
    pub fn result_excerpt(&self, text: &str) -> Option<String> {
        if let Some(seen) = self.stands(text) {
            return Some(seen);
        }
        let parts: Vec<_> = text.split(" | ").collect();
        if parts.len() < 2 || parts.contains(&"") {
            return None;
        }
        fn selected<'a>(parts: &[&str], mut cells: impl Iterator<Item = &'a str>) -> bool {
            parts.iter().all(|p| cells.any(|s| s == *p))
        }
        let web = self.in_browser();
        let rows = self.visual_rows("", None);
        let visible = rows
            .iter()
            .flat_map(|r| {
                r.chunk_by(|a, b| {
                    a.x + a.w <= b.x && (a.page, &a.ancestor, &a.dialog) == (b.page, &b.ancestor, &b.dialog)
                })
            })
            .filter(|part| selected(&parts, part.iter().filter(|e| e.is_text() && (e.page || !web)).map(|e| e.text())));
        let offscreen = self.above.iter().chain(&self.below).filter(|row| selected(&parts, row.split(" | ")));
        (visible.count() + offscreen.count() == 1).then(|| text.to_owned())
    }

    /// The address as the browser shows it.
    pub fn place(&self) -> Option<&str> {
        self.address_bar().map(|bar| bar.value.trim())
    }

    /// The address of the page, to open it again.
    pub fn address(&self) -> Option<String> {
        let shown = self.place()?;
        let name = shown.split_once("://").map_or(shown, |u| u.1).split(['/', ':']).next().unwrap_or("");
        let own = ["localhost", "127.0.0.1"].contains(&name) || name.ends_with(".localhost");
        let url = match shown.split_once("://") {
            Some(_) => shown.to_string(),
            None => format!("{}://{shown}", if own { "http" } else { "https" }),
        };
        let host = url.split_once("://").map_or("", |u| u.1).split('/').next().unwrap_or("");
        let plain = !url.contains(|c: char| c.is_whitespace() || "<>()[]\"".contains(c));
        (url.starts_with("http") && plain && (own || host.contains('.'))).then_some(url)
    }

    /// Far less in the browser than `before`: half loaded, or just a small page.
    pub fn shrunk(&self, before: Option<&Rc<List>>) -> bool {
        self.in_browser() && before.is_some_and(|b| 2 * self.els.len() < b.els.len())
    }

    fn address_bar(&self) -> Option<&El> {
        self.els.iter().find(|e| !e.page && is_address(e.name()))
    }

    pub fn in_browser(&self) -> bool {
        self.address_bar().is_some()
    }

    /// A browser with an address and nothing under its toolbar: the page is still coming.
    pub fn page_blank(&self) -> bool {
        self.address_bar().is_some_and(|bar| {
            let gone = !bar.value.is_empty() && !bar.value.starts_with("about:");
            gone && !self.els.iter().any(|e| e.y > bar.y + 2 * bar.h)
        })
    }

    /// The same for two looks at one screen. In a browser that is the page and its
    /// address: tabs come and go, and their names change with the memory they use.
    pub fn key(&self, app: &str) -> Option<u64> {
        let mut h = DefaultHasher::new();
        app.hash(&mut h);
        let bar = self.address_bar();
        bar.map(|b| &b.value).hash(&mut h);
        let page = bar.is_some() && self.els.iter().any(|e| e.page);
        for e in self.els.iter().filter(|e| e.page || !page || !e.layer.is_empty()) {
            (&e.role, e.name(), &e.value, &e.layer, e.enabled).hash(&mut h);
        }
        (!self.els.is_empty()).then(|| h.finish())
    }
}

/// "£550,000" -> "550000", "Flats / Apartments" -> "flats apartments"
pub fn words(s: &str) -> String {
    let c: Vec<char> = s.to_lowercase().chars().collect();
    let digit = |i: usize| c.get(i).is_some_and(char::is_ascii_digit);
    let kept = (0..c.len()).filter(|&i| !(c[i] == ',' && i > 0 && digit(i - 1) && digit(i + 1)));
    let spaced: String = kept.map(|i| if c[i].is_alphanumeric() { c[i] } else { ' ' }).collect();
    let words = spaced.split_whitespace().collect::<Vec<_>>().join(" ");
    // Of a name that is only a sign, such as ">" or "+", the sign is the name.
    if words.is_empty() { s.trim().into() } else { words }
}

/// `want` is in `label` as whole words ("2" in "2 Bed", not in "12"), also with an s at the end.
pub fn says(label: &str, want: &str) -> bool {
    let (label, want) = (format!(" {} ", words(label)), words(want));
    !want.is_empty() && (label.contains(&format!(" {want} ")) || label.contains(&format!(" {want}s ")))
}

/// Screens of this task and what was done from each: the model does not see
/// earlier screens, so when one comes back it is told.
#[derive(Default)]
pub struct Screens {
    seen: Vec<(u64, u32, Vec<String>)>,
}

impl Screens {
    pub fn visit(&mut self, key: Option<u64>, did: Vec<String>) {
        let Some(key) = key else { return };
        let old = self.seen.iter().position(|s| s.0 == key).map(|i| self.seen.remove(i));
        let (_, times, mut lines) = old.unwrap_or((key, 0, vec![]));
        for line in did {
            lines.retain(|l| *l != line);
            lines.push(line);
        }
        lines.drain(..lines.len().saturating_sub(6));
        self.seen.push((key, times + 1, lines));
        self.seen.drain(..self.seen.len().saturating_sub(64));
    }

    pub fn again(&self, key: Option<u64>) -> Option<String> {
        let (_, times, did) = self.seen.iter().rev().skip(1).find(|s| Some(s.0) == key)?;
        let s = if *times == 1 { "" } else { "s" };
        let mut before = format!("You were on this same screen before in this task ({times} time{s}).");
        if *times > 1 {
            before += " You are going round in circles, because you do not see earlier screens: on the next screen, first write the facts you need from it as a note line, then go on.";
        }
        Some(if did.is_empty() {
            format!("{before} Use what you already saw, or keep facts with note.")
        } else {
            format!(
                "{before} From here you did: {}. Doing the same again gives the same result; use what you already saw, or keep facts with note.",
                did.join("; ")
            )
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(v: serde_json::Value) -> List {
        serde_json::from_value::<ListMessage>(v).unwrap().list()
    }

    #[test]
    fn a_list_shows_clean_text_and_no_passwords() {
        let l = list(serde_json::json!({"table": "t", "frame_seq": 3, "frame": [400, 300], "elements": [
            {"n": 1, "role": "AXButton", "title": "Se\u{200b}nd", "x": 10, "y": 10, "w": 40, "h": 20},
            {"n": 3, "role": "AXTextField", "value": "a\tb", "enabled": false, "layer": "sheet", "x": 0, "y": 100, "w": 200, "h": 20},
            {"n": 4, "role": "AXTextField", "subrole": "AXSecureTextField", "title": "Password", "value": "x", "x": 0, "y": 200, "w": 200, "h": 20}]}));
        assert_eq!(
            l.lines("", None),
            [
                r#"#1 button "Send" @30,20"#,
                r#"#3 textfield = "a b" (disabled) (in open sheet) @100,110"#,
                "#4 securetextfield @100,210"
            ]
        );
    }

    #[test]
    fn rows_read_like_the_screen() {
        let at = |n: i64, role: &str, text: &str, x: i64, y: i64, more: serde_json::Value| {
            let mut e = serde_json::json!({"n": n, "role": role, "title": text, "x": x, "y": y, "w": 80, "h": 20, "page": y > 80});
            e.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            e
        };
        let none = || serde_json::json!({});
        let l = list(serde_json::json!({"table": "t", "frame_seq": 1, "frame": [400, 300], "elements": [
            at(1, "AXTextField", "Address and search bar", 100, 40, serde_json::json!({"value": "a.com"})),
            at(2, "AXButton", "Wallet", 300, 40, none()), at(3, "AXButton", "My bank", 0, 70, none()),
            at(4, "AXButton", "Book", 200, 102, none()), at(5, "AXLink", "Garden flat", 0, 100, none()),
            at(6, "AXStaticText", "Task: pay", 100, 100, none()), at(9, "AXStaticText", "The guest’s room", 300, 100, none()), at(7, "AXStaticText", "Garden", 0, 100, none()),
            at(8, "AXMenuItem", "Two", 0, 200, serde_json::json!({"layer": "menu"}))]}));
        assert_eq!(
            l.rows("Find a flat", None),
            [
                r#"(in open menu) #8 menuitem "Two" @40"#,
                r#"#1 textfield "Address and search bar" = "a.com" @140"#,
                r##"#5 link "Garden flat" @40 | "Task: pay" @140 | #4 button "Book" @240 | "The guest’s room" @340"##
            ]
        );
        assert!(l.rows("Open my bank", None)[2].contains("My bank"));
        assert!(l.rows("Find a flat", Some(&BTreeSet::new()))[1].contains("Wallet")); // new since the start
        let says = ["garden flat", "Garden Flat", "Task: pay", "Task $ pay", "a.com", "Wallet"];
        assert_eq!(l.stands("the guest's room").as_deref(), Some("The guest’s room"));
        let found = |s: &str| l.stands(s).unwrap_or_default();
        assert_eq!(says.map(found), ["Garden flat", "", "Task: pay", "", "", ""]);
    }

    #[test]
    fn result_excerpts_preserve_selected_cells_from_one_observed_row() {
        let mut l = list(serde_json::json!({"table":"t","frame_seq":20,"frame":[800,600],"elements":[],
            "offscreen":{"above":[],"below":["Quill | Testperson | 555-0142 | quill.testperson@example.invalid"]}}));
        let carson = ["Carson", "Gross", "123-456-7890", "carson@example.comz"];
        let joe = ["Joe", "Blow", "123-456-7890", "joe@example.com"];
        for (y, row) in [(271, carson), (317, joe)] {
            for (x, value) in [40, 114, 224, 367].into_iter().zip(row) {
                l.els.push(El {
                    role: "AXStaticText".into(),
                    value: value.into(),
                    x,
                    y,
                    w: 50,
                    h: 19,
                    ..El::default()
                });
            }
        }
        for text in [
            "Carson | Gross | 123-456-7890 | carson@example.comz",
            "Carson | Gross | carson@example.comz",
            "Quill | Testperson | quill.testperson@example.invalid",
        ] {
            assert_eq!(l.result_excerpt(text).as_deref(), Some(text));
        }
        for text in ["Carson | Gross | joe@example.com", "carson@example.comz | Carson", "Saved!"] {
            assert_eq!(l.result_excerpt(text), None);
        }
        l.els[1].x = 40;
        assert_eq!(l.result_excerpt("Carson | Gross"), None);
        l.els[1].x = 114;
        l.els.extend_from_within(..4);
        for e in &mut l.els[8..] {
            e.y = 350;
        }
        assert_eq!(l.result_excerpt("Carson | carson@example.comz"), None);
    }

    #[test]
    fn a_name_means_one_control() {
        let at = |n: i64, role: &str, title: &str, layer: &str| serde_json::json!({"n": n, "role": role, "title": title, "layer": layer, "x": 1, "y": n * 10, "w": 5, "h": 5});
        let l = list(serde_json::json!({"table": "t", "frame_seq": 1, "frame": [400, 300], "elements": [
            at(1, "AXButton", "Delete all", ""), at(2, "AXButton", "Go", ""), at(3, "AXLink", "Go", ""),
            at(4, "AXMenuItem", "£550,000", "menu"), at(5, "AXMenuItem", "2 Beds", "menu"), at(6, "AXMenuItem", "12", "menu")]}));
        assert_eq!(l.find("press", "Delete"), Err("not found".into()));
        assert_eq!(l.find("press", "delete ALL"), Ok(1));
        assert_eq!(l.find("press", "Go"), Err("2 controls match".into()));
        assert_eq!((l.find("pick", "550000"), l.find("pick", "2 bed")), (Ok(4), Ok(5)));
    }

    #[test]
    fn a_screen_that_comes_back_is_told() {
        let mut s = Screens::default();
        s.visit(Some(1), vec!["press \"Road\"".into()]);
        assert_eq!((s.again(Some(1)), s.again(Some(2))), (None, None));
        s.visit(Some(2), vec![]);
        assert!(s.again(Some(1)).unwrap().contains("(1 time). From here you did: press \"Road\". Doing"));
    }
}
