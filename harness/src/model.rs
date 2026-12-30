//! The model: one request, sent again when it hangs, and its reply read word
//! by word. `bedrock.rs` and `openai.rs` carry it to the provider.

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::rc::Rc;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, LazyLock};
use std::time::{Duration, Instant};

use fancy_regex::Regex;
use serde::{Deserialize, Serialize};
use tokio::task::JoinHandle;
use tokio::time::timeout;

use crate::{bedrock, codex, openai};

/// About 1 reply in 200 hangs for 30 s: after this long without a word, the
/// same request goes out again. With more thinking the silence is normal.
/// And in a reply: it can freeze, or think on unseen up to the token limit.
const HANG: Duration = Duration::from_secs(5);
const HANG_THINKING: Duration = Duration::from_secs(20);
/// Some models write their lines, then think in silence for 20 s, and mostly write the same lines again.
const PAUSE: Duration = Duration::from_millis(800);
/// A model on this Mac may have to be read from the disk first.
pub const LOADING: Duration = Duration::from_secs(180);
pub const SILENCE: Duration = Duration::from_secs(30);
const SILENT: &str = "The AI model did not answer in time. Try again.";
pub const MAX_TOKENS: i32 = 600;

/// Ends in a whole line.
static WHOLE: LazyLock<Regex> = LazyLock::new(|| {
    let p = r#"\n\s*$|(?:^|\n)\s*(?:(?:press|say|done|note|quote|type #\d+|choose #\d+)|(?:choose|fill) "[^"\n]*") "(?:[^"\\\n]|\\.)*"$|(?:^|\n)\s*press (?:return|enter|tab|escape)$"#;
    Regex::new(p).expect("a valid pattern")
});

/// What the user chose in the app.
#[derive(Clone, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Of an OpenAI-compatible service; none: Amazon Bedrock.
    pub address: String,
    pub key: String,
    /// The program of Codex, for a ChatGPT plan; none: another provider.
    pub codex: String,
    /// The app on this Mac that runs the model: Ollama or LM Studio; none: any other service.
    pub runner: String,
    pub model: String,
    /// Of AWS; none: the standard sign-in.
    pub profile: String,
    pub region: String,
    /// Changes when the user signs in to AWS again: the same profile may be another account now.
    #[serde(rename = "signIns")]
    pub sign_ins: u32,
    /// medium or high; none: the least the model allows, which is the fastest.
    pub thinking: String,
    /// With OpenRouter: only companies that do not keep what they are sent.
    pub private: bool,
    /// AI sites it may ask in the browser.
    pub sites: Vec<String>,
}

impl Settings {
    /// More thinking than the least, when the user chose that.
    pub fn more(&self) -> Option<&'static str> {
        ["medium", "high"].into_iter().find(|level| *level == self.thinking)
    }

    /// The provider, by its name in OpenTelemetry.
    pub fn provider(&self) -> &'static str {
        match self.runner.as_str() {
            "Ollama" => return "ollama",
            "LM Studio" => return "lmstudio",
            _ => {}
        }
        let known = [
            ("anthropic", "anthropic"),
            ("googleapis", "gcp.gemini"),
            ("azure.com", "azure.ai.openai"),
            ("openrouter", "openrouter"),
            ("api.openai", "openai"),
        ];
        if self.address.is_empty() {
            return if self.codex.is_empty() { "aws.bedrock" } else { "openai" };
        }
        known.iter().find(|k| self.address.contains(k.0)).map_or("other", |k| k.1)
    }

    /// The longest reply of a model that thinks: that counts too.
    pub fn room(&self) -> i32 {
        MAX_TOKENS + if self.more().is_some() { 16000 } else { 4000 }
    }
}

/// A model to choose from.
#[derive(Serialize)]
pub struct Listed {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Ask {
    pub system: String,
    /// The start of the message, when it is long and comes again.
    pub stays: String,
    pub user: String,
    /// JPEG.
    pub images: Vec<Vec<u8>>,
}

/// All that went in, what came out, and of what went in: read from what was kept, and kept.
pub type Tokens = [i32; 4];

impl Ask {
    pub fn whole(&self) -> String {
        format!("{}{}", self.stays, self.user)
    }
}

pub enum Event {
    Text(String),
    Thinking,
    /// It stopped at the limit.
    Cut,
    /// The tokens, when it told them.
    End(Option<Tokens>),
}

enum Stream {
    Aws(Box<bedrock::Stream>),
    Http(openai::Stream),
    Plan(codex::Stream),
}

impl Stream {
    async fn next(&mut self) -> Result<Option<Event>, String> {
        match self {
            Stream::Aws(s) => bedrock::next(s).await,
            Stream::Http(s) => s.next().await,
            Stream::Plan(s) => s.next().await,
        }
    }
}

enum Provider {
    Aws(bedrock::Aws),
    Http(openai::Http),
    Plan(codex::Codex),
}

struct Asker {
    provider: Provider,
    hang: Duration,
    /// The connection that asks first: the last to answer.
    lead: AtomicUsize,
    /// Requests since the last reply: also those that were dropped cost something.
    asked: AtomicUsize,
}

impl Asker {
    /// Send the request once and read up to its first word.
    async fn once(&self, which: usize, ask: &Ask) -> Result<First, String> {
        self.asked.fetch_add(1, Relaxed);
        let open = async {
            Ok::<_, String>(match &self.provider {
                Provider::Aws(p) => Stream::Aws(Box::new(p.open(which, ask).await?)),
                Provider::Http(p) => Stream::Http(p.open(which, ask).await?),
                Provider::Plan(p) => Stream::Plan(p.open(ask).await?),
            })
        };
        let local = matches!(&self.provider, Provider::Http(p) if p.local);
        let wait = if local { LOADING } else { SILENCE };
        let mut stream = timeout(wait, open).await.map_err(|_| SILENT)??;
        let mut read = VecDeque::new();
        while let Some(ev) = timeout(wait, stream.next()).await.map_err(|_| SILENT)?? {
            let word = matches!(ev, Event::Text(_) | Event::Thinking);
            read.push_back(ev);
            if word {
                break; // words, or a sign that it is thinking
            }
        }
        Ok(First { stream, read })
    }

    /// `once`, sent again after HANG without a word: the first to answer wins
    /// and the other is dropped, which closes it.
    async fn first(&self, ask: &Ask) -> Result<First, String> {
        let lead = self.lead.load(Relaxed);
        if matches!(&self.provider, Provider::Http(p) if p.local) {
            return self.once(lead, ask).await;
        }
        let mut one = std::pin::pin!(self.once(lead, ask));
        if let Ok(done) = timeout(self.hang, &mut one).await {
            return done;
        }
        let mut two = std::pin::pin!(self.once(1 - lead, ask));
        let (done, by) = tokio::select! {
            done = &mut one => if done.is_ok() { (done, lead) } else { (two.await, 1 - lead) },
            done = &mut two => if done.is_ok() { (done, 1 - lead) } else { (one.await, lead) },
        };
        if done.is_ok() {
            self.lead.store(by, Relaxed);
        }
        done
    }
}

/// A reply up to its first word: the stream and the events already read.
struct First {
    stream: Stream,
    read: VecDeque<Event>,
}

/// A request under way; dropping it stops it.
struct Asked(JoinHandle<Result<First, String>>);

impl Drop for Asked {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub struct Model {
    asker: Arc<Asker>,
    early: RefCell<Option<(Ask, Asked)>>,
    /// Lines of the reply that wait or run: no hurry to end it.
    pub busy: Rc<Cell<usize>>,
}

impl Model {
    pub fn new(settings: &Settings) -> Model {
        let provider = if !settings.codex.is_empty() {
            Provider::Plan(codex::Codex::new(settings))
        } else if settings.address.is_empty() {
            Provider::Aws(bedrock::Aws {
                settings: settings.clone(),
                clients: Default::default(),
                plain: Default::default(),
            })
        } else {
            Provider::Http(openai::Http::new(settings))
        };
        let hang = match &provider {
            Provider::Http(p) if p.local => SILENCE, // on this Mac it is slow, not lost
            _ if settings.more().is_some() => HANG_THINKING,
            _ => HANG,
        };
        let asker = Asker { provider, hang, lead: AtomicUsize::new(0), asked: AtomicUsize::new(0) };
        Model { asker: Arc::new(asker), early: RefCell::default(), busy: Rc::default() }
    }

    pub fn asked(&self) -> usize {
        self.asker.asked.swap(0, Relaxed)
    }

    pub async fn list(&self) -> Result<Vec<Listed>, String> {
        match &self.asker.provider {
            Provider::Aws(p) => p.list().await,
            Provider::Http(p) => p.list().await,
            Provider::Plan(p) => p.list().await,
        }
    }

    /// Read the settings and sign-in of AWS, or start Codex, before the first task.
    pub async fn warm(&self) {
        match &self.asker.provider {
            Provider::Aws(p) => drop(p.clients(None).await),
            Provider::Plan(p) => p.warm().await,
            Provider::Http(p) => p.warm().await,
        }
    }

    fn ask(&self, ask: Ask) -> Asked {
        let asker = self.asker.clone();
        Asked(tokio::spawn(async move { asker.first(&ask).await }))
    }

    /// Ask now what `start` will probably be asked in a moment.
    pub fn early(&self, ask: Ask) {
        if self.early.borrow().as_ref().is_some_and(|(was, _)| *was == ask) {
            return; // under way already
        }
        let asked = self.ask(ask.clone());
        *self.early.borrow_mut() = Some((ask, asked));
    }

    pub fn drop_early(&self) {
        self.early.take();
    }

    /// Send the request, or take the early one when it asked the very same.
    /// It does not wait: errors come from `Reply::next`.
    pub fn start(&self, ask: Ask) -> Reply {
        let early = self.early.take().filter(|(was, _)| *was == ask);
        let was_early = early.is_some();
        let asked = early.map_or_else(|| self.ask(ask), |(_, asked)| asked);
        Reply {
            state: State::Asked(asked),
            was_early,
            first: None,
            tokens: None,
            truncated: false,
            text: String::new(),
            last: Instant::now(),
            sign: Instant::now(),
            hang: self.asker.hang,
            busy: self.busy.clone(),
        }
    }
}

/// Words, or the end of a line that has some; not a blank or an empty line.
fn says(text: &str, part: &str) -> bool {
    let line = text.rsplit('\n').next().unwrap_or_default();
    !part.trim().is_empty() || part.contains('\n') && !line.trim().is_empty()
}

enum State {
    Asked(Asked),
    Reading(Box<First>),
    Ended,
}

pub struct Reply {
    state: State,
    pub was_early: bool,
    /// When the first word came.
    pub first: Option<Instant>,
    pub tokens: Option<Tokens>,
    /// It stopped at the limit or froze: its last line may be cut in the middle.
    pub truncated: bool,
    pub text: String,
    /// When the last words came, and the last sign of anything.
    last: Instant,
    sign: Instant,
    hang: Duration,
    busy: Rc<Cell<usize>>,
}

impl Reply {
    /// The next piece of text; None when the reply has ended.
    pub async fn next(&mut self) -> Option<Result<String, String>> {
        let part = self.read().await;
        if part.is_err() {
            self.state = State::Ended;
        }
        part.transpose()
    }

    async fn read(&mut self) -> Result<Option<String>, String> {
        loop {
            let first = match &mut self.state {
                State::Ended => return Ok(None),
                State::Reading(first) => first,
                State::Asked(asked) => {
                    let first =
                        (&mut asked.0).await.map_err(|e| format!("The request to the AI model broke off: {e}"))??;
                    self.state = State::Reading(Box::new(first));
                    continue;
                }
            };
            let ev = match first.read.pop_front() {
                Some(ev) => ev,
                None => {
                    // After a whole line, a silence ends the reply: what it wrote can run now. So does
                    // a longer time without words, whatever else comes; half a line is not run then.
                    let whole = WHOLE.is_match(&self.text).unwrap_or(false);
                    let since = Instant::now();
                    let begun = !self.text.trim().is_empty();
                    // Only a model on this Mac has a hang as long as that.
                    let most = if self.hang >= SILENCE && !begun { LOADING } else { SILENCE };
                    let step = if begun { Duration::from_millis(50) } else { most };
                    loop {
                        let read = timeout(step, first.stream.next()).await;
                        let words = match &read {
                            Err(_) | Ok(Ok(Some(Event::Thinking))) => false,
                            Ok(Ok(Some(Event::Text(part)))) => says(&self.text, part),
                            _ => true,
                        };
                        let silent = read.is_err() && whole && self.last.max(self.sign).elapsed() >= PAUSE;
                        if begun && !words && self.busy.get() == 0 && (silent || self.last.elapsed() >= self.hang) {
                            self.truncated |= !whole;
                            self.state = State::Ended;
                            return Ok(None);
                        }
                        if let Ok(read) = read {
                            self.sign = Instant::now();
                            break read?.ok_or("The AI model’s answer broke off. Try again.")?;
                        }
                        if since.elapsed() >= most {
                            return Err(SILENT.into());
                        }
                    }
                }
            };
            match ev {
                Event::Text(part) if !part.is_empty() => {
                    if says(&self.text, &part) {
                        self.last = Instant::now();
                    }
                    self.text.push_str(&part);
                    self.first.get_or_insert_with(Instant::now);
                    return Ok(Some(part));
                }
                Event::Text(_) | Event::Thinking => {}
                Event::Cut => self.truncated = true,
                Event::End(tokens) => {
                    self.tokens = tokens;
                    // Reading a whole reply to its end keeps the connection for the next one.
                    if let State::Reading(mut first) = std::mem::replace(&mut self.state, State::Ended) {
                        tokio::spawn(timeout(
                            SILENCE,
                            async move { while let Ok(Some(_)) = first.stream.next().await {} },
                        ));
                    }
                    return Ok(None);
                }
            }
        }
    }
}
