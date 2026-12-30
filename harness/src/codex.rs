//! A ChatGPT plan, through the Codex that the user installed and signed in to
//! themselves. Hansom never sees that sign-in. Codex is only the way to the
//! model: each request is a thread of its own that is not kept, with no tools,
//! no servers of the user and none of their instructions.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex, mpsc as pipe};

use serde_json::{Value, json};
use tokio::sync::{Mutex as Lock, mpsc};
use tokio::time::timeout;

use crate::model::{Ask, Event, Listed, SILENCE, Settings, Tokens};

const GONE: &str = "Codex stopped working. Try again.";
const SIGN_IN: &str = "Codex is not signed in with ChatGPT. Sign in, then try again.";
const OLD: &str = "This version of Codex does not work with Hansom. Update it, then try again.";
/// None: Codex is gone.
type Waiting = Arc<Mutex<Option<HashMap<String, mpsc::UnboundedSender<Value>>>>>;

pub struct Codex {
    pub settings: Settings,
    server: Lock<Option<Arc<Server>>>,
}

/// One Codex, for as long as Hansom's harness runs with these settings.
struct Server {
    child: Mutex<Child>,
    to: pipe::Sender<String>,
    /// Who waits for the answer to a request ("7") or for the news of a thread (its id).
    waiting: Waiting,
    last: AtomicU64,
    models: Vec<Value>,
}

impl Drop for Server {
    fn drop(&mut self) {
        let child = self.child.get_mut().unwrap();
        let _ = child.kill();
        let _ = child.wait();
    }
}

/// A build for tests may use the Codex of this Mac as it is, without a ChatGPT account.
fn as_is() -> bool {
    cfg!(debug_assertions) && std::env::var("HANSOM_CODEX_AS_IS").is_ok()
}

impl Server {
    async fn start(tool: &str) -> Result<Arc<Server>, String> {
        let mut c = Command::new(tool);
        c.arg("app-server").args(["-c", "notify=[]", "-c", "web_search=\"disabled\""]);
        let own = as_is();
        if !own {
            c.args(["--forced-login-method", "chatgpt", "-c", "model_provider=\"openai\""]);
        }
        // Its plan, not an API key that lies around. An empty folder: no project of the user.
        // A Codex from npm needs the node next to it, and an app has a short PATH.
        let folder = std::path::Path::new(tool).parent().map(|f| f.display().to_string()).unwrap_or_default();
        let path = std::env::var("PATH").unwrap_or_default();
        c.env("PATH", format!("{folder}:{path}"))
            .env_remove("OPENAI_API_KEY")
            .env_remove("CODEX_API_KEY")
            .env_remove("OPENAI_BASE_URL")
            .current_dir("/var/empty");
        c.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        let mut child = c.spawn().map_err(|_| "Hansom could not start Codex. Install it again.")?;
        let (mut stdin, stdout) = (child.stdin.take().unwrap(), child.stdout.take().unwrap());
        let (to, lines) = pipe::channel::<String>();
        std::thread::spawn(move || lines.iter().all(|l| writeln!(stdin, "{l}").and_then(|()| stdin.flush()).is_ok()));
        let waiting: Waiting = Arc::new(Mutex::new(Some(HashMap::new())));
        let (who, late) = (waiting.clone(), to.clone());
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines().map_while(Result::ok) {
                let v: Value = serde_json::from_str(&line).unwrap_or_default();
                let thread = v["params"]["threadId"].as_str();
                let mut who = who.lock().unwrap();
                let Some(who) = who.as_mut() else { break };
                if let Some(thread) = thread {
                    match who.get(thread) {
                        Some(tx) => drop(tx.send(v)),
                        // Nobody wants its answer any more: it was asked twice, or stopped.
                        None if v["method"] == "turn/started" => {
                            drop(late.send(stop(thread, &v["params"]["turn"]["id"])))
                        }
                        None => {}
                    }
                } else if let Some(tx) = v["id"].as_u64().and_then(|n| who.remove(&n.to_string())) {
                    let _ = tx.send(v);
                }
            }
            who.lock().unwrap().take(); // everyone who waits is told that it is gone
        });
        let mut s = Server { child: child.into(), to, waiting, last: 0.into(), models: vec![] };
        let me = json!({"clientInfo": {"name": "hansom", "title": "Hansom", "version": env!("CARGO_PKG_VERSION")}, "capabilities": {"experimentalApi": true}});
        s.call("initialize", me).await?;
        let _ = s.to.send(json!({"method": "initialized"}).to_string());
        let who = s.call("account/read", json!({"refreshToken": false})).await?;
        if !own && who["account"]["type"] != "chatgpt" {
            return Err(SIGN_IN.into());
        }
        s.models = s.call("model/list", json!({})).await?["data"].as_array().cloned().unwrap_or_default();
        Ok(Arc::new(s))
    }

    fn wait_for(&self, name: String) -> mpsc::UnboundedReceiver<Value> {
        let (tx, rx) = mpsc::unbounded_channel();
        if let Some(who) = self.waiting.lock().unwrap().as_mut() {
            who.insert(name, tx);
        }
        rx
    }

    async fn call(&self, method: &str, params: Value) -> Result<Value, String> {
        let id = self.last.fetch_add(1, Relaxed) + 1;
        let mut answer = self.wait_for(id.to_string());
        let _ = self.to.send(json!({"id": id, "method": method, "params": params}).to_string());
        let mut v = answer.recv().await.ok_or(GONE)?;
        if v["error"].is_object() { Err(failed(&v["error"])) } else { Ok(v["result"].take()) }
    }
}

impl Codex {
    pub fn new(settings: &Settings) -> Codex {
        Codex { settings: settings.clone(), server: Lock::default() }
    }

    async fn server(&self) -> Result<Arc<Server>, String> {
        let mut server = self.server.lock().await;
        if server.as_ref().is_some_and(|s| s.child.lock().unwrap().try_wait().is_ok_and(|end| end.is_none())) {
            return Ok(server.clone().unwrap());
        }
        *server = Some(timeout(SILENCE, Server::start(&self.settings.codex)).await.map_err(|_| GONE)??);
        Ok(server.clone().unwrap())
    }

    pub async fn warm(&self) {
        let _ = self.server().await;
    }

    pub async fn list(&self) -> Result<Vec<Listed>, String> {
        let server = self.server().await?;
        let sees = |m: &&Value| {
            m["hidden"] != true && m["inputModalities"].as_array().is_none_or(|i| i.contains(&json!("image")))
        };
        let listed = server.models.iter().filter(sees).filter_map(|m| {
            let id = m["model"].as_str()?;
            Some(Listed { id: id.into(), name: m["displayName"].as_str().unwrap_or(id).into() })
        });
        let first = Listed { id: "default".into(), name: "Default (chosen by Codex)".into() };
        Ok(std::iter::once(first).chain(listed).collect())
    }

    pub async fn open(&self, ask: &Ask) -> Result<Stream, String> {
        let server = self.server().await?;
        let model = server.models.iter().find(|m| {
            if self.settings.model == "default" { m["isDefault"] == true } else { m["model"] == *self.settings.model }
        });
        let levels = model.and_then(|m| m["supportedReasoningEfforts"].as_array()).cloned().unwrap_or_default(); // the least first
        let has = |more: &&str| levels.iter().any(|l| l["reasoningEffort"] == **more);
        let least = levels.first().and_then(|l| l["reasoningEffort"].as_str()).unwrap_or("low");
        let named = (self.settings.model != "default").then_some(&self.settings.model);
        let name = model.map_or(json!(named), |m| m["model"].clone());
        let from = (!as_is()).then_some("openai"); // whatever the user's own settings of Codex say
        let system = if ask.system.is_empty() { "Answer the user." } else { &ask.system };
        let made = server.call("thread/start", json!({
            "model": name, "modelProvider": from, "ephemeral": true, "isolatedDynamicTools": true, "environments": [], "dynamicTools": [],
            "sandbox": "read-only", "approvalPolicy": "never", "baseInstructions": system, "developerInstructions": "Reply with plain text only.",
        })).await?;
        // An older Codex takes no notice of the word that keeps its tools and the user's servers out.
        let thread =
            made["thread"]["id"].as_str().filter(|_| made["isolatedDynamicTools"] == true).ok_or(OLD)?.to_string();
        if from.is_some_and(|f| made["modelProvider"] != f) {
            return Err(
                "Codex is set to use a provider other than ChatGPT, so Hansom did not ask it. Change that in Codex’s settings.".into()
            );
        }
        let news = server.wait_for(thread.clone());
        let stream = Stream { server, thread, turn: None, news, tokens: None, ended: false };
        let mut input = vec![json!({"type": "text", "text": ask.whole()})];
        input.extend(ask.images.iter().map(|i| json!({"type": "image", "url": format!("data:image/jpeg;base64,{}", aws_smithy_types::base64::encode(i))})));
        let turn = json!({"threadId": stream.thread, "input": input, "effort": self.settings.more().filter(has).unwrap_or(least)});
        stream.server.call("turn/start", turn).await?;
        Ok(stream)
    }
}

pub struct Stream {
    server: Arc<Server>,
    thread: String,
    /// Under way.
    turn: Option<String>,
    news: mpsc::UnboundedReceiver<Value>,
    tokens: Option<Tokens>,
    ended: bool,
}

fn stop(thread: &str, turn: &Value) -> String {
    json!({"id": 0, "method": "turn/interrupt", "params": {"threadId": thread, "turnId": turn}}).to_string()
}

impl Drop for Stream {
    fn drop(&mut self) {
        if let Some(who) = self.server.waiting.lock().unwrap().as_mut() {
            who.remove(&self.thread);
        }
        while let Ok(v) = self.news.try_recv() {
            self.turn = v["params"]["turn"]["id"].as_str().map(Into::into).or(self.turn.take());
            self.ended |= v["method"] == "turn/completed";
        }
        if let (Some(turn), false) = (&self.turn, self.ended) {
            let _ = self.server.to.send(stop(&self.thread, &json!(turn)));
        }
        let done = json!({"id": 0, "method": "thread/unsubscribe", "params": {"threadId": self.thread}});
        let _ = self.server.to.send(done.to_string());
    }
}

impl Stream {
    pub async fn next(&mut self) -> Result<Option<Event>, String> {
        while !self.ended {
            let v = self.news.recv().await.ok_or(GONE)?;
            let p = &v["params"];
            match v["method"].as_str().unwrap_or("") {
                "turn/started" => self.turn = p["turn"]["id"].as_str().map(Into::into),
                "item/agentMessage/delta" => return Ok(Some(Event::Text(p["delta"].as_str().unwrap_or("").into()))),
                "item/started" => match p["item"]["type"].as_str().unwrap_or("") {
                    "reasoning" => return Ok(Some(Event::Thinking)),
                    "userMessage" | "agentMessage" => {}
                    _ => return Err("Codex began to use a tool of its own, so Hansom stopped it. Try again.".into()),
                },
                "thread/tokenUsage/updated" => {
                    let count = |k| p["tokenUsage"]["last"][k].as_i64().unwrap_or(0) as i32;
                    self.tokens = Some([count("inputTokens"), count("outputTokens"), count("cachedInputTokens"), 0]);
                }
                "error" if p["willRetry"] != true => return Err(failed(&p["error"])),
                "turn/completed" => {
                    self.ended = true;
                    if p["turn"]["error"].is_object() {
                        return Err(failed(&p["turn"]["error"]));
                    }
                    return Ok(Some(Event::End(self.tokens)));
                }
                _ => {}
            }
        }
        Ok(None)
    }
}

fn failed(error: &Value) -> String {
    match error["codexErrorInfo"].as_str().unwrap_or("") {
        "usageLimitExceeded" | "rateLimitExceeded" => {
            "Your ChatGPT plan has reached its limit for now. Wait, or choose another provider in Settings.".into()
        }
        "unauthorized" => SIGN_IN.into(),
        "modelNotFound" => "Your ChatGPT plan does not offer this model. Choose another one.".into(),
        _ => format!(
            "Codex gave an error: {}",
            error["message"].as_str().unwrap_or("no details").chars().take(200).collect::<String>()
        ),
    }
}
