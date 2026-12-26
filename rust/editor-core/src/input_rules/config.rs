use super::block::attributes;
use crate::boundary::{
    deserialize_non_null_option, MAX_ORDERED_LIST_START, MIN_ORDERED_LIST_START,
};
use crate::boundary::{BoundaryError, BoundaryResult};
use crate::command_planner::validate_mark_request;
use crate::schema::Schema;
use regex::{Captures, Regex, RegexBuilder};
use serde::Deserialize;

const MAX_RULES: usize = 32;
const MAX_PATTERN_BYTES: usize = 1024;
const MAX_DELIMITER_BYTES: usize = 64;
const MAX_REGEX_BYTES: usize = 256 * 1024;
const HEADING_LEVELS: std::ops::RangeInclusive<u32> = 1..=6;
pub(super) const START: &str = "start";
pub(super) const CHECKED: &str = "checked";

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct InputRulesConfig {
    #[serde(default, deserialize_with = "deserialize_non_null_option")]
    preset: Option<Preset>,
    #[serde(default)]
    rules: Vec<RuleConfig>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Preset {
    Markdown,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
enum RuleConfig {
    Block {
        #[serde(rename = "match")]
        pattern: String,
        action: BlockAction,
    },
    Inline {
        open: String,
        close: String,
        action: InlineAction,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum InlineAction {
    SetMark { mark_type: String },
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
enum BlockAction {
    SetHeading {
        level: Field<u32>,
    },
    WrapInList {
        list_type: String,
        #[serde(default, deserialize_with = "deserialize_non_null_option")]
        start: Option<Field<u32>>,
        #[serde(default, deserialize_with = "deserialize_non_null_option")]
        checked: Option<Field<bool>>,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Field<T> {
    Fixed(T),
    Capture {
        capture: usize,
        #[serde(rename = "as")]
        conversion: Conversion,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Conversion {
    Integer,
    Length,
    Checkbox,
}

impl<T: Copy> Field<T> {
    fn validate(&self, pattern: &Regex, allowed: &[Conversion]) -> Result<(), String> {
        if let Self::Capture {
            capture,
            conversion,
        } = self
        {
            if *capture == 0 || *capture >= pattern.captures_len() {
                return Err(format!("capture {capture} does not exist"));
            }
            if !allowed.contains(conversion) {
                return Err("unsupported capture conversion for this field".into());
            }
        }
        Ok(())
    }

    fn resolve(
        &self,
        captures: &Captures,
        convert: impl FnOnce(&str, Conversion) -> Option<T>,
    ) -> Option<T> {
        match self {
            Self::Fixed(value) => Some(*value),
            Self::Capture {
                capture,
                conversion,
            } => convert(captures.get(*capture)?.as_str(), *conversion),
        }
    }
}

fn number(value: &str, conversion: Conversion) -> Option<u32> {
    match conversion {
        Conversion::Length => u32::try_from(value.chars().count()).ok(),
        Conversion::Integer if value.bytes().all(|byte| byte.is_ascii_digit()) => {
            value.parse().ok()
        }
        _ => None,
    }
}

fn heading_available(schema: &Schema, level: u32) -> bool {
    HEADING_LEVELS.contains(&level)
        && schema
            .node_by_html_tag(&format!("h{level}"))
            .is_some_and(|spec| schema.is_text_block(&spec.name))
}

fn valid_start(start: u32) -> bool {
    (MIN_ORDERED_LIST_START..=MAX_ORDERED_LIST_START).contains(&start)
}

pub(super) enum BlockTarget<'a> {
    Heading(u8),
    List {
        list_type: &'a str,
        item_type: &'a str,
        start: Option<u32>,
        checked: Option<bool>,
    },
}

impl BlockAction {
    fn bind(&self, schema: &Schema, pattern: &Regex) -> Result<Option<String>, String> {
        match self {
            Self::SetHeading { level } => {
                level.validate(pattern, &[Conversion::Integer, Conversion::Length])?;
                let available = match level {
                    Field::Fixed(value) => heading_available(schema, *value),
                    Field::Capture { .. } => HEADING_LEVELS
                        .into_iter()
                        .any(|value| heading_available(schema, value)),
                };
                if !available {
                    return Err("heading level is not supported by this schema".into());
                }
                Ok(None)
            }
            Self::WrapInList {
                list_type,
                start,
                checked,
            } => {
                let item_type = schema
                    .list_item_type_for(list_type)
                    .filter(|_| schema.is_list(list_type))
                    .ok_or_else(|| format!("unsupported list type {list_type}"))?;
                if start.is_some() && checked.is_some() {
                    return Err("start and checked cannot be combined".into());
                }
                let initial_start = if let Some(start) = start {
                    start.validate(pattern, &[Conversion::Integer])?;
                    let value = match start {
                        Field::Fixed(value) => *value,
                        _ => crate::render::DEFAULT_ORDERED_LIST_START,
                    };
                    if !schema.is_ordered_list(list_type) || !valid_start(value) {
                        return Err(format!("invalid start for {list_type}"));
                    }
                    Some(value.into())
                } else {
                    None
                };
                let initial_checked = if let Some(checked) = checked {
                    checked.validate(pattern, &[Conversion::Checkbox])?;
                    if !crate::schema::is_task_list_type(list_type) {
                        return Err(format!("{list_type} is not a task list"));
                    }
                    Some(matches!(checked, Field::Fixed(true)).into())
                } else {
                    None
                };
                if attributes(schema, list_type, START, initial_start).is_none()
                    || attributes(schema, &item_type, CHECKED, initial_checked).is_none()
                {
                    return Err(format!("unsupported or missing attributes for {list_type}"));
                }
                Ok(Some(item_type))
            }
        }
    }
}

pub(super) struct BlockRule {
    pattern: Regex,
    action: BlockAction,
    item_type: Option<String>,
    preset: bool,
}

impl BlockRule {
    fn new(
        schema: &Schema,
        pattern: &str,
        action: BlockAction,
        preset: bool,
    ) -> Result<Self, String> {
        if pattern.is_empty() || pattern.len() > MAX_PATTERN_BYTES {
            return Err(format!("match must contain 1 to {MAX_PATTERN_BYTES} bytes"));
        }
        let build = |source: &str| {
            RegexBuilder::new(source)
                .size_limit(MAX_REGEX_BYTES)
                .dfa_size_limit(MAX_REGEX_BYTES)
                .build()
                .map_err(|error| format!("invalid match pattern: {error}"))
        };
        // An unmatched group must not be able to close the anchoring group.
        if !preset {
            build(pattern)?;
        }
        let pattern = build(&format!(r"\A(?:{pattern})\z"))?;
        if pattern.is_match("") {
            return Err("match must consume text".into());
        }
        let item_type = action.bind(schema, &pattern)?;
        Ok(Self {
            pattern,
            action,
            item_type,
            preset,
        })
    }

    pub(super) fn target(&self, prefix: &str) -> Option<BlockTarget<'_>> {
        let captures = self.pattern.captures(prefix)?;
        match &self.action {
            BlockAction::SetHeading { level } => {
                let value = level.resolve(&captures, number)?;
                HEADING_LEVELS
                    .contains(&value)
                    .then_some(BlockTarget::Heading(value as u8))
            }
            BlockAction::WrapInList {
                list_type,
                start,
                checked,
            } => {
                let start = match start {
                    Some(start) => Some(
                        start
                            .resolve(&captures, number)
                            .filter(|v| valid_start(*v))?,
                    ),
                    None => None,
                };
                let checked = match checked {
                    Some(checked) => Some(checked.resolve(&captures, |text, _| match text {
                        "x" | "X" => Some(true),
                        " " => Some(false),
                        _ => None,
                    })?),
                    None => None,
                };
                Some(BlockTarget::List {
                    list_type,
                    item_type: self.item_type.as_deref()?,
                    start,
                    checked,
                })
            }
        }
    }
}

pub(super) enum Rule {
    Block(BlockRule),
    Inline {
        open: String,
        close: String,
        mark_type: String,
    },
}

impl Rule {
    pub(super) fn may_end_with(&self, last: char) -> bool {
        match self {
            Self::Block(block) => !block.preset || last == ' ',
            Self::Inline { close, .. } => close.ends_with(last),
        }
    }

    fn inline(schema: &Schema, open: &str, close: &str, mark_type: &str) -> Result<Self, String> {
        if [open, close]
            .iter()
            .any(|s| s.is_empty() || s.len() > MAX_DELIMITER_BYTES || s.contains(['\r', '\n']))
        {
            return Err(format!(
                "delimiters must be single-line strings of 1 to {MAX_DELIMITER_BYTES} bytes"
            ));
        }
        validate_mark_request(schema, mark_type, &Default::default())
            .map_err(|_| format!("unsupported mark {mark_type} or missing required attributes"))?;
        Ok(Self::Inline {
            open: open.to_owned(),
            close: close.to_owned(),
            mark_type: mark_type.to_owned(),
        })
    }
}

#[derive(Default)]
pub(crate) struct InputRules(pub(super) Vec<Rule>);

impl InputRulesConfig {
    pub(crate) fn compile(&self, schema: &Schema) -> BoundaryResult<InputRules> {
        let invalid = |message: String| BoundaryError::new("CONFIG_INVALID", message);
        if self.rules.is_empty() && self.preset.is_none() {
            return Err(invalid(
                "policy.inputRules requires a preset or at least one rule".into(),
            ));
        }
        if self.rules.len() > MAX_RULES {
            return Err(invalid(format!(
                "policy.inputRules.rules exceeds {MAX_RULES} rules"
            )));
        }
        let mut rules = Vec::new();
        for (index, config) in self.rules.iter().enumerate() {
            let rule = match config {
                RuleConfig::Block { pattern, action } => {
                    BlockRule::new(schema, pattern, action.clone(), false).map(Rule::Block)
                }
                RuleConfig::Inline {
                    open,
                    close,
                    action: InlineAction::SetMark { mark_type },
                } => Rule::inline(schema, open, close, mark_type),
            }
            .map_err(|error| invalid(format!("policy.inputRules.rules[{index}]: {error}")))?;
            rules.push(rule);
        }
        if self.preset.is_some() {
            markdown(schema, &mut rules);
        }
        Ok(InputRules(rules))
    }
}

fn markdown(schema: &Schema, rules: &mut Vec<Rule>) {
    let mut add = |pattern, action| {
        if let Ok(rule) = BlockRule::new(schema, pattern, action, true) {
            rules.push(Rule::Block(rule));
        }
    };
    add(
        r"(#{1,6}) ",
        BlockAction::SetHeading {
            level: Field::Capture {
                capture: 1,
                conversion: Conversion::Length,
            },
        },
    );
    for (tag, task, pattern) in [
        ("ul", false, r"[-*+] "),
        ("ol", false, r"([0-9]+)\. "),
        ("ul", true, r"\[([ xX])\] "),
    ] {
        let list = schema
            .all_nodes()
            .filter(|spec| {
                spec.html_tag.as_deref() == Some(tag)
                    && schema.is_list(&spec.name)
                    && crate::schema::is_task_list_type(&spec.name) == task
            })
            .min_by_key(|spec| &spec.name);
        if let Some(list) = list {
            add(
                pattern,
                BlockAction::WrapInList {
                    list_type: list.name.clone(),
                    start: schema
                        .is_ordered_list(&list.name)
                        .then_some(Field::Capture {
                            capture: 1,
                            conversion: Conversion::Integer,
                        }),
                    checked: task.then_some(Field::Capture {
                        capture: 1,
                        conversion: Conversion::Checkbox,
                    }),
                },
            );
        }
    }
    if let Some(spec) = schema.mark_by_html_tag("strong") {
        if let Ok(rule) = Rule::inline(schema, "**", "**", &spec.name) {
            rules.push(rule);
        }
    }
}
