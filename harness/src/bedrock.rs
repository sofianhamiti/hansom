//! Amazon Bedrock over the AWS SDK. Sign-in: a Bedrock API key, the named profile,
//! else the standard AWS chain. Region: the settings, else AWS_REGION, else the profile's.

use std::collections::HashMap;
use std::error::Error;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::time::Duration;

use aws_config::profile::ProfileFileCredentialsProvider;
use aws_config::provider_config::ProviderConfig;
use aws_config::retry::RetryConfig;
use aws_config::stalled_stream_protection::StalledStreamProtectionConfig;
use aws_config::timeout::TimeoutConfig;
use aws_config::{BehaviorVersion, Region, SdkConfig};
use aws_credential_types::provider::error::CredentialsError;
use aws_sdk_bedrock::types::{FoundationModelLifecycleStatus, InferenceProfileType, InferenceType, ModelModality};
use aws_sdk_bedrockruntime::Client;
use aws_sdk_bedrockruntime::config::{IdentityCache, Token};
use aws_sdk_bedrockruntime::error::{ProvideErrorMetadata, SdkError};
use aws_sdk_bedrockruntime::operation::converse_stream::ConverseStreamOutput as Converse;
use aws_sdk_bedrockruntime::operation::invoke_model_with_response_stream::InvokeModelWithResponseStreamOutput as Invoke;
use aws_sdk_bedrockruntime::primitives::Blob;
use aws_sdk_bedrockruntime::types::{
    CachePointBlock, CachePointType, ContentBlock, ContentBlockDelta, ConversationRole, ConverseStreamOutput,
    ImageBlock, ImageFormat, ImageSource, InferenceConfiguration, Message, ResponseStream, StopReason,
    SystemContentBlock,
};
use aws_smithy_types::Document;
use serde_json::json;
use tokio::sync::Mutex;

use crate::model::{Ask, Event, Listed, MAX_TOKENS, SILENCE, Settings};
use crate::openai::{Read, chat, marks};

pub enum Stream {
    Converse(Converse),
    /// OpenAI's own format: only there can it be told what to keep.
    Invoke(Invoke, Read),
}

/// The AWS answers that newer credentials can cure.
const REFUSED: [&str; 6] = [
    "ExpiredToken",
    "ExpiredTokenException",
    "UnrecognizedClientException",
    "InvalidClientTokenId",
    "InvalidSignatureException",
    "MissingAuthenticationTokenException",
];

/// Every token before the first line is a pause on screen: the least thinking each model allows, or what the user chose.
pub fn effort(settings: &Settings) -> (i32, Option<(&'static str, &'static str, &'static str)>) {
    let (model, thinks, more) = (&settings.model, settings.room(), settings.more());
    if model.contains("claude-haiku") {
        (MAX_TOKENS, Some(("thinking", "type", "disabled")))
    } else if model.contains("claude") {
        (thinks, Some(("output_config", "effort", more.unwrap_or("low"))))
    } else if more.is_none() && (model.contains("terra") || model.contains("luna")) {
        (MAX_TOKENS, Some(("reasoning", "effort", "none")))
    } else if model.contains("openai") || model.contains("xai.") {
        (thinks, Some(("reasoning", "effort", more.unwrap_or("low")))) // the others refuse none
    } else {
        (MAX_TOKENS, None)
    }
}

fn signed_out<E: Error + ProvideErrorMetadata + 'static, R: std::fmt::Debug>(e: &SdkError<E, R>) -> bool {
    let mut causes = std::iter::successors(e.source(), |&e| e.source());
    e.code().is_some_and(|c| REFUSED.contains(&c)) || causes.any(|e| e.is::<CredentialsError>())
}

/// What went wrong, in words for the person.
fn plain<E: Error + ProvideErrorMetadata + 'static, R: std::fmt::Debug>(e: &SdkError<E, R>) -> String {
    if signed_out(e) {
        return "Your AWS sign-in is missing or has expired. Sign in to AWS, then try again.".into();
    }
    match (e.code(), e) {
        (Some("AccessDeniedException"), _) if e.message().is_some_and(|m| m.to_lowercase().contains("api key")) => {
            "The Bedrock API key was not accepted. It may have expired, or be for another region.".into()
        }
        (Some("AccessDeniedException"), _) => {
            "Your AWS account is not allowed to use this model. Ask for access to it in Amazon Bedrock.".into()
        }
        (Some(code), _) => format!("Amazon Bedrock gave an error: {} ({code})", e.message().unwrap_or("no details")),
        (None, SdkError::DispatchFailure(d)) if d.is_io() || d.is_timeout() => {
            "Cannot reach Amazon Bedrock. Check your internet connection.".into()
        }
        _ => {
            let causes: Vec<String> =
                std::iter::successors(Some(e as &dyn Error), |&e| e.source()).map(|e| e.to_string()).collect();
            format!("Amazon Bedrock gave an error: {}", causes.join(": "))
        }
    }
}

pub struct Aws {
    pub settings: Settings,
    /// Two, each with its own connections: over HTTP/2 both tries would share
    /// one connection, and wait together when it is dead.
    pub clients: Mutex<Option<Arc<[Client; 2]>>>,
    /// The model takes only Converse.
    pub plain: AtomicBool,
}

impl Aws {
    /// Clients made after `old`: the SDK reads the credential files only when
    /// it is set up, and a login helper may have written new ones since.
    pub async fn clients(&self, old: Option<&Arc<[Client; 2]>>) -> Arc<[Client; 2]> {
        let mut now = self.clients.lock().await;
        if let Some(c) = now.as_ref().filter(|c| old.is_none_or(|o| !Arc::ptr_eq(c, o))) {
            return c.clone();
        }
        let conf = self.conf().await;
        now.insert(Arc::new([Client::new(&conf), Client::new(&conf)])).clone()
    }

    async fn conf(&self) -> SdkConfig {
        let given = |s: &String| Some(s.clone()).filter(|s| !s.is_empty());
        let region = given(&self.settings.region).or_else(|| std::env::var("AWS_REGION").ok()).map(Region::new);
        let limits = TimeoutConfig::builder().connect_timeout(Duration::from_secs(5)).read_timeout(SILENCE).build();
        let mut conf = aws_config::defaults(BehaviorVersion::latest())
            // A login helper may take a while; the default is 5 s.
            .identity_cache(IdentityCache::lazy().load_timeout(SILENCE).build())
            // It ends a reply after 5 s of silence, and a thinking model is silent for longer.
            .stalled_stream_protection(StalledStreamProtectionConfig::disabled())
            .retry_config(RetryConfig::standard().with_max_attempts(3))
            .timeout_config(limits);
        if let Some(region) = &region {
            conf = conf.region(region.clone());
        }
        if let Some(key) = given(&self.settings.key) {
            conf = conf.no_credentials().token_provider(Token::new(key, None));
        } else if let Some(name) = given(&self.settings.profile) {
            // Said outright, or keys in the environment would win over the named profile.
            let from = ProfileFileCredentialsProvider::builder()
                .configure(&ProviderConfig::without_region().with_region(region))
                .profile_name(&name);
            conf = conf.profile_name(&name).credentials_provider(from.build());
        }
        conf.load().await
    }

    /// The models of this region that see pictures: first those with a cross-region profile, the newest at the top.
    pub async fn list(&self) -> Result<Vec<Listed>, String> {
        let client = aws_sdk_bedrock::Client::new(&self.conf().await);
        let profiles = client.list_inference_profiles().type_equals(InferenceProfileType::SystemDefined);
        let (models, profiles) = tokio::join!(
            client.list_foundation_models().by_output_modality(ModelModality::Text).send(),
            profiles.into_paginator().items().send().collect::<Result<Vec<_>, _>>()
        );
        let models = models.map_err(|e| plain(&e))?.model_summaries.unwrap_or_default();
        let mut profiles = profiles.map_err(|e| plain(&e))?;
        let sees: HashMap<&str, _> = models
            .iter()
            .filter(|m| {
                m.input_modalities().contains(&ModelModality::Image)
                    && m.output_modalities() == [ModelModality::Text]
                    && m.response_streaming_supported == Some(true)
                    && m.model_lifecycle().is_none_or(|l| *l.status() == FoundationModelLifecycleStatus::Active)
            })
            .map(|m| (m.model_id(), m))
            .collect();
        profiles.retain(|p| {
            let ids = p.models().iter().filter_map(|m| m.model_arn()?.rsplit('/').next());
            ids.into_iter().any(|id| sees.contains_key(id))
        });
        profiles.sort_by_key(|p| std::cmp::Reverse(p.created_at().map(|t| t.secs())));
        let alone = models.iter().filter(|m| {
            sees.contains_key(m.model_id()) && m.inference_types_supported().contains(&InferenceType::OnDemand)
        });
        let listed = |id: &str, name: &str| Listed { id: id.into(), name: name.into() };
        let across = profiles.iter().map(|p| listed(p.inference_profile_id(), p.inference_profile_name()));
        Ok(across.chain(alone.map(|m| listed(m.model_id(), m.model_name().unwrap_or(m.model_id())))).collect())
    }

    async fn send(
        &self,
        client: &Client,
        ask: &Ask,
    ) -> Result<Result<Converse, SdkError<impl Error + ProvideErrorMetadata + 'static + use<>>>, String> {
        let (max, extra) = effort(&self.settings);
        let mut message = Message::builder().role(ConversationRole::User);
        for jpeg in &ask.images {
            let image =
                ImageBlock::builder().format(ImageFormat::Jpeg).source(ImageSource::Bytes(Blob::new(jpeg.clone())));
            message = message.content(ContentBlock::Image(image.build().map_err(|e| e.to_string())?));
        }
        let message = message.content(ContentBlock::Text(ask.whole())).build().map_err(|e| e.to_string())?;
        // The instructions are the same each time and cost a tenth when they are kept. Claude keeps them when asked.
        let keep = if self.settings.model.contains("claude") && !self.settings.model.contains("claude-3-") {
            let point =
                CachePointBlock::builder().r#type(CachePointType::Default).build().map_err(|e| e.to_string())?;
            vec![SystemContentBlock::CachePoint(point)]
        } else {
            vec![]
        };
        let object = |k: &str, v| Document::Object(HashMap::from([(k.to_string(), v)]));
        let call = client
            .converse_stream()
            .model_id(&self.settings.model)
            .messages(message)
            .set_system(
                (!ask.system.is_empty()).then(|| [vec![SystemContentBlock::Text(ask.system.clone())], keep].concat()),
            )
            .inference_config(InferenceConfiguration::builder().max_tokens(max).build())
            .set_additional_model_request_fields(
                extra.map(|(a, b, v)| object(a, object(b, Document::String(v.into())))),
            );
        Ok(call.send().await)
    }

    async fn invoke(
        &self,
        client: &Client,
        ask: &Ask,
    ) -> Result<Invoke, Box<SdkError<impl Error + ProvideErrorMetadata + 'static + use<>>>> {
        let (max, extra) = effort(&self.settings);
        let mut body = chat(ask, true);
        body["stream_options"] = json!({"include_usage": true});
        body["max_completion_tokens"] = max.into();
        body["reasoning_effort"] = extra.map_or("low", |e| e.2).into();
        let call = client.invoke_model_with_response_stream().model_id(&self.settings.model);
        call.content_type("application/json").body(Blob::new(body.to_string())).send().await.map_err(Box::new)
    }

    pub async fn open(&self, which: usize, ask: &Ask) -> Result<Stream, String> {
        let clients = self.clients(None).await;
        if marks(&self.settings.model) && !self.plain.load(Relaxed) {
            let mut sent = self.invoke(&clients[which], ask).await;
            if sent.as_ref().is_err_and(|e| signed_out(e)) {
                sent = self.invoke(&self.clients(Some(&clients)).await[which], ask).await;
            }
            // A model that does not take this format takes the other one.
            if sent.as_ref().err().and_then(|e| e.code()) != Some("ValidationException") {
                return sent.map(|s| Stream::Invoke(s, Read::default())).map_err(|e| plain(&e));
            }
            let sent = self.send(&clients[which], ask).await?;
            self.plain.store(sent.is_ok(), Relaxed);
            return sent.map(Stream::Converse).map_err(|e| plain(&e));
        }
        let mut sent = self.send(&clients[which], ask).await?;
        if sent.as_ref().is_err_and(signed_out) {
            sent = self.send(&self.clients(Some(&clients)).await[which], ask).await?;
        }
        sent.map(Stream::Converse).map_err(|e| plain(&e))
    }
}

/// The next event that matters; None when the answer broke off.
pub async fn next(stream: &mut Stream) -> Result<Option<Event>, String> {
    let stream = match stream {
        Stream::Converse(s) => s,
        Stream::Invoke(s, read) => {
            if std::mem::take(&mut read.cut) {
                return Ok(Some(Event::Cut));
            }
            while let Some(ev) = s.body.recv().await.map_err(|e| plain(&e))? {
                let ResponseStream::Chunk(part) = ev else { continue };
                let bytes = part.bytes.map(Blob::into_inner).unwrap_or_default();
                let piece = serde_json::from_slice(&bytes);
                let piece = piece.map_err(|_| "The AI model’s answer broke off. Try again.")?;
                if let Some(ev) = read.piece(&piece)? {
                    return Ok(Some(ev));
                }
            }
            return Ok(std::mem::take(&mut read.stopped).then_some(Event::End(read.tokens)));
        }
    };
    while let Some(ev) = stream.stream.recv().await.map_err(|e| plain(&e))? {
        return Ok(Some(match ev {
            ConverseStreamOutput::ContentBlockDelta(d) => match d.delta {
                Some(ContentBlockDelta::Text(part)) => Event::Text(part),
                _ => Event::Thinking,
            },
            ConverseStreamOutput::MessageStop(s) if s.stop_reason == StopReason::MaxTokens => Event::Cut,
            ConverseStreamOutput::Metadata(meta) => Event::End(meta.usage.map(|u| {
                let (read, wrote) = (u.cache_read_input_tokens.unwrap_or(0), u.cache_write_input_tokens.unwrap_or(0));
                [u.input_tokens + read + wrote, u.output_tokens, read, wrote]
            })),
            _ => continue,
        }));
    }
    Ok(None)
}
