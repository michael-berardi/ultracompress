// UltraCompress 0.10.12: local, deterministic VCC compaction and raw history search.
// Only compact() applies compaction boundaries. Recall always uses the originals.
fn fail(reason: &str) {
    eprintln!("ultracompress: {}", reason);
    std::process::exit(2);
}

fn smaller(a: usize, b: usize) -> usize
    ensures { result <= a && result <= b }
{
    if a < b { a } else { b }
}

fn excess(n: usize, limit: usize) -> usize
    ensures { result <= n }
{
    if n > limit { n - limit } else { 0 }
}

fn decimal(s: &str) -> usize {
    if s.len() == 0 { fail("expected a number"); }
    let bytes = s.as_bytes();
    let mut n: usize = 0;
    for i in 0..s.len() {
        if bytes[i] < 48 || bytes[i] > 57 || n > 100000000 { fail("invalid number"); }
        n = n * 10 + (bytes[i] as usize) - 48;
    }
    n
}

// JSON strings may contain any C0 control, including escaped NUL.
fn quote(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = String::new();
    let mut from: usize = 0;
    let digits = "0123456789abcdef";
    out.push_str("\"");
    for i in 0..s.len() {
        let b: usize = bytes[i] as usize;
        if b == 34 || b == 92 || b < 32 {
            out.push_str(s.slice(from,i));
            if b == 10 { out.push_str("\\n"); }
            else if b == 13 { out.push_str("\\r"); }
            else if b == 9 { out.push_str("\\t"); }
            else if b < 32 {
                out.push_str("\\u00");
                out.push_str(digits.slice(b/16,b/16+1));
                out.push_str(digits.slice(b%16,b%16+1));
            } else {
                out.push_str("\\");
                out.push_str(s.slice(i,i+1));
            }
            from = i + 1;
        }
    }
    out.push_str(s.slice(from,s.len()));
    out.push_str("\"");
    out
}

fn boundary(s: &str, pos: usize) -> usize {
    let mut i = smaller(pos,s.len());
    let b = s.as_bytes();
    while i > 0 && i < s.len() && b[i] >= 128 && b[i] < 192 { i -= 1; }
    i
}
fn clip(s: &str, max: usize) -> String { s.slice(0,boundary(s,max)).to_string() }
fn string(v: &Json, key: &str) -> String {
    if v.get(key).is_str() { return v.get(key).as_str().to_string(); }
    String::new()
}
fn either(v: &Json, a: &str, b: &str) -> String {
    if v.get(a).is_str() { return string(v,a); }
    string(v,b)
}
fn classify(s: &str) -> String {
    let t = s.trim_ascii();
    if t.len() == 0 { return "empty".to_string(); }
    if (t.starts_with("{") || t.starts_with("[")) && std::json::parse(t.as_str()).is_ok() { return "json".to_string(); }
    "text".to_string()
}
fn role_name(s: &str) -> String {
    if s == "toolResult" || s == "tool_result" || s == "tool" { return "toolResult".to_string(); }
    if s == "assistant" || s == "user" || s == "system" || s == "custom" { return s.to_string(); }
    "other".to_string()
}
fn tool_kind(name: &str) -> String {
    let key = format!("|{}|",name.trim_ascii().to_ascii_lowercase());
    if "|edit|multiedit|multi_edit|notebookedit|patch|apply_patch|str_replace|str_replace_editor|str_replace_based_edit_tool|edit_file|replace|".contains(key.as_str()) { return "Modified".to_string(); }
    if "|write|write_file|create_file|create|".contains(key.as_str()) { return "Created".to_string(); }
    if "|read|read_file|view|view_file|cat|readfile|read_file_content|".contains(key.as_str()) { return "Read".to_string(); }
    if "|bash|shell|terminal|execute|exec|run_command|run_terminal_cmd|execute_command|powershell|".contains(key.as_str()) { return "Shell".to_string(); }
    String::new()
}

fn number(v: &Json) -> f64 {
    if v.is_int() {
        let digits = std::json::stringify(v);
        if digits.starts_with("-") { return 0.0-(decimal(digits.slice(1,digits.len())) as f64); }
        return decimal(digits.as_str()) as f64;
    }
    if !v.is_float() { fail("expected a number"); }
    v.as_f64()
}
fn real(s: &str) -> f64 {
    let parsed = std::json::parse(s);
    if parsed.is_err() { fail("bad number"); }
    let v: Json = parsed.unwrap();
    number(&v)
}
fn setting(v: &Json, name: &str, default_value: usize) -> usize {
    let item: Json = v.get(name);
    if item.is_null() { return default_value; }
    if !item.is_int() { fail(name); }
    decimal(std::json::stringify(&item).as_str())
}
fn float_setting(v: &Json, name: &str, default_value: f64) -> f64 {
    let item: Json = v.get(name);
    if item.is_null() { return default_value; }
    number(&item)
}
fn boolean(v: &Json, name: &str, default_value: bool) -> bool {
    let item: Json = v.get(name);
    if item.is_null() { return default_value; }
    let val = std::json::stringify(&item);
    if val != "true" && val != "false" { fail(name); }
    val == "true"
}
fn optional_string(v: &Json, name: &str) -> String {
    if !v.get(name).is_null() && !v.get(name).is_str() { fail(name); }
    string(v,name)
}
struct Options {
    keep_default: bool, vision: String, model_vision: bool, snap_min: usize, image_cost: usize,
    cols: usize, rows: usize, label: String, cpt: f64, prompt: String, has_prompt: bool,
    dry: bool, enabled: bool, min_tokens: usize, min_turns: usize, min_words: usize,
    threshold: f64, min_savings: f64, containment: f64,
    command: String, session: String, policy: String, keep: usize, explicit: bool,
    smart: bool, budget: usize, query: String, regex: bool, exact: bool, raw: bool,
    scope: String, leaf: String, role: String, tool: String, after: String, before: String,
    page: usize, per: usize, snippet: usize, max_output: usize, json: bool, format: String
}
fn options(args: &Vec<String>) -> Options {
    let mut o = Options {
        keep_default: false, vision: String::new(), model_vision: false, snap_min: 2000000000, image_cost: 2000000000,
        cols: 160, rows: 100, label: "text".to_string(), cpt: 3.8, prompt: String::new(), has_prompt: false,
        dry: false, enabled: true, min_tokens: 2000000000, min_turns: 1, min_words: 3,
        threshold: -1.0, min_savings: -1.0, containment: 0.20,
        command: String::new(), session: String::new(), policy: String::new(), keep: 1,
        explicit: false, smart: true, budget: 0, query: String::new(), regex: false,
        exact: false, raw: false, scope: "lineage".to_string(), leaf: String::new(),
        role: String::new(), tool: String::new(), after: String::new(), before: String::new(),
        page: 1, per: 5, snippet: 1000, max_output: 12000, json: false, format: "auto".to_string()
    };
    let mut i: usize = 1;
    while i < args.len() {
        let flag = args[i].as_str();
        i += 1;
        if flag == "--json" { o.json = true; }
        else if o.command.len() == 0 { o.command = flag.to_string(); }
        else if flag == "--dry-run" { o.dry = true; }
        else if flag == "--regex" { o.regex = true; }
        else if flag == "--exact" { o.exact = true; }
        else if flag == "--raw" { o.raw = true; }
        else if flag == "--no-smart-keep" { o.smart = false; }
        else if flag == "--keep-default" { o.explicit = false; o.keep_default = true; o.keep = 1; }
        else if !flag.starts_with("-") && o.session.len() == 0 { o.session = flag.to_string(); }
        else {
            if i >= args.len() { fail("missing option value"); }
            let v = args[i].as_str();
            i += 1;
            if flag == "--session" { o.session = v.to_string(); }
            else if flag == "--policy" { o.policy = v.to_ascii_lowercase(); }
            else if flag == "--vision" { o.vision = v.to_ascii_lowercase(); }
            else if flag == "--snap-min-chars" { o.snap_min = decimal(v); }
            else if flag == "--image-tokens-per-frame" { o.image_cost = decimal(v); }
            else if flag == "--cols" { o.cols = decimal(v); }
            else if flag == "--rows" { o.rows = decimal(v); }
            else if flag == "--label" { o.label = v.to_string(); }
            else if flag == "--prompt" { o.prompt = v.to_string(); o.has_prompt = true; }
            else if flag == "--min-prior-tokens" { o.min_tokens = decimal(v); }
            else if flag == "--threshold" { o.threshold = real(v); }
            else if flag == "--min-savings-pct" { o.min_savings = real(v); }
            else if flag == "--keep" || flag == "--keep-user-turns" { o.keep = decimal(v); o.explicit = true; }
            else if flag == "--summary-max-bytes" { o.budget = decimal(v); if o.budget < 1024 { o.budget = 1024; } }
            else if flag == "--query" { o.query = v.to_string(); }
            else if flag == "--scope" { o.scope = v.to_string(); }
            else if flag == "--leaf" { o.leaf = v.to_string(); }
            else if flag == "--role" { o.role = v.to_string(); }
            else if flag == "--tool-name" { o.tool = v.to_string(); }
            else if flag == "--after-entry" { o.after = v.to_string(); }
            else if flag == "--before-entry" { o.before = v.to_string(); }
            else if flag == "--format" { o.format = v.to_ascii_lowercase(); }
            else if flag == "--page" { o.page = decimal(v); }
            else if flag == "--per-page" || flag == "--limit" { o.per = decimal(v); }
            else if flag == "--snippet-bytes" { o.snippet = decimal(v); }
            else if flag == "--max-output-bytes" { o.max_output = decimal(v); }
            else { fail("unknown option"); }
        }
    }
    o
}

struct Call { name: String, id: String, args: String, path: String, command: String }
struct ToolBlock { index: usize, text: String }
struct Entry {
    id: String, parent: String, role: String, timestamp: String, tool: String, call_id: String,
    text: String, flat: String, chars: usize, images: usize, error: bool, calls: Vec<Call>,
    raw: String, compaction: bool, first: String, blocks: Vec<ToolBlock>
}
struct Session {
    id: String, cwd: String, rows: Vec<Entry>, warnings: usize, previous: String, measured: usize
}
fn content_text(v: &Json) -> String {
    if v.is_str() { return v.as_str().to_string(); }
    let mut parts: Vec<String> = Vec::new();
    if v.is_array() {
        for i in 0..v.len() {
            let item: Json = v.at(i);
            if item.get("text").is_str() { parts.push(string(&item,"text")); }
        }
    }
    parts.join("\n")
}
fn parse_call(b: &Json) -> Call {
    let mut a: Json = b.get("arguments");
    if a.is_null() { a = b.get("input"); }
    let mut path = either(&a,"path","file_path");
    if path.len() == 0 { path = string(&a,"filePath"); }
    Call { name: string(b,"name"), id: string(b,"id"), args: std::json::stringify(&a), path: path, command: either(&a,"command","cmd") }
}
fn parse_entry(v: &Json, fallback: usize) -> Entry {
    let kind = string(v,"type");
    let mut id = either(v,"id","uuid");
    if id.len() == 0 { id = format!("entry-{}",fallback); }
    let mut m: Json = v.get("message");
    if !m.is_object() { m = v.clone(); }
    let mut role = string(&m,"role");
    if role.len() == 0 && (kind == "user" || kind == "assistant") { role = kind.clone(); }
    if role.len() > 0 { role = role_name(role.as_str()); }
    let ts: Json = v.get("timestamp");
    let mut stamp = "null".to_string();
    if ts.is_int() { stamp = std::json::stringify(&ts); }
    let mts: Json = m.get("timestamp");
    if mts.is_int() { stamp = std::json::stringify(&mts); }
    let err: Json = m.get("isError");
    let mut e = Entry {
        id: id, parent: either(v,"parentId","parentUuid"), role: role, timestamp: stamp,
        tool: either(&m,"toolName","tool_name"), call_id: either(&m,"toolCallId","tool_call_id"),
        text: String::new(), flat: String::new(), chars: 0, images: 0,
        error: std::json::stringify(&err) == "true", calls: Vec::new(), raw: String::new(),
        compaction: kind == "compaction", first: string(v,"firstKeptEntryId"), blocks: Vec::new()
    };
    if e.compaction { e.text = string(v,"summary"); return e; }
    let content: Json = m.get("content");
    let mut flat: Vec<String> = Vec::new();
    let mut plain: Vec<String> = Vec::new();
    if content.is_str() {
        plain.push(content.as_str().to_string());
        flat.push(content.as_str().to_string());
        e.chars = content.as_str().len();
    }
    if content.is_array() {
        for i in 0..content.len() {
            let b: Json = content.at(i);
            let ty = string(&b,"type");
            if ty == "toolCall" || ty == "tool_call" || ty == "tool_use" || ty == "toolUse" {
                let c = parse_call(&b);
                e.chars += c.args.len();
                flat.push(format!("[call {}] {}",c.name,c.args));
                e.calls.push(c);
            } else if ty == "image" || ty == "image_url" { e.images += 1200; }
            else if ty == "thinking" {
                let thinking = string(&b,"thinking");
                let text = string(&b,"text");
                e.chars += thinking.len() + text.len();
                flat.push(format!("{}{}",thinking,text));
            } else {
                let mut text = string(&b,"text");
                if ty == "tool_result" || ty == "toolResult" {
                    let result: Json = b.get("content");
                    if !result.is_null() { text = content_text(&result); }
                    e.blocks.push(ToolBlock { index: i, text: text.clone() });
                    e.role = "toolResult".to_string();
                    e.call_id = either(&b,"tool_use_id","toolCallId");
                    e.tool = either(&b,"toolName","tool_name");
                    let is_error: Json = b.get("is_error");
                    e.error = std::json::stringify(&is_error) == "true";
                }
                e.chars += text.len();
                plain.push(text.clone());
                flat.push(text);
            }
        }
    }
    e.text = plain.join("\n");
    e.flat = flat.join("\n");
    if e.role == "toolResult" { e.chars = e.text.len(); }
    e
}
fn add_row(s: &mut Session, v: &Json, o: &Options) {
    if !v.is_object() { s.warnings += 1; return; }
    let kind = string(v,"type");
    if o.command == "recall" {
        let pi = kind == "session" || (kind == "message" && v.get("id").is_str());
        let claude = v.get("uuid").is_str();
        if o.format == "pi" && claude && !pi { fail("duplicate or missing Pi entry id"); }
        if o.format == "claude" && pi && !claude { fail("expected Claude Code transcript"); }
        // Snapshots and queue metadata are not graph nodes and cannot be the active leaf.
        if !pi && !claude && !v.get("id").is_str() && !v.get("role").is_str() && !v.get("message").is_object() && kind != "compaction" { return; }
    }
    if kind == "session" {
        s.id = string(v,"id"); s.cwd = string(v,"cwd"); return;
    }
    if s.id.len() == 0 { s.id = string(v,"sessionId"); }
    if s.cwd.len() == 0 { s.cwd = string(v,"cwd"); }
    let mut row = parse_entry(v,s.rows.len());
    if o.format == "claude" || (o.format == "auto" && v.get("uuid").is_str()) {
        if v.get("uuid").is_str() { row.id = string(v,"uuid"); row.parent = string(v,"parentUuid"); }
    }
    if o.raw { row.raw = std::json::stringify(v); }
    s.rows.push(row);
}
// Explicit command-line choices override the adapter envelope, including --keep-default.
fn settings(o: &mut Options, s: &mut Session, v: &Json) {
    if !o.keep_default && !o.explicit && !v.get("keepUserTurns").is_null() {
        o.keep = setting(v,"keepUserTurns",1); o.explicit = true;
    }
    if o.budget == 0 && !v.get("summaryMaxBytes").is_null() {
        o.budget = setting(v,"summaryMaxBytes",0);
        if o.budget < 1024 { o.budget = 1024; }
    }
    s.measured = setting(v,"tokensBefore",0);
    s.previous = optional_string(v,"previousSummary");
    if o.smart { o.smart = boolean(v,"smartKeepTail",true); }
    if o.policy.len() == 0 { o.policy = optional_string(v,"policy"); }
    if o.vision.len() == 0 { o.vision = optional_string(v,"vision"); }
    o.model_vision = boolean(v,"modelVision",false);
    if o.snap_min == 2000000000 { o.snap_min = setting(v,"snapMinChars",6000); }
    if o.image_cost == 2000000000 { o.image_cost = setting(v,"imageTokensPerFrame",2000000000); }
    if o.command == "transform" { o.cpt = float_setting(v,"charsPerToken",3.8); }
    if o.command != "auto-compress" && o.command != "topic-shift" { return; }
    if !o.has_prompt {
        o.has_prompt = v.get("newPrompt").is_str() || v.get("prompt").is_str();
        o.prompt = either(v,"newPrompt","prompt");
    }
    o.dry = o.dry || boolean(v,"dryRun",false);
    let cfg: Json = v.get("autoCompress");
    if !cfg.is_null() && !cfg.is_object() { fail("bad autoCompress"); }
    o.enabled = boolean(&cfg,"enabled",true);
    if o.min_tokens == 2000000000 { o.min_tokens = setting(&cfg,"minPriorTokens",1500); }
    o.min_turns = setting(&cfg,"minPriorTurns",1);
    o.min_words = setting(&cfg,"minNewPromptTokens",3);
    if o.threshold < 0.0 { o.threshold = float_setting(&cfg,"threshold",0.65); }
    if o.min_savings < 0.0 { o.min_savings = float_setting(&cfg,"minSavingsPct",25.0); }
    o.containment = float_setting(&cfg,"maxWeightedContainment",0.20);
}
fn load(text: &str, o: &mut Options, s: &mut Session) {
    let stdin = o.session.len() == 0 || o.session == "-";
    if stdin || text.trim_ascii().starts_with("[") {
        let result = std::json::parse(text);
        if result.is_ok() {
            let v: Json = result.unwrap();
            let mut entries: Json = v.get("entries");
            if v.is_array() { entries = v.clone(); }
            else if o.command == "transform" && !v.get("messages").is_null() { entries = v.get("messages"); }
            if entries.is_array() {
                settings(&mut *o,&mut *s,&v);
                for i in 0..entries.len() {
                    let row: Json = entries.at(i);
                    add_row(&mut *s,&row,&*o);
                }
                return;
            }
            if !v.get("entries").is_null() || !v.get("messages").is_null() { fail("entries or messages must be an array"); }
            if !v.is_object() || (v.get("type").is_null() && v.get("role").is_null()) { fail("expected entries or a message array"); }
        } else if stdin && !text.trim_ascii().contains("\n") { fail("bad stdin JSON"); }
    }
    let empty: Json = std::json::parse("{}").unwrap();
    settings(&mut *o,&mut *s,&empty);
    let lines: Vec<String> = text.split("\n");
    for i in 0..lines.len() {
        let line = lines[i].trim_ascii();
        if line.len() == 0 { continue; }
        match std::json::parse(line.as_str()) {
            Ok(v) => { let row: Json = v; add_row(&mut *s,&row,&*o); },
            Err(reason) => { s.warnings += 1; }
        }
    }
}

// Resolve a branch in append order. Flat, parentless message arrays are linear.
fn lineage(s: &Session, o: &Options) -> Vec<usize> {
    let mut ix: Map<String,usize> = Map::new();
    let mut order: Vec<usize> = Vec::new();
    let n = s.rows.len();
    let mut tree = false;
    for i in 0..n {
        let r = &s.rows[i];
        if r.parent.len() > 0 { tree = true; }
        if ix.get(r.id.as_str()).is_some() { fail("duplicate entry id"); }
        ix.insert(r.id.clone(),i);
        if o.scope == "all" { order.push(i); }
    }
    if o.scope == "all" {
        if o.leaf.len() > 0 { fail("explicit leaf incompatible with scope all"); }
        return order;
    }
    if o.scope != "lineage" { fail("bad --scope"); }
    if n == 0 { return order; }
    let mut pos = n - 1;
    if o.leaf.len() > 0 { pos = ix.get(o.leaf.as_str()).unwrap_or(n); if pos == n { fail("leaf not found"); } }
    let mut rev: Vec<usize> = Vec::new();
    while pos < n {
        rev.push(pos);
        let row = &s.rows[pos];
        if row.parent.len() == 0 {
            if pos == 0 || (tree && o.command == "recall") { break; }
            pos -= 1;
        } else {
            let next = ix.get(row.parent.as_str()).unwrap_or(n);
            if next >= pos {
                if o.command == "recall" { fail("missing or invalid parent"); }
                if pos == 0 { break; }
                pos -= 1;
            } else { pos = next; }
        }
    }
    for i in 0..rev.len() { order.push(rev[rev.len()-i-1]); }
    order
}
fn stats(s: &Session, order: &Vec<usize>) -> String {
    let mut total: usize = 0;
    let mut count: usize = 0;
    let mut json: usize = 0;
    let mut groups: Vec<String> = Vec::new();
    let roles: Vec<String> = "assistant custom other system toolResult user".split(" ");
    for role in roles {
        let mut chars: usize = 0;
        let mut messages: usize = 0;
        for i in 0..order.len() {
            let r = &s.rows[order[i]];
            if r.role == role {
                messages += 1;
                chars += r.chars;
                if role == "toolResult" && classify(r.text.as_str()) == "json" { json += 1; }
            }
        }
        if messages > 0 {
            total += chars;
            count += messages;
            groups.push(format!("{{\"role\":\"{}\",\"messages\":{},\"chars\":{}}}",role,messages,chars));
        }
    }
    format!("{{\"session\":{},\"cwd\":{},\"entries\":{},\"messages\":{},\"totalChars\":{},\"estTokens\":{},\"jsonToolResults\":{},\"byRole\":[{}]}}",quote(s.id.as_str()),quote(s.cwd.as_str()),s.rows.len(),count,total,(total as f64)/3.8,json,groups.join(","))
}
fn main() {
    let args: Vec<String> = std::env::args();
    let mut o = options(&args);
    if o.command == "version" || o.command == "--version" || o.command == "-V" {
        if o.json { println!("{{\"name\":\"ultracompress\",\"version\":\"0.10.12\"}}"); }
        else { println!("ultracompress 0.10.12"); }
        return;
    }
    if !"|stats|compact|plan|recall|auto-compress|topic-shift|transform|frames|".contains(format!("|{}|",o.command).as_str()) {
        fail("usage: ultracompress <compact|plan|recall|stats|auto-compress|topic-shift|transform|frames|version> [--session FILE] [options]");
    }
    let mut text = String::new();
    if o.session.len() == 0 || o.session == "-" {
        text = std::io::read_stdin();
    } else {
        if o.command == "frames" { fail("frames reads text on stdin"); }
        let input = std::fs::read_to_string(o.session.as_str());
        if input.is_err() { fail("cannot load session"); }
        text = input.unwrap();
    }
    if o.command == "frames" { println!("{}",frames(text.as_str(),&o)); return; }
    let mut s = Session { id: String::new(), cwd: String::new(), rows: Vec::new(), warnings: 0, previous: String::new(), measured: 0 };
    load(text.as_str(),&mut o,&mut s);
    if o.policy == "vcc-only" { o.policy = "vcc".to_string(); }
    if o.policy == "snapcompact" || o.policy == "snap-compact" { o.policy = "snap".to_string(); }
    if o.policy.len() == 0 { o.policy = "auto".to_string(); }
    if o.vision.len() == 0 { o.vision = "auto".to_string(); }
    if o.policy != "auto" && o.policy != "snap" && o.policy != "vcc" { fail("bad --policy"); }
    if o.vision != "auto" && o.vision != "on" && o.vision != "off" { fail("bad --vision"); }
    if s.warnings > 0 && (o.session.len() == 0 || o.session == "-") && o.command != "recall" && o.command != "stats" { fail("bad stdin JSON"); }
    if s.warnings > 0 { eprintln!("ultracompress: skipped {} malformed transcript lines",s.warnings); }
    if o.command == "transform" { println!("{}",transform(&s,&o)); return; }
    if o.command == "recall" && s.id.len() == 0 && o.session.len() > 0 && o.session != "-" {
        let parts: Vec<String> = o.session.split("/");
        let base = parts[parts.len()-1].as_str();
        s.id = base.slice(0,base.find(".jsonl").unwrap_or(base.len())).to_string();
    }
    let order = lineage(&s,&o);
    if o.command == "stats" { println!("{}",stats(&s,&order)); }
    else if o.command == "recall" { println!("{}",recall(&s,&order,&o)); }
    else if o.command == "auto-compress" || o.command == "topic-shift" { println!("{}",automatic(&s,&order,&mut o)); }
    else { println!("{}",compact(&s,&order,&o)); }
}

// Search only original message evidence, never the compacted representation.
// --raw includes the entire original entry (including edit arguments) as JSON.
fn snippet(text: &str, pos: usize, budget: usize) -> String {
    if budget < 8 { return String::new(); }
    let start = boundary(text,excess(pos,budget/4));
    let mut prefix = String::new();
    if start > 0 { prefix = "…".to_string(); }
    let tail = text.slice(start,text.len());
    if tail.len()+prefix.len() <= budget { return format!("{}{}",prefix,tail); }
    format!("{}{}…",prefix,clip(tail.as_str(),budget-prefix.len()-3))
}
// Natural logarithm from the platform math library. BM25 only calls it for ratios >= 1.
#[axiom]
extern "C" fn log(x: f64) -> f64;

struct Match {
    index: usize, text: String, offset: usize, terms: String, score: f64,
    counts: Vec<usize>, first: Vec<usize>
}
// Stable merge sort of indices keeps ties in append order without copying evidence.
fn rank(matches: &Vec<Match>) -> Vec<usize> {
    let mut ids: Vec<usize> = Vec::new();
    let mut tmp: Vec<usize> = Vec::new();
    let n = matches.len();
    for i in 0..n { ids.push(i); tmp.push(0); }
    let mut width: usize = 1;
    while width < n {
        let mut start: usize = 0;
        while start < n {
            let mid = smaller(start+width,n);
            let end = smaller(mid+width,n);
            let mut a = start;
            let mut b = mid;
            for k in start..end {
                if b == end || (a < mid && matches[ids[a]].score >= matches[ids[b]].score) {
                    tmp[k] = ids[a]; a += 1;
                } else { tmp[k] = ids[b]; b += 1; }
            }
            start = end;
        }
        for k in 0..n { ids[k] = tmp[k]; }
        width *= 2;
    }
    ids
}
fn count_term(text: &str, term: &str, start: usize) -> usize {
    if term.len() == 0 || start >= text.len() { return 0; }
    let bytes = text.as_bytes();
    let pattern = term.as_bytes();
    let mut i = start;
    let mut count: usize = 0;
    while i+term.len() <= text.len() {
        let mut j: usize = 0;
        while j < term.len() && bytes[i+j] == pattern[j] { j += 1; }
        if j == term.len() { count += 1; i += j; }
        else { i += 1; }
    }
    count
}
fn bm25(matches: &mut Vec<Match>, index: usize, queries: &Vec<String>, df: &Vec<usize>, searched: usize, mean: f64) {
    let m = &mut matches[index];
    let norm = 0.25+0.75*(m.text.len() as f64)/mean;
    let mut found: Vec<String> = Vec::new();
    let mut rare = searched+1;
    let mut repeats: usize = 0;
    let mut score = 0.0;
    for j in 0..queries.len() {
        let n = m.counts[j];
        if n == 0 { continue; }
        if df[j] < rare || (df[j] == rare && (n < repeats || (n == repeats && m.first[j] < m.offset))) {
            rare = df[j]; repeats = n; m.offset = m.first[j];
        }
        let mut idf: f64 = unsafe { log((searched as f64)/(df[j] as f64)) };
        if idf < 0.5 { idf = 0.5; }
        score += idf * (n as f64) * 2.2 / ((n as f64) + 1.2*norm);
        found.push(quote(queries[j].as_str()));
    }
    let coverage = (found.len() as f64)/(queries.len() as f64);
    m.score = score*coverage*coverage;
    m.terms = found.join(",");
}
fn recall(s: &Session, order: &Vec<usize>, o: &Options) -> String {
    let bytes = o.query.as_bytes();
    let mut chars: usize = 0;
    for i in 0..o.query.len() { if bytes[i] < 128 || bytes[i] >= 192 { chars += 1; } }
    if o.query.trim_ascii().len() == 0 || chars > 512 { fail("query must be 1..512 characters"); }
    if o.regex && o.exact { fail("--regex and --exact cannot be combined"); }
    if o.per < 1 || o.per > 20 || o.page < 1 || o.page > 1000000 { fail("invalid page or per-page"); }
    if o.snippet < 128 || o.snippet > 4000 || o.max_output < 1024 || o.max_output > 32000 { fail("invalid output budget"); }
    if o.format != "auto" && o.format != "pi" && o.format != "claude" { fail("bad --format"); }
    let mut leaf = "null".to_string();
    if o.scope != "all" && order.len() > 0 { leaf = quote(s.rows[order[order.len()-1]].id.as_str()); }
    let mut lo: usize = 0;
    let mut hi = order.len();
    for i in 0..order.len() {
        let row = &s.rows[order[i]];
        if row.id == o.after { lo = i+1; }
        if row.id == o.before { hi = i; }
    }
    if (lo == 0 && o.after.len() > 0) || (hi == order.len() && o.before.len() > 0) || lo > hi { fail("invalid entry range"); }
    if o.role.len() > 0 && o.role != "user" && o.role != "assistant" && o.role != "toolResult" { fail("invalid role"); }
    let mut searched: usize = 0;
    let mut length: usize = 0;
    let mut matches: Vec<Match> = Vec::new();
    let mut queries: Vec<String> = Vec::new();
    let mut df: Vec<usize> = Vec::new();
    let mut tools: Map<String,String> = Map::new();
    if !o.regex && !o.exact {
        let parts: Vec<String> = std::regex::replace_all("\\s+",o.query.to_ascii_lowercase().as_str()," ").split(" ");
        for part in parts { if part.len() > 0 { queries.push(part); df.push(0); } }
        if queries.len() == 0 { fail("empty query"); }
    }
    for i in 0..hi {
        let r = &s.rows[order[i]];
        for j in 0..r.calls.len() {
            let call = &r.calls[j];
            if call.id.len() > 0 { tools.insert(call.id.clone(),call.name.clone()); }
        }
        if i < lo || r.role.len() == 0 || (o.role.len() > 0 && o.role != r.role) { continue; }
        let mut tool = r.tool.clone();
        if tool.len() == 0 && r.call_id.len() > 0 { tool = tools.get(r.call_id.as_str()).unwrap_or(String::new()); }
        if o.tool.len() > 0 && (r.role != "toolResult" || o.tool != tool) { continue; }
        let mut text = r.flat.clone();
        if tool.len() > 0 { text = format!("[{}] {}",tool,text); }
        if text.len() == 0 { continue; }
        searched += 1;
        length += text.len();
        let mut counts: Vec<usize> = Vec::new();
        let mut first: Vec<usize> = Vec::new();
        let mut pos = text.len()+1;
        let mut term = o.query.clone();
        if o.regex {
            if std::regex::is_match(o.query.as_str(),text.as_str()) {
                // The stdlib exposes replacement, not offsets. Use a marker absent from the source.
                let mut marker = "__uc_match__".to_string();
                while text.contains(marker.as_str()) { marker.push_str("_"); }
                let marked = std::regex::replace_all(o.query.as_str(),text.as_str(),marker.as_str());
                pos = marked.find(marker.as_str()).unwrap_or(0);
                if pos+marker.len() <= marked.len() && pos <= text.len() {
                let suffix = marked.slice(pos+marker.len(),marked.len());
                let next = suffix.find(marker.as_str()).unwrap_or(suffix.len());
                let tail = text.slice(pos,text.len());
                let mut end = tail.len();
                if next > 0 { end = tail.find(suffix.slice(0,next)).unwrap_or(end); }
                    term = clip(tail.as_str(),smaller(end,60));
                }
            }
        } else if o.exact { pos = text.find(o.query.as_str()).unwrap_or(pos); }
        else {
            let folded = text.to_ascii_lowercase();
            for j in 0..queries.len() {
                let offset = folded.find(queries[j].as_str()).unwrap_or(folded.len());
                let count = count_term(folded.as_str(),queries[j].as_str(),offset);
                first.push(offset); counts.push(count);
                if count > 0 { df[j] += 1; pos = smaller(offset,text.len()); }
            }
        }
        if pos > text.len() { continue; }
        matches.push(Match { index: order[i], text: text, offset: pos, terms: quote(term.as_str()), score: 1.0, counts: counts, first: first });
    }
    let total = matches.len();
    if queries.len() > 0 && total > 0 {
        let avg = (length as f64)/(searched as f64);
        for i in 0..total { bm25(&mut matches,i,&queries,&df,searched,avg); }
    }
    let ranked = rank(&matches);
    let mut pages = (total+o.per-1)/o.per;
    if pages == 0 { pages = 1; }
    if o.page > pages { fail("page exceeds available result pages"); }
    let mut budget = o.snippet;
    while true {
        let mut hits: Vec<String> = Vec::new();
        let start = (o.page-1)*o.per;
        let end = smaller(start+o.per,total);
        for i in start..end {
            let hit = &matches[ranked[i]];
            let row = &s.rows[hit.index];
            let sample = snippet(hit.text.as_str(),hit.offset,budget);
            let mut raw = String::new();
            if o.raw { raw = format!(",\"raw\":{}",row.raw); }
            hits.push(format!("{{\"entry_id\":{},\"role\":{},\"score\":{},\"snippet\":{},\"timestamp\":{},\"matched_terms\":[{}]{}}}",quote(row.id.as_str()),quote(row.role.as_str()),hit.score,quote(sample.as_str()),row.timestamp,hit.terms,raw));
        }
        let out = format!("{{\"query\":{},\"hits\":[{}],\"total\":{},\"page\":{},\"page_count\":{},\"searched_messages\":{},\"session_id\":{},\"scope\":{},\"leaf_id\":{},\"warnings\":{}}}",quote(o.query.as_str()),hits.join(","),total,o.page,pages,searched,quote(s.id.as_str()),quote(o.scope.as_str()),leaf,s.warnings);
        if o.raw || out.len() <= o.max_output { return out; }
        if budget == 0 { fail("max_output_bytes too small for result metadata"); }
        budget = budget*3/4;
    }
    String::new()
}

// Sticky VCC sections retain newest unique items, unlike the rolling transcript.
struct Brief {
    goal: Vec<String>, files: Vec<String>, commits: Vec<String>, facts: Vec<String>,
    pending: Vec<String>, prefs: Vec<String>, lines: Vec<String>
}
fn touch(items: &mut Vec<String>, value: &str, cap: usize) {
    if value.len() == 0 { return; }
    let mut start = items.len();
    for i in 0..items.len() { if items[i] == value { start = i; } }
    if start == items.len() && items.len() < cap { items.push(value.to_string()); return; }
    if start == items.len() { start = 0; }
    for i in start+1..items.len() { items[i-1] = items[i].clone(); }
    items[items.len()-1] = value.to_string();
}
fn merge_previous(b: &mut Brief, prev: &str) {
    let mut title = String::new();
    let lines: Vec<String> = prev.split("\n");
    for line in lines {
        if line.starts_with("[") && line.ends_with("]") { title = line.clone(); }
        if !line.starts_with("- ") { continue; }
        let t = line.slice(2,line.len());
        if title == "[Session Goal]" { touch(&mut b.goal,t.as_str(),4); }
        if title == "[Files And Changes]" { touch(&mut b.files,t.as_str(),48); }
        if title == "[Commits]" { touch(&mut b.commits,t.as_str(),8); }
        if title == "[Key Facts]" { touch(&mut b.facts,t.as_str(),10); }
        if title == "[User Preferences]" { touch(&mut b.prefs,t.as_str(),8); }
    }
}
fn extract(s: &Session, live: &Vec<usize>, cut: usize, prev: &str) -> Brief {
    let mut b = Brief { goal: Vec::new(), files: Vec::new(), commits: Vec::new(), facts: Vec::new(), pending: Vec::new(), prefs: Vec::new(), lines: Vec::new() };
    merge_previous(&mut b,prev);
    let mut seen: Map<String,usize> = Map::new();
    let mut num: usize = 0;
    for i in 0..cut {
        let row = &s.rows[live[i]];
        let text = row.text.trim_ascii();
        if row.role == "user" && text.len() > 0 {
            if b.goal.len() == 0 { b.goal.push(clip(text.as_str(),1400)); }
            let lower = text.to_ascii_lowercase();
            if lower.contains("always ") || lower.contains("never ") || lower.contains("prefer ") || lower.contains("do not ") { touch(&mut b.prefs,clip(text.as_str(),220).as_str(),8); }
        }
        if (row.role == "user" || row.role == "assistant") && text.len() > 0 {
            b.lines.push(format!("[{}] {}",row.role,clip(text.as_str(),220)));
        }
        for j in 0..row.calls.len() {
            let c = &row.calls[j];
            num += 1;
            if c.id.len() > 0 { seen.insert(c.id.clone(),num); }
            let kind = tool_kind(c.name.as_str());
            let mut digest = clip(c.args.as_str(),80);
            if kind == "Shell" {
                digest = quote(clip(c.command.as_str(),160).as_str());
                if c.command.contains("git commit") { touch(&mut b.commits,clip(c.command.as_str(),220).as_str(),8); }
            } else if kind.len() > 0 && c.path.len() > 0 {
                digest = quote(c.path.as_str());
                let mut path = c.path.clone();
                let dev = path.find("/dev/").unwrap_or(0);
                if dev > 0 { path = path.slice(dev+5,path.len()).to_string(); }
                let item = format!("{}: {}",kind,path);
                touch(&mut b.files,item.as_str(),48);
            }
            b.lines.push(format!("* {} {} (#{})",c.name,digest,num));
        }
        if row.role == "toolResult" {
            let end = text.find("\n").unwrap_or(text.len());
            let first = clip(text.slice(0,end).as_str(),160);
            let mut tag = String::new();
            if row.error { tag = "ERROR ".to_string(); touch(&mut b.pending,first.as_str(),8); }
            let mut prefix = String::new();
            if !seen.get(row.call_id.as_str()).is_some() {
                num += 1;
                let mut tool = row.tool.clone();
                if tool.len() == 0 { tool = "tool".to_string(); }
                prefix = format!("* {} result (#{}) ",tool,num);
            }
            if text.len() == 0 { b.lines.push(format!("{}(empty result)",prefix)); }
            else { b.lines.push(format!("{}→ {}{}",prefix,tag,first)); }
            let mut scan = clip(text.as_str(),32768);
            if text.len() > 32768 {
                let start = boundary(text.as_str(),text.len()-16384);
                scan = format!("{}\n{}",clip(text.as_str(),16384),text.slice(start,text.len()));
            }
            let parts: Vec<String> = scan.split("\n");
            let mut hits: usize = 0;
            for line in parts {
                if line.len() > 240 { continue; }
                let lower = line.trim_ascii().to_ascii_lowercase();
                if lower.contains("error:") || lower.contains("error[") || lower.contains("fatal:") || lower.starts_with("warn") || lower.contains("failed") || lower.contains("exit code") {
                    touch(&mut b.facts,line.trim_ascii().as_str(),10); hits += 1;
                    if hits == 4 { break; }
                }
            }
        }
    }
    b
}
fn section(out: &mut String, names: &mut Vec<String>, title: &str, items: &Vec<String>) {
    if items.len() == 0 { return; }
    names.push(quote(title));
    out.push_str(format!("[{}]\n- {}\n\n",title,items.join("\n- ")));
}
fn tokens(chars: usize, ratio: f64) -> usize
    requires { ratio >= 2.0 && ratio <= 8.0 }
    ensures { result <= chars }
{
    ((chars as f64)/ratio) as usize
}
fn live_start(s: &Session, order: &Vec<usize>) -> usize {
    let mut start: usize = 0;
    for i in 0..order.len() {
        let r = &s.rows[order[i]];
        if r.compaction {
            start = i+1;
            for j in 0..i { if s.rows[order[j]].id == r.first { start = j; } }
        }
    }
    start
}
fn previous(s: &Session, order: &Vec<usize>) -> String {
    let mut prev = String::new();
    for i in 0..order.len() {
        let r = &s.rows[order[i]];
        if r.compaction { prev = r.text.clone(); }
    }
    if s.previous.len() > 0 { prev = s.previous.clone(); }
    prev
}
fn compact(s: &Session, order: &Vec<usize>, o: &Options) -> String {
    let policy = o.policy.clone();
    let start = live_start(s,order);
    let prev = previous(s,order);
    let mut live: Vec<usize> = Vec::new();
    let mut users: Vec<usize> = Vec::new();
    let mut chars = prev.len();
    let mut images: usize = 0;
    for i in start..order.len() {
        let r = &s.rows[order[i]];
        if r.role.len() == 0 { continue; }
        if r.role == "user" { users.push(live.len()); }
        live.push(order[i]); chars += r.chars; images += r.images;
    }
    let mut ratio: f64 = 3.8;
    let mut calibrated = false;
    if s.measured > images+200 && chars > 1000 {
        let cpt = (chars as f64)/((s.measured-images) as f64);
        if cpt >= 2.0 && cpt <= 8.0 { ratio = cpt; calibrated = true; }
    }
    let n = live.len();
    let mut costs: Vec<usize> = Vec::new();
    let mut before = tokens(prev.len(),ratio);
    costs.push(0);
    for i in 0..n {
        let row = &s.rows[live[i]];
        let cost = tokens(row.chars,ratio)+row.images;
        before += cost;
        costs.push(costs[i]+cost);
    }
    let mut keep = o.keep;
    let mut cut = n;
    let mut reason = "null".to_string();
    if keep > 0 && users.len() >= 2 {
        if keep > users.len() { fail("nothing to compact: no safe cut point"); }
        if keep < users.len() { cut = users[users.len()-keep]; }
        if !o.explicit && o.smart && costs[n]-costs[cut] <= 5000 {
            while keep+1 < users.len() {
                let next = users[users.len()-keep-1];
                if costs[n]-costs[next] > 25000 { break; }
                keep += 1; cut = next;
            }
        }
    }
    if keep > 0 && (users.len() < 2 || (!o.explicit && costs[n]-costs[cut] > 50000)) {
        if users.len() < 2 && n < 4 { fail("nothing to compact: no safe cut point"); }
        let mut k = n;
        while k > 1 && costs[n]-costs[k] < 25000 { k -= 1; }
        while k < n && s.rows[live[k]].role == "toolResult" { k += 1; }
        if users.len() < 2 {
            if k == n { fail("nothing to compact: no safe cut point"); }
            cut = k;
        } else if k > cut && k < n { cut = k; reason = quote("oversized_tail"); }
    }
    if cut == 0 { fail("nothing to compact: no safe cut point"); }
    let mut first = String::new();
    if cut < n { first = s.rows[live[cut]].id.clone(); }
    let b = extract(s,&live,cut,prev.as_str());
    let mut core = String::new();
    let mut names: Vec<String> = Vec::new();
    section(&mut core,&mut names,"Session Goal",&b.goal);
    section(&mut core,&mut names,"Files And Changes",&b.files);
    section(&mut core,&mut names,"Commits",&b.commits);
    section(&mut core,&mut names,"Key Facts",&b.facts);
    section(&mut core,&mut names,"Outstanding Context",&b.pending);
    section(&mut core,&mut names,"User Preferences",&b.prefs);
    let mut omitted = excess(b.lines.len(),120);
    let mut summary = core.trim_ascii().to_string();
    while omitted < b.lines.len() {
        let mut body = String::new();
        if omitted > 0 { body.push_str(format!("- ({} earlier lines omitted; full history recoverable via ultracompress_recall)\n",omitted)); }
        for j in omitted..b.lines.len() { body.push_str(b.lines[j].as_str()); body.push_str("\n"); }
        let candidate = format!("{}[Transcript]\n{}",core,body.trim_ascii());
        if o.budget == 0 || candidate.len() <= o.budget {
            summary = candidate; names.push(quote("Transcript")); break;
        }
        let mut drop = candidate.len()-o.budget+96;
        while drop > 0 && omitted < b.lines.len() { drop = excess(drop,b.lines[omitted].len()+1); omitted += 1; }
    }
    if o.budget > 0 && summary.len() > o.budget { summary = clip(summary.as_str(),o.budget); }
    let after = tokens(summary.len(),ratio)+costs[n]-costs[cut];
    let mut savings: f64 = 0.0;
    if before > 0 { savings = (1.0-(after as f64)/(before as f64))*100.0; }
    let details = format!("{{\"compactor\":\"ultracompress\",\"version\":\"0.10.12\",\"policy\":\"{}\",\"sections\":[{}],\"sourceMessageCount\":{},\"previousSummaryUsed\":{},\"transcriptLines\":{},\"transcriptOmitted\":{},\"budgetCut\":{},\"imageTokensEst\":{},\"explicitKeep\":{}}}",policy,names.join(","),cut,prev.len()>0,b.lines.len()-omitted,omitted,reason,images,o.explicit);
    let metrics = format!("{{\"tokens_before_est\":{},\"tokens_after_est\":{},\"savings_pct\":{},\"summarized_messages\":{},\"kept_messages\":{},\"keep_user_turns_resolved\":{},\"smart_keep_adjusted\":{},\"snap_blocks\":0,\"snap_frames\":0,\"snap_chars_archived\":0,\"chars_per_token\":{},\"calibrated\":{}}}",before,after,savings,cut,n-cut,keep,keep!=o.keep,ratio,calibrated);
    if o.command == "plan" {
        return format!("{{\"first_kept_entry_id\":{},\"details\":{},\"stats\":{},\"policy\":\"{}\",\"dry_run\":true}}",quote(first.as_str()),details,metrics,policy);
    }
    format!("{{\"summary\":{},\"first_kept_entry_id\":{},\"details\":{},\"stats\":{},\"policy\":\"{}\",\"dry_run\":false}}",quote(summary.as_str()),quote(first.as_str()),details,metrics,policy)
}

#[test]
fn classification() {
    assert_eq!(classify(" [1,2] "),"json");
    assert_eq!(classify("{broken"),"text");
    assert_eq!(classify(" \n"),"empty");
    assert_eq!(tool_kind("Edit"),"Modified");
    assert_eq!(role_name("tool"),"toolResult");
}
#[test]
fn estimates_and_boundaries() {
    assert_eq!(tokens(38,3.8),10);
    assert_eq!(clip("a🙂z",4),"a");
    assert_eq!(quote("a\n\"b"),"\"a\\n\\\"b\"");
}
#[test]
fn edit_recovery() {
    let v: Json = std::json::parse("{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"name\":\"Edit\",\"input\":{\"file_path\":\"src/a\",\"new_string\":\"exact replacement\"}}]}").unwrap();
    let row = parse_entry(&v,0);
    assert!(row.flat.contains("exact replacement"));
    assert_eq!(row.calls[0].path,"src/a");
}

// Topic-shift vocabulary and initiation cues mirror the core detector.
fn is_stopword(word: &str) -> bool {
    "|a|an|the|and|or|but|if|then|else|for|of|to|in|on|at|by|with|from|as|is|are|was|were|be|been|being|am|do|does|did|done|have|has|had|having|will|would|shall|should|can|could|may|might|must|that|this|these|those|it|its|they|them|their|we|us|our|you|your|me|my|mine|he|she|his|her|who|what|which|when|where|why|how|not|no|nor|so|too|very|just|only|also|even|still|now|here|there|all|any|some|each|every|both|few|more|most|other|such|than|into|onto|over|under|about|above|below|between|through|during|before|after|again|out|up|down|off|please|thanks|thank|hey|hi|hello|want|need|like|let|lets|give|tell|sure|really|actually|basically|maybe|probably|quickly|quick|simple|small|short|good|best|well|right|one|two|three|first|second|last|next|way|thing|things|stuff|something|anything|nothing|everything|someone|anyone|same|different|unrelated|separate|fresh|gears|topic|note|forget|ignore|switch|switching|pivot|pivoting|nevermind|instead|".contains(format!("|{}|",word).as_str())
}
fn is_generic_coding_word(word: &str) -> bool {
    "|code|file|files|fix|bug|error|errors|test|tests|testing|add|update|check|run|build|write|create|edit|change|changes|function|method|class|script|app|project|repo|repository|issue|problem|feature|implement|refactor|debug|review|explain|show|list|find|search|work|working|task|new|use|using|used|make|get|set|help|line|lines|output|input|data|value|values|type|types|name|names|path|paths|dir|directory|folder|command|cli|tool|tools|config|option|options|setting|settings|mode|system|support|handle|return|print|read|save|load|start|stop|open|close|move|copy|remove|delete|clean|install|deploy|version|release|commit|push|branch|merge|diff|log|logs|status|format|parse|string|number|array|object|json|text|message|messages|user|response|request|server|client|api|example|examples|result|results|step|steps|verify|confirm|ensure|current|existing|default|local|global|custom|auto|manual|enable|disable|true|false|null|none|flag|flags|time|timeout|header|headers|".contains(format!("|{}|",word).as_str())
}
fn is_known_short_domain_token(word: &str) -> bool {
    "|go|py|js|ts|rs|rb|sh|db|ci|cd|ui|ux|ai|ml|os|ip|vm|pr|mr|qa|k8|s3|d1|r2|kv|cf|".contains(format!("|{}|",word).as_str())
}
fn is_generic_filename(word: &str) -> bool {
    "|index.js|index.ts|index.tsx|main.rs|main.py|main.go|main.ts|main.js|lib.rs|mod.rs|app.js|app.ts|app.tsx|readme.md|package.json|cargo.toml|tsconfig.json|dockerfile|makefile|.env|.gitignore|".contains(format!("|{}|",word).as_str())
}
fn domain(word: &str) -> String {
    let key = format!("|{}|",word);
    if "|auth|oauth|oauth2|jwt|login|logout|signin|signup|cookie|cookies|credential|credentials|bearer|rbac|sso|passkey|csrf|revocation|revoke|revoked|".contains(key.as_str()) { return "auth".to_string(); }
    if "|css|scss|tailwind|navbar|footer|sidebar|modal|dropdown|hero|responsive|styling|react|nextjs|astro|vue|svelte|aria|a11y|accessibility|accessible|typography|gradient|".contains(key.as_str()) { return "frontend_ui".to_string(); }
    if "|sql|postgres|postgresql|mysql|sqlite|prisma|drizzle|migration|migrations|mongodb|duckdb|parquet|".contains(key.as_str()) { return "database".to_string(); }
    if "|rust|rustc|cargo|crate|crates|clippy|tokio|serde|borrow|lifetime|lifetimes|".contains(key.as_str()) { return "rust".to_string(); }
    if "|python|pytest|pip|venv|pandas|numpy|matplotlib|fastapi|django|flask|asyncio|beautifulsoup|celery|".contains(key.as_str()) { return "python".to_string(); }
    if "|docker|dockerfile|kubernetes|k8s|helm|terraform|nginx|cloudfront|ansible|autoscaler|rabbitmq|".contains(key.as_str()) { return "devops".to_string(); }
    if "|stripe|billing|invoice|invoices|checkout|subscription|refund|".contains(key.as_str()) { return "payments".to_string(); }
    if "|bm25|tfidf|ranking|recall|tokenizer|stemmer|inverted|excerpt|snippet|".contains(key.as_str()) { return "search_ir".to_string(); }
    if "|swift|swiftui|ios|xcode|android|kotlin|flutter|".contains(key.as_str()) { return "mobile".to_string(); }
    if "|ffmpeg|video|audio|webp|cwebp|subtitles|srt|codec|mp4|mov|transcode|hls|".contains(key.as_str()) { return "media".to_string(); }
    String::new()
}
fn stem(word: &str) -> String {
    let suffixes: Vec<String> = "ation tion ment ing ies ed es s ly".split(" ");
    for suffix in suffixes {
        if !word.ends_with(suffix.as_str()) || word.len() < suffix.len()+3 { continue; }
        let base = word.slice(0,word.len()-suffix.len());
        if suffix == "ies" { return format!("{}y",base); }
        if suffix == "es" && !base.ends_with("sh") && !base.ends_with("ch") && !base.ends_with("s") && !base.ends_with("x") && !base.ends_with("z") { continue; }
        if suffix == "s" && (base.ends_with("s") || base.ends_with("u")) { continue; }
        if (suffix == "ing" || suffix == "ed") && base.len() >= 4 {
            let b = base.as_bytes();
            if b[base.len()-1] == b[base.len()-2] { return base.slice(0,base.len()-1).to_string(); }
        }
        return base.to_string();
    }
    word.to_string()
}
struct Vocabulary {
    words: Vec<String>, anchors: Vec<String>, domains: Vec<String>, projects: Vec<String>,
    seen: Map<String,usize>
}
fn vocabulary() -> Vocabulary {
    Vocabulary { words: Vec::new(), anchors: Vec::new(), domains: Vec::new(), projects: Vec::new(), seen: Map::new() }
}
fn anchor(v: &mut Vocabulary, kind: &str, item: &str) {
    let key = format!("{}:{}",kind,item);
    if v.seen.get(key.as_str()).is_some() { return; }
    v.seen.insert(key.clone(),1);
    v.anchors.push(key);
    if kind == "proj" { v.projects.push(item.to_string()); }
}
fn scan(v: &mut Vocabulary, text: &str) {
    let mut sample = clip(text,8192);
    if text.len() > 8192 {
        sample = format!("{} {}",clip(text,4096),text.slice(boundary(text,text.len()-4096),text.len()));
    }
    let lower = sample.to_ascii_lowercase();
    let paths: Vec<String> = std::regex::replace_all("[^a-z0-9_./~-]+",lower.as_str()," ").split(" ");
    for path in paths {
        if path.len() < 3 || path.len() > 512 { continue; }
        let mut name = path.clone();
        if name.ends_with(".") { name = name.slice(0,name.len()-1).to_string(); }
        if name.contains("/") && !name.ends_with("/") {
            anchor(&mut *v,"path",name.as_str());
            let parts: Vec<String> = name.split("/");
            for j in 1..parts.len() {
                if "|dev|code|repos|projects|work|src|".contains(format!("|{}|",parts[j-1]).as_str()) && parts[j].contains("-") {
                    anchor(&mut *v,"proj",parts[j].as_str());
                }
            }
            name = parts[parts.len()-1].clone();
        }
        if name.contains(".") && !is_generic_filename(name.as_str()) { anchor(&mut *v,"file",name.as_str()); }
        else if name.contains("-") || name.contains("_") { anchor(&mut *v,"sym",name.as_str()); }
    }
    let parts: Vec<String> = std::regex::replace_all("[^a-z0-9_]+",lower.as_str()," ").split(" ");
    for word in parts {
        if word.len() < 2 || word.len() > 128 || v.seen.get(word.as_str()).is_some() { continue; }
        if !std::regex::is_match("[a-z]",word.as_str()) { continue; }
        v.seen.insert(word.clone(),1);
        v.seen.insert(format!("stem:{}",stem(word.as_str())),1);
        let d = domain(word.as_str());
        let key = format!("domain:{}",d);
        if d.len() > 0 && !v.seen.get(key.as_str()).is_some() { v.seen.insert(key,1); v.domains.push(d); }
        if !is_stopword(word.as_str()) { v.words.push(word); }
    }
}
fn overlap(v: &Vocabulary, word: &str, root: &str) -> bool {
    v.seen.get(word).is_some() || v.seen.get(format!("stem:{}",root).as_str()).is_some()
}
fn round3(value: f64) -> f64 {
    if value < 0.0 { return 0.0; }
    if value > 1.0 { return 1.0; }
    (((value*1000.0+0.5) as usize) as f64)/1000.0
}
struct Decision {
    yes: bool, reason: String, confidence: f64, similarity: f64, prior: usize, turns: usize,
    weighted: f64, recent: f64, specific: f64, count: usize, content: usize,
    anchors: Vec<String>, domains: Vec<String>, fresh: Vec<String>, old: usize,
    conflict: bool, switch_task: bool, soft: bool
}
fn detect(s: &Session, order: &Vec<usize>, o: &Options) -> Decision {
    let mut d = Decision { yes: false, reason: "disabled".to_string(), confidence: 0.0, similarity: 0.0,
        prior: 0, turns: 0, weighted: 0.0, recent: 0.0, specific: 0.0, count: 0, content: 0,
        anchors: Vec::new(), domains: Vec::new(), fresh: Vec::new(), old: 0, conflict: false, switch_task: false, soft: false };
    if !o.enabled { return d; }
    let prompt = o.prompt.trim_ascii().to_ascii_lowercase();
    if prompt.len() == 0 || prompt.starts_with("/") { d.reason = "empty_or_command".to_string(); return d; }
    let start = live_start(s,order);
    let mut live: Vec<usize> = Vec::new();
    let mut assistant = false;
    let mut chars: usize = 0;
    let mut total: usize = 0;
    for i in start..order.len() {
        let r = &s.rows[order[i]];
        if r.role.len() == 0 { continue; }
        live.push(order[i]); total += r.chars;
        let text = r.text.trim_ascii();
        if r.role != "assistant" && r.role != "toolResult" && (text.starts_with("[compacted:") || text.starts_with("[Session Goal]") || text.starts_with("The conversation history before this point was compacted") || text.starts_with("<compaction_summary>") || text.starts_with("[Context compacted")) { continue; }
        if r.role == "user" { d.turns += 1; }
        if r.role == "assistant" { assistant = true; }
        chars += r.chars; d.prior += r.images;
    }
    d.prior += chars/4;
    if total > 0 {
        let measured = ((s.measured as f64)*(chars as f64)/(total as f64)+0.5) as usize;
        if measured > d.prior { d.prior = measured; }
    }
    if d.turns < o.min_turns || !assistant { d.reason = "insufficient_history".to_string(); return d; }
    if d.prior < o.min_tokens { d.reason = "below_min_tokens".to_string(); return d; }
    let polite = std::regex::replace_all("^(thanks|thank you|great|cool|nice|perfect|ok|okay|awesome)(, that worked)?[!.]+\\s+",prompt.as_str(),"");
    let mut q = std::regex::replace_all("^(by the way|btw)[,:]?\\s+",polite.as_str(),"");
    d.switch_task = std::regex::is_match("(^|[^a-z])(new task|unrelated|separate (task|question|topic|issue|problem|thing)|different (task|topic|project|repo|question)|completely different|totally different|(switch|chang)(ing)? gears|switch over to|let'?s switch to|switch to (writing|building|working on|a new|another)|change of (topic|subject|plans?)|changing (topics?|subjects?)|mov(e|ing) on to|new question|forget (about )?(that|the previous|everything above)|ignore (the )?(previous|above|prior)|start(ing)? fresh|fresh (task|topic|start)|new topic|next task|pivot(ing)? to|done with that|something (else|different))([^a-z]|$)",clip(q.as_str(),260).as_str());
    if d.switch_task { q = std::regex::replace_all("^(forget|ignore|done with|never mind)[^,;!?]+[,;!?]\\s*",q.as_str(),""); }
    d.soft = !d.switch_task && polite == prompt && std::regex::is_match("^(now|next|then|and|so|after that|from there)[,: ]",q.as_str());
    let mut prior = vocabulary();
    let mut recent = vocabulary();
    let mut query = vocabulary();
    scan(&mut prior,previous(s,order).as_str());
    scan(&mut query,q.as_str());
    for i in 0..live.len() {
        let text = s.rows[live[i]].flat.as_str();
        scan(&mut prior,text);
        if i+8 >= live.len() { scan(&mut recent,text); }
    }
    d.old = prior.anchors.len();
    d.conflict = prior.projects.len() > 0 && query.projects.len() > 0;
    for key in query.anchors {
        if d.fresh.len() < 16 { d.fresh.push(quote(key.as_str())); }
        if prior.seen.get(key.as_str()).is_some() {
            d.anchors.push(quote(key.as_str()));
            if key.starts_with("proj:") { d.conflict = false; }
        }
    }
    let mut disjoint = false;
    for name in query.domains {
        if prior.seen.get(format!("domain:{}",name).as_str()).is_some() { d.domains.push(quote(name.as_str())); }
        else { disjoint = true; }
    }
    let related = !d.conflict && !d.switch_task && !disjoint && d.domains.len() > 0;
    let mut weight = 0.0;
    let mut specific = 0.0;
    d.content = query.words.len();
    for word in query.words {
        let root = stem(word.as_str());
        let mut w = 1.0;
        if is_generic_coding_word(word.as_str()) || is_generic_coding_word(root.as_str()) { w = 0.15; }
        else if word.len() >= 6 { w = 1.25; }
        else if word.len() < 3 && !is_known_short_domain_token(word.as_str()) { w = 0.25; }
        weight += w;
        if w >= 1.0 { specific += w; d.count += 1; }
        if overlap(&prior,word.as_str(),root.as_str()) {
            d.weighted += w;
            if w >= 1.0 { d.specific += w; }
        }
        if overlap(&recent,word.as_str(),root.as_str()) { d.recent += w; }
    }
    if weight > 0.0 { d.weighted = d.weighted/weight; d.recent = d.recent/weight; }
    if specific > 0.0 { d.specific = d.specific/specific; } else { d.specific = d.weighted; }
    d.similarity = 0.7*d.weighted + 0.3*d.recent;
    if d.specific > d.similarity { d.similarity = d.specific; }
    if related { d.similarity += 0.35; }
    if d.similarity > 1.0 { d.similarity = 1.0; }
    let pasted = q.contains("```") || (q.contains("\n") && q.len() > 40) || q.contains(": \"");
    let mut limit = o.containment;
    if d.conflict || d.switch_task { limit += 0.30; if limit > 0.55 { limit = 0.55; } }
    if !d.switch_task && d.content < o.min_words { d.reason = "too_short_likely_followup".to_string(); }
    else if !d.switch_task && std::regex::is_match("^(yes|yeah|yep|no|ok|okay|sure|great|nice|cool|good|thanks|thank you|go ahead|proceed|continue|keep going|carry on|do it|try again|retry|revert|undo|stop|also|and also|plus|what about|how about|can you also|please also|one more|another thing|regarding|still|actually|wait|instead|make sure|ensure|pero|haz que|muestra un|it|they)([^a-z]|$)| (too|as well)[.!?]?$",q.as_str()) { d.reason = "continuation_cue".to_string(); }
    else if !d.switch_task && !d.conflict && std::regex::is_match("(^| )(we|our (nodes|app|code|repo|service|db|tests)|in the repo|in the docs|in production|pr description|changelog|jsdoc|edge cases|remaining|still|instead of|backwards compatibility|won't|what happens|what if|make the)([^a-z]|$)",q.as_str()) { d.reason = "implicit_followup".to_string(); }
    else if !d.switch_task && !d.conflict && !pasted && std::regex::is_match("(^| )(it|that|this|these|those|your fix|the error|again|option [0-9]+)([^a-z]|$)",q.as_str()) { d.reason = "anaphoric_reference".to_string(); }
    else if d.anchors.len() > 0 {
        d.reason = "shared_anchor".to_string(); d.confidence = (1.0-d.similarity)*0.35;
        if d.similarity < 0.5 { d.similarity = 0.5; }
    } else if !d.switch_task && d.count < 2 { d.reason = "generic_followup".to_string(); }
    else if d.specific > limit || related { d.reason = "related_context".to_string(); d.confidence = 1.0-d.similarity; }
    else if !d.switch_task && !d.conflict && !pasted && !std::regex::is_match("^(write|build|create|generate|implement|set up|setup|draft|compose|plan|design|convert|calculate|compute|recommend|suggest|summarize|translate|proofread|give me|show me|help me|can you|could you|would you|please|i need|i want|let's|explain|how do i|how does|how to|what is|what are|what does|what causes|what's the|difference between|compare|list|find me|make an?|necesito|escribe|crea|dame|schreib|erstell|wie|was ist|explique|comment|escreva|crie|como|qual) |[?]$",q.as_str()) {
        d.reason = "no_new_task_signal".to_string(); d.confidence = (1.0-d.similarity)*0.45;
    } else {
        d.confidence = 1.0-d.similarity;
        if d.switch_task { d.confidence += 0.30; if d.count < 2 { d.confidence -= 0.15; } }
        if d.conflict { d.confidence += 0.25; }
        if d.count >= 3 && q.len() >= 20 { d.confidence += 0.05; }
        if d.soft { d.confidence -= 0.45; }
        if q != polite && !d.switch_task && !d.conflict && d.count < 4 { d.confidence -= 0.25; }
        if d.confidence > 1.0 { d.confidence = 1.0; }
        d.yes = d.confidence >= o.threshold;
        if !d.yes { d.reason = "below_threshold".to_string(); }
        else if d.switch_task { d.reason = "explicit_topic_switch".to_string(); }
        else if d.conflict { d.reason = "project_switch".to_string(); }
        else { d.reason = "unrelated_task".to_string(); }
    }
    d
}
fn automatic(s: &Session, order: &Vec<usize>, o: &mut Options) -> String {
    if !o.has_prompt { fail("auto-compress requires --prompt TEXT or stdin newPrompt"); }
    let mut d = detect(s,order,&*o);
    let mut result = "null".to_string();
    if d.yes && !o.dry && o.command == "auto-compress" {
        o.keep = 0; o.explicit = true; o.smart = false;
        if o.budget == 0 { o.budget = 8192; }
        result = compact(s,order,&*o);
        let parsed: Json = std::json::parse(result.as_str()).unwrap();
        let metrics: Json = parsed.get("stats");
        if float_setting(&metrics,"savings_pct",0.0) < o.min_savings || setting(&metrics,"tokens_after_est",0) >= setting(&metrics,"tokens_before_est",0) {
            d.yes = false; d.reason = "insufficient_savings".to_string(); result = "null".to_string();
        }
    }
    let signals = format!("{{\"weighted_containment\":{},\"recent_containment\":{},\"specific_containment\":{},\"specific_token_count\":{},\"content_token_count\":{},\"shared_anchors\":[{}],\"shared_domains\":[{}],\"new_anchors\":[{}],\"prior_anchors_count\":{},\"project_conflict\":{},\"explicit_switch\":{},\"soft_continuation\":{}}}",round3(d.weighted),round3(d.recent),round3(d.specific),d.count,d.content,d.anchors.join(","),d.domains.join(","),d.fresh.join(","),d.old,d.conflict,d.switch_task,d.soft);
    let decision = format!("{{\"should_compress\":{},\"confidence\":{},\"reason\":\"{}\",\"similarity\":{},\"prior_tokens_est\":{},\"prior_turns\":{},\"keep_user_turns\":0,\"signals\":{}}}",d.yes,round3(d.confidence),d.reason,round3(d.similarity),d.prior,d.turns,signals);
    format!("{{\"should_compress\":{},\"should_compact\":{},\"decision\":{},\"compacted\":{}}}",d.yes,d.yes,decision,result)
}

// Monochrome PNG: one byte per 8x8 cell per scanline, stored DEFLATE blocks.
// The small built-in alphabet keeps rendering independent of installed fonts.
fn alphabet() -> Vec<usize> {
    // Seven 5-bit rows per glyph, ordered from ASCII space to tilde.
    let rows: Vec<String> = "00000000000000 04040404040004 0a0a0a00000000 0a1f0a0a1f0a00 040f140e051e04 19190204081313 0c12140815120d 04040400000000 02040808080402 08040202020408 000a041f040a00 0004041f040400 00000000000408 0000001f000000 00000000000004 01010204081010 0e11131519110e 040c040404040e 0e11010204081f 1e01010e01011e 02060a121f0202 1f10101e01011e 0e10101e11110e 1f010204080808 0e11110e11110e 0e11110f01010e 00000400000400 00000400000408 01020408040201 00001f001f0000 10080402040810 0e110102040004 0e11171517100f 0e11111f111111 1e11111e11111e 0f10101010100f 1e11111111111e 1f10101e10101f 1f10101e101010 0f10101711110e 1111111f111111 0e04040404040e 0702020212120c 11121418141211 1010101010101f 111b1515111111 11191513111111 0e11111111110e 1e11111e101010 0e11111115120d 1e11111e141211 0f10100e01011e 1f040404040404 1111111111110e 11111111110a04 1111111515150a 11110a040a1111 11110a04040404 1f01020408101f 0e08080808080e 10100804020101 0e02020202020e 040a1100000000 0000000000001f 08040000000000 00000e010f110f 10101e1111111e 00000f1010100f 01010f1111110f 00000e111f100e 0608081e080808 000f11110f010e 10101e11111111 04000c0404040e 0200060202120c 10101214181412 0c04040404040e 00001a15151515 00001e11111111 00000e1111110e 001e11111e1010 000f11110f0101 00001619101010 00000f100e011e 08081e08080906 0000111111110f 00001111110a04 0000111115150a 0000110a040a11 001111110f010e 00001f0204081f 02040408040402 04040404040404 08040402040408 00000815020000".split(" ");
    let mut glyphs: Vec<usize> = Vec::new();
    let digits = "0123456789abcdef";
    for row in rows {
        for y in 0..7 {
            let a = digits.find(row.slice(y*2,y*2+1)).unwrap_or(0);
            let b = digits.find(row.slice(y*2+1,y*2+2)).unwrap_or(0);
            glyphs.push(255-(16*a+b)*4);
        }
        glyphs.push(255);
    }
    glyphs
}
fn big_endian(out: &mut Vec<u8>, n: usize) {
    out.push(((n/16777216)%256) as u8); out.push(((n/65536)%256) as u8);
    out.push(((n/256)%256) as u8); out.push((n%256) as u8);
}
fn chunk(out: &mut Vec<u8>, name: &str, data: &Vec<u8>) {
    big_endian(&mut *out,data.len());
    let start = out.len();
    let b = name.as_bytes();
    for i in 0..4 { out.push(b[i]); }
    for i in 0..data.len() { out.push(data[i]); }
    let mut crc: usize = 4294967295;
    for i in start..out.len() {
        crc = crc ^ (out[i] as usize);
        for j in 0..8 {
            if crc%2 == 1 { crc = (crc/2) ^ 3988292384; } else { crc = crc/2; }
        }
    }
    big_endian(&mut *out,4294967295-crc);
}
fn png(lines: &Vec<String>, first: usize, cols: usize, rows: usize, glyphs: &Vec<usize>) -> String {
    let mut out: Vec<u8> = Vec::new();
    big_endian(&mut out,2303741511); big_endian(&mut out,218765834);
    let mut header: Vec<u8> = Vec::new();
    big_endian(&mut header,cols*8+8); big_endian(&mut header,rows*8+8);
    header.push(1 as u8); big_endian(&mut header,0); chunk(&mut out,"IHDR",&header);
    let mut z: Vec<u8> = Vec::new();
    z.push(120 as u8); z.push(1 as u8);
    let mut a: usize = 1;
    let mut b: usize = 0;
    let mut left = (cols+2)*(rows+1)*8;
    let mut block: usize = 0;
    for r in 0..rows+1 {
        let mut line = String::new();
        if r < rows && first+r < lines.len() { line = lines[first+r].clone(); }
        let bytes = line.as_bytes();
        for y in 0..8 {
            for x in 0..cols+2 {
                if block == 0 {
                    block = smaller(left,65535);
                    if block == left { z.push(1 as u8); } else { z.push(0 as u8); }
                    z.push((block%256) as u8); z.push((block/256) as u8);
                    z.push((255-block%256) as u8); z.push((255-block/256) as u8);
                }
                let mut pixel: usize = 255;
                if x == 0 { pixel = 0; }
                else if x <= line.len() {
                    let mut code = bytes[x-1] as usize;
                    if code < 32 || code > 126 { code = 63; }
                    pixel = glyphs[(code-32)*8+(y as usize)];
                }
                z.push(pixel as u8);
                a = (a+pixel)%65521; b = (b+a)%65521;
                left -= 1; block -= 1;
            }
        }
    }
    big_endian(&mut z,b*65536+a); chunk(&mut out,"IDAT",&z);
    let empty: Vec<u8> = Vec::new(); chunk(&mut out,"IEND",&empty);
    std::encoding::base64::encode(&out)
}
struct Layout { head: String, tail: String, archived: usize, lines: Vec<String>, cols: usize, rows: usize, count: usize }
fn layout(text: &str, label: &str, cols: usize, rows: usize, adaptive: bool) -> Layout {
    if cols < 1 || rows < 2 || cols > 512 || rows > 512 { fail("invalid frame dimensions"); }
    let start = boundary(text,600);
    let mut end = text.len();
    if text.len() > 1000 { end = boundary(text,text.len()-400); }
    let mut head = text.slice(0,start).to_string();
    if !head.ends_with("\n") { head.push_str("\n"); }
    let mut tail = String::new();
    if end < text.len() { tail = format!("\n{}",text.slice(end,text.len())); }
    let mut body = String::new();
    if end > start { body = text.slice(start,end).to_string(); }
    let parts: Vec<String> = body.split("\n");
    let mut width = cols;
    if adaptive {
        width = 40;
        for i in 0..parts.len() {
            let w = smaller((parts[i].len()+15)/8*8,200);
            if w > width { width = w; }
        }
    }
    let mut lines: Vec<String> = Vec::new();
    lines.push(clip(label,width));
    for part in parts {
        let mut p: usize = 0;
        while p+width < part.len() {
            let next = boundary(part.as_str(),p+width);
            if next == p { fail("column width too small for character"); }
            lines.push(part.slice(p,next).to_string()); p = next;
        }
        lines.push(part.slice(p,part.len()).to_string());
    }
    let count = (lines.len()+rows-1)/rows;
    Layout { head: head, tail: tail, archived: body.len(), lines: lines, cols: width, rows: rows, count: count }
}
fn render(plan: &Layout, glyphs: &Vec<usize>, debug: bool) -> String {
    let mut frames: Vec<String> = Vec::new();
    for i in 0..plan.count {
        let start = i*plan.rows;
        let data = png(&plan.lines,start,plan.cols,plan.rows,glyphs);
        let mut extra = String::new();
        if debug {
            let mut chars: usize = 0;
            for j in start..smaller(start+plan.rows,plan.lines.len()) { chars += plan.lines[j].len(); }
            extra = format!(",\"chars\":{}",chars);
        }
        frames.push(format!("{{\"id\":\"f{}\",\"width\":{},\"height\":{},\"png_base64\":\"{}\"{}}}",i+1,plan.cols*8+8,plan.rows*8+8,data,extra));
    }
    frames.join(",")
}
fn frames(text: &str, o: &Options) -> String {
    let plan = layout(text,o.label.as_str(),o.cols,o.rows,false);
    let glyphs = alphabet();
    format!("{{\"head\":{},\"tail\":{},\"sourceChars\":{},\"archivedChars\":{},\"frames\":[{}]}}",quote(plan.head.as_str()),quote(plan.tail.as_str()),text.len(),plan.archived,render(&plan,&glyphs,true))
}
fn transform(s: &Session, o: &Options) -> String {
    let mut ops: Vec<String> = Vec::new();
    let mut skipped: Vec<String> = Vec::new();
    let vision = o.vision == "on" || (o.vision == "auto" && o.model_vision);
    let mut before: usize = 0;
    let mut after: usize = 0;
    let glyphs = alphabet();
    if o.cpt <= 0.0 { fail("invalid charsPerToken"); }
    for i in 0..s.rows.len() {
        let r = &s.rows[i];
        if r.role != "toolResult" { continue; }
        let mut blocks = r.blocks.len();
        if blocks == 0 { blocks = 1; }
        for j in 0..blocks {
            let mut block_index: usize = 0;
            let mut text = r.text.as_str();
            if r.blocks.len() > 0 {
                block_index = r.blocks[j].index;
                text = r.blocks[j].text.as_str();
            }
            if text.len() < o.snap_min { continue; }
            let index = format!("\"message_index\":{},\"block_index\":{}",i,block_index);
            // Never replace unrenderable evidence or JSON with an image.
            if !vision || o.policy == "vcc" || classify(text) != "text" || text.len() <= 1000 || std::regex::is_match("[^ -~\\n]",text) {
                skipped.push(format!("{{{}}}",index)); continue;
            }
            let plan = layout(text,r.tool.as_str(),200,120,true);
            let mut price = o.image_cost;
            if price == 2000000000 { price = ((plan.cols*8+8)*968+375)/750; }
            let original = ((text.len() as f64)/o.cpt) as usize;
            let cost = (((text.len()-plan.archived) as f64)/o.cpt) as usize + plan.count*price;
            if cost*4 > original*3 || cost >= original { skipped.push(format!("{{{}}}",index)); continue; }
            before += original; after += cost;
            ops.push(format!("{{\"op\":\"snap\",{},\"head\":{},\"tail\":{},\"frames\":[{}],\"tokens_before\":{},\"tokens_after\":{}}}",index,quote(plan.head.as_str()),quote(plan.tail.as_str()),render(&plan,&glyphs,false),original,cost));
        }
    }
    let mut savings = 0.0;
    if before > 0 { savings = (1.0-(after as f64)/(before as f64))*100.0; }
    format!("{{\"ops\":[{}],\"no_gain\":[{}],\"stats\":{{\"blocks_scanned\":{},\"snap_ops\":{},\"tokens_before\":{},\"tokens_after\":{},\"savings_pct\":{}}}}}",ops.join(","),skipped.join(","),ops.len()+skipped.len(),ops.len(),before,after,savings)
}

#[test]
fn bm25_frequency_and_coverage() {
    assert_eq!(count_term("aaaaa","aa",0),2);
    assert_eq!(count_term("alpha beta alpha","alpha",0),2);
    assert_eq!(count_term("alpha","beta",5),0);
    assert_eq!(round3(0.4567),0.457);
}
#[test]
fn frame_font_covers_printable_ascii() {
    let glyphs = alphabet();
    assert_eq!(glyphs.len(),760);
}
