//! The lines the model writes, one step each.

use std::sync::LazyLock;

use fancy_regex::Regex;

use crate::screen::{List, is_address, quote};

#[derive(Debug, Clone, PartialEq)]
pub enum Do {
    Press(i64),
    /// Into a field, or where the keyboard is.
    Type(Option<i64>, String),
    /// All at once at the cursor or in place of the selection, which that control has.
    Insert(Option<i64>, String),
    Focus(i64),
    Click {
        x: i64,
        y: i64,
        button: String,
        count: i64,
    },
    Move(i64, i64),
    Drag(i64, i64, i64, i64),
    Scroll(i64, i64, i64, i64),
    Keys(Vec<String>),
    /// A key, or "mouse" with its button.
    Hold(String, String),
    Release(String, String),
    Open(String),
    Wait(u64),
    Inspect(i64, i64, i64, i64),
    Say(String),
    Note(String),
    /// Words of the page, kept as proof.
    Quote(String),
    Done(String),
    /// A separate answer requested alongside an action.
    Result(String),
    /// The visible reason the submitted editor refused a requested action.
    Blocked {
        text: String,
        finish: bool,
    },
    /// A literal answer for Copy Answer. Without text, reuse the last unsupported insert.
    Cells(Option<String>),
    /// Keeps the text of the page that a step just opened, for the next question.
    Read,
    /// A control that may not be there yet, by name: press, fill or pick.
    Late {
        how: &'static str,
        name: String,
        text: String,
    },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Cmd {
    /// The line as written.
    pub raw: String,
    pub what: Do,
}

impl Cmd {
    /// It changes something on the Mac.
    pub fn acts(&self) -> bool {
        !matches!(
            self.what,
            Do::Move(..)
                | Do::Wait(_)
                | Do::Inspect(..)
                | Do::Say(_)
                | Do::Note(_)
                | Do::Quote(_)
                | Do::Read
                | Do::Done(_)
                | Do::Result(_)
                | Do::Blocked { .. }
                | Do::Cells(_)
        )
    }

    pub fn has_key(&self, names: &[&str]) -> bool {
        matches!(&self.what, Do::Keys(keys) if keys.iter().any(|k| names.contains(&k.as_str())))
    }

    /// Command+N or Command+T: a new window or tab.
    pub fn opens_new(&self) -> bool {
        self.has_key(&["cmd"]) && self.has_key(&["n", "t"])
    }

    pub fn text(&self) -> &str {
        if let Do::Type(_, t) | Do::Insert(_, t) = &self.what { t } else { "" }
    }

    /// The number of the control it names.
    pub fn el(&self) -> Option<i64> {
        match self.what {
            Do::Press(n) | Do::Focus(n) | Do::Type(Some(n), _) | Do::Insert(Some(n), _) => Some(n),
            _ => None,
        }
    }

    /// The points where it presses.
    pub fn spots(&self) -> Vec<(i64, i64)> {
        match self.what {
            Do::Click { x, y, .. } => vec![(x, y)],
            Do::Drag(a, b, c, d) => vec![(a, b), (c, d)],
            _ => vec![],
        }
    }
}

const KEYS: &str = "a b c d e f g h i j k l m n o p q r s t u v w x y z 0 1 2 3 4 5 6 7 8 9 = + - ] [ ' ; \\ , / . ` return tab space delete escape forwarddelete home end pageup pagedown left right down up help capslock f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12 volumeup volumedown mute cmd shift option control fn rightcmd rightshift rightoption rightcontrol";
const MODIFIERS: [&str; 5] = ["cmd", "shift", "option", "control", "fn"];
const ALIASES: &str = "command=cmd meta=cmd super=cmd win=cmd ⌘=cmd rightalt=rightoption rightctrl=rightcontrol alt=option opt=option ⌥=option ctrl=control ctl=control ⌃=control ⇧=shift enter=return ret=return ↩=return esc=escape backspace=delete bksp=delete del=forwarddelete pgup=pageup pgdn=pagedown page_up=pageup page_down=pagedown arrowleft=left arrowright=right arrowup=up arrowdown=down spacebar=space minus=- equal== equals== comma=, period=. slash=/ backslash=\\ semicolon=; quote=' backtick=` grave=` plus=+";

fn key(name: &str) -> Option<String> {
    let k = name.trim().to_lowercase();
    let k = ALIASES.split(' ').filter_map(|a| a.split_once('=')).find(|(a, _)| *a == k).map_or(k.as_str(), |(_, v)| v);
    KEYS.split(' ').find(|n| *n == k).map(Into::into)
}

/// "cmd+shift+t"; "cmd++" is cmd and plus.
fn combo(s: &str) -> Option<Vec<String>> {
    let s = s.replace(' ', "");
    let (s, plus) = s.strip_suffix("++").map_or((s.as_str(), false), |s| (s, true));
    let mut keys: Vec<String> = s.split('+').map(key).collect::<Option<_>>()?;
    keys.extend(plus.then(|| "+".to_string()));
    Some(keys)
}

/// Reads a quoted text and its escapes; None when it is not one or not
/// closed. Quotes inside it that are not escaped are part of the text.
fn unquote(s: &str) -> Option<String> {
    let s = s.trim();
    let q = s.chars().next().filter(|c| ['"', '\''].contains(c))?;
    let inner = s[1..].strip_suffix(q)?;
    if inner.chars().rev().take_while(|c| *c == '\\').count() % 2 == 1 {
        return None; // the last quote is escaped: the line was cut off
    }
    let (mut out, mut chars) = (String::new(), inner.chars());
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next()? {
            'n' => out.push('\n'),
            't' => out.push('\t'),
            c @ ('"' | '\'' | '\\') => out.push(c),
            c => out.extend(['\\', c]),
        }
    }
    Some(out)
}

macro_rules! re {
    ($name:ident, $p:expr) => {
        static $name: LazyLock<Regex> = LazyLock::new(|| Regex::new($p).expect("a valid pattern"));
    };
}
re!(PREFIX, r"^\s*(?:[-*•>]+\s*|\d+[.)]\s+|`+)?");
re!(CALL, r"^([A-Za-z_]+)\((.*)\)\s*;?$");
re!(NAMED, r#"(?i)^(press|click|choose|fill|type)\s+(#\d+|"(?:[^"\\]|\\.)*")(?:\s+("(?:[^"\\]|\\.)*"))?$"#);
re!(LINK, r#"(?i)^https?://[^\s/?#@%:"<>\\\[\]]+(?::[1-9]\d{0,4})?(?:[/?#][^\s"<>\\]*)?$"#);
re!(
    MAIL,
    r#"(?i)^mailto:[^@/:,;?&%\s]+@[\w.-]+(?:\?(?:subject|body)=[^&\s"<>\\]*(?:&(?:subject|body)=[^&\s"<>\\]*)*)?$"#
);
re!(SCHEME, r"(?i)^\s*([a-z][a-z0-9+.-]*):(?!\d|\s)");

/// Lines -> steps. Nothing for prose; Err says what is wrong with a step.
/// `size`: of the picture, in pixels.
pub fn read(line: &str, list: Option<&List>, size: (i64, i64)) -> Vec<Result<Cmd, String>> {
    // Curly quotes around a text, not the ones in it.
    let s = if line.contains('"') {
        line.into()
    } else {
        line.replace(['“', '”', '„'], "\"").replace(['‘', '’'], "'")
    };
    let s = PREFIX.replace(s.trim(), "");
    let s = CALL.replace(s.trim_end_matches('`').trim(), "$1 $2").into_owned();
    let cmd = |what| Ok(Cmd { raw: s.clone(), what });
    let late = |how: &'static str, name: &str, text: Option<&str>| {
        let shown = text.map_or(String::new(), |t| format!(" {t}"));
        let read = |t: &str| unquote(t).unwrap_or_default();
        let what = Do::Late { how, name: read(name), text: text.map(read).unwrap_or_default() };
        Ok(Cmd { raw: format!("{how} {name}{shown}"), what })
    };
    if let Ok(Some(m)) = NAMED.captures(s.as_str()) {
        let (verb, on, text) = (m[1].to_lowercase(), &m[2], m.get(3).map(|t| t.as_str()));
        let named = !on.starts_with('#');
        match (verb.as_str(), text) {
            ("press" | "click", None) if named => return vec![late("press", on, None)],
            ("fill" | "type", Some(_)) if named => return vec![late("fill", on, text)],
            ("fill", Some(t)) => return read(&format!("type {on} {t}"), list, size),
            ("choose", Some(t)) => {
                let first =
                    if named { vec![late("press", on, None)] } else { read(&format!("press {on}"), list, size) };
                return first.into_iter().chain([late("pick", t, None)]).collect();
            }
            _ => {}
        }
    }
    let end = s.find(|c: char| !(c.is_ascii_alphabetic() || c == '_')).unwrap_or(s.len());
    let (word, rest) = (&s[..end], s[end..].trim().trim_start_matches(':').trim());
    let prose = word.starts_with(|c: char| c.is_ascii_uppercase());
    let verb = match word.to_lowercase().as_str() {
        "doubleclick" | "double_click" | "dblclick" => "double".into(),
        "mouse_move" | "hover" => "move".into(),
        "key" | "hotkey" | "keypress" => "press".into(),
        "sleep" => "wait".into(),
        "finish" => "done".into(),
        "write" => "type".into(),
        v => v.to_string(),
    };
    let bad = |why: &str| vec![Err(format!("rejected {}: {why}", quote(&s)))];
    let nums: Vec<i64> = rest
        .split([' ', ',', '\t'])
        .filter(|t| !t.is_empty())
        .map_while(|t| t.parse::<f64>().ok().filter(|v| v.abs() < 1e6))
        .map(|v| v.round() as i64)
        .collect();
    let inside = |x: i64, y: i64| (0..size.0).contains(&x) && (0..size.1).contains(&y);
    let outside = || bad("the point is outside the screenshot");

    if let Some(n) = rest.strip_prefix('#') {
        let digits = n.find(|c: char| !c.is_ascii_digit()).unwrap_or(n.len());
        let (n, tail) = (n[..digits].parse::<i64>().unwrap_or(0), n[digits..].trim().trim_start_matches(':'));
        if !["press", "click", "type", "insert", "focus"].contains(&verb.as_str()) {
            return if prose { vec![] } else { bad("this command takes no #N") };
        }
        let Some(e) = list.and_then(|l| l.get(n)) else { return bad(&format!("no element #{n} in the list")) };
        if verb != "focus" && e.enabled == Some(false) {
            return bad(&format!("element #{n} is disabled"));
        }
        if verb != "type" && verb != "insert" {
            return if tail.is_empty() {
                vec![cmd(if verb == "focus" { Do::Focus(n) } else { Do::Press(n) })]
            } else {
                bad("press #N takes no options; use coordinates for right or multiple clicks")
            };
        }
        let Some(text) = unquote(tail).filter(|t| !t.is_empty()) else {
            return bad(&format!("{verb} #N needs quoted text: {verb} #N \"text\""));
        };
        if verb == "insert" {
            return vec![cmd(Do::Insert(Some(n), text))];
        }
        // Only a web address or words to search for, as with open.
        if is_address(e.name())
            && let Ok(Some(m)) = SCHEME.captures(text.as_str())
            && !["http", "https", "site"].contains(&m[1].to_lowercase().as_str())
        {
            return bad(&format!("{}: addresses are not opened", &m[1]));
        }
        return vec![cmd(Do::Type(Some(n), text))];
    }
    let what = match verb.as_str() {
        "done" if rest.starts_with("result ") || rest.starts_with("blocked ") => {
            let (kind, value) = rest.split_once(' ').unwrap();
            let Ok(text) = serde_json::from_str::<String>(value) else {
                return bad("done result or done blocked needs a JSON-quoted string");
            };
            if kind == "result" { Do::Result(text) } else { Do::Blocked { text, finish: true } }
        }
        "done" if rest == "cells" => Do::Cells(None),
        "done" if rest.starts_with("cells ") => {
            let Ok(text) = serde_json::from_str::<String>(&rest["cells ".len()..]) else {
                return bad("done cells takes a JSON-quoted string, or no argument after a refused insert");
            };
            Do::Cells(Some(text))
        }
        "type" | "say" | "done" | "note" | "quote" | "blocked" | "open" => {
            let quoted = rest.starts_with(['"', '\'']);
            if !quoted && prose {
                return vec![]; // "Type the query into..."
            }
            if !quoted && !rest.is_empty() && !rest.contains(char::is_alphanumeric) {
                return bad("say it in quotes"); // "done?"
            }
            let Some(t) = (if quoted { unquote(rest) } else { Some(rest.to_string()) }) else {
                return bad("unterminated quoted string");
            };
            match verb.as_str() {
                "type" if t.is_empty() => return bad("type needs text"),
                "type" => Do::Type(None, t),
                "say" => Do::Say(t),
                "note" => Do::Note(t),
                "quote" => Do::Quote(t),
                "blocked" => Do::Blocked { text: t, finish: false },
                "done" => Do::Done(t),
                _ => {
                    let t = t.trim().to_string();
                    let scheme = t.split_once(':').is_some_and(|(s, _)| {
                        s.starts_with(|c: char| c.is_ascii_alphabetic())
                            && s.chars().all(|c| c.is_ascii_alphanumeric() || "+.-".contains(c))
                    });
                    if t.is_empty() || t.chars().count() > 2000 || t.contains(char::is_control) {
                        return bad("open needs an app, folder or link");
                    }
                    if scheme && !LINK.is_match(&t).unwrap_or(false) && !MAIL.is_match(&t).unwrap_or(false) {
                        return bad("open takes an http or https link or a mailto draft; encode spaces as %20");
                    }
                    Do::Open(t)
                }
            }
        }
        "insert" if !rest.starts_with(['"', '\'']) && prose => return vec![],
        "insert" => match unquote(rest).filter(|t| !t.is_empty()) {
            Some(t) => Do::Insert(None, t),
            None => return bad("insert needs quoted text: insert \"text\""),
        },
        "read" if rest.is_empty() => Do::Read,
        "press" | "hold" | "release" if rest.is_empty() => return bad("needs a key"),
        "press" => match combo(if rest.contains('+') { rest } else { rest.split(' ').next().unwrap_or("") }) {
            Some(k) => Do::Keys(k),
            None if prose => return vec![],
            None => return bad("unknown key"),
        },
        "hold" | "release" => {
            let mut t = rest.split_whitespace();
            let (first, second) = (t.next().unwrap_or("").to_lowercase(), t.next().unwrap_or("left").to_lowercase());
            let k = match first.as_str() {
                "mouse" if ["left", "right", "middle"].contains(&second.as_str()) => "mouse".to_string(),
                "all" if verb == "release" => "all".into(),
                k => match key(k) {
                    // Held, any other key would get past the questions of the gate.
                    Some(k) if verb == "hold" && !MODIFIERS.contains(&k.trim_start_matches("right")) => {
                        return bad("only cmd, shift, option, control, fn and the mouse can be held");
                    }
                    Some(k) => k,
                    None => return bad("unknown key"),
                },
            };
            if verb == "hold" { Do::Hold(k, second) } else { Do::Release(k, second) }
        }
        "click" | "rightclick" | "right_click" | "double" | "move" if nums.len() >= 2 => {
            let (x, y) = (nums[0], nums[1]);
            if !inside(x, y) {
                return outside();
            }
            let options = rest.to_lowercase();
            let button = if word.to_lowercase().starts_with("right") || options.contains("right") {
                "right"
            } else if options.contains("middle") {
                "middle"
            } else {
                "left"
            };
            let count = if verb == "double" || options.contains("x2") {
                2
            } else if options.contains("x3") {
                3
            } else {
                1
            };
            if verb == "move" { Do::Move(x, y) } else { Do::Click { x, y, button: button.into(), count } }
        }
        "drag" | "scroll" | "inspect" if nums.len() >= 4 => {
            let (a, b, c, d) = (nums[0], nums[1], nums[2], nums[3]);
            if !inside(a, b) || verb == "drag" && !inside(c, d) {
                return outside();
            }
            match verb.as_str() {
                "drag" => Do::Drag(a, b, c, d),
                "scroll" => Do::Scroll(a, b, c, d),
                _ => Do::Inspect(a, b, c, d),
            }
        }
        "wait" if !nums.is_empty() => Do::Wait(nums[0].clamp(0, 10_000) as u64),
        "drag" | "scroll" | "inspect" => return bad("needs four numbers"),
        "click" | "double" | "move" | "wait" if !prose && !rest.starts_with(|c: char| c.is_alphabetic()) => {
            return bad("needs numbers");
        }
        _ => return vec![],
    };
    vec![cmd(what)]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::screen::ListMessage;

    fn one(line: &str) -> Result<Do, String> {
        let list = serde_json::from_value::<ListMessage>(
            serde_json::json!({"table": "t", "frame_seq": 1, "frame": [100, 100], "elements": [
            {"n": 1, "role": "AXTextField", "title": "Address and search bar", "x": 1, "y": 1, "w": 5, "h": 5},
            {"n": 2, "role": "AXButton", "title": "Go", "enabled": false, "x": 1, "y": 1, "w": 5, "h": 5}]}),
        )
        .unwrap()
        .list();
        let mut got = read(line, Some(&list), (100, 100));
        assert!(got.len() < 2, "{got:?}");
        got.pop().unwrap_or(Err("prose".into())).map(|c| c.what)
    }

    #[test]
    fn steps() {
        let click = |button: &str, count| Ok(Do::Click { x: 10, y: 20, button: button.into(), count });
        let keys = |k: &[&str]| Ok(Do::Keys(k.iter().map(|k| k.to_string()).collect()));
        let late = |how, name: &str, text: &str| Ok(Do::Late { how, name: name.into(), text: text.into() });
        for (line, want) in [
            ("click(10, 20)", click("left", 1)),
            ("- click 10.4 20 right x2", click("right", 2)),
            ("double 10 20", click("left", 2)),
            ("press Cmd+Shift+Enter", keys(&["cmd", "shift", "return"])),
            ("press cmd++", keys(&["cmd", "+"])),
            ("press #1", Ok(Do::Press(1))),
            ("press \"Go on\"", late("press", "Go on", "")),
            ("fill \"To\" \"a \\\"b\\\"\\n\"", late("fill", "To", "a \"b\"\n")),
            ("fill #1 \"cats\"", Ok(Do::Type(Some(1), "cats".into()))),
            ("insert \"a\\tb\\nc\\td\"", Ok(Do::Insert(None, "a\tb\nc\td".into()))),
            ("insert #1 \"cats\"", Ok(Do::Insert(Some(1), "cats".into()))),
            ("type “hi”", Ok(Do::Type(None, "hi".into()))),
            (
                "say \"The top story is “Cats,” it's \"new\"\"",
                Ok(Do::Say("The top story is “Cats,” it's \"new\"".into())),
            ),
            ("hold rightcmd", Ok(Do::Hold("rightcmd".into(), "left".into()))),
            ("hold mouse", Ok(Do::Hold("mouse".into(), "left".into()))),
            ("release all", Ok(Do::Release("all".into(), "left".into()))),
            ("scroll 5 5 0 -300", Ok(Do::Scroll(5, 5, 0, -300))),
            ("open \"Notes\"", Ok(Do::Open("Notes".into()))),
            ("open \"https://a.org:80/b?c=%20d#e\"", Ok(Do::Open("https://a.org:80/b?c=%20d#e".into()))),
            ("done", Ok(Do::Done(String::new()))),
            ("wait 99999", Ok(Do::Wait(10_000))),
        ] {
            assert_eq!(one(line), want, "{line}");
        }
        for bad in [
            "press #2",
            "done?",
            "press #9",
            "click 100 5",
            "press cmd+foo",
            "hold delete",
            "type \"a",
            "type \"a \\\"b\\\"",
            "type #1 \"javascript:x\"",
            "open \"file:///etc\"",
            "open \"https://a@b.org\"",
            "open \"https://a b\"",
            "open \"mailto:a@b.org?cc=c@d.org\"",
            "scroll 5 5 1",
            "type #1 cats",
            "insert cats",
            "insert \"\"",
            "insert \"a",
            "insert #2 \"a\"",
        ] {
            assert!(one(bad).is_err_and(|e| e.starts_with("rejected")), "{bad}: {:?}", one(bad));
        }
        for prose in [
            "",
            "Insert the rows",
            "Type the query into the box",
            "I will press the button",
            "Click on Go",
            "Press the Go button",
            "```",
        ] {
            assert_eq!(one(prose), Err("prose".into()), "{prose}");
        }
    }

    #[test]
    fn choose_is_two_steps() {
        let got = read("choose \"Beds\" \"2\"", None, (9, 9));
        let raw: Vec<_> = got.iter().map(|c| c.as_ref().unwrap().raw.as_str()).collect();
        assert_eq!(raw, ["press \"Beds\"", "pick \"2\""]);
    }
}
