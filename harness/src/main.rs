//! `hansom-harness [LOGS]`: plans and orders the steps for the Mac app that
//! started it, over stdin and stdout.

mod app;
mod bedrock;
mod codex;
mod form;
mod gate;
mod harness;
mod lines;
mod model;
mod openai;
mod pointed;
mod screen;
mod words;

use std::io::{BufRead, Read};
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

use serde_json::{Value, json};
use tokio::sync::mpsc;
use tokio::task::{JoinHandle, LocalSet, spawn_local};

use harness::{Harness, Memory};
use model::{Ask, Model, Settings};

/// Does the model answer, and does it see? What is wrong, else none.
async fn check(settings: Settings) -> Option<String> {
    let mut red = std::io::Cursor::new(vec![]);
    let _ =
        image::RgbImage::from_pixel(256, 256, image::Rgb([230, 20, 20])).write_to(&mut red, image::ImageFormat::Jpeg);
    let user = "Which colour is this picture? Reply with the colour only, in English.".into();
    let mut reply = Model::new(&settings).start(Ask {
        system: String::new(),
        stays: String::new(),
        user,
        images: vec![red.into_inner()],
    });
    while let Some(part) = reply.next().await {
        if let Err(e) = part {
            return Some(e);
        }
    }
    if reply.text.trim().is_empty() {
        return Some("This model gave no answer. Try again, or choose another one.".into());
    }
    let said = reply.text.to_lowercase();
    let sees = said.split(|c: char| !c.is_alphabetic()).any(|w| ["red", "crimson", "scarlet", "orange"].contains(&w));
    (!sees).then(|| "This model does not see pictures. Choose another one.".into())
}

/// Messages from the app, one JSON line each; a picture's bytes follow its line.
fn read_app(tx: mpsc::UnboundedSender<(Value, Vec<u8>)>) {
    let mut from = std::io::stdin().lock();
    let mut line = String::new();
    while from.read_line(&mut line).is_ok_and(|n| n > 0) {
        let v: Value = serde_json::from_str(&line).unwrap_or_default();
        line.clear();
        let mut bytes =
            vec![0; if v["type"] == "frame" { v["bytes"].as_u64().unwrap_or(0).min(32 << 20) as usize } else { 0 }];
        if from.read_exact(&mut bytes).is_err() || tx.send((v, bytes)).is_err() {
            break;
        }
    }
    std::process::exit(0); // the app is gone
}

async fn serve(runs: Option<PathBuf>) {
    let (tx, mut rx) = mpsc::unbounded_channel();
    std::thread::spawn(move || read_app(tx));
    let app = Rc::new(app::App::new());
    let mut settings = Settings::default();
    let mut harness = Rc::new(Harness::new(app.clone(), settings.clone(), Memory::default()));
    let mut point_job: Option<JoinHandle<()>> = None;
    let mut checking: Option<JoinHandle<()>> = None;
    gate::warm();
    let mut job: Option<JoinHandle<()>> = None;
    while let Some((v, bytes)) = rx.recv().await {
        let bad = |e: serde_json::Error| eprintln!("not understood: {e}");
        match v["type"].as_str().unwrap_or("") {
            "frame" => app.frame(v["seq"].as_i64().unwrap_or(0), v["captured"].as_f64().unwrap_or(0.0), bytes),
            "elements" => serde_json::from_value(v).map_or_else(bad, |m| app.elements(m)),
            "state" => serde_json::from_value(v).map_or_else(bad, |s| app.state(s)),
            "settings" => {
                match serde_json::from_value::<Settings>(v) {
                    Ok(new) => settings = new,
                    Err(e) => bad(e),
                }
                if job.as_ref().is_none_or(|j| j.is_finished()) && !harness.m.borrow().can_go_on() {
                    take(&mut harness, &settings);
                    let harness = harness.clone();
                    spawn_local(async move { harness.model.warm().await });
                }
            }
            "point" | "cancel_point" => {
                if let Some(old) = point_job.take() {
                    old.abort();
                }
                if v["type"] == "point" {
                    let id = v["id"].clone();
                    let (app, settings) = (app.clone(), settings.clone());
                    point_job = Some(spawn_local(async move {
                        let result = match serde_json::from_value::<pointed::Request>(v) {
                            Ok(request) => request.answer(&settings).await,
                            Err(_) => Err("Could not read the selected item.".into()),
                        };
                        app.send(pointed::message(id, result));
                    }));
                }
            }
            "check" => {
                if let Some(old) = checking.take() {
                    old.abort();
                }
                let (app, settings, id) = (app.clone(), settings.clone(), v["id"].clone());
                checking = Some(spawn_local(async move {
                    // On this Mac it may have to be loaded first.
                    let limit = if settings.address.starts_with("http://") { 120 } else { 20 };
                    let late =
                        || Some(format!("This model is too slow: no answer in {limit} seconds. Choose another one."));
                    let done = tokio::time::timeout(Duration::from_secs(limit), check(settings)).await;
                    let problem = done.unwrap_or_else(|_| late());
                    app.send(json!({"type": "checked", "id": id, "problem": problem}));
                }));
            }
            "models" => {
                let (app, model, id) = (app.clone(), Model::new(&settings), v["id"].clone());
                spawn_local(async move {
                    let (models, problem) = model.list().await.map_or_else(|e| (vec![], Some(e)), |m| (m, None));
                    app.send(json!({"type": "models", "id": id, "models": models, "problem": problem}));
                });
            }
            "result" | "answer" => app.answered(v["id"].as_u64().unwrap_or(0), v),
            kind @ ("stop" | "task" | "continue") => {
                // Dropping the run stops it: no step of it goes out any more.
                if let Some(job) = job.take().filter(|j| !j.is_finished()) {
                    job.abort();
                    let _ = job.await;
                    harness.m.borrow_mut().stopped();
                    harness.model.drop_early();
                    app.log("stopped", json!({}));
                }
                if kind == "stop" {
                    harness.rest();
                    app.send(json!({"type": "stopped", "used": app.used()}));
                    continue;
                }
                take(&mut harness, &settings);
                if kind == "task" {
                    app.asked_for(v["text"].as_str().unwrap_or("").trim(), v["more"] == true);
                    if v["new"] == true {
                        *harness.m.borrow_mut() =
                            Memory::after(serde_json::from_value(v["before"].clone()).unwrap_or_default());
                        harness.m.borrow_mut().visual = serde_json::from_value(v["visual_research"].clone()).ok();
                    }
                    harness.m.borrow_mut().tell(v["text"].as_str().unwrap_or("").trim(), v["instead"] == true);
                    // Keep the existing approval only for a correction to the same local task.
                    // Point and assistant commands must never opt themselves into a user's guides.
                    let more = v["more"] == true;
                    let point = !v["point_correction"].is_null();
                    if !(more && v["retain_guides"] == true && v["new"] != true && !point) {
                        harness.m.borrow_mut().guides =
                            if more || point { Vec::new() } else { task_guides(&v["guides"]) };
                    }
                    harness.m.borrow_mut().referent = serde_json::from_value(v["point_correction"].clone()).ok();
                    app.open_log(runs.as_deref().filter(|_| v["log"] != false), v["new"] == true);
                } else if harness.m.borrow().can_go_on() {
                    harness.m.borrow_mut().go_on();
                } else {
                    harness.end_again(); // it finished just before the user stopped it
                    continue;
                }
                harness.m.borrow_mut().today = v["today"].as_str().unwrap_or("").into();
                harness.m.borrow_mut().browsers = v["browsers"].as_str().unwrap_or("").into();
                harness.m.borrow_mut().apps = v["apps"].as_str().unwrap_or("").into();
                harness.m.borrow_mut().off = v["off"].as_str().unwrap_or("").into();
                app.model.replace((settings.provider(), settings.model.clone()));
                app.log(kind, json!({"text": v["text"]}));
                app.forget_screen();
                let harness = harness.clone();
                job = Some(spawn_local(async move { harness.run().await }));
            }
            other => eprintln!("not understood: {other}"),
        }
    }
}

/// The app offers at most one app guide and one workflow guide, each up to 8 KiB.
fn task_guides(value: &serde_json::Value) -> Vec<String> {
    let Some(values) = value.as_array().filter(|v| v.len() <= 2) else { return Vec::new() };
    values
        .iter()
        .map(|v| v.as_str().filter(|s| !s.trim().is_empty() && s.len() <= 8192 && !s.contains('\0')).map(str::to_owned))
        .collect::<Option<_>>()
        .unwrap_or_default()
}

/// The settings as they are now.
fn take(harness: &mut Rc<Harness>, settings: &Settings) {
    if harness.settings != *settings {
        *harness = Rc::new(Harness::new(harness.app.clone(), settings.clone(), harness.m.take()));
    }
}

fn main() {
    let runs = std::env::args_os().nth(1).map(PathBuf::from);
    let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("a runtime");
    LocalSet::new().block_on(&rt, serve(runs));
}

#[cfg(test)]
mod guide_tests {
    use super::*;
    #[test]
    fn guide_wire_bounds_match_the_editor() {
        let max = "x".repeat(8192);
        assert_eq!(task_guides(&json!([max, max])).len(), 2);
        for invalid in [json!(null), json!([max, max, max]), json!(["ok", ""]), json!([3]), json!([max + "x"])] {
            assert!(task_guides(&invalid).is_empty());
        }
    }
}
