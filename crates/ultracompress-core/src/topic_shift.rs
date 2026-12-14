//! Automatic topic/task-shift detection for UltraCompress (`auto-compress`).
//!
//! Decides deterministically — with zero LLM calls and in <2 ms — whether an
//! incoming user prompt starts an unrelated new task where carrying the prior
//! conversation verbatim wastes tokens instead of helping.
//!
//! Design: conservative multi-signal model tuned for coding-agent and
//! general-assistant sessions, optimizing first for near-zero false positives
//! (never drop helpful context during a continuing task) while reliably folding
//! genuinely unrelated stale context into a compact VCC brief with lossless recall.

use crate::compact::{collect_live, run as run_compact, CompactInput, CompactResult};
use crate::estimate::tokens_from_chars;
use crate::model::{Block, RcMessage, Role};
use crate::policy::{Policy, VisionMode};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeSet, HashSet};
use std::sync::OnceLock;

/// Per-message character scan cap (head + tail) so giant tool outputs never
/// slow down detection.
const MAX_SCAN_CHARS_PER_MSG: usize = 8192;
/// Maximum recent messages scanned for immediate-context containment.
const RECENT_WINDOW_MESSAGES: usize = 8;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoCompressConfig {
    /// Master switch. Default: true.
    #[serde(default = "default_true")]
    pub enabled: bool,
    /// Minimum uncompacted prior context (estimated tokens) before auto-compress
    /// can fire. Avoids busting prompt cache for tiny prior histories.
    #[serde(default = "default_min_prior_tokens")]
    pub min_prior_tokens: u64,
    /// Minimum prior user turns before auto-compress can fire.
    #[serde(default = "default_min_prior_turns")]
    pub min_prior_turns: usize,
    /// Minimum shift confidence in `[0.0, 1.0]` required to compress.
    #[serde(default = "default_threshold")]
    pub threshold: f64,
    /// Minimum non-stopword content tokens required in `new_prompt` unless an
    /// explicit topic-switch phrase is present.
    #[serde(default = "default_min_new_prompt_tokens")]
    pub min_new_prompt_tokens: usize,
    /// Upper bound on specific-token containment; above this the prompt is
    /// considered related to prior context.
    #[serde(default = "default_max_weighted_containment")]
    pub max_weighted_containment: f64,
    /// Minimum net token savings percentage required when executing compaction.
    #[serde(default = "default_min_savings_pct")]
    pub min_savings_pct: f64,
}

fn default_true() -> bool {
    true
}
fn default_min_prior_tokens() -> u64 {
    1500
}
fn default_min_prior_turns() -> usize {
    1
}
fn default_threshold() -> f64 {
    0.65
}
fn default_min_new_prompt_tokens() -> usize {
    3
}
fn default_max_weighted_containment() -> f64 {
    0.20
}
fn default_min_savings_pct() -> f64 {
    25.0
}

impl Default for AutoCompressConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            min_prior_tokens: default_min_prior_tokens(),
            min_prior_turns: default_min_prior_turns(),
            threshold: default_threshold(),
            min_new_prompt_tokens: default_min_new_prompt_tokens(),
            max_weighted_containment: default_max_weighted_containment(),
            min_savings_pct: default_min_savings_pct(),
        }
    }
}

#[derive(Debug, Clone, Default, Serialize)]
pub struct TopicShiftSignals {
    pub weighted_containment: f64,
    pub recent_containment: f64,
    pub specific_containment: f64,
    pub specific_token_count: usize,
    pub content_token_count: usize,
    pub shared_anchors: Vec<String>,
    pub shared_domains: Vec<String>,
    pub new_anchors: Vec<String>,
    pub prior_anchors_count: usize,
    pub project_conflict: bool,
    pub explicit_switch: bool,
    pub soft_continuation: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct TopicShiftDecision {
    pub should_compress: bool,
    pub confidence: f64,
    pub reason: String,
    pub similarity: f64,
    pub prior_tokens_est: u64,
    pub prior_turns: usize,
    pub keep_user_turns: usize,
    pub signals: TopicShiftSignals,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoCompressInput {
    pub entries: Vec<Value>,
    pub new_prompt: String,
    #[serde(default)]
    pub tokens_before: Option<u64>,
    #[serde(default)]
    pub previous_summary: Option<String>,
    #[serde(default)]
    pub policy: Option<Policy>,
    #[serde(default)]
    pub vision: Option<VisionMode>,
    #[serde(default)]
    pub model_vision: Option<bool>,
    #[serde(default)]
    pub summary_max_bytes: Option<usize>,
    #[serde(default)]
    pub dry_run: bool,
    #[serde(default)]
    pub auto_compress: AutoCompressConfig,
}

#[derive(Debug, Clone, Serialize)]
pub struct AutoCompressResult {
    pub should_compress: bool,
    pub decision: TopicShiftDecision,
    pub compacted: Option<CompactResult>,
}

/// Evaluate whether `new_prompt` shifts away from `entries` AND, if so (and
/// `!dry_run`), run UltraCompress with `keep_user_turns = 0` so all prior
/// unrelated turns fold cleanly into a compact VCC brief.
pub fn run_auto_compress(input: &AutoCompressInput) -> Result<AutoCompressResult, String> {
    let mut decision = evaluate_topic_shift(
        &input.entries,
        &input.new_prompt,
        input.previous_summary.as_deref(),
        input.tokens_before,
        &input.auto_compress,
    );
    if !decision.should_compress || input.dry_run {
        return Ok(AutoCompressResult {
            should_compress: decision.should_compress,
            decision,
            compacted: None,
        });
    }

    let compact_input = CompactInput {
        entries: input.entries.clone(),
        tokens_before: input.tokens_before,
        previous_summary: input.previous_summary.clone(),
        policy: input.policy.unwrap_or(Policy::Vcc),
        keep_user_turns: Some(0),
        smart_keep_tail: false,
        vision: input.vision.unwrap_or(VisionMode::Off),
        model_vision: input.model_vision,
        snap: None,
        transcript: None,
        image_tokens_per_frame: None,
        dry_run: false,
        summary_max_bytes: input.summary_max_bytes.or(Some(8192)),
    };

    match run_compact(&compact_input) {
        Ok(res) => {
            if res.stats.savings_pct < input.auto_compress.min_savings_pct
                || res.stats.tokens_after_est >= res.stats.tokens_before_est
            {
                decision.should_compress = false;
                decision.reason = "insufficient_savings".into();
                return Ok(AutoCompressResult {
                    should_compress: false,
                    decision,
                    compacted: None,
                });
            }
            Ok(AutoCompressResult {
                should_compress: true,
                decision,
                compacted: Some(res),
            })
        }
        Err(_) => {
            decision.should_compress = false;
            decision.reason = "nothing_to_compact".into();
            Ok(AutoCompressResult {
                should_compress: false,
                decision,
                compacted: None,
            })
        }
    }
}

/// Evaluate topic shift from raw Pi-style session entries.
pub fn evaluate_topic_shift(
    entries: &[Value],
    new_prompt: &str,
    previous_summary: Option<&str>,
    tokens_before: Option<u64>,
    config: &AutoCompressConfig,
) -> TopicShiftDecision {
    let (live, _ids) = collect_live(entries);
    let extracted_prev = if previous_summary.is_none() {
        entries
            .iter()
            .rev()
            .find(|e| e.get("type").and_then(|t| t.as_str()) == Some("compaction"))
            .and_then(|e| e.get("summary").and_then(|s| s.as_str()))
    } else {
        None
    };
    evaluate_messages(
        &live,
        previous_summary.or(extracted_prev),
        new_prompt,
        tokens_before,
        config,
    )
}

/// Evaluate topic shift directly over normalized `RcMessage` history.
pub fn evaluate_messages(
    live: &[RcMessage],
    previous_summary: Option<&str>,
    new_prompt: &str,
    tokens_before: Option<u64>,
    config: &AutoCompressConfig,
) -> TopicShiftDecision {
    let make_no = |reason: &str,
                   prior_tokens_est: u64,
                   prior_turns: usize,
                   confidence: f64,
                   similarity: f64,
                   signals: TopicShiftSignals| TopicShiftDecision {
        should_compress: false,
        confidence: round3(confidence.clamp(0.0, 1.0)),
        reason: reason.to_string(),
        similarity: round3(similarity.clamp(0.0, 1.0)),
        prior_tokens_est,
        prior_turns,
        keep_user_turns: 0,
        signals,
    };

    if !config.enabled {
        return make_no("disabled", 0, 0, 0.0, 0.0, TopicShiftSignals::default());
    }

    let trimmed = new_prompt.trim();
    if trimmed.is_empty() || trimmed.starts_with('/') {
        return make_no(
            "empty_or_command",
            0,
            0,
            0.0,
            0.0,
            TopicShiftSignals::default(),
        );
    }

    // Count real (non-compaction-brief) user & assistant turns and measure
    // uncompacted prior tokens so we never thrash right after a compaction.
    let mut prior_user_turns = 0usize;
    let mut prior_assistant_turns = 0usize;
    let mut uncompacted_chars = 0usize;
    let mut uncompacted_image_tokens = 0u64;
    let mut total_live_chars = 0usize;
    for m in live {
        let chars = m.total_chars();
        total_live_chars += chars;
        let is_brief = is_compaction_brief_message(m);
        if !is_brief {
            uncompacted_chars += chars;
            uncompacted_image_tokens += m.image_tokens();
            match m.role {
                Role::User => prior_user_turns += 1,
                Role::Assistant => prior_assistant_turns += 1,
                _ => {}
            }
        }
    }

    let uncompacted_tokens = tokens_from_chars(uncompacted_chars, 4.0) + uncompacted_image_tokens;
    let live_tokens = tokens_from_chars(total_live_chars, 4.0) + uncompacted_image_tokens;
    let prior_tokens_est = if let Some(tb) = tokens_before {
        if uncompacted_chars > 0 && total_live_chars > 0 {
            let ratio = uncompacted_chars as f64 / total_live_chars as f64;
            let scaled = (tb as f64 * ratio).round() as u64;
            scaled.max(uncompacted_tokens)
        } else {
            uncompacted_tokens
        }
    } else {
        live_tokens.min(uncompacted_tokens)
    };

    if prior_user_turns < config.min_prior_turns || prior_assistant_turns == 0 {
        return make_no(
            "insufficient_history",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            0.0,
            TopicShiftSignals::default(),
        );
    }

    if prior_tokens_est < config.min_prior_tokens {
        return make_no(
            "below_min_tokens",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            0.0,
            TopicShiftSignals::default(),
        );
    }

    // Strip a leading standalone polite acknowledgment ("Thanks! ", "Cool. ",
    // "Great, that worked. ") so polite closures followed by a brand-new task
    // are judged on the new task itself, while bare acknowledgments still veto.
    let (after_polite, had_polite_closure) = strip_polite_closure(trimmed);
    if after_polite.is_empty() {
        return make_no(
            "continuation_cue",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            0.0,
            TopicShiftSignals::default(),
        );
    }

    let explicit_switch =
        has_explicit_topic_switch(trimmed) || has_explicit_topic_switch(after_polite);

    // Strip "by the way, " / "btw, " only when followed by a substantial standalone
    // clause; we still apply all continuation/we/anaphora vetoes to the remainder.
    let (candidate_clause, had_btw) = strip_btw_opener(after_polite);
    let effective_text = if explicit_switch {
        extract_positive_clause_after_switch(candidate_clause)
    } else {
        candidate_clause
    };

    let (q_tokens, q_specific_count, q_content_count) = extract_weighted_tokens(effective_text);
    let new_anchors = extract_anchors(effective_text);
    let new_projects = extract_project_roots(effective_text);
    let new_domains = extract_domains(&q_tokens);

    let mut prior_all_tokens: HashSet<String> = HashSet::new();
    let mut prior_all_stems: HashSet<String> = HashSet::new();
    let mut prior_recent_tokens: HashSet<String> = HashSet::new();
    let mut prior_recent_stems: HashSet<String> = HashSet::new();
    let mut prior_anchors: BTreeSet<String> = BTreeSet::new();
    let mut prior_projects: BTreeSet<String> = BTreeSet::new();

    if let Some(prev) = previous_summary {
        let s = clip_scan(prev, MAX_SCAN_CHARS_PER_MSG);
        ingest_prior_text(&s, &mut prior_all_tokens, &mut prior_all_stems);
        for a in extract_anchors(&s) {
            prior_anchors.insert(a);
        }
        for p in extract_project_roots(&s) {
            prior_projects.insert(p);
        }
    }

    let recent_start = live.len().saturating_sub(RECENT_WINDOW_MESSAGES);
    for (idx, m) in live.iter().enumerate() {
        let text = message_scan_text(m);
        if text.is_empty() {
            continue;
        }
        ingest_prior_text(&text, &mut prior_all_tokens, &mut prior_all_stems);
        if idx >= recent_start {
            ingest_prior_text(&text, &mut prior_recent_tokens, &mut prior_recent_stems);
        }
        for a in extract_anchors(&text) {
            prior_anchors.insert(a);
        }
        for p in extract_project_roots(&text) {
            prior_projects.insert(p);
        }
    }

    let prior_domains = extract_domains_from_set(&prior_all_tokens);
    let shared_domains: Vec<String> = new_domains
        .intersection(&prior_domains)
        .map(|d| (*d).to_string())
        .collect();

    let shared_anchors: Vec<String> = new_anchors
        .iter()
        .filter(|a| prior_anchors.contains(*a))
        .cloned()
        .collect();

    let project_conflict = !new_projects.is_empty()
        && !prior_projects.is_empty()
        && new_projects.iter().all(|p| !prior_projects.contains(p));

    let (weighted_containment, specific_containment) =
        compute_containment(&q_tokens, &prior_all_tokens, &prior_all_stems);
    let (recent_containment, _) =
        compute_containment(&q_tokens, &prior_recent_tokens, &prior_recent_stems);

    // "Thanks! Now I need a PostgreSQL query..." after polite closure is a
    // transition into a new task, NOT a soft continuation of the previous task.
    let soft_continuation =
        !explicit_switch && !had_polite_closure && has_soft_continuation_opener(effective_text);

    // Domain continuity only applies when the new prompt doesn't introduce a
    // clean standalone unrelated domain or switch repos.
    let has_disjoint_new_domain = new_domains.iter().any(|d| !prior_domains.contains(d));
    let domain_continuity = !shared_domains.is_empty()
        && !project_conflict
        && !explicit_switch
        && !has_disjoint_new_domain;

    let signals = TopicShiftSignals {
        weighted_containment: round3(weighted_containment),
        recent_containment: round3(recent_containment),
        specific_containment: round3(specific_containment),
        specific_token_count: q_specific_count,
        content_token_count: q_content_count,
        shared_anchors: shared_anchors.clone(),
        shared_domains: shared_domains.clone(),
        new_anchors: new_anchors.into_iter().take(16).collect(),
        prior_anchors_count: prior_anchors.len(),
        project_conflict,
        explicit_switch,
        soft_continuation,
    };

    let domain_boost = if domain_continuity { 0.35 } else { 0.0 };
    let similarity = (specific_containment
        .max(0.7 * weighted_containment + 0.3 * recent_containment)
        + domain_boost)
        .min(1.0);

    // ── Hard Vetoes (zero-false-positive protection for continuing tasks) ────

    // 1. Short prompt without explicit reset: almost always a follow-up.
    if !explicit_switch && q_content_count < config.min_new_prompt_tokens {
        return make_no(
            "too_short_likely_followup",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            similarity,
            signals,
        );
    }

    // 2. Hard continuation / approval / multilingual refinement openers.
    if !explicit_switch && has_hard_continuation_opener(effective_text) {
        return make_no(
            "continuation_cue",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            similarity,
            signals,
        );
    }

    // 3. Collaborative / implicit codebase / refinement / artifact follow-up cues
    //    ("can we", "should we", "do we", "our nodes", "in the repo", "in the docs",
    //     "PR description", "changelog", "JSDoc", "edge cases", "won't ...?", "still ...").
    //    Skipped when the user explicitly switched to a different repo.
    if !explicit_switch && !project_conflict && has_implicit_workspace_followup(effective_text) {
        return make_no(
            "implicit_followup",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            similarity,
            signals,
        );
    }

    // 4. Dangling anaphora / backward reference (cataphora & intra-prompt NPs excluded).
    if !explicit_switch && has_dangling_anaphora(effective_text) {
        return make_no(
            "anaphoric_reference",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            similarity,
            signals,
        );
    }

    // 5. Shared high-specificity anchor (same file, symbol, technical ID, repo, URL, ticket).
    if !shared_anchors.is_empty() {
        return make_no(
            "shared_anchor",
            prior_tokens_est,
            prior_user_turns,
            (1.0 - similarity) * 0.35,
            similarity.max(0.5),
            signals,
        );
    }

    // 6. Generic-only prompt with no new domain subject.
    if !explicit_switch && q_specific_count < 2 {
        return make_no(
            "generic_followup",
            prior_tokens_est,
            prior_user_turns,
            0.0,
            similarity,
            signals,
        );
    }

    // 7. Specific-token containment or domain continuity indicates related work.
    let effective_max_containment = if project_conflict || explicit_switch {
        (config.max_weighted_containment + 0.30).min(0.55)
    } else {
        config.max_weighted_containment
    };
    if specific_containment > effective_max_containment || domain_continuity {
        return make_no(
            "related_context",
            prior_tokens_est,
            prior_user_turns,
            1.0 - similarity,
            similarity,
            signals,
        );
    }

    // 8. Positive New-Task Initiation requirement (strict low-FPR guard):
    //    Unless the prompt explicitly switches topic, targets a different repo,
    //    or pastes a standalone code/error payload, require an affirmative
    //    new-task / standalone-question signal rather than a bare observation or
    //    refinement statement.
    let has_pasted = has_pasted_code_payload(effective_text);
    let has_initiation = explicit_switch
        || project_conflict
        || has_pasted
        || has_new_task_initiation(effective_text);
    if !has_initiation {
        return make_no(
            "no_new_task_signal",
            prior_tokens_est,
            prior_user_turns,
            (1.0 - similarity) * 0.45,
            similarity,
            signals,
        );
    }

    // ── Score combination ────────────────────────────────────────────────────
    let mut score = 1.0 - similarity;
    if explicit_switch {
        score += 0.30;
    }
    if project_conflict {
        score += 0.25;
    }
    if q_specific_count >= 3 && effective_text.len() >= 20 {
        score += 0.05;
    }
    if soft_continuation {
        score -= 0.45;
    }
    if had_btw && !explicit_switch && !project_conflict && q_specific_count < 4 {
        score -= 0.25;
    }
    if q_specific_count < 2 && explicit_switch {
        score -= 0.15;
    }
    let confidence = score.clamp(0.0, 1.0);

    if confidence >= config.threshold {
        let reason = if explicit_switch {
            "explicit_topic_switch"
        } else if project_conflict {
            "project_switch"
        } else {
            "unrelated_task"
        };
        TopicShiftDecision {
            should_compress: true,
            confidence: round3(confidence),
            reason: reason.to_string(),
            similarity: round3(similarity.clamp(0.0, 1.0)),
            prior_tokens_est,
            prior_turns: prior_user_turns,
            keep_user_turns: 0,
            signals,
        }
    } else {
        make_no(
            "below_threshold",
            prior_tokens_est,
            prior_user_turns,
            confidence,
            similarity,
            signals,
        )
    }
}

fn round3(v: f64) -> f64 {
    (v * 1000.0).round() / 1000.0
}

fn is_compaction_brief_message(m: &RcMessage) -> bool {
    if m.role != Role::User && m.role != Role::System && m.role != Role::Custom {
        return false;
    }
    for b in &m.content {
        if let Block::Text { text } = b {
            let t = text.trim_start();
            if t.starts_with("[compacted:")
                || t.starts_with("[Session Goal]")
                || t.starts_with("The conversation history before this point was compacted")
                || t.starts_with("<compaction_summary>")
                || t.starts_with("[Context compacted")
            {
                return true;
            }
        }
    }
    false
}

fn clip_scan(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_string();
    }
    let half = max_bytes / 2;
    let mut head_end = half;
    while head_end > 0 && !text.is_char_boundary(head_end) {
        head_end -= 1;
    }
    let mut tail_start = text.len().saturating_sub(max_bytes - half);
    while tail_start < text.len() && !text.is_char_boundary(tail_start) {
        tail_start += 1;
    }
    format!("{}\n{}", &text[..head_end], &text[tail_start..])
}

fn message_scan_text(m: &RcMessage) -> String {
    let mut parts = Vec::new();
    for b in &m.content {
        match b {
            Block::Text { text } => parts.push(clip_scan(text, MAX_SCAN_CHARS_PER_MSG)),
            Block::ToolCall {
                name, arguments, ..
            } => {
                let args = arguments.to_string();
                parts.push(format!("{name} {}", clip_scan(&args, 1024)));
            }
            Block::ToolResult {
                tool_name, text, ..
            } => {
                parts.push(format!("{tool_name} {}", clip_scan(text, 2048)));
            }
            _ => {}
        }
    }
    parts.join("\n")
}

// ── Pattern matchers (compiled once) ─────────────────────────────────────────

/// Strip a standalone polite acknowledgment sentence at the start of a prompt
/// (e.g. `"Thanks! ..."`, `"Great, that worked. ..."`, `"Cool. ..."`).
fn strip_polite_closure(text: &str) -> (&str, bool) {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:(?:awesome|great|nice|cool|perfect|thanks|thank you|thx|got it|sounds good|lgtm|ok|okay)(?:,\s*(?:thanks|thank you|that worked|that works|worked|work|looks good|good))?(?:\s+(?:that worked|that works|for that|so much|a lot|work))?[!.]+)\s+"
        )
        .expect("polite closure regex")
    });
    if let Some(m) = re.find(text) {
        let rest = text[m.end()..].trim();
        if !rest.is_empty() {
            return (rest, true);
        }
    }
    (text, false)
}

fn strip_btw_opener(text: &str) -> (&str, bool) {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE
        .get_or_init(|| Regex::new(r"(?i)^(?:by the way|btw)[,:]?\s+").expect("btw opener regex"));
    if let Some(m) = re.find(text) {
        let rest = text[m.end()..].trim();
        if !rest.is_empty() {
            return (rest, true);
        }
    }
    (text, false)
}

fn explicit_switch_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(new task|unrelated|completely unrelated|totally unrelated|separate (?:task|question|topic|issue|problem|thing)|different (?:task|topic|project|repo|question)|completely different|totally different|(?:switch|chang)(?:ing)? gears|switch over to|ganz anderes thema|anderes thema|mudando de assunto|cambiando de tema|changement de sujet|autre sujet|let'?s switch to|switch to (?:writing|building|working on|a new|another)|change of (?:topic|subject|plans?)|changing (?:topics?|subjects?)|mov(?:e|ing) on to|on (?:another|a different|a separate) note|new question|forget (?:about )?(?:that|the previous|everything above|the above|what we were doing)|ignore (?:the )?(?:previous|above|prior)|start(?:ing)? fresh|fresh (?:task|topic|start)|new topic|next task|pivot(?:ing)? to|done with that|something (?:completely |totally )?(?:else|different|unrelated))\b|\b(?:forget|ignore|never\s?mind)\b[^.!?\n]{0,40}[,;.]\s*(?:let'?s|now|can you|please|instead|do|help|write|build|fix|check|explain|switch)"
        )
        .expect("explicit switch regex")
    })
}

fn has_explicit_topic_switch(text: &str) -> bool {
    let head = clip_scan(text, 260);
    explicit_switch_re().is_match(&head)
}

fn extract_positive_clause_after_switch(text: &str) -> &str {
    static DISMISS_RE: OnceLock<Regex> = OnceLock::new();
    let re = DISMISS_RE.get_or_init(|| {
        Regex::new(r"(?i)^(?:ok(?:ay)?[,.]?\s+)?(?:forget|ignore|never\s?mind|done with|skip|drop)[^,!?\n;:]{0,80}(?:\.\s+|[!?\n;:,]\s*)")
            .expect("dismiss regex")
    });
    if let Some(m) = re.find(text) {
        let rest = text[m.end()..].trim();
        if rest.len() >= 10 {
            return rest;
        }
    }
    text
}

fn hard_continuation_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:yes|yeah|yep|yup|no|nope|nah|ok|okay|sure|great|nice|cool|good|perfect|awesome|thanks|thank you|thx|lgtm|sounds good|go ahead|proceed|continue|keep going|carry on|do it|ship it|commit it|push it|merge it|apply it|try again|retry|revert|undo|stop|hold on|also|and also|plus|and then|what about|how about|can you also|could you also|please also|one more(?: thing)?|another thing|one question|speaking of|regarding|about that|about the|for that|on that|with that|still\b|actually\b|wait\b|instead\b|make sure\b|ensure (?:that )?\b|don'?t forget\b|be sure to\b|did that|does that|is that|was that|can you explain that|explain that|pero|y qu[eé]|qu[eé] pasa|y si|ahora|tambi[eé]n|adem[aá]s|haz que|muestra un|agrega|a[nñ]ade|e se|et si|was wenn|pourquoi (?:le|la|les|ce|cette)|warum (?:schl[aä]gt|gibt|ist|wird|funktioniert))\b|^(?:it|they)\s+[a-z]|^pourquoi l'[a-z]"
        )
        .expect("hard continuation regex")
    })
}

fn trailing_additive_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:too|as well)\s*[.!?]?\s*$|\b(?:tambi[eé]n|tamb[eé]m|aussi)\b")
            .expect("trailing additive regex")
    })
}

fn has_hard_continuation_opener(text: &str) -> bool {
    hard_continuation_re().is_match(text) || trailing_additive_re().is_match(text)
}

fn soft_continuation_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)^(?:now|next|then|and|so|after that|from there)\b[,:\s]")
            .expect("soft continuation regex")
    })
}

fn has_soft_continuation_opener(text: &str) -> bool {
    soft_continuation_re().is_match(text)
}

/// Implicit follow-ups about the active codebase/implementation: collaborative
/// `"we/our"`, artifact-of-current-work requests (`PR description`, `changelog`,
/// `JSDoc`, `in the docs`, `in the repo`), and diagnostic/scenario worries about
/// the current change (`what happens during`, `won't ...?`, `edge cases`, `still`,
/// `remaining`, `could ... cause ...?`, `otro formato`).
fn implicit_workspace_followup_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(?:can we|could we|should we|do we|did we|are we|will we|would we|if we|when we|so we|how do we|how should we|what if we|we (?:don'?t|do|can|could|should|need|have|are|want|already|currently|just)|our (?:nodes?|app|api|code|codebase|repo|service|services|server|servers|db|database|users?|clients?|tests?|ci|pipeline|build|deploy|system|endpoint|endpoints|workers?|cluster|pods?|primary|brand|theme|design|default|existing|current|main|staging|prod|production|backend|frontend))\b|\b(?:in the repo|in this repo|in the codebase|across the codebase|in the workspace|rest of the workspace|in the docs|to the docs|in the readme|manpage docs|help text|in production|in staging|en ci\b)\b|\b(?:pr description|pull request description|changelog entry|commit message|jsdoc|docstrings?|release notes|breaking (?:api )?changes?)\b|\b(?:what edge cases|any edge cases|remaining places|other places|still catching|still cause|still fail|still break|still work|still return|still need|started failing|started breaking|started throwing|started returning|instead of|backwards compatibility|backward compatibility)\b|\bit\s+(?:should|must|needs|still|now|currently|always|never|doesn'?t|won'?t|can'?t|isn'?t|wasn'?t)\b|^(?:what happens (?:during|when|if|on|with|for|under|to|in|after|before)\b|what if\b|are there any\b|are all\b|any [a-z]+ [a-z]+ changes\b|won'?t\b|wouldn'?t\b|doesn'?t\b|isn'?t\b|aren'?t\b|can'?t\b|check performance\b|rename\b|wire up\b|hook up\b|tighten\b|nudge\b|tweak\b|adjust\b|make the\b|change the\b|if the\b|when the\b|distinguish\b|(?:write|add)\s+(?:[a-z-]+\s+){0,2}(?:unit|integration|regression|e2e)\s+tests?\b|add\s+(?:an?\s+|the\s+)?(?:option|flag|parameter|arg|argument|field|column|prop|subcommand|fallback|validation|logging|metric|metrics)\b)|\bcould [a-z][a-z0-9_-]{2,}(?:\s+[a-z0-9_-]+){0,3}\s+cause\b|\b(?:otro formato|en producci[oó]n|ya est[aá]n|podemos|deber[ií]amos|k[oö]nnen wir|sollten wir|peut-on|devrait-on|pouvons-nous)\b"
        )
        .expect("implicit workspace followup regex")
    })
}

fn strip_quoted_spans(text: &str) -> String {
    static QUOTED_RE: OnceLock<Regex> = OnceLock::new();
    let re = QUOTED_RE
        .get_or_init(|| Regex::new(r#"(?:'[^']{12,}'|"[^"]{12,}")"#).expect("quoted span regex"));
    re.replace_all(text, " ").into_owned()
}

fn has_implicit_workspace_followup(text: &str) -> bool {
    let raw_prose = match text.find("```") {
        Some(idx) => &text[..idx],
        None => text,
    };
    let unquoted = strip_quoted_spans(raw_prose);
    let prose = unquoted.as_str();

    static EXPLAIN_CMD_RE: OnceLock<Regex> = OnceLock::new();
    let explain_cmd = EXPLAIN_CMD_RE.get_or_init(|| {
        Regex::new(r"(?i)^(?:explain|expl[ií]came|what does|what causes|how does|why does|can you explain|what'?s wrong with)\b").expect("explain cmd regex")
    });
    if explain_cmd.is_match(prose) && (prose.contains('`') || text.contains("```")) {
        static WE_OUR_RE: OnceLock<Regex> = OnceLock::new();
        let we_our = WE_OUR_RE.get_or_init(|| {
            Regex::new(r"(?i)\b(?:can we|could we|should we|do we|our (?:app|api|code|repo|service|nodes?|db)|in the repo)\b").expect("we our regex")
        });
        return we_our.is_match(prose);
    }

    // Standalone "How do I ... instead of ...?" or "Write a ... script. It should ..."
    // check `it should` only in Sentence 1 and ignore `instead of` inside `how do i / in excel, how do i`.
    static HOW_TO_RE: OnceLock<Regex> = OnceLock::new();
    let how_to = HOW_TO_RE.get_or_init(|| {
        Regex::new(r"(?i)^(?:in [a-z0-9._-]+,?\s+)?how do i\b").expect("how to regex")
    });
    static CREATE_STANDALONE_RE: OnceLock<Regex> = OnceLock::new();
    let create_standalone = CREATE_STANDALONE_RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:write|build|create|generate|implement|draft|compose|design)\s+(?:a|an)\b",
        )
        .expect("create standalone regex")
    });

    if how_to.is_match(prose) {
        let stripped = prose.replace("instead of", " ").replace("Instead of", " ");
        return implicit_workspace_followup_re().is_match(&stripped);
    }
    if create_standalone.is_match(prose) {
        // For multi-sentence standalone creation prompts ("Write a bash backup script ... It should also..."),
        // only apply `it should/must/needs` to Sentence 1, not Sentence 2+ describing the script just requested.
        let s1 = first_sentence(prose);
        if s1.len() < prose.len() {
            static WE_OR_REPO_RE: OnceLock<Regex> = OnceLock::new();
            let we_or_repo = WE_OR_REPO_RE.get_or_init(|| {
                Regex::new(r"(?i)\b(?:can we|could we|should we|do we|our (?:app|api|code|repo|service|nodes?|db)|in the repo|in this repo|in the codebase)\b").expect("we or repo regex")
            });
            return implicit_workspace_followup_re().is_match(s1)
                || we_or_repo.is_match(&prose[s1.len()..]);
        }
    }
    implicit_workspace_followup_re().is_match(prose)
}

fn has_quoted_payload(text: &str) -> bool {
    static QUOTED_PAYLOAD_RE: OnceLock<Regex> = OnceLock::new();
    let re = QUOTED_PAYLOAD_RE.get_or_init(|| {
        Regex::new(r#":\s*(?:'[^']{20,}'|"[^"]{20,}")"#).expect("quoted payload regex")
    });
    re.is_match(text)
}

fn has_pasted_code_payload(text: &str) -> bool {
    static LONG_INLINE_CODE_RE: OnceLock<Regex> = OnceLock::new();
    let long_inline = LONG_INLINE_CODE_RE
        .get_or_init(|| Regex::new(r"`[^`]{25,}`").expect("long inline code regex"));
    text.contains("```")
        || long_inline.is_match(text)
        || has_quoted_payload(text)
        || text
            .find('\n')
            .is_some_and(|nl| text[nl + 1..].trim().len() >= 30)
}

/// Positive speech-act signal that the prompt initiates a standalone new task
/// or standalone knowledge question (in English or common European languages).
fn has_new_task_initiation(text: &str) -> bool {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:write|build|create|generate|implement|set up|setup|draft|compose|plan|design|convert|calculate|compute|recommend|suggest|summarize|translate|proofread|give me|show me|help me|can you|could you|would you|please|i need|i want|let'?s (?:write|build|create|make|set up|plan|draft|compare)|i'?m making |explain|how do i|how does|how to|what is|what are|what does|what causes|what'?s the|difference between|compare|list|find me|make an?|necesito|escribe|crea|expl[ií]came|c[oó]mo|qu[eé] es|dame|ay[uú]dame|schreib|erstell|erkl[aä]r|wie|was ist|[eé]cris|cr[eé]e|explique|comment|qu'?est-ce|escreva|crie|como|qual)\b|\?\s*$"
        )
        .expect("new task initiation regex")
    });
    re.is_match(text)
}

fn dangling_anaphora_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(?:above|earlier|previous(?:ly)?|last time|just now|you just|you wrote|you mentioned|you suggested|you said|your (?:changes?|edits?|fix|code|solution|reply|answer|suggestion|implementation|patch|output)|the same (?:thing|way|file|error|bug|test|approach|pattern)|option\s*[1-9]|choice\s*[1-9]|the (?:first|second|third) one|both of them|all of them|either one)\b|\b(?:will|would|could|should|can|may|might|does|did|do)\s+(?:that|it|they|those|these)\b|^(?:is|was|are|were)\s+(?:it|that|this|they|those|these)\b|\b(?:is|was|are|were)\s+(?:that|those|these)\b|\b(?:for|of|with|to|from|on|about|into|using|against|around)\s+(?:this|that|it|them|those|these)(?:\s*$|[.!?,;]|\s+(?:for|in|on|to|with|at|from|as|if|when|so|and|or|but|into|over|under|by)\b)|\b(?:fix|explain|debug|test|run|check|verify|apply|commit|push|merge|revert|undo|redo|refactor|rewrite|split|wrap|inline|extract|replace|rename|memoize|benchmark|profile|migrate|integrate|expose|disable|enable|clean up|optimize|improve|review|deploy|ship|update|extend|expand|simplify|polish|retry|re-?run|format|lint|document)\s+(?:it|that|them|those)\b|\b(?:why|how|what|where)\s+(?:did|does|is|was|were|do)\s+(?:it|that|they|those|these)\b|\b(?:make|keep|leave|change|turn|convert|move|put|pass|give|show|send|add|remove|delete|throw|respect|use|call|wire|return|handle|support)\s+(?:that|them|those)\b|\b[a-z\u{00e0}-\u{00ff}]{4,}(?:-(?:le|la|les)|(?:ar|er|ir)(?:lo|la|los|las))\b"
        )
        .expect("dangling anaphora regex")
    })
}

/// Bare `"<verb> it"` or `"<verb> this"` in Sentence 1 (no preceding sentence in
/// the prompt to supply an antecedent, and not cataphoric to a pasted block).
fn first_sentence_bare_pronoun_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(?:fix|explain|debug|test|run|check|verify|apply|commit|push|merge|revert|undo|redo|refactor|optimize|improve|review|deploy|ship|update|extend|simplify|polish|retry|format|lint|document|make|keep|leave|change|turn|convert|move|put|pass|give|show|send|add|remove|delete|throw|respect|use|call|wire|return|handle|support)\s+(?:it|this|these)(?:\s*$|[.!?,;\s])"
        )
        .expect("first sentence bare pronoun regex")
    })
}

fn demonstrative_noun_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)\b(the|that|this|those|these)\s+(?:[a-z0-9_-]+\s+){0,2}?(error|bug|issue|failure|crash|exception|warning|fix|patch|diff|change|changes|pr|commit|branch|test|tests|spec|output|log|logs|result|results|file|files|function|method|class|module|component|endpoint|query|script|command|build|ci|pipeline|stack\s?trace|traceback|implementation|refactor|code|snippet|image|container|service|worker|route|page|table|hook|migration|schema|package|crate|plugin|workflow|job|queue|cache|helper|handler|middleware|validator|parser|app|repo|project|workspace|timeout)\b"
        )
        .expect("demonstrative noun regex")
    })
}

/// First sentence boundary (before `. `, `! `, `? `, or `\n`).
fn first_sentence(text: &str) -> &str {
    for (i, ch) in text.char_indices() {
        if ch == '\n' {
            return &text[..i];
        }
        if matches!(ch, '.' | '!' | '?') {
            let rest = &text[i + ch.len_utf8()..];
            if rest.is_empty() || rest.starts_with(char::is_whitespace) {
                return &text[..=i];
            }
        }
    }
    text
}

fn has_dangling_anaphora(text: &str) -> bool {
    let prose = match text.find("```") {
        Some(idx) => &text[..idx],
        None => text,
    };
    static LONG_INLINE_CODE_RE: OnceLock<Regex> = OnceLock::new();
    let long_inline = LONG_INLINE_CODE_RE
        .get_or_init(|| Regex::new(r"`[^`]{25,}`").expect("long inline code regex"));
    let has_pasted_payload = text.contains("```")
        || long_inline.is_match(text)
        || text
            .find('\n')
            .is_some_and(|nl| text[nl + 1..].trim().len() >= 30);

    if dangling_anaphora_re().is_match(prose) {
        return true;
    }
    static AUX_THIS_RE: OnceLock<Regex> = OnceLock::new();
    let aux_this = AUX_THIS_RE.get_or_init(|| {
        Regex::new(r"(?i)\b(?:is|was|will|would|could|should|does|did|can|may|might)\s+this\b")
            .expect("aux this regex")
    });
    if !has_pasted_payload && aux_this.is_match(prose) {
        return true;
    }

    // Check bare "throw it" / "respect it" / "fix this?" in Sentence 1 only
    // (avoiding false hits on Sentence 2 intra-prompt "it" like "Write a test...
    // Make sure it takes a screenshot").
    let s1 = first_sentence(prose);
    for m in first_sentence_bare_pronoun_re().find_iter(s1) {
        let before_s1 = s1[..m.start()].to_ascii_lowercase();
        // Intra-sentence object reference: "trim a screen recording ... and convert it to a GIF"
        if before_s1.contains(" and ") && (before_s1.contains(" a ") || before_s1.contains(" an "))
        {
            continue;
        }
        let matched = m.as_str().trim_end();
        let after_in_text = text[m.end()..].trim_start();
        let is_this = matched.to_ascii_lowercase().ends_with("this")
            || matched.to_ascii_lowercase().ends_with("these")
            || matched.to_ascii_lowercase().ends_with("this?")
            || matched.to_ascii_lowercase().ends_with("this:");
        if is_this {
            // Cataphoric: "Can you fix this?\n<pasted stack trace>" or
            // "Fix this Python traceback:\n```...```" or "Convert this JSON: {...}"
            let cataphoric = has_pasted_payload
                || after_in_text.starts_with(':')
                || after_in_text.starts_with('{')
                || after_in_text.starts_with('[')
                || after_in_text.starts_with('`')
                || (!matched.ends_with('?')
                    && !matched.ends_with('.')
                    && !after_in_text.is_empty());
            if cataphoric {
                continue;
            }
        }
        return true;
    }

    for cap in demonstrative_noun_re().captures_iter(prose) {
        let det = cap.get(1).map(|m| m.as_str()).unwrap_or("");
        let full = cap.get(0).unwrap();
        let after = prose[full.end()..].trim_start();
        if det.eq_ignore_ascii_case("the") {
            let full_str = full.as_str();
            let noun = cap.get(2).map(|m| m.as_str()).unwrap_or("");
            let middle = full_str[det.len()..full_str.len().saturating_sub(noun.len())].trim();
            if !middle.is_empty() {
                let ml = middle.to_ascii_lowercase();
                let back_mod = ml.contains("same")
                    || ml.contains("last")
                    || ml.contains("previous")
                    || ml.contains("prior")
                    || ml.contains("old")
                    || ml.contains("earlier")
                    || ml.contains("other")
                    || ml.contains("above")
                    || ml.contains("new")
                    || ml.contains("existing")
                    || ml.contains("current");
                if !back_mod {
                    continue;
                }
            }
            let before_lower = prose[..full.start()].to_ascii_lowercase();
            let noun_lower = noun.to_ascii_lowercase();
            if !noun_lower.is_empty() && before_lower.contains(&noun_lower) {
                continue;
            }
            let after_lower = after.to_ascii_lowercase();
            let self_specified = after_lower.starts_with("in ")
                || after_lower.starts_with("for ")
                || after_lower.starts_with("of ")
                || after_lower.starts_with("to ")
                || after_lower.starts_with("from ")
                || after_lower.starts_with("that ")
                || after_lower.starts_with("which ")
                || after_lower.starts_with("when ")
                || after_lower.starts_with("where ")
                || after.starts_with('`')
                || after.starts_with(':')
                || after.starts_with('"')
                || after.starts_with('\'');
            if self_specified {
                continue;
            }
            return true;
        }
        if det.eq_ignore_ascii_case("this") || det.eq_ignore_ascii_case("these") {
            let cataphoric = after.starts_with(':')
                || has_pasted_payload
                || after.starts_with("```")
                || after.starts_with('`')
                || after.starts_with('"')
                || after.starts_with('\'');
            if cataphoric {
                continue;
            }
        }
        return true;
    }
    false
}

// ── Anchor extraction (paths, repos, symbols, technical IDs, URLs, tickets) ──

fn path_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r#"(?:~|/|\./|\.\./)?(?:[A-Za-z0-9._-]+/)+[A-Za-z0-9._-]+|\b[A-Za-z0-9_-]+\.(?:rs|ts|tsx|js|jsx|mjs|cjs|py|go|rb|java|kt|swift|c|cc|cpp|h|hpp|cs|php|sql|toml|yaml|yml|json|jsonl|md|sh|bash|zsh|css|scss|html|astro|vue|svelte|dockerfile|tf|proto|graphql|csv|parquet|env)\b"#)
            .expect("path regex")
    })
}

fn domain_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r#"(?i)\b(?:https?://)?([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.(?:com|org|net|io|dev|ai|app|co|gov|edu|ar|uk|de|es|fr))\b"#)
            .expect("domain regex")
    })
}

fn ticket_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"\b(?:[A-Z]{1,6}-\d{2,6}|#[1-9]\d{1,6})\b").expect("ticket regex")
    })
}

fn ident_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"`([A-Za-z0-9_./:-]{3,64})`|\b([a-z]+[A-Z][A-Za-z0-9]*|[A-Z][a-z]+[A-Z][A-Za-z0-9]*|[a-zA-Z][a-zA-Z0-9]*_[a-zA-Z0-9_]+|[a-zA-Z][a-zA-Z0-9]*-[a-zA-Z0-9-]+|[A-Za-z]{2,12}\d+[A-Za-z0-9]*)\b")
            .expect("ident regex")
    })
}

fn proper_ident_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\b([A-Z][a-z]{3,24}|[A-Z]{3,8})\b").expect("proper ident regex"))
}

fn project_root_re() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?:(?:~|/Users/[^/\s]+|/home/[^/\s]+)/(?:dev|projects|code|src|repos|work)/|\b[Ii]n\s+)([a-z][a-z0-9_]*-[a-z0-9_-]+)(?:[/\s.,:;!?]|$)")
            .expect("project root regex")
    })
}

fn is_generic_filename(name: &str) -> bool {
    matches!(
        name,
        "index.js"
            | "index.ts"
            | "index.tsx"
            | "main.rs"
            | "main.py"
            | "main.go"
            | "main.ts"
            | "main.js"
            | "lib.rs"
            | "mod.rs"
            | "app.js"
            | "app.ts"
            | "app.tsx"
            | "readme.md"
            | "package.json"
            | "cargo.toml"
            | "tsconfig.json"
            | "dockerfile"
            | "makefile"
            | ".env"
            | ".gitignore"
    )
}

fn is_generic_kebab(s: &str) -> bool {
    matches!(
        s,
        "non-empty"
            | "read-only"
            | "real-time"
            | "built-in"
            | "end-to-end"
            | "step-by-step"
            | "command-line"
            | "open-source"
            | "follow-up"
            | "one-shot"
            | "full-stack"
            | "front-end"
            | "back-end"
            | "re-run"
            | "dry-run"
            | "no-op"
            | "well-known"
            | "high-level"
            | "low-level"
            | "long-running"
            | "multi-turn"
            | "multi-stage"
            | "multi-term"
            | "single-line"
            | "multi-line"
            | "dark-mode"
            | "light-mode"
            | "utf-8"
            | "x86-64"
            | "arm-64"
            | "node-js"
            | "pinch-to-zoom"
            | "b-trees"
            | "lsm-trees"
            | "retry-after"
            | "max-time"
    )
}

/// Generic language / OS / protocol names that can appear across completely
/// unrelated projects and must not act as hard-veto project anchors.
fn is_generic_ecosystem_name(s: &str) -> bool {
    matches!(
        s,
        "typescript"
            | "javascript"
            | "python"
            | "golang"
            | "rust"
            | "java"
            | "swift"
            | "kotlin"
            | "ruby"
            | "bash"
            | "shell"
            | "linux"
            | "macos"
            | "windows"
            | "github"
            | "http"
            | "https"
            | "json"
            | "yaml"
            | "html"
            | "css"
            | "sql"
            | "csv"
            | "xml"
            | "utf8"
            | "ascii"
            | "node"
            | "nodejs"
    )
}

fn extract_anchors(text: &str) -> BTreeSet<String> {
    let mut out = BTreeSet::new();
    for m in path_re().find_iter(text) {
        let raw = m
            .as_str()
            .trim_matches(|c: char| matches!(c, '\'' | '"' | '`' | ',' | ';' | ')' | '('));
        if raw.len() < 3 || raw.starts_with("http") || raw.contains("://") {
            continue;
        }
        let lower = raw.to_ascii_lowercase();
        if lower.contains('/') {
            if lower.chars().all(|c| c.is_ascii_digit() || c == '/') {
                continue;
            }
            out.insert(format!("path:{lower}"));
            if let Some(base) = lower.rsplit('/').next() {
                if base.len() >= 4 && base.contains('.') && !is_generic_filename(base) {
                    out.insert(format!("file:{base}"));
                }
            }
        } else if !is_generic_filename(&lower)
            && !lower.ends_with(".com")
            && !lower.ends_with(".org")
            && !lower.ends_with(".io")
        {
            out.insert(format!("file:{lower}"));
        }
    }
    for cap in domain_re().captures_iter(text) {
        if let Some(d) = cap.get(1) {
            let dom = d.as_str().to_ascii_lowercase();
            if dom != "example.com" && dom != "localhost.com" {
                out.insert(format!("domain:{dom}"));
            }
        }
    }
    for m in ticket_re().find_iter(text) {
        out.insert(format!("ticket:{}", m.as_str().to_ascii_uppercase()));
    }
    for cap in ident_re().captures_iter(text) {
        let raw = cap
            .get(1)
            .or_else(|| cap.get(2))
            .map(|m| m.as_str())
            .unwrap_or("");
        if raw.len() < 3 {
            continue;
        }
        if raw.starts_with("--") {
            let lower = raw.to_ascii_lowercase();
            if !is_generic_kebab(lower.trim_start_matches('-')) {
                out.insert(format!("flag:{lower}"));
            }
            continue;
        }
        if raw.starts_with('-') {
            continue;
        }
        let lower = raw.to_ascii_lowercase();
        if is_generic_kebab(&lower)
            || is_generic_ecosystem_name(&lower)
            || is_stopword(&lower)
            || is_generic_coding_word(&lower)
        {
            continue;
        }
        out.insert(format!("sym:{lower}"));
    }
    for cap in proper_ident_re().captures_iter(text) {
        let m = cap.get(1).unwrap();
        let raw = m.as_str();
        let lower = raw.to_ascii_lowercase();
        if is_stopword(&lower)
            || is_generic_coding_word(&lower)
            || is_generic_ecosystem_name(&lower)
        {
            continue;
        }
        let is_all_caps = raw.bytes().all(|b| b.is_ascii_uppercase());
        if !is_all_caps {
            let before = text[..m.start()].trim_end();
            let sentence_start = before.is_empty()
                || before.ends_with('.')
                || before.ends_with('!')
                || before.ends_with('?')
                || before.ends_with('\n')
                || before.ends_with(':');
            if sentence_start {
                continue;
            }
        }
        out.insert(format!("ent:{lower}"));
    }
    for root in extract_project_roots(text) {
        out.insert(format!("proj:{root}"));
    }
    out
}

fn extract_project_roots(text: &str) -> BTreeSet<String> {
    let mut out = BTreeSet::new();
    for cap in project_root_re().captures_iter(text) {
        if let Some(p) = cap.get(1) {
            let name = p.as_str().to_ascii_lowercase();
            if name.len() >= 2 {
                out.insert(name);
            }
        }
    }
    out
}

// ── Tight, unambiguous software domain concept clusters ──────────────────────

fn domain_of(tok: &str) -> Option<&'static str> {
    match tok {
        "auth" | "oauth" | "oauth2" | "jwt" | "login" | "logout" | "signin" | "signup"
        | "cookie" | "cookies" | "credential" | "credentials" | "bearer" | "rbac" | "sso"
        | "passkey" | "csrf" | "revocation" | "revoke" | "revoked" => Some("auth"),

        "css" | "scss" | "tailwind" | "navbar" | "footer" | "sidebar" | "modal" | "dropdown"
        | "hero" | "responsive" | "styling" | "react" | "nextjs" | "astro" | "vue" | "svelte"
        | "aria" | "a11y" | "accessibility" | "accessible" | "typography" | "gradient" => {
            Some("frontend_ui")
        }

        "sql" | "postgres" | "postgresql" | "mysql" | "sqlite" | "prisma" | "drizzle"
        | "migration" | "migrations" | "mongodb" | "duckdb" | "parquet" => Some("database"),

        "rust" | "rustc" | "cargo" | "crate" | "crates" | "clippy" | "tokio" | "serde"
        | "borrow" | "lifetime" | "lifetimes" => Some("rust"),

        "python" | "pytest" | "pip" | "venv" | "pandas" | "numpy" | "matplotlib" | "fastapi"
        | "django" | "flask" | "asyncio" | "beautifulsoup" | "celery" => Some("python"),

        "docker" | "dockerfile" | "kubernetes" | "k8s" | "helm" | "terraform" | "nginx"
        | "cloudfront" | "ansible" | "autoscaler" | "rabbitmq" => Some("devops"),

        "stripe" | "billing" | "invoice" | "invoices" | "checkout" | "subscription" | "refund" => {
            Some("payments")
        }

        "bm25" | "tfidf" | "ranking" | "recall" | "tokenizer" | "stemmer" | "inverted"
        | "excerpt" | "snippet" => Some("search_ir"),

        "swift" | "swiftui" | "ios" | "xcode" | "android" | "kotlin" | "flutter" => Some("mobile"),

        "ffmpeg" | "video" | "audio" | "webp" | "cwebp" | "subtitles" | "srt" | "codec" | "mp4"
        | "mov" | "transcode" | "hls" => Some("media"),

        _ => None,
    }
}

fn extract_domains(tokens: &[(String, String, f64)]) -> BTreeSet<&'static str> {
    let mut out = BTreeSet::new();
    for (tok, st, _) in tokens {
        if let Some(d) = domain_of(tok).or_else(|| domain_of(st)) {
            out.insert(d);
        }
    }
    out
}

fn extract_domains_from_set(tokens: &HashSet<String>) -> BTreeSet<&'static str> {
    let mut out = BTreeSet::new();
    for tok in tokens {
        if let Some(d) = domain_of(tok) {
            out.insert(d);
        }
    }
    out
}

// ── Tokenization, stemming, and specificity weights ──────────────────────────

fn tokenize(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let bytes = text.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        while i < bytes.len() && !bytes[i].is_ascii_alphanumeric() {
            i += 1;
        }
        let start = i;
        while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
            i += 1;
        }
        if i <= start {
            continue;
        }
        let word = &text[start..i];
        let lower = word.to_ascii_lowercase();
        if lower.len() >= 2 && !lower.chars().all(|c| c.is_ascii_digit()) {
            out.push(lower.clone());
        }
        let mut sub_start = 0usize;
        let wb = word.as_bytes();
        let mut emitted_sub = false;
        for j in 1..wb.len() {
            let split = wb[j] == b'_'
                || (wb[j].is_ascii_uppercase() && wb[j - 1].is_ascii_lowercase())
                || (wb[j].is_ascii_lowercase()
                    && j >= 2
                    && wb[j - 1].is_ascii_uppercase()
                    && wb[j - 2].is_ascii_uppercase());
            if split {
                let end = if wb[j] == b'_' {
                    j
                } else if wb[j].is_ascii_lowercase() && wb[j - 1].is_ascii_uppercase() {
                    j - 1
                } else {
                    j
                };
                if end > sub_start {
                    let sub = word[sub_start..end].trim_matches('_').to_ascii_lowercase();
                    if sub.len() >= 2 && sub != lower && !sub.chars().all(|c| c.is_ascii_digit()) {
                        out.push(sub);
                        emitted_sub = true;
                    }
                }
                sub_start = if wb[j] == b'_' { j + 1 } else { end };
            }
        }
        if emitted_sub && sub_start < wb.len() {
            let sub = word[sub_start..].trim_matches('_').to_ascii_lowercase();
            if sub.len() >= 2 && sub != lower && !sub.chars().all(|c| c.is_ascii_digit()) {
                out.push(sub);
            }
        }
    }
    out
}

fn stem(word: &str) -> String {
    let w = word;
    if w.len() <= 3 {
        return w.to_string();
    }
    if let Some(s) = w.strip_suffix("ation") {
        if s.len() >= 3 {
            return s.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("tion") {
        if s.len() >= 3 {
            return s.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("ment") {
        if s.len() >= 3 {
            return s.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("ing") {
        if s.len() >= 3 {
            let trimmed = if s.len() >= 4 && s.as_bytes()[s.len() - 1] == s.as_bytes()[s.len() - 2]
            {
                &s[..s.len() - 1]
            } else {
                s
            };
            return trimmed.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("ies") {
        if s.len() >= 2 {
            return format!("{s}y");
        }
    }
    if let Some(s) = w.strip_suffix("ed") {
        if s.len() >= 3 {
            let trimmed = if s.len() >= 4 && s.as_bytes()[s.len() - 1] == s.as_bytes()[s.len() - 2]
            {
                &s[..s.len() - 1]
            } else {
                s
            };
            return trimmed.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("es") {
        if s.len() >= 3
            && (s.ends_with("sh")
                || s.ends_with("ch")
                || s.ends_with('s')
                || s.ends_with('x')
                || s.ends_with('z'))
        {
            return s.to_string();
        }
    }
    if let Some(s) = w.strip_suffix('s') {
        if s.len() >= 3 && !s.ends_with('s') && !s.ends_with('u') {
            return s.to_string();
        }
    }
    if let Some(s) = w.strip_suffix("ly") {
        if s.len() >= 4 {
            return s.to_string();
        }
    }
    w.to_string()
}

fn ingest_prior_text(text: &str, tokens: &mut HashSet<String>, stems: &mut HashSet<String>) {
    for tok in tokenize(text) {
        if is_stopword(&tok) {
            continue;
        }
        let st = stem(&tok);
        tokens.insert(tok);
        stems.insert(st);
    }
}

fn extract_weighted_tokens(text: &str) -> (Vec<(String, String, f64)>, usize, usize) {
    let mut seen = HashSet::new();
    let mut weighted = Vec::new();
    let mut specific_count = 0usize;
    let mut content_count = 0usize;
    for tok in tokenize(text) {
        if is_stopword(&tok) {
            continue;
        }
        if !seen.insert(tok.clone()) {
            continue;
        }
        content_count += 1;
        let st = stem(&tok);
        let weight = if is_generic_coding_word(&tok) || is_generic_coding_word(&st) {
            0.15
        } else if tok.len() >= 6 {
            specific_count += 1;
            1.25
        } else if tok.len() >= 3 || is_known_short_domain_token(&tok) {
            specific_count += 1;
            1.0
        } else {
            0.25
        };
        weighted.push((tok, st, weight));
    }
    (weighted, specific_count, content_count)
}

fn compute_containment(
    query: &[(String, String, f64)],
    prior_tokens: &HashSet<String>,
    prior_stems: &HashSet<String>,
) -> (f64, f64) {
    let mut total_w = 0.0;
    let mut hit_w = 0.0;
    let mut spec_total_w = 0.0;
    let mut spec_hit_w = 0.0;

    for (tok, st, w) in query {
        total_w += *w;
        let is_spec = *w >= 1.0;
        if is_spec {
            spec_total_w += *w;
        }
        let match_score = if prior_tokens.contains(tok) || prior_stems.contains(st) {
            1.0
        } else if is_spec && tok.len() >= 4 && has_prefix_or_stem_match(tok, st, prior_tokens) {
            0.75
        } else {
            0.0
        };
        hit_w += *w * match_score;
        if is_spec {
            spec_hit_w += *w * match_score;
        }
    }

    let weighted = if total_w > 0.0 { hit_w / total_w } else { 0.0 };
    let specific = if spec_total_w > 0.0 {
        spec_hit_w / spec_total_w
    } else {
        weighted
    };
    (weighted, specific)
}

fn has_prefix_or_stem_match(tok: &str, st: &str, prior_tokens: &HashSet<String>) -> bool {
    let base = if st.len() >= 4 { st } else { tok };
    if base.len() < 4 {
        return false;
    }
    for p in prior_tokens {
        if p.len() < 4 || is_generic_coding_word(p) {
            continue;
        }
        if p.starts_with(base) || base.starts_with(p.as_str()) {
            let shorter = p.len().min(base.len());
            if shorter >= 4 {
                return true;
            }
        }
        if base.len() >= 5 && p.len() >= 5 && (p.contains(base) || base.contains(p.as_str())) {
            return true;
        }
    }
    false
}

fn is_known_short_domain_token(t: &str) -> bool {
    matches!(
        t,
        "go" | "py"
            | "js"
            | "ts"
            | "rs"
            | "rb"
            | "sh"
            | "db"
            | "ci"
            | "cd"
            | "ui"
            | "ux"
            | "ai"
            | "ml"
            | "os"
            | "ip"
            | "vm"
            | "pr"
            | "mr"
            | "qa"
            | "k8"
            | "s3"
            | "d1"
            | "r2"
            | "kv"
            | "cf"
    )
}

fn is_stopword(t: &str) -> bool {
    matches!(
        t,
        "a" | "an"
            | "the"
            | "and"
            | "or"
            | "but"
            | "if"
            | "then"
            | "else"
            | "for"
            | "of"
            | "to"
            | "in"
            | "on"
            | "at"
            | "by"
            | "with"
            | "from"
            | "as"
            | "is"
            | "are"
            | "was"
            | "were"
            | "be"
            | "been"
            | "being"
            | "am"
            | "do"
            | "does"
            | "did"
            | "done"
            | "have"
            | "has"
            | "had"
            | "having"
            | "will"
            | "would"
            | "shall"
            | "should"
            | "can"
            | "could"
            | "may"
            | "might"
            | "must"
            | "that"
            | "this"
            | "these"
            | "those"
            | "it"
            | "its"
            | "they"
            | "them"
            | "their"
            | "we"
            | "us"
            | "our"
            | "you"
            | "your"
            | "me"
            | "my"
            | "mine"
            | "he"
            | "she"
            | "his"
            | "her"
            | "who"
            | "what"
            | "which"
            | "when"
            | "where"
            | "why"
            | "how"
            | "not"
            | "no"
            | "nor"
            | "so"
            | "too"
            | "very"
            | "just"
            | "only"
            | "also"
            | "even"
            | "still"
            | "now"
            | "here"
            | "there"
            | "all"
            | "any"
            | "some"
            | "each"
            | "every"
            | "both"
            | "few"
            | "more"
            | "most"
            | "other"
            | "such"
            | "than"
            | "into"
            | "onto"
            | "over"
            | "under"
            | "about"
            | "above"
            | "below"
            | "between"
            | "through"
            | "during"
            | "before"
            | "after"
            | "again"
            | "out"
            | "up"
            | "down"
            | "off"
            | "please"
            | "thanks"
            | "thank"
            | "hey"
            | "hi"
            | "hello"
            | "want"
            | "need"
            | "like"
            | "let"
            | "lets"
            | "give"
            | "tell"
            | "sure"
            | "really"
            | "actually"
            | "basically"
            | "maybe"
            | "probably"
            | "quickly"
            | "quick"
            | "simple"
            | "small"
            | "short"
            | "good"
            | "best"
            | "well"
            | "right"
            | "one"
            | "two"
            | "three"
            | "first"
            | "second"
            | "last"
            | "next"
            | "way"
            | "thing"
            | "things"
            | "stuff"
            | "something"
            | "anything"
            | "nothing"
            | "everything"
            | "someone"
            | "anyone"
            | "same"
            | "different"
            | "unrelated"
            | "separate"
            | "fresh"
            | "gears"
            | "topic"
            | "note"
            | "forget"
            | "ignore"
            | "switch"
            | "switching"
            | "pivot"
            | "pivoting"
            | "nevermind"
            | "instead"
    )
}

fn is_generic_coding_word(t: &str) -> bool {
    matches!(
        t,
        "code"
            | "file"
            | "files"
            | "fix"
            | "bug"
            | "error"
            | "errors"
            | "test"
            | "tests"
            | "testing"
            | "add"
            | "update"
            | "check"
            | "run"
            | "build"
            | "write"
            | "create"
            | "edit"
            | "change"
            | "changes"
            | "function"
            | "method"
            | "class"
            | "script"
            | "app"
            | "project"
            | "repo"
            | "repository"
            | "issue"
            | "problem"
            | "feature"
            | "implement"
            | "refactor"
            | "debug"
            | "review"
            | "explain"
            | "show"
            | "list"
            | "find"
            | "search"
            | "work"
            | "working"
            | "task"
            | "new"
            | "use"
            | "using"
            | "used"
            | "make"
            | "get"
            | "set"
            | "help"
            | "line"
            | "lines"
            | "output"
            | "input"
            | "data"
            | "value"
            | "values"
            | "type"
            | "types"
            | "name"
            | "names"
            | "path"
            | "paths"
            | "dir"
            | "directory"
            | "folder"
            | "command"
            | "cli"
            | "tool"
            | "tools"
            | "config"
            | "option"
            | "options"
            | "setting"
            | "settings"
            | "mode"
            | "system"
            | "support"
            | "handle"
            | "return"
            | "print"
            | "read"
            | "save"
            | "load"
            | "start"
            | "stop"
            | "open"
            | "close"
            | "move"
            | "copy"
            | "remove"
            | "delete"
            | "clean"
            | "install"
            | "deploy"
            | "version"
            | "release"
            | "commit"
            | "push"
            | "branch"
            | "merge"
            | "diff"
            | "log"
            | "logs"
            | "status"
            | "format"
            | "parse"
            | "string"
            | "number"
            | "array"
            | "object"
            | "json"
            | "text"
            | "message"
            | "messages"
            | "user"
            | "response"
            | "request"
            | "server"
            | "client"
            | "api"
            | "example"
            | "examples"
            | "result"
            | "results"
            | "step"
            | "steps"
            | "verify"
            | "confirm"
            | "ensure"
            | "current"
            | "existing"
            | "default"
            | "local"
            | "global"
            | "custom"
            | "auto"
            | "manual"
            | "enable"
            | "disable"
            | "true"
            | "false"
            | "null"
            | "none"
            | "flag"
            | "flags"
            | "time"
            | "timeout"
            | "header"
            | "headers"
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn make_entry(id: &str, role: &str, text: &str) -> Value {
        json!({
            "type": "message",
            "id": id,
            "message": {
                "role": role,
                "content": [{ "type": "text", "text": text }]
            }
        })
    }

    fn make_prior_session(topic_text: &str, tool_path: &str, extra_tool_text: &str) -> Vec<Value> {
        let padding = extra_tool_text.repeat(75);
        vec![
            make_entry("u1", "user", topic_text),
            json!({
                "type": "message",
                "id": "a1",
                "message": {
                    "role": "assistant",
                    "content": [
                        { "type": "text", "text": format!("Investigating: {topic_text}") },
                        { "type": "toolCall", "id": "tc1", "name": "read", "arguments": { "path": tool_path } }
                    ]
                }
            }),
            json!({
                "type": "message",
                "id": "t1",
                "message": {
                    "role": "toolResult",
                    "toolCallId": "tc1",
                    "toolName": "read",
                    "content": [{ "type": "text", "text": padding }]
                }
            }),
            make_entry(
                "a2",
                "assistant",
                &format!("Done analyzing and updated the implementation. {extra_tool_text}"),
            ),
        ]
    }

    #[test]
    fn tuning_benchmark_precision_and_recall() {
        let auth_session = make_prior_session(
            "Fix the OAuth2 refresh token expiry bug in ~/dev/acme-api/src/auth/oauth.ts where JWT sessions drop after 15 minutes",
            "src/auth/oauth.ts",
            "export async function refreshOAuthToken(userId: string, jwtSecret: string) { // src/auth/oauth.ts token rotation redis session store }\n",
        );

        let rust_session = make_prior_session(
            "Optimize the BM25 ranking loop in ~/dev/ultracompress/crates/ultracompress-core/src/recall.rs so cargo test passes faster",
            "crates/ultracompress-core/src/recall.rs",
            "fn score_bm25(tf: f64, df: usize, dl: usize) -> f64 { // crates/ultracompress-core/src/recall.rs cargo clippy rustc }\n",
        );

        let css_session = make_prior_session(
            "Redesign the hero section and responsive navbar in ~/dev/shop-web/apps/menu/src/components/Navbar.tsx using Tailwind CSS",
            "apps/menu/src/components/Navbar.tsx",
            "export function Navbar() { return <nav className='flex bg-slate-900 text-white tailwind sticky top-0'>ShopMenu</nav>; }\n",
        );

        let cases: Vec<(&str, &Vec<Value>, &str, bool)> = vec![
            // === MUST NOT COMPRESS (46 continuations / related / implicit follow-ups) ===
            ("short_yes", &auth_session, "yes", false),
            ("short_ok_ship", &auth_session, "ok ship it", false),
            ("short_run_tests", &auth_session, "run the tests", false),
            ("anaphora_fix_it", &auth_session, "now fix it properly", false),
            ("anaphora_why_fail", &auth_session, "why did that fail in production?", false),
            ("anaphora_explain", &auth_session, "can you explain that change in more detail?", false),
            ("anaphora_the_error", &auth_session, "look at the error again and handle timeouts", false),
            ("anaphora_your_fix", &auth_session, "your fix missed the null check case", false),
            ("anaphora_option_2", &auth_session, "let's go with option 2 and add retries", false),
            ("anaphora_will_that", &auth_session, "Will that break backwards compatibility for webhook consumers?", false),
            ("anaphora_for_this", &auth_session, "Draft a concise PR description and changelog entry for this.", false),
            ("anaphora_throw_it", &auth_session, "Update the auth routes to throw it instead of raw strings.", false),
            ("anaphora_respect_it_too", &auth_session, "Respect it inside the deploy command too.", false),
            ("implicit_clock_skew", &auth_session, "What happens during clock skew between the identity provider and our nodes?", false),
            ("implicit_cold_start", &css_session, "Can we benchmark cold start latency and peak RSS under 5k concurrent requests?", false),
            ("implicit_hydration", &css_session, "Won't users see a white flash before hydration?", false),
            ("implicit_make_sure", &auth_session, "Make sure empty arrays don't crash and escape commas inside values.", false),
            ("implicit_jsdoc", &css_session, "Add JSDoc comments and a short usage example in the docs.", false),
            ("implicit_edge_cases", &css_session, "What edge cases could still cause stale results to overwrite newer ones?", false),
            ("implicit_remaining_repo", &rust_session, "Are there any remaining places in the repo still catching raw error codes?", false),
            ("implicit_should_we", &css_session, "Users often leave 12 dashboard tabs open in the background overnight. Should we pause timers when the browser tab is hidden?", false),
            ("implicit_spanish_pero", &auth_session, "pero qué pasa con los correos que ya están duplicados en producción?", false),
            ("implicit_spanish_tambien", &rust_session, "haz que respete la variable de entorno NO_COLOR también", false),
            ("implicit_spanish_otro", &css_session, "muestra un mensaje de error claro si suben otro formato", false),
            ("continuation_also", &auth_session, "also add logging when cookies are cleared", false),
            ("continuation_what_about", &auth_session, "what about mobile safari incognito mode?", false),
            ("continuation_actually", &auth_session, "actually let's keep the ttl at 30 minutes", false),
            ("continuation_wait", &auth_session, "wait don't commit yet, check edge cases", false),
            ("generic_tests_build", &auth_session, "run all the unit tests and verify the build output cleanly", false),
            ("generic_commit_push", &auth_session, "commit all the changes and push to the current branch", false),
            ("same_file_anchor", &auth_session, "Write comprehensive unit tests for src/auth/oauth.ts", false),
            ("same_symbol_anchor", &auth_session, "Can refreshOAuthToken handle concurrent requests safely?", false),
            ("same_domain_jwt", &auth_session, "Add JWT revocation support using Redis blocklist", false),
            ("same_domain_oauth_morph", &auth_session, "How should OAuth2 authentication handle revoked refresh tokens?", false),
            ("same_domain_login_csrf", &auth_session, "Add CSRF protection for cookie-based login endpoints", false),
            ("same_repo_anchor", &auth_session, "Check ~/dev/acme-api for any other expired session bugs", false),
            ("rust_followup_bench", &rust_session, "Benchmark recall.rs on a 50MB session file with cargo bench", false),
            ("rust_followup_bm25", &rust_session, "Tune BM25 k1 and b parameters for multi-term queries", false),
            ("rust_followup_clippy", &rust_session, "Fix all cargo clippy warnings in ultracompress-core", false),
            ("rust_followup_continue", &rust_session, "Great, now also add a regression test for empty queries", false),
            ("rust_followup_stemmer", &rust_session, "Improve the tokenizer and stemmer to handle hyphenated identifiers", false),
            ("css_followup_mobile", &css_session, "Make the Navbar dropdown accessible with keyboard navigation", false),
            ("css_followup_tailwind", &css_session, "Switch the hero gradient to dark mode Tailwind palette", false),
            ("css_followup_shopmenu", &css_session, "Update the ShopMenu footer spacing to match the header", false),
            ("css_followup_a11y", &css_session, "Audit ARIA labels and responsive sidebar layout on mobile screens", false),
            ("soft_now_followup", &auth_session, "Now check if rate limiting breaks login retries", false),
            ("soft_next_followup", &rust_session, "Next profile memory allocations during line parsing", false),
            ("slash_command", &auth_session, "/compact", false),
            ("explicit_switch_still_same_file", &auth_session, "Switching gears: refactor src/auth/oauth.ts error types", false),
            ("edge_case_followup", &auth_session, "Handle malformed bearer credentials without crashing the worker", false),
            ("short_question_followup", &css_session, "Why is the sticky header overlapping modals?", false),

            // === MUST COMPRESS (31 genuinely unrelated new tasks) ===
            ("unrelated_python_csv", &auth_session, "Write a Python script to parse monthly sales CSV files and plot a Matplotlib histogram", true),
            ("unrelated_sql_dupes", &auth_session, "Write a PostgreSQL query using window functions to deduplicate customer email addresses", true),
            ("unrelated_docker_nginx", &auth_session, "Create a multi-stage Dockerfile with Nginx reverse proxy and gzip compression for a static Astro site", true),
            ("unrelated_bash_webp", &auth_session, "Write a bash loop to convert all PNG screenshots in ~/Downloads to WebP using cwebp at quality 82", true),
            ("unrelated_cooking", &auth_session, "Give me a traditional Argentine chimichurri recipe with garlic, parsley, oregano, and red wine vinegar", true),
            ("unrelated_terraform", &auth_session, "Set up a Terraform module for an AWS S3 bucket with CloudFront CDN distribution and KMS encryption", true),
            ("unrelated_raft_explain", &auth_session, "Explain how the Raft consensus algorithm handles leader election and split brain network partitions", true),
            ("unrelated_cataphora_paste", &auth_session, "Fix this Python traceback:\n```\nKeyError: 'invoice_total' in pandas dataframe groupby aggregation\n```", true),
            ("unrelated_cataphora_fix_this_nl", &css_session, "Can you fix this?\nActiveRecord::RecordNotUnique (PG::UniqueViolation: ERROR: duplicate key value violates unique constraint \"index_users_on_email\")\napp/models/user.rb:18", true),
            ("unrelated_polite_terraform", &auth_session, "Thanks! Now can you help me write a Terraform module for Cloudflare R2 with a custom domain and CORS rules?", true),
            ("unrelated_polite_python", &css_session, "Cool. Can you write a Python script to parse an Apache access log and output the top 10 IP addresses by 404 count?", true),
            ("unrelated_polite_btw", &rust_session, "Great, that worked. By the way, can you write a bash script to resize JPEG images in a folder to 1200px wide using ImageMagick?", true),
            ("unrelated_different_repo_same_lang", &auth_session, "Build a new TypeScript CLI in ~/dev/widget-cli that reads a Markdown table from stdin and outputs RFC-4180 compliant CSV to stdout.", true),
            ("unrelated_different_repo", &auth_session, "In ~/dev/northstar-docs/src/pages/visas.astro update the Spanish citizenship residency requirements table", true),
            ("unrelated_different_repo_same_domain", &css_session, "In ~/dev/northstar-docs/src/components/ContactForm.astro redesign the responsive footer layout", true),
            ("unrelated_kubernetes", &rust_session, "Write a Kubernetes HorizontalPodAutoscaler manifest scaling Celery workers based on RabbitMQ queue depth", true),
            ("unrelated_stripe_webhook", &rust_session, "Implement a Stripe webhook signature verifier in Go for checkout.session.completed billing events", true),
            ("unrelated_swift_ios", &rust_session, "Create a SwiftUI photo gallery grid with lazy loading and pinch-to-zoom gestures for iOS 18", true),
            ("unrelated_regex_iban", &rust_session, "Write a regular expression and checksum validator for European IBAN bank account numbers", true),
            ("unrelated_git_bisect", &css_session, "Explain how to automate git bisect with a shell script to find a Linux kernel regression commit", true),
            ("unrelated_python_scraper", &css_session, "Build a Python asyncio script using BeautifulSoup to extract real estate listings into SQLite", true),
            ("unrelated_explicit_switch", &auth_session, "New task: draft an onboarding checklist for hiring a senior DevOps engineer", true),
            ("unrelated_explicit_forget", &auth_session, "Forget auth.ts, let's switch to writing a PostgreSQL migration for inventory warehouses", true),
            ("unrelated_explicit_gears", &rust_session, "Switching gears to something completely different: compose an email announcing our Q3 pricing tiers", true),
            ("unrelated_explicit_done", &css_session, "Done with that. Now write a DuckDB query to aggregate parquet clickstream logs by country", true),
            ("unrelated_ffmpeg_video", &rust_session, "Give me an ffmpeg command to crop a 4K MOV video to 9:16 vertical aspect ratio and burn SRT subtitles", true),
            ("unrelated_go_dns", &auth_session, "Write a Go command-line benchmark measuring DNS resolution latency across Cloudflare and Quad9 resolvers", true),
            ("unrelated_storage_engines", &css_session, "Compare B-tree and LSM-tree write amplification trade-offs in modern embedded storage engines", true),
            ("unrelated_now_explicit", &auth_session, "Now completely unrelated: help me calculate compound mortgage amortization schedules in Excel", true),
            ("unrelated_intra_prompt_definite_np", &auth_session, "Write a concise 5-line Python function using csv.DictReader to sum monthly revenue from a sales.csv file. Do not run bash, just reply with the Python function.", true),
            ("unrelated_short_chmod", &rust_session, "Difference between chmod 750 and 640 on directories?", true),
            ("unrelated_travel_itinerary", &rust_session, "Plan a five-day Mendoza wine tasting itinerary visiting Lujan de Cuyo and Valle de Uco vineyards", true),
        ];

        let cfg = AutoCompressConfig::default();
        let mut tp = 0usize;
        let mut tn = 0usize;
        let mut fp = Vec::new();
        let mut fn_cases = Vec::new();

        for (name, session, prompt, expected) in &cases {
            let dec = evaluate_topic_shift(session, prompt, None, None, &cfg);
            if dec.should_compress == *expected {
                if *expected {
                    tp += 1;
                } else {
                    tn += 1;
                }
            } else if dec.should_compress {
                fp.push(format!(
                    "{name}: got TRUE (conf={}, sim={}, reason={}, shared_anchors={:?}, shared_domains={:?})",
                    dec.confidence, dec.similarity, dec.reason, dec.signals.shared_anchors, dec.signals.shared_domains
                ));
            } else {
                fn_cases.push(format!(
                    "{name}: got FALSE (conf={}, sim={}, reason={}, shared_anchors={:?}, shared_domains={:?})",
                    dec.confidence, dec.similarity, dec.reason, dec.signals.shared_anchors, dec.signals.shared_domains
                ));
            }
        }

        assert!(fp.is_empty(), "False positives (must be 0): {fp:#?}");
        assert!(
            fn_cases.is_empty(),
            "False negatives: {fn_cases:#?} (tp={tp}, tn={tn})"
        );
        assert_eq!(tp + tn, cases.len());
    }

    #[test]
    fn below_min_tokens_never_compresses() {
        let tiny = vec![
            make_entry("u1", "user", "Fix OAuth token expiry"),
            make_entry("a1", "assistant", "Updated expiry to 1 hour."),
        ];
        let dec = evaluate_topic_shift(
            &tiny,
            "Write a Python script to parse monthly sales CSV files and plot a histogram",
            None,
            None,
            &AutoCompressConfig::default(),
        );
        assert!(!dec.should_compress);
        assert_eq!(dec.reason, "below_min_tokens");
    }

    #[test]
    fn run_auto_compress_folds_prior_with_keep_zero() {
        let session = make_prior_session(
            "Fix the OAuth2 refresh token expiry bug in src/auth/oauth.ts",
            "src/auth/oauth.ts",
            "export async function refreshOAuthToken(userId: string) { /* redis session store */ }\n",
        );
        let input = AutoCompressInput {
            entries: session,
            new_prompt: "Write a Python script to parse monthly sales CSV files and plot a Matplotlib histogram".into(),
            tokens_before: None,
            previous_summary: None,
            policy: None,
            vision: None,
            model_vision: None,
            summary_max_bytes: Some(4096),
            dry_run: false,
            auto_compress: AutoCompressConfig::default(),
        };
        let res = run_auto_compress(&input).expect("auto compress succeeds");
        assert!(res.should_compress);
        let compacted = res.compacted.expect("compacted result present");
        assert!(
            compacted.first_kept_entry_id.is_empty(),
            "keep:0 folds all prior turns"
        );
        assert!(compacted.stats.savings_pct >= 25.0);
        assert!(compacted.summary.contains("src/auth/oauth.ts"));
    }

    #[test]
    fn no_recompress_immediately_after_compaction() {
        let compacted_session = vec![json!({
            "type": "compaction",
            "id": "c1",
            "firstKeptEntryId": "",
            "summary": "[Session Goal]\n- Fix OAuth2 refresh token expiry in src/auth/oauth.ts"
        })];
        let dec = evaluate_topic_shift(
            &compacted_session,
            "Write a PostgreSQL query to deduplicate customer email addresses",
            None,
            Some(5000),
            &AutoCompressConfig::default(),
        );
        assert!(!dec.should_compress);
        assert_eq!(dec.reason, "insufficient_history");
    }
}
