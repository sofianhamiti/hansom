//! OpenAI's Chat Completions over HTTPS: OpenAI itself and every service that speaks it.
//! And Anthropic's Messages: its own copy of Chat Completions is only for trying out.

use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::time::Duration;

use reqwest::{Client, RequestBuilder, Response, StatusCode, Url, redirect::Policy};
use serde_json::{Value, json};
use tokio::sync::OnceCell;

use crate::bedrock::effort;
use crate::model::{Ask, Event, LOADING, Listed, SILENCE, Settings, Tokens};

/// Tokens that a model on this Mac must be able to read at once: a full page and what was done so far.
const ROOM: u64 = 32768;

pub struct Http {
    settings: Settings,
    /// Two, each with its own connections, as for Bedrock.
    clients: [Client; 2],
    /// A model on this Mac.
    pub local: bool,
    /// Ollama there: its own format, or it reads only the first few pages of a request.
    ollama: bool,
    studio: bool,
    /// One at a time loads the model.
    loading: tokio::sync::Mutex<()>,
    /// OpenAI itself, Bedrock in OpenAI's format, or OpenRouter.
    official: bool,
    router: bool,
    claude: bool,
    gemini: bool,
    azure: bool,
    /// It refused the mark once.
    unmarked: AtomicBool,
    /// The least thinking that the model of OpenRouter allows.
    least: OnceCell<Option<String>>,
}

/// In the names of models that do something else than read and write.
const OTHERS: [&str; 14] = [
    "embed",
    "tts",
    "whisper",
    "audio",
    "realtime",
    "live",
    "image",
    "imagen",
    "veo",
    "sora",
    "dall-e",
    "moderation",
    "transcribe",
    "aqa",
];

/// GPT-5.6 and later bill 25% more for what they keep for the next request, and keep all of it when left alone.
/// Only the instructions come again: with a mark after them they cost a twentieth, and the rest nothing extra.
pub fn marks(model: &str) -> bool {
    let version = model.split_once("gpt-").map_or("", |(_, v)| v.split('-').next().unwrap_or(""));
    let mut n = version.split('.').map(|n| n.parse::<u32>().ok());
    n.next().flatten().is_some_and(|major| (major, n.next().flatten().unwrap_or(0)) >= (5, 6))
}

/// The request in the format of Chat Completions.
pub fn chat(ask: &Ask, marked: bool) -> Value {
    let mut content: Vec<Value> = vec![];
    for data in ask.images.iter().map(aws_smithy_types::base64::encode) {
        content.push(json!({"type": "image_url", "image_url": {"url": format!("data:image/jpeg;base64,{data}")}}));
    }
    if !ask.stays.is_empty() {
        let mut stays = json!({"type": "text", "text": ask.stays});
        if marked {
            stays["prompt_cache_breakpoint"] = json!({"mode": "explicit"});
        }
        content.insert(0, stays);
    }
    content.push(json!({"type": "text", "text": ask.user}));
    let mut body = json!({"stream": true, "messages": [{"role": "user", "content": content}]});
    if marked {
        body["prompt_cache_options"] = json!({"mode": "explicit"});
    }
    if !ask.system.is_empty() {
        let mut system = json!({"role": "system", "content": ask.system});
        if marked {
            system["content"] =
                json!([{"type": "text", "text": ask.system, "prompt_cache_breakpoint": {"mode": "explicit"}}]);
        }
        body["messages"].as_array_mut().expect("a list").insert(0, system);
    }
    body
}

impl Http {
    pub fn new(settings: &Settings) -> Http {
        let client = || {
            // The key must not follow to another address.
            let c = Client::builder().redirect(Policy::none()).connect_timeout(Duration::from_secs(5));
            c.read_timeout(if settings.address.starts_with("http://") { LOADING } else { SILENCE })
                .build()
                .expect("a client")
        };
        let host = Url::parse(&settings.address).ok().and_then(|u| u.host_str().map(String::from)).unwrap_or_default();
        let local = ["localhost", "127.0.0.1", "[::1]"].contains(&host.as_str());
        let (ollama, studio) = (settings.runner == "Ollama", settings.runner == "LM Studio");
        let router = host == "openrouter.ai";
        let azure = [".openai.azure.com", ".services.ai.azure.com", ".cognitiveservices.azure.com"]
            .iter()
            .any(|end| host.ends_with(end));
        let official = azure
            || router
            || host == "api.openai.com"
            || host.starts_with("bedrock-") && host.ends_with(".amazonaws.com");
        let claude = host == "api.anthropic.com";
        Http {
            settings: settings.clone(),
            clients: [client(), client()],
            local,
            ollama,
            studio,
            loading: Default::default(),
            official,
            router,
            claude,
            gemini: host == "generativelanguage.googleapis.com",
            azure,
            unmarked: AtomicBool::new(false),
            least: OnceCell::new(),
        }
    }

    /// Ollama's own way to ask. It gives every model little room to read unless it is told how much.
    fn own(&self, ask: &Ask) -> Value {
        let images: Vec<_> = ask.images.iter().map(aws_smithy_types::base64::encode).collect();
        json!({"model": self.settings.model, "stream": true, "think": false,
            "messages": [{"role": "system", "content": ask.system}, {"role": "user", "content": ask.whole(), "images": images}],
            "options": {"num_ctx": ROOM, "num_predict": self.settings.room()}})
    }

    /// The models that LM Studio has, with what each can do and what is loaded.
    async fn studio(&self) -> Result<Vec<Value>, String> {
        let url = self.url("models")?.replace("/v1/", "/api/v1/");
        let r = self.sign(self.clients[0].get(url)).send().await;
        let r =
            r.map_err(|_| "LM Studio’s server is off. In LM Studio, open Developer and start it, then try again.")?;
        if !r.status().is_success() {
            return Err(refused(r).await);
        }
        let mut all: Value = r.json().await.map_err(|_| "LM Studio did not list its models.")?;
        Ok(all["models"].as_array_mut().map(std::mem::take).unwrap_or_default())
    }

    /// The name to ask for, once it is loaded with enough room to read: left to itself, LM Studio gives it little.
    async fn loaded(&self) -> Result<String, String> {
        let _one = self.loading.lock().await;
        let name = &self.settings.model;
        let all = self.studio().await?;
        let Some(m) = all.iter().find(|m| m["key"] == **name) else { return Ok(name.clone()) };
        let room = m["max_context_length"].as_u64().unwrap_or(ROOM).min(ROOM);
        let mut there = m["loaded_instances"].as_array().into_iter().flatten();
        if let Some(i) = there.find(|i| i["config"]["context_length"].as_u64() >= Some(room)) {
            return Ok(i["id"].as_str().unwrap_or(name).into());
        }
        let load = self.clients[0].post(self.url("models/load")?.replace("/v1/", "/api/v1/"));
        let r = self.sign(load).json(&json!({"model": name, "context_length": room})).send().await;
        let r = r.map_err(|_| "LM Studio could not load this model. It may be too large for this Mac.")?;
        if !r.status().is_success() {
            return Err(refused(r).await);
        }
        let v: Value = r.json().await.unwrap_or_default();
        Ok(v["instance_id"].as_str().unwrap_or(name).into())
    }

    /// The model is there before the first task.
    pub async fn warm(&self) {
        if self.studio {
            let _ = self.loaded().await;
        }
    }

    /// The models of Ollama on this Mac that see pictures. Those of its cloud would leave it.
    async fn installed(&self) -> Result<Vec<Listed>, String> {
        let url = self.url("tags")?.replace("/v1/", "/api/");
        let r = self.clients[0].get(url).send().await.map_err(|_| "Ollama is not running. Open it, then try again.")?;
        let all: Value = r.json().await.map_err(|_| "Ollama did not list its models.")?;
        let here = |m: &&Value| {
            m["remote_host"].is_null() && m["capabilities"].as_array().is_none_or(|c| c.contains(&json!("vision")))
        };
        let names = all["models"].as_array().into_iter().flatten().filter(here).filter_map(|m| m["name"].as_str());
        Ok(names.map(|n| Listed { id: n.into(), name: n.trim_end_matches(":latest").into() }).collect())
    }

    fn url(&self, path: &str) -> Result<String, String> {
        let url = format!("{}/{path}", self.settings.address.trim_end_matches('/'));
        let safe = url.starts_with("https://") || self.local;
        safe.then_some(url).ok_or_else(|| "The address must start with https://. Change it in Settings.".into())
    }

    fn sign(&self, call: RequestBuilder) -> RequestBuilder {
        let key = &self.settings.key;
        if self.claude {
            call.header("x-api-key", key).header("anthropic-version", "2026-10-21")
        } else if key.is_empty() {
            call
        } else {
            call.bearer_auth(key)
        }
    }

    /// The models to choose from. OpenAI does not tell which ones see pictures; the check finds out.
    pub async fn list(&self) -> Result<Vec<Listed>, String> {
        if self.ollama {
            return self.installed().await;
        }
        if self.studio {
            let all = self.studio().await?;
            let sees = all.iter().filter(|m| m["capabilities"]["vision"] == true);
            return Ok(sees
                .filter_map(|m| {
                    let id = m["key"].as_str()?;
                    Some(Listed { id: id.into(), name: m["display_name"].as_str().unwrap_or(id).into() })
                })
                .collect());
        }
        let mut path = "models".to_string();
        if self.router {
            path += "?input_modalities=text,image&endpoints=/api/v1/chat/completions&sort=most-popular";
            path += if self.settings.private { "&zdr=true" } else { "" };
        }
        if self.claude {
            path += "?limit=1000";
        }
        let call = self.clients[0].get(self.url(&path)?);
        // OpenRouter shows it to everyone, also with a key that has ended.
        let call = if self.router { call } else { self.sign(call) };
        let r = call.send().await.map_err(|_| "Nothing answers at this address. Check it in Settings.")?;
        if !r.status().is_success() {
            return Err(refused(r).await);
        }
        let all: Value =
            r.json().await.map_err(|_| "This address does not list its models. Type the model’s ID instead.")?;
        let mut all = all["data"].as_array().cloned().unwrap_or_default();
        if self.router {
            all.sort_by_key(|m| m["id"].as_str().is_some_and(|id| id.ends_with(":free"))); // most are too busy to use
        } else {
            all.sort_by_key(|m| std::cmp::Reverse(m["created"].as_i64())); // the newest at the top
        }
        let listed = all.iter().filter_map(|m| {
            let id = m["id"].as_str()?.trim_start_matches("models/");
            let writes = &m["architecture"]["output_modalities"];
            let can = |what: &str| m["capabilities"][what]["supported"].as_bool();
            let other = if self.router {
                writes.as_array().is_none_or(|w| !w.contains(&json!("text")) || w.contains(&json!("audio")))
            } else {
                OTHERS.iter().any(|o| id.contains(o))
            };
            if other || can("image_input") == Some(false) {
                return None;
            }
            Some(Listed { id: id.into(), name: m["name"].as_str().or(m["display_name"].as_str()).unwrap_or(id).into() })
        });
        Ok(listed.collect())
    }

    /// Left to itself, many a model there thinks as long as it can.
    async fn least(&self) -> Option<String> {
        let url = self.url(&format!("model/{}", self.settings.model)).ok()?;
        let call = self.clients[0].get(url).timeout(Duration::from_secs(5)).send();
        let m: Value = call.await.ok()?.json().await.ok()?;
        let how = m["data"]["reasoning"].as_object()?;
        if how.get("mandatory") != Some(&json!(true)) {
            return Some("none".into());
        }
        let levels = how.get("supported_efforts").and_then(Value::as_array); // the highest first
        Some(levels.and_then(|l| l.last()?.as_str()).unwrap_or("low").into())
    }

    pub async fn open(&self, which: usize, ask: &Ask) -> Result<Stream, String> {
        let s = &self.settings;
        let url = self.url(if self.claude { "messages" } else { "chat/completions" })?;
        let marked = self.official && marks(&s.model) && !self.unmarked.load(Relaxed);
        let mut body = chat(ask, marked);
        body["model"] = s.model.clone().into();
        if self.claude {
            let mut content = vec![];
            for data in ask.images.iter().map(aws_smithy_types::base64::encode) {
                let source = json!({"type": "base64", "media_type": "image/jpeg", "data": data});
                content.push(json!({"type": "image", "source": source}));
            }
            content.push(json!({"type": "text", "text": ask.whole()}));
            body["messages"] = json!([{"role": "user", "content": content}]);
        }
        // OpenAI and Bedrock know the newer fields; another service may refuse them.
        let gpt = s.model.contains("gpt-") && self.official;
        // Azure asks by the name that its owner gave the model.
        body[if gpt || self.azure { "max_completion_tokens" } else { "max_tokens" }] = s.room().into();
        if self.official {
            body["stream_options"] = json!({"include_usage": true});
        }
        if self.claude {
            let (max, extra) = effort(s);
            body["max_tokens"] = max.into();
            if let Some((a, b, v)) = extra {
                body[a] = json!({b: v});
            }
            if !ask.system.is_empty() {
                body["system"] = json!([{"type": "text", "text": ask.system, "cache_control": {"type": "ephemeral"}}]);
            }
        } else if self.router {
            let least = self.least.get_or_init(|| self.least()).await.as_deref();
            if let Some(effort) = least.map(|l| s.more().unwrap_or(l)) {
                body["reasoning"] = json!({"effort": effort});
            }
            if s.private {
                body["provider"] = json!({"zdr": true});
            }
        } else if self.gemini {
            body["reasoning_effort"] = s.more().unwrap_or("low").into(); // every one of them takes low, and only old ones none
        } else if gpt {
            let fast = s.model.contains("terra") || s.model.contains("luna"); // the others refuse none
            body["reasoning_effort"] = s.more().unwrap_or(if fast { "none" } else { "low" }).into();
        }
        let url = if self.ollama { url.replace("/v1/chat/completions", "/api/chat") } else { url };
        if self.ollama {
            // Never one that has gone since, or that runs in its cloud.
            if !self.installed().await?.iter().any(|m| m.id == s.model) {
                return Err("This model is not on this Mac, or cannot see pictures. Choose another one.".into());
            }
            body = self.own(ask);
        } else if self.studio {
            body["model"] = self.loaded().await?.into();
            body["reasoning_effort"] = "none".into();
        }
        let mut tries = 0;
        loop {
            tries += 1;
            match self.sign(self.clients[which].post(&url)).json(&body).send().await {
                Ok(r) if r.status().is_success() => {
                    // It took the request only without the mark.
                    let refused = marked && !body["prompt_cache_options"].is_object();
                    self.unmarked.fetch_or(refused, Relaxed);
                    return Ok(Stream { from: r, half: vec![], read: Read::default() });
                }
                Ok(r) if tries < 3 && (r.status().is_server_error() || r.status() == StatusCode::TOO_MANY_REQUESTS) => {
                }
                Err(_) if tries < 3 && !self.local => {}
                Ok(r) if self.router && r.status() == StatusCode::UNAUTHORIZED => {
                    return Err(
                        "OpenRouter did not accept the sign-in. It may have expired. In Settings, sign out, then sign in again."
                            .into(),
                    );
                }
                // Some must think, whatever the list says.
                Ok(r)
                    if tries < 3 && r.status() == StatusCode::BAD_REQUEST && body["reasoning"]["effort"] == "none" =>
                {
                    body["reasoning"] = json!({"effort": "low"});
                }
                // It does not know the mark.
                Ok(r)
                    if tries < 3
                        && r.status() == StatusCode::BAD_REQUEST
                        && body["prompt_cache_options"].is_object() =>
                {
                    body["messages"] = chat(ask, false)["messages"].take();
                    body.as_object_mut().map(|b| b.remove("prompt_cache_options"));
                }
                Ok(r) if self.router && r.status() == StatusCode::NOT_FOUND => {
                    return Err(if s.private {
                        "OpenRouter does not offer this model to your account, or only from providers that keep data. Choose another one, or turn off “Use only providers that don’t keep your data”."
                    } else {
                        "OpenRouter does not offer this model to your account. Choose another one."
                    }
                    .into());
                }
                Ok(r) if self.router && r.status() == StatusCode::PAYMENT_REQUIRED => {
                    return Err("Your OpenRouter account has too little credit. Add credit, then try again.".into());
                }
                Ok(r) if s.model.ends_with(":free") && r.status() == StatusCode::TOO_MANY_REQUESTS => {
                    return Err(
                        "This free model is too busy right now, as free ones often are. Choose a paid one.".into()
                    );
                }
                Ok(r) => return Err(refused(r).await),
                Err(e) if self.local && !e.is_connect() => {
                    return Err("The model on this Mac took too long. Try again.".into());
                }
                Err(_) if self.local => {
                    return Err("Nothing answers at this address. Is the model running on this Mac?".into());
                }
                Err(_) => {
                    return Err(
                        "Cannot reach the AI model. Check your internet connection and the address in Settings.".into(),
                    );
                }
            }
            tokio::time::sleep(Duration::from_millis(300 * tries)).await;
        }
    }
}

/// What went wrong, in words for the person.
async fn refused(r: Response) -> String {
    let status = r.status();
    if status == StatusCode::UNAUTHORIZED {
        return "The API key was not accepted. Check it in Settings.".into();
    }
    let said: Value = r.json().await.unwrap_or_default();
    failed(&said["error"], status.as_u16().into())
}

fn failed(error: &Value, code: u64) -> String {
    let code = error["code"].as_u64().unwrap_or(code);
    if code == 429 || code == 502 || code == 503 || code == 529 {
        return "This model is too busy right now. Try again, or choose another one.".into();
    }
    // OpenRouter puts what the company behind it said in raw.
    let said =
        error["metadata"]["raw"].as_str().or(error["message"].as_str()).or(error.as_str()).unwrap_or("no details");
    format!("The AI model gave an error: {}", said.chars().take(200).collect::<String>())
}

/// Lines of `data: {...}`, the last one `data: [DONE]`.
pub struct Stream {
    from: Response,
    half: Vec<u8>,
    read: Read,
}

/// What the pieces of a reply said so far.
#[derive(Default)]
pub struct Read {
    pub tokens: Option<Tokens>,
    pub stopped: bool,
    /// The end came with the last word.
    pub cut: bool,
}

impl Stream {
    /// The next event that matters; None when the answer broke off.
    pub async fn next(&mut self) -> Result<Option<Event>, String> {
        if std::mem::take(&mut self.read.cut) {
            return Ok(Some(Event::Cut));
        }
        loop {
            while let Some(end) = self.half.iter().position(|b| *b == b'\n') {
                let line: Vec<u8> = self.half.drain(..=end).collect();
                if let Some(ev) = self.read.line(&String::from_utf8_lossy(&line))? {
                    return Ok(Some(ev));
                }
            }
            match self.from.chunk().await.map_err(|_| "The AI model’s answer broke off. Try again.")? {
                Some(bytes) => self.half.extend_from_slice(&bytes),
                // Not every service says [DONE].
                None => return Ok(std::mem::take(&mut self.read.stopped).then_some(Event::End(self.read.tokens))),
            }
        }
    }
}

impl Read {
    fn line(&mut self, line: &str) -> Result<Option<Event>, String> {
        if line.starts_with('{') {
            return self.ollama(&serde_json::from_str(line).unwrap_or_default());
        }
        let Some(data) = line.trim().strip_prefix("data:").map(str::trim) else { return Ok(None) };
        if data == "[DONE]" {
            self.stopped = false;
            return Ok(Some(Event::End(self.tokens)));
        }
        if data.is_empty() {
            return Ok(None);
        }
        self.piece(&serde_json::from_str(data).map_err(|_| "The AI model’s answer broke off. Try again.")?)
    }

    pub fn piece(&mut self, v: &Value) -> Result<Option<Event>, String> {
        if v["error"].is_object() {
            return Err(failed(&v["error"], 0));
        }
        if let Some(kind) = v["type"].as_str() {
            return Ok(self.claude(kind, v)); // only Anthropic names its events
        }
        if let Some(all) = v["usage"]["prompt_tokens"].as_i64() {
            let (n, kept) = (|n: &Value| n.as_i64().unwrap_or(0) as i32, &v["usage"]["prompt_tokens_details"]);
            let (out, read, wrote) =
                (n(&v["usage"]["completion_tokens"]), n(&kept["cached_tokens"]), n(&kept["cache_write_tokens"]));
            self.tokens = Some([all as i32, out, read, wrote]);
        }
        let choice = &v["choices"][0];
        self.stopped |= !choice["finish_reason"].is_null();
        if let Some(text) = choice["delta"]["content"].as_str().filter(|t| !t.is_empty()) {
            self.cut = choice["finish_reason"] == "length";
            return Ok(Some(Event::Text(text.into())));
        }
        Ok(match choice["finish_reason"].as_str() {
            Some("length") => Some(Event::Cut),
            None if choice.is_object() => Some(Event::Thinking),
            _ => None,
        })
    }

    fn ollama(&mut self, v: &Value) -> Result<Option<Event>, String> {
        if let Some(e) = v["error"].as_str() {
            return Err(failed(&json!({"message": e}), 0));
        }
        if v["done"] == true {
            let n = |k: &str| v[k].as_i64().unwrap_or(0) as i32;
            self.tokens = Some([n("prompt_eval_count"), n("eval_count"), n("prompt_eval_cached_count"), 0]);
            return Ok(Some(if v["done_reason"] == "length" { Event::Cut } else { Event::End(self.tokens) }));
        }
        let text = v["message"]["content"].as_str().unwrap_or("");
        Ok(Some(if text.is_empty() { Event::Thinking } else { Event::Text(text.into()) }))
    }

    fn claude(&mut self, kind: &str, v: &Value) -> Option<Event> {
        let count = |from: &Value, k| from[k].as_i64().unwrap_or(0) as i32;
        match kind {
            "message_start" => {
                let n = |k| count(&v["message"]["usage"], k);
                let (read, wrote) = (n("cache_read_input_tokens"), n("cache_creation_input_tokens"));
                self.tokens = Some([n("input_tokens") + read + wrote, 0, read, wrote]);
            }
            "content_block_delta" => {
                let text = v["delta"]["text"].as_str();
                return Some(text.map_or(Event::Thinking, |t| Event::Text(t.into())));
            }
            "message_delta" => {
                self.tokens = self.tokens.map(|[i, _, r, w]| [i, count(&v["usage"], "output_tokens"), r, w]);
                return (v["delta"]["stop_reason"] == "max_tokens").then_some(Event::Cut);
            }
            "message_stop" => return Some(Event::End(self.tokens)),
            _ => {}
        }
        None
    }
}
