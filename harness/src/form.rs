//! The AX host acknowledges button delivery. An editable form still showing its draft
//! cannot tell us whether the app stored it. Keep the submitted values local to the task.

use std::hash::{DefaultHasher, Hash, Hasher};

use reqwest::Url;

use crate::app::State;
use crate::gate;
use crate::screen::{El, List, cut, quote};

#[derive(Clone)]
pub(super) struct WebForm {
    pub app: String,
    pub window_token: Option<u64>,
    pub address: String,
    pub button: El,
    pub fields: Vec<El>,
    pub page_title: Option<String>,
    pub edited: Vec<String>,
}

fn same_control(a: &El, b: &El) -> bool {
    a.same(b) && a.id == b.id && a.ancestor == b.ancestor && a.page == b.page && a.layer == b.layer
}

impl WebForm {
    /// One Save action, and only small, named, non-sensitive scalar
    /// inputs. Do not guess which button belongs to a form with competing actions.
    pub fn visible(state: &State, list: &List) -> Option<Self> {
        let address = list.address()?;
        if state.app.is_empty() || list.truncated || list.els.iter().any(|e| !e.layer.is_empty() || e.secure()) {
            return None;
        }
        // Cancel can sit beside Save without authorizing a different action.
        // More than one Save, or a competing action, makes the form ambiguous.
        let mut buttons = list.els.iter().filter(|e| e.page && e.kind() == "button");
        let (first, second) = (buttons.next()?, buttons.next());
        if buttons.next().is_some() {
            return None;
        }
        let button = match second {
            None => first,
            Some(other) if other.name().eq_ignore_ascii_case("cancel") => first,
            Some(other) if first.name().eq_ignore_ascii_case("cancel") => other,
            _ => return None,
        };
        if !Self::save_button(button) {
            return None;
        }
        let mut fields = Vec::new();
        for e in list.els.iter().filter(|e| e.page) {
            let kind = e.kind();
            let scalar = matches!(kind.as_str(), "textfield" | "popupbutton" | "combobox");
            if !scalar
                && !e.is_field()
                && !matches!(kind.as_str(), "incrementor" | "checkbox" | "radiobutton" | "slider" | "datefield")
            {
                continue;
            }
            if !scalar
                || e.secure()
                || gate::is_search(e)
                || !gate::field_category(e).is_empty()
                || e.name().is_empty()
                || e.value.chars().count() > 64
                || e.value.contains(['\r', '\n', '\t'])
            {
                return None;
            }
            fields.push(e.clone());
        }
        fields.sort_by(|a, b| (a.name(), &a.role, &a.id, &a.ancestor).cmp(&(b.name(), &b.role, &b.id, &b.ancestor)));
        if fields.is_empty() || fields.windows(2).any(|p| p[0].name() == p[1].name()) {
            return None;
        }
        // A visible title helps the user recognise the page. It is not proof of
        // record identity or persistence.
        let page_title = list
            .els
            .iter()
            .filter(|e| e.page && matches!(e.kind().as_str(), "heading" | "statictext"))
            .min_by_key(|e| (e.kind() != "heading", e.y, e.x))
            .map(|e| if e.value.is_empty() { e.name() } else { &e.value })
            .filter(|s| !s.trim().is_empty())
            .map(|s| cut(s, 80));
        Some(Self {
            app: state.app.clone(),
            window_token: list.window_token,
            address,
            button: button.clone(),
            fields,
            page_title,
            edited: Vec::new(),
        })
    }

    pub fn save_button(e: &El) -> bool {
        e.page
            && e.kind() == "button"
            && e.name().split_whitespace().next().is_some_and(|word| word.eq_ignore_ascii_case("save"))
    }

    pub fn activates(&self, c: &crate::lines::Cmd, on: Option<&El>) -> bool {
        use crate::lines::Do;
        let button = on.is_some_and(|e| same_control(&self.button, e));
        match &c.what {
            Do::Press(_) | Do::Click { .. } | Do::Hold(_, _) => button,
            Do::Keys(keys) => matches!(keys.join("+").as_str(), "space" | "return") && button || self.may_submit(c, on),
            Do::Type(..) => self.may_submit(c, on),
            _ => false,
        }
    }

    /// Return in a field can either finish editing or submit. Ask the planner
    /// to use the explicit button instead of miscounting a keyboard event.
    pub fn may_submit(&self, c: &crate::lines::Cmd, on: Option<&El>) -> bool {
        use crate::lines::Do;
        let field = on.is_some_and(|e| self.fields.iter().any(|f| same_control(f, e)));
        match &c.what {
            Do::Keys(k) => match k.join("+").as_str() {
                "return" => field,
                "cmd+s" | "cmd+return" => on.is_none_or(|e| e.page),
                _ => false,
            },
            Do::Type(_, text) => field && text.contains(['\r', '\n']),
            _ => false,
        }
    }

    /// An observation from a directly opened, read-only page. Its heading and
    /// rows belong to that page; their correspondence to storage is unknown.
    pub fn linked_values(&self, list: &List) -> Option<String> {
        let editor = Url::parse(&self.address).ok()?;
        let view = Url::parse(&list.address()?).ok()?;
        if list.truncated
            || view == editor
            || view.origin() != editor.origin()
            || list.els.iter().any(|e| {
                e.secure()
                    || !e.layer.is_empty()
                    || e.page && !matches!(e.kind().as_str(), "statictext" | "heading" | "link")
            })
        {
            return None;
        }
        let items: Vec<_> = list.els.iter().filter(|e| e.page).collect();
        let text = |e: &El| if e.value.is_empty() { e.name().to_owned() } else { e.value.clone() };
        let heading = text(items.iter().find(|e| matches!(e.kind().as_str(), "statictext" | "heading"))?);
        if heading.is_empty() || self.fields.iter().any(|f| f.name() == heading) {
            return None;
        }
        let mut rows = Vec::new();
        let mut differs = false;
        for f in self.fields.iter().filter(|f| self.edited.iter().any(|name| name == f.name())) {
            let mut values = items
                .iter()
                .enumerate()
                .filter(|(_, e)| e.kind() == "statictext" && (e.name() == f.name() || text(e) == f.name()));
            let (i, e) = values.next()?;
            if values.next().is_some() {
                return None;
            }
            let value = if e.name() == f.name() && !e.value.is_empty() && e.value != f.name() {
                e.value.clone()
            } else {
                let next = items.get(i + 1)?;
                if next.kind() != "statictext"
                    || !next.name().is_empty() && !next.value.is_empty() && next.name() != next.value
                {
                    return None;
                }
                text(next)
            };
            if value.is_empty() || value.chars().count() > 64 || self.fields.iter().any(|f| f.name() == value) {
                return None;
            }
            differs |= value != f.value;
            rows.push(format!("{} = {}", f.name(), quote(&value)));
        }
        if rows.is_empty() {
            return None;
        }
        Some(format!(
            "The linked page {} showed {}{}.",
            quote(&cut(&heading, 80)),
            rows.join(", "),
            if differs { ", differing from the submitted values" } else { ", matching the submitted values" }
        ))
    }

    pub fn target(&self) -> String {
        let button = quote(&cut(self.button.name(), 80));
        self.page_title.as_ref().map_or(button.clone(), |title| format!("{button} on {}", quote(title)))
    }

    pub fn sent_edits(&self) -> String {
        let values = self
            .fields
            .iter()
            .filter(|f| self.edited.iter().any(|name| name == f.name()))
            .map(|f| format!("{} = {}", f.name(), f.value))
            .collect::<Vec<_>>()
            .join(", ");
        if values.is_empty() { values } else { format!(" with {values}") }
    }

    pub fn values(&self) -> String {
        cut(&self.fields.iter().map(|f| format!("{} = {}", f.name(), f.value)).collect::<Vec<_>>().join(", "), 400)
    }

    pub fn changes(&self, next: &Self) -> String {
        self.fields
            .iter()
            .zip(&next.fields)
            .filter(|(a, b)| a.value != b.value)
            .map(|(a, b)| format!("{}: {} → {}", a.name(), quote(&a.value), quote(&b.value)))
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Used only to detect a possible repeat. Native control IDs and capture
    /// tokens can change when the next task opens the same editor.
    pub fn proposal(&self) -> u64 {
        let mut hash = DefaultHasher::new();
        (&self.app, &self.address, &self.page_title).hash(&mut hash);
        for field in &self.fields {
            (&field.role, field.name(), &field.value).hash(&mut hash);
        }
        hash.finish()
    }

    pub fn same_fields(&self, other: &Self) -> bool {
        self.fields.iter().map(|e| (&e.role, e.name())).eq(other.fields.iter().map(|e| (&e.role, e.name())))
    }

    pub fn same_values(&self, other: &Self) -> bool {
        self.same_form(other) && self.fields.iter().zip(&other.fields).all(|(a, b)| a.value == b.value)
    }

    /// Broad membership only prevents another first submission. Dispatch still
    /// requires the exact observed control identities and values.
    pub fn same_action(&self, other: &Self) -> bool {
        self.app == other.app && self.address == other.address
    }

    pub fn same_form(&self, other: &Self) -> bool {
        self.app == other.app
            && self.address == other.address
            && same_control(&self.button, &other.button)
            && self.fields.len() == other.fields.len()
            && self.fields.iter().zip(&other.fields).all(|(a, b)| same_control(a, b))
    }
}

#[derive(PartialEq)]
pub(super) enum Submission {
    First,
    Additional,
    RepeatedFromPriorTask,
}

pub(super) struct Delivery {
    pub form: WebForm,
    /// The desktop replied to the latest activation before the task stopped.
    pub acknowledged: bool,
    pub posted: Option<(i64, f64)>,
    pub target: Option<i64>,
    pub submission: Submission,
    pub linked_editor: Option<String>,
    pub notes: Vec<String>,
    /// An unresolved refusal verified on this editor and its source frame.
    pub blocked_reason: Option<(String, i64)>,
    pub observation: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lines::{Cmd, Do};
    use crate::screen::ListMessage;
    use serde_json::json;

    fn screen(address: &str, rows: &[(&str, &str, &str)]) -> List {
        let mut els = vec![json!({"role": "AXTextField", "title": "Address and search bar", "value":address})];
        els.extend(rows.iter().map(|(role, name, value)| json!({"role":role,"title":name,"value":value,"page":true})));
        serde_json::from_value::<ListMessage>(json!({"frame":[160,120],"frame_seq":2,"table":"t","elements":els}))
            .unwrap()
            .list()
    }

    const EDIT: &[(&str, &str, &str)] = &[
        ("AXHeading", "", "Work item 42"),
        ("AXTextField", "Station", "Graz"),
        ("AXTextField", "Team", "R1"),
        ("AXButton", "Save changes", ""),
    ];
    #[test]
    fn read_only_excerpts_preserve_the_heading_and_only_the_edited_field() {
        let state = State { app: "Browser".into(), ..Default::default() };
        let editor = screen("https://inventory.test/work#edit", EDIT);
        let mut form = WebForm::visible(&state, &editor).unwrap();
        form.edited = vec!["Station".into()];
        let rows = [
            ("AXHeading", "", "Shift summary"),
            ("AXStaticText", "", "Station"),
            ("AXStaticText", "", "Vienna"),
            ("AXStaticText", "Team", "R1"),
        ];
        let view = "https://inventory.test/work#summary";
        let seen = form.linked_values(&screen(view, &rows)).unwrap();
        assert!(
            seen.contains("differing from the submitted values")
                && seen.contains("Shift summary")
                && seen.contains("Station =")
                && seen.contains("Vienna")
                && !seen.contains("R1")
        );
        let mut same = rows;
        same[2].2 = "Graz";
        assert!(form.linked_values(&screen(view, &same)).unwrap().contains("matching the submitted values"));
        for (url, changes) in [
            (view, vec![("AXStaticText", "Station", "Graz")]),
            (view, vec![("AXTextField", "Draft", "")]),
            ("https://other.test/work#summary", vec![]),
            ("https://inventory.test/work#edit", vec![]),
        ] {
            let mut entries = rows.to_vec();
            entries.extend(changes);
            assert!(form.linked_values(&screen(url, &entries)).is_none());
        }
    }

    #[test]
    fn a_direct_read_only_page_on_another_path_can_supply_an_attributed_observation() {
        let state = State { app: "Browser".into(), ..Default::default() };
        let mut form = WebForm::visible(&state, &screen("https://inventory.test/edit/42", EDIT)).unwrap();
        form.edited = vec!["Station".into()];
        let rows =
            [("AXHeading", "", "Work item 42"), ("AXStaticText", "Station", "Vienna"), ("AXStaticText", "Team", "R1")];
        let destination = "https://inventory.test/items/42";
        let seen = form.linked_values(&screen(destination, &rows)).unwrap();
        assert!(
            seen.contains("differing from the submitted values")
                && seen.contains("Work item 42")
                && seen.contains("Vienna")
        );
        let mut other = rows;
        other[0].2 = "Other work item";
        let seen = form.linked_values(&screen(destination, &other)).unwrap();
        assert!(
            seen.contains("differing from the submitted values")
                && seen.contains("Other work item")
                && seen.contains("Vienna")
        );
        assert!(form.linked_values(&screen("https://example.org/items/42", &rows)).is_none());
    }

    #[test]
    fn save_and_cancel_have_distinct_actions() {
        let state = State { app: "Browser".into(), ..Default::default() };
        let mut rows = EDIT.to_vec();
        rows.insert(1, ("AXButton", "Cancel", ""));
        let list = screen("https://inventory.test/work?item=42", &rows);
        let form = WebForm::visible(&state, &list).unwrap();
        let cancel = list.els.iter().find(|e| e.name() == "Cancel").unwrap();
        let press = Cmd { raw: "press".into(), what: Do::Press(cancel.n) };
        assert!(!form.activates(&press, Some(cancel)));
        assert!(form.activates(&press, Some(&form.button)));
        for name in ["Save copy", "Delete", "Preview"] {
            rows[1] = ("AXButton", name, "");
            assert!(WebForm::visible(&state, &screen("https://inventory.test/work?item=42", &rows)).is_none());
        }
    }

    #[test]
    fn secure_or_unsupported_fields_exclude_the_form() {
        let state = State { app: "Browser".into(), ..Default::default() };
        for role in ["AXSecureTextField", "AXCheckBox", "AXSlider", "AXDateField"] {
            let mut fields = EDIT.to_vec();
            fields.push((role, "Another field", "1"));
            assert!(WebForm::visible(&state, &screen("https://inventory.test/work?item=42", &fields)).is_none());
        }
    }

    #[test]
    fn a_submit_gesture_depends_on_the_focused_control() {
        let state = State { app: "Browser".into(), ..Default::default() };
        let list = screen("https://inventory.test/orders/42", EDIT);
        let form = WebForm::visible(&state, &list).unwrap();
        let keys =
            |k: &str| Cmd { raw: format!("press {k}"), what: Do::Keys(k.split('+').map(str::to_string).collect()) };
        assert!(form.activates(&keys("return"), Some(&form.fields[0])));
        assert!(form.activates(&keys("space"), Some(&form.button)));
        assert!(form.activates(&keys("cmd+s"), Some(&form.fields[0])));
        assert!(!form.activates(&keys("space"), Some(&form.fields[0])));
        assert!(!form.activates(&keys("return"), Some(&list.els[0])));
    }
}
