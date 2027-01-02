//! The app at the other end of the pipe: what it last told us, and steps to it.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::fs::File;
use std::io::Write;
use std::rc::Rc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{oneshot, watch};

use crate::lines::{Cmd, Do};
use crate::screen::{El, Frame, List, ListMessage, clean, jpeg_size};

/// What the app says besides pictures and lists.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct State {
    pub app: String,
    /// First frame number of this capture target, when sent by the desktop.
    pub first_seq: Option<i64>,
    /// The last step done when this was read.
    pub after: u64,
    pub held: Vec<String>,
    pub focus: Option<El>,
}

/// A task as OpenTelemetry has it: a trace, one line of JSON for each step, reply and the task itself (OTLP JSON lines).
struct Log {
    name: String,
    file: File,
    /// The first trace of the file: the ones after a pause belong to it.
    first: String,
    trace: String,
    /// Lines so far: each is known by its number, and the task by 1.
    spans: u64,
    began: u64,
    asked: Value,
    context: Value,
    tokens: [i64; 2],
}

/// What a task took so far, also when no log is kept.
#[derive(Default)]
struct Used {
    asked: Vec<String>,
    sites: std::collections::BTreeSet<String>,
    /// In, out, and of those in: from the cache and into it.
    tokens: [i64; 4],
    steps: u64,
    errors: u64,
    /// The last step, how often it came in a row, and the longest such row.
    last: String,
    row: u64,
    repeats: u64,
}

pub struct App {
    used: RefCell<Used>,
    newest: RefCell<Option<Rc<Frame>>>,
    pub list: RefCell<Option<Rc<List>>>,
    pub state: RefCell<State>,
    /// Pictures that differed from the one before.
    pub changes: Cell<u64>,
    /// Rung when anything came.
    bell: watch::Sender<()>,
    waiting: RefCell<HashMap<u64, oneshot::Sender<Value>>>,
    /// When the last picture that differed was taken.
    pub changed_at: Cell<f64>,
    last_id: Cell<u64>,
    last_run: Cell<u64>,
    #[cfg(test)]
    pub sent_run: RefCell<Option<Value>>,
    #[cfg(test)]
    pub capture_requested: tokio::sync::Notify,
    /// Since when a question is open, and how long the earlier ones of this task were.
    asking: Cell<Option<Instant>>,
    asked: Cell<Duration>,
    log: RefCell<Option<Log>>,
    /// The provider and the model, by the names that OpenTelemetry has for them.
    pub model: RefCell<(&'static str, String)>,
    /// What was typed: it never reaches the log.
    typed: RefCell<Vec<String>>,
}

impl App {
    pub fn new() -> App {
        App {
            used: RefCell::default(),
            newest: RefCell::default(),
            list: RefCell::default(),
            state: RefCell::default(),
            changes: Cell::new(0),
            bell: watch::channel(()).0,
            waiting: RefCell::default(),
            changed_at: Cell::new(0.0),
            last_id: Cell::new(0),
            last_run: Cell::new(0),
            #[cfg(test)]
            sent_run: RefCell::default(),
            #[cfg(test)]
            capture_requested: tokio::sync::Notify::new(),
            asking: Cell::default(),
            asked: Cell::default(),
            log: RefCell::default(),
            model: RefCell::default(),
            typed: RefCell::default(),
        }
    }

    pub fn send(&self, v: Value) {
        #[cfg(test)]
        if v["type"] == "capture" {
            self.capture_requested.notify_one();
        }
        let mut out = std::io::stdout().lock();
        let _ = writeln!(out, "{v}").and_then(|()| out.flush()); // without the app there is nobody to tell
    }

    /// A new task or a continued one starts from what is on screen from now on.
    pub fn forget_screen(&self) {
        self.newest.take();
        self.list.take();
        self.waiting.borrow_mut().clear();
    }

    pub fn frame(&self, seq: i64, captured: f64, jpeg: Vec<u8>) {
        let Some((w, h)) = jpeg_size(&jpeg) else { return };
        let mut newest = self.newest.borrow_mut();
        if newest.as_ref().is_none_or(|f| f.jpeg != jpeg) {
            self.changes.set(self.changes.get() + 1);
            self.changed_at.set(captured);
        }
        *newest = Some(Rc::new(Frame { seq, captured, jpeg, w, h, open: Default::default() }));
        self.bell.send_replace(());
    }

    pub fn elements(&self, m: ListMessage) {
        let mut list = self.list.borrow_mut();
        if !m.unchanged {
            *list = Some(Rc::new(m.list()));
        } else if let Some(l) =
            list.as_mut().filter(|l| l.window_token == m.window_token && l.table == m.table && (l.w, l.h) == m.frame)
        {
            let l = Rc::make_mut(l);
            l.pointed = m.pointed;
            l.frame_seq = l.frame_seq.max(m.frame_seq);
            l.read = Instant::now();
        }
        self.bell.send_replace(());
    }

    pub fn state(&self, s: State) {
        // The desktop announces a new target before sending its first frame and control list.
        let mut current = self.state.borrow_mut();
        if current.app != s.app || current.first_seq != s.first_seq {
            self.newest.take();
            self.list.take();
        }
        *current = s;
        self.bell.send_replace(());
    }

    pub fn answered(&self, id: u64, v: Value) {
        if let Some(tx) = self.waiting.borrow_mut().remove(&id) {
            let _ = tx.send(v);
        }
    }

    pub fn newest(&self) -> Option<Rc<Frame>> {
        self.newest.borrow().clone()
    }

    /// The newest list, when it is of a picture of this size.
    pub fn list_for(&self, f: &Frame) -> Option<Rc<List>> {
        self.list.borrow().clone().filter(|l| (l.w, l.h) == (f.w, f.h))
    }

    /// Wait up to `seconds` until `is` gives something. It is asked again
    /// whenever the app says something.
    pub async fn wait<T>(&self, seconds: f64, mut is: impl FnMut() -> Option<T>) -> Option<T> {
        let mut bell = self.bell.subscribe();
        let found = async {
            loop {
                if let Some(v) = is() {
                    return v;
                }
                let _ = bell.changed().await;
            }
        };
        tokio::time::timeout(Duration::from_secs_f64(seconds), found).await.ok()
    }

    /// `seconds`: none waits for as long as it takes.
    async fn request(&self, id: u64, seconds: Option<u64>, v: Value) -> Option<Value> {
        let (tx, rx) = oneshot::channel();
        self.waiting.borrow_mut().insert(id, tx);
        self.send(v);
        let got = match seconds {
            Some(s) => tokio::time::timeout(Duration::from_secs(s), rx).await.ok().and_then(Result::ok),
            None => rx.await.ok(),
        };
        self.waiting.borrow_mut().remove(&id);
        got
    }

    #[cfg(test)]
    pub fn is_waiting(&self, id: u64) -> bool {
        self.waiting.borrow().contains_key(&id)
    }

    /// How long this task has waited for answers.
    pub fn asked(&self) -> Duration {
        self.asked.get() + self.asking.get().map_or(Duration::ZERO, |t| t.elapsed())
    }

    pub fn nothing_asked(&self) {
        self.asking.set(None);
        self.asked.set(Duration::ZERO);
    }

    fn next_id(&self) -> u64 {
        self.last_id.set(self.last_id.get() + 1);
        self.last_id.get()
    }

    /// Ask the person, and wait until they answer: that time is not the task's.
    pub async fn ask(&self, question: &str) -> bool {
        self.decision(question).await.is_some_and(|v| v["yes"] == true)
    }

    pub async fn decision(&self, question: &str) -> Option<Value> {
        let id = self.next_id();
        self.log("asked", json!({"question": question}));
        let began = Instant::now();
        self.asking.set(Some(began));
        let got = self.request(id, None, json!({"type": "ask", "id": id, "question": question})).await;
        self.asking.set(None);
        self.asked.set(self.asked.get() + began.elapsed());
        got
    }

    /// Do one step: when it was posted and the app that came forward, or why it failed.
    /// `at`: where the pointer was put last.
    pub async fn run(
        &self,
        c: &Cmd,
        f: &Frame,
        list: Option<&List>,
        at: Option<(i64, i64)>,
        confirmed: bool,
        window_token: Option<u64>,
    ) -> Result<(f64, Option<String>), (String, Option<f64>)> {
        let id = self.next_id();
        self.last_run.set(id);
        let mut m = match &c.what {
            Do::Press(n) => json!({"do": "press", "n": n}),
            Do::Focus(n) => json!({"do": "focus", "n": n}),
            Do::Type(Some(n), t) => json!({"do": "type", "n": n, "text": t}),
            Do::Type(None, t) => json!({"do": "type", "text": t}),
            Do::Insert(n, t) => {
                let mut m = json!({"do": "insert", "text": t});
                if let Some(n) = n {
                    m["n"] = (*n).into();
                }
                m
            }
            Do::Click { x, y, button, count } => {
                json!({"do": "click", "x": x, "y": y, "button": button, "count": count})
            }
            Do::Move(x, y) => json!({"do": "move", "x": x, "y": y}),
            Do::Drag(a, b, c, d) => json!({"do": "drag", "x1": a, "y1": b, "x2": c, "y2": d}),
            Do::Scroll(x, y, dx, dy) => json!({"do": "scroll", "x": x, "y": y, "dx": dx, "dy": dy}),
            Do::Keys(k) => json!({"do": "keys", "keys": k}),
            Do::Hold(k, b) => json!({"do": "hold", "key": k, "button": b}),
            Do::Release(k, b) => json!({"do": "release", "key": k, "button": b}),
            Do::Open(t) => json!({"do": "open", "text": t}),
            _ => return Err(("not a step for the app".into(), None)),
        };
        // The mouse goes down where the gate looked, wherever the pointer is by now.
        if let (Do::Hold(k, _), Some((x, y))) = (&c.what, at)
            && k == "mouse"
        {
            (m["x"], m["y"]) = (x.into(), y.into());
        }
        if let Some(token) = window_token {
            m["window_token"] = json!(token);
        }
        (m["type"], m["id"], m["frame_seq"], m["confirmed"]) =
            ("run".into(), id.into(), f.seq.into(), confirmed.into());
        if let Some(l) = list {
            m["table"] = l.table.clone().into();
            let (x, y) = c.spots().first().copied().unwrap_or((-1, -1));
            // For the person: its own name, or the text in it.
            let shown = |e: &El| {
                let own = [&e.title, &e.label, &e.placeholder, &e.help].into_iter().find(|s| !s.is_empty()).cloned();
                let inside = |t: &&El| {
                    let (x, y) = t.center();
                    t.kind() == "statictext" && (e.x..e.x + e.w).contains(&x) && (e.y..e.y + e.h).contains(&y)
                };
                own.or_else(|| l.els.iter().find(inside).map(|t| t.value.clone()))
            };
            if let Some(name) = c.el().map_or_else(|| l.at(x, y), |n| l.get(n)).and_then(shown) {
                m["label"] = name.into();
            }
        }
        // macOS may ask the user before it opens a folder.
        let most = if matches!(c.what, Do::Open(_)) { 80 } else { 30 };
        #[cfg(test)]
        self.sent_run.replace(Some(m.clone()));
        let r = self.request(id, Some(most), m).await.ok_or_else(|| ("no answer from the app".to_string(), None))?;
        if r["ok"] == true {
            Ok((r["at"].as_f64().unwrap_or(0.0), r["app"].as_str().map(Into::into)))
        } else {
            Err((r["error"].as_str().unwrap_or("it did not say why").into(), r["at"].as_f64()))
        }
    }

    /// What has the keyboard after the last step; the app says so a moment later.
    pub async fn focus(&self) -> Option<El> {
        let now = || Some(self.state.borrow().clone()).filter(|s| s.after >= self.last_run.get());
        self.wait(0.4, now).await?.focus
    }

    // ---- the log: one file per task, for this Mac only ----

    /// No `dir`: the user keeps no logs. `new`: nothing from before comes into it.
    /// A conversation without a log, or whose log was deleted, stays without: a later one would hold what was said before.
    pub fn open_log(&self, dir: Option<&std::path::Path>, new: bool) {
        use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
        let at = now();
        let kept = self.log.borrow().as_ref().is_some_and(|l| l.file.metadata().is_ok_and(|m| m.nlink() > 0));
        let dir = dir.filter(|_| new || kept);
        *self.log.borrow_mut() = dir.and_then(|dir| {
            let _ = std::fs::DirBuilder::new().recursive(true).mode(0o700).create(dir);
            let name = format!("{at}-{}.jsonl", std::process::id());
            let file = std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(dir.join(&name)).ok()?;
            let trace = trace();
            Some(Log {
                name,
                file,
                first: trace.clone(),
                trace,
                spans: 1,
                began: at,
                asked: Value::Null,
                context: Value::Null,
                tokens: [0, 0],
            })
        });
        if new {
            self.typed.borrow_mut().clear();
        }
    }

    /// `more`: said during a task, so it is still that one.
    pub fn asked_for(&self, text: &str, more: bool) {
        let mut used = self.used.borrow_mut();
        if !more {
            *used = Used::default();
        }
        used.asked.push(text.into());
    }

    /// Only the site of `url` is kept: no name, password or port in it.
    pub fn visited(&self, url: &str) {
        let place = url.split_once("://").map_or("", |u| u.1).split(['/', '?', '#']).next().unwrap_or("");
        let site = place.rsplit('@').next().unwrap_or("").split(':').next().unwrap_or("");
        if !site.is_empty() {
            self.used.borrow_mut().sites.insert(site.trim_start_matches("www.").into());
        }
    }

    pub fn used(&self) -> Value {
        let u = self.used.borrow();
        let mut v = json!({"text": u.asked.join("\n"), "sites": u.sites, "tokens": u.tokens, "steps": u.steps, "errors": u.errors,
            "repeats": u.repeats});
        hide(&mut v, &self.typed.borrow());
        v["log"] = self.log.borrow().as_ref().map(|l| l.name.clone()).into(); // whatever was typed, the name stays whole
        v
    }

    fn count(&self, kind: &str, v: &Value) {
        let u = &mut *self.used.borrow_mut();
        match kind {
            "reply" => {
                let t: [i64; 4] = serde_json::from_value(v["tokens"].clone()).unwrap_or_default();
                (0..4).for_each(|i| u.tokens[i] += t[i]);
            }
            "step" => {
                let line = v["line"].as_str().unwrap_or("");
                u.row = if u.last == line { u.row + 1 } else { 1 };
                (u.last, u.repeats) = (line.into(), u.repeats.max(u.row));
                u.steps += 1;
                u.errors += u64::from(!v["error"].is_null());
            }
            _ => {}
        }
    }

    pub fn typed(&self, text: &str) {
        // Also as a list shows it: on one line and cut off.
        let mut typed = self.typed.borrow_mut();
        typed.extend([text.into(), clean(text, 60)]);
        typed.sort_by_key(|t| std::cmp::Reverse(t.len())); // else the start of a longer one goes, and its end stays
    }

    pub fn log(&self, kind: &str, mut v: Value) {
        self.count(kind, &v);
        let mut log = self.log.borrow_mut();
        let Some(log) = log.as_mut() else { return };
        let typed = self.typed.borrow();
        hide(&mut v, &typed);
        // A request and a page wait here for their line: what was typed since goes from them then.
        let kept = |v: &Value| {
            let mut v = v.clone();
            hide(&mut v, &typed);
            v
        };
        let mut take = |k: &str| v[k].take();
        let said = |role: &str, text: &Value| {
            text.as_str().map(|t| json!([{"role": role, "parts": [{"type": "text", "content": t}]}]).to_string())
        };
        let (at, ms, error) = (now(), take("ms").as_u64().unwrap_or(0), take("error"));
        let mut root = false;
        let (name, more) = match kind {
            "task" => return log.asked = take("text"),
            "continue" => {
                // Stopping ended the trace before.
                (log.trace, log.spans, log.began, log.tokens) = (trace(), 1, at, [0, 0]);
                log.asked = Some(take("text"))
                    .filter(|t| t.as_str().is_some_and(|t| !t.is_empty()))
                    .unwrap_or(log.asked.take());
                return;
            }
            "turn" => return log.context = take("context"),
            "reply" => {
                let t: [i64; 4] = serde_json::from_value(take("tokens")).unwrap_or_default();
                log.tokens = [log.tokens[0] + t[0], log.tokens[1] + t[1]];
                let (provider, model) = &*self.model.borrow();
                let more = json!({"gen_ai.operation.name": "chat", "gen_ai.provider.name": provider, "gen_ai.request.model": model,
                    "gen_ai.usage.input_tokens": t[0], "gen_ai.usage.output_tokens": t[1],
                    "gen_ai.usage.cache_read.input_tokens": t[2], "gen_ai.usage.cache_write.input_tokens": t[3],
                    "gen_ai.input.messages": said("user", &kept(&log.context.take())), "gen_ai.output.messages": said("assistant", &take("text")),
                    "hansom.first_word_ms": take("first_ms"), "hansom.turn": take("turn"), "hansom.requests": take("asked")});
                (format!("chat {model}"), more)
            }
            "step" => {
                let line = take("line");
                let tool = line.as_str().unwrap_or("").split(' ').next().unwrap_or("").to_string();
                let more = json!({"gen_ai.operation.name": "execute_tool", "gen_ai.tool.name": tool, "gen_ai.tool.call.arguments": line,
                    "hansom.on": take("on"), "hansom.app": self.state.borrow().app});
                (format!("execute_tool {tool}"), more)
            }
            "end" | "stopped" => {
                root = true;
                let unanswered = kept(&log.context.take());
                let more = json!({"gen_ai.operation.name": "invoke_agent", "gen_ai.agent.name": "Hansom", "gen_ai.conversation.id": log.first, "hansom.outcome": v["outcome"],
                    "gen_ai.usage.input_tokens": log.tokens[0], "gen_ai.usage.output_tokens": log.tokens[1],
                    "gen_ai.input.messages": said("user", &kept(&log.asked)), "gen_ai.output.messages": said("assistant", &v["text"]), "hansom.unanswered": unanswered});
                ("invoke_agent Hansom".into(), more)
            }
            _ => (kind.to_string(), json!({"hansom.said": take("question").as_str().or(take("why").as_str())})),
        };
        // Stopped by the user, or it ended with a problem; else what a step or reply said.
        let failed = match (root, &error) {
            (true, _) if v["ok"] == true || v["outcome"] == "submitted" => None,
            (true, _) => Some(v["text"].as_str().unwrap_or("stopped by the user").to_string()),
            (_, Value::Null) => None,
            (_, e) => Some(e.as_str().map_or_else(|| e.to_string(), String::from)),
        };
        let value = |v: &Value| match v {
            Value::Number(n) => json!({"intValue": n.to_string()}),
            v => json!({"stringValue": v.as_str().map_or_else(|| v.to_string(), String::from)}),
        };
        let more = more.as_object().into_iter().flatten().filter(|(_, v)| !v.is_null());
        let more: Vec<_> = more.map(|(k, v)| json!({"key": k, "value": value(v)})).collect();
        log.spans += 1;
        let ns = |ms: u64| format!("{ms}000000");
        let id = |n: u64| format!("{n:016x}");
        let span = json!({"traceId": log.trace, "spanId": id(if root { 1 } else { log.spans }), "parentSpanId": if root { String::new() } else { id(1) },
            "name": name, "kind": if kind == "reply" { 3 } else { 1 }, "startTimeUnixNano": ns(if root { log.began } else { at - ms }), "endTimeUnixNano": ns(at),
            "attributes": more, "status": failed.map_or(json!({}), |why| json!({"code": 2, "message": why}))});
        let service = json!({"attributes": [{"key": "service.name", "value": {"stringValue": "hansom"}}]});
        let line = json!({"resourceSpans": [{"resource": service, "scopeSpans": [{"scope": {"name": "hansom"}, "spans": [span]}]}]});
        let _ = log.file.write_all(format!("{line}\n").as_bytes()); // a full disk must not end a task
    }
}

/// A name that no other trace has.
fn trace() -> String {
    static LAST: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
    let n = LAST.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    format!("{:016x}{:08x}{n:08x}", now(), std::process::id())
}

/// In milliseconds since 1970.
fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as u64
}

/// Take typed text out of everything in `v`.
fn hide(v: &mut Value, typed: &[String]) {
    match v {
        Value::String(s) => {
            for t in typed.iter().filter(|t| !t.is_empty()) {
                let gone = format!("[typed {} chars]", t.chars().count());
                let quoted = crate::screen::quote(t);
                *s = s.replace(&quoted, &gone);
                let code = t.len() == 3 && t.bytes().all(|b| b.is_ascii_digit()); // of a card
                if code || t.chars().count() > 3 {
                    *s = s.replace(t.as_str(), &gone);
                }
            }
        }
        Value::Array(a) => a.iter_mut().for_each(|v| hide(v, typed)),
        Value::Object(o) => o.values_mut().for_each(|v| hide(v, typed)),
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_target_change_discards_its_predecessors_screen() {
        let app = App::new();
        let target = |first_seq| State { app: "Editor".into(), first_seq: Some(first_seq), ..Default::default() };
        app.state(target(1));
        app.newest.replace(Some(Rc::new(Frame {
            seq: 1,
            captured: 0.0,
            w: 10,
            h: 10,
            jpeg: vec![],
            open: Default::default(),
        })));
        app.elements(serde_json::from_value(json!({"table":"t1", "frame_seq":1, "frame":[10,10]})).unwrap());
        app.state(target(1));
        assert!(app.newest().is_some() && app.list.borrow().is_some());
        app.state(target(2));
        assert!(app.newest().is_none() && app.list.borrow().is_none());
    }

    #[test]
    fn a_task_is_a_trace_without_what_was_typed() {
        let scratch = tempfile::tempdir().unwrap();
        let dir = scratch.path().join("logs");
        let app = App::new();
        app.model.replace(("openai", "gpt".into()));
        app.open_log(Some(&dir), true);
        app.log("task", json!({"text": "Say hello, my \"secret\""}));
        app.log("turn", json!({"turn": 1, "context": "a page with my \"secret\""}));
        app.typed("my \"secret\"");
        app.typed("secret.example");
        app.asked_for("Say my \"secret\"", false);
        app.visited("https://ann:pw@www.a.example:81/x?q=secret");
        app.visited("https://secret.example/");
        app.typed("jsonl");
        app.typed("731");
        app.asked_for("The code is 731", true);
        let used = app.used();
        assert!(
            used["sites"][0] == "a.example"
                && !used.to_string().contains("secret")
                && !used["text"].to_string().contains("731"),
            "{used}"
        );
        assert!(used["log"].as_str().is_some_and(|l| dir.join(l).exists()), "{used}");
        app.log(
            "reply",
            json!({"turn": 1, "text": "type my \"secret\"", "ms": 5, "tokens": [10, 2, 3, 4], "error": null}),
        );
        app.log(
            "step",
            json!({"line": "type my \"secret\"", "ms": 7, "error": "it failed: my \"secret\" is not there"}),
        );
        app.log("turn", json!({"turn": 2, "context": "the last page"}));
        app.log("stopped", json!({}));
        app.log("continue", json!({"text": null}));
        app.log("end", json!({"ok": true, "text": "Hello."}));
        let file = std::fs::read_dir(&dir).unwrap().next().unwrap().unwrap().path();
        let text = std::fs::read_to_string(&file).unwrap();
        let logged = |dir, new| {
            app.open_log(dir, new);
            !app.used()["log"].is_null()
        };
        assert!(logged(Some(&*dir), false)); // the same conversation goes on
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(!logged(Some(&*dir), false)); // its log was deleted
        assert!(!logged(None, true) && !logged(Some(&*dir), false)); // turned on halfway
        assert!(logged(Some(&*dir), true));
        assert!(!text.contains("secret"));
        let all: Vec<Value> = text.lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        let spans: Vec<&Value> = all.iter().map(|v| &v["resourceSpans"][0]["scopeSpans"][0]["spans"][0]).collect();
        let names: Vec<_> = spans.iter().map(|s| s["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["chat gpt", "execute_tool type", "invoke_agent Hansom", "invoke_agent Hansom"]);
        assert_eq!(spans[1]["parentSpanId"], spans[2]["spanId"]);
        assert_eq!(spans[1]["status"]["message"], "it failed: [typed 11 chars] is not there");
        assert_eq!(spans[2]["status"]["code"], 2);
        assert!(spans[2].to_string().contains("the last page")); // stopped before the model said anything to it
        assert_eq!(spans[3]["status"], json!({}));
        assert_ne!(spans[2]["traceId"], spans[3]["traceId"]);
    }
}
