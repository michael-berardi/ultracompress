// UltraCompress 0.9: local, deterministic VCC compaction and raw history search.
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
    let t = s.trim();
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
    let key = format!("|{}|",name.trim().to_lowercase());
    if "|edit|multiedit|multi_edit|notebookedit|patch|apply_patch|str_replace|str_replace_editor|str_replace_based_edit_tool|edit_file|replace|".contains(key.as_str()) { return "Modified".to_string(); }
    if "|write|write_file|create_file|create|".contains(key.as_str()) { return "Created".to_string(); }
    if "|read|read_file|view|view_file|cat|readfile|read_file_content|".contains(key.as_str()) { return "Read".to_string(); }
    if "|bash|shell|terminal|execute|exec|run_command|run_terminal_cmd|execute_command|powershell|".contains(key.as_str()) { return "Shell".to_string(); }
    String::new()
}

struct Options {
    command: String, session: String, policy: String, keep: usize, explicit: bool,
    smart: bool, budget: usize, query: String, regex: bool, exact: bool, raw: bool,
    scope: String, leaf: String, role: String, tool: String, after: String, before: String,
    page: usize, per: usize, snippet: usize, max_output: usize, json: bool, format: String
}
fn options(args: &Vec<String>) -> Options {
    let mut o = Options {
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
        else if flag == "--regex" { o.regex = true; }
        else if flag == "--exact" { o.exact = true; }
        else if flag == "--raw" { o.raw = true; }
        else if flag == "--no-smart-keep" { o.smart = false; }
        else if flag == "--keep-default" { o.explicit = false; o.keep = 1; }
        else if !flag.starts_with("-") && o.session.len() == 0 { o.session = flag.to_string(); }
        else {
            if i >= args.len() { fail("missing option value"); }
            let v = args[i].as_str();
            i += 1;
            if flag == "--session" { o.session = v.to_string(); }
            else if flag == "--policy" { o.policy = v.to_string(); }
            else if flag == "--vision" { if v != "auto" && v != "off" && v != "on" { fail("bad --vision"); } }
            else if flag == "--keep" || flag == "--keep-user-turns" { o.keep = decimal(v); o.explicit = true; }
            else if flag == "--summary-max-bytes" { o.budget = decimal(v); if o.budget < 1024 { o.budget = 1024; } }
            else if flag == "--query" { o.query = v.to_string(); }
            else if flag == "--scope" { o.scope = v.to_string(); }
            else if flag == "--leaf" { o.leaf = v.to_string(); }
            else if flag == "--role" { o.role = v.to_string(); }
            else if flag == "--tool-name" { o.tool = v.to_string(); }
            else if flag == "--after-entry" { o.after = v.to_string(); }
            else if flag == "--before-entry" { o.before = v.to_string(); }
            else if flag == "--format" { o.format = v.to_string(); }
            else if flag == "--page" { o.page = decimal(v); }
            else if flag == "--per-page" { o.per = decimal(v); }
            else if flag == "--snippet-bytes" { o.snippet = decimal(v); }
            else if flag == "--max-output-bytes" { o.max_output = decimal(v); }
            else { fail("unknown option"); }
        }
    }
    o
}

struct Call { name: String, id: String, args: String, path: String, command: String }
struct Entry {
    id: String, parent: String, role: String, timestamp: String, tool: String, call_id: String,
    text: String, flat: String, chars: usize, images: usize, error: bool, calls: Vec<Call>,
    raw: String, compaction: bool, first: String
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
    let err: Json = m.get("isError");
    let mut e = Entry {
        id: id, parent: either(v,"parentId","parentUuid"), role: role, timestamp: stamp,
        tool: either(&m,"toolName","tool_name"), call_id: either(&m,"toolCallId","tool_call_id"),
        text: String::new(), flat: String::new(), chars: 0, images: 0,
        error: std::json::stringify(&err) == "true", calls: Vec::new(), raw: String::new(),
        compaction: kind == "compaction", first: string(v,"firstKeptEntryId")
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
fn add_row(s: &mut Session, v: &Json, raw: bool) {
    if !v.is_object() { s.warnings += 1; return; }
    if string(v,"type") == "session" {
        s.id = string(v,"id"); s.cwd = string(v,"cwd"); return;
    }
    if s.id.len() == 0 { s.id = string(v,"sessionId"); }
    if s.cwd.len() == 0 { s.cwd = string(v,"cwd"); }
    let mut row = parse_entry(v,s.rows.len());
    if raw { row.raw = std::json::stringify(v); }
    s.rows.push(row);
}
fn load(text: &str, o: &mut Options, s: &mut Session) {
    if o.session.len() == 0 || o.session == "-" || text.trim().starts_with("[") {
        let result = std::json::parse(text);
        if result.is_ok() {
            let v: Json = result.unwrap();
            let mut entries: Json = v.get("entries");
            if v.is_array() { entries = v.clone(); }
            if entries.is_array() {
                let keep: Json = v.get("keepUserTurns");
                let budget: Json = v.get("summaryMaxBytes");
                let tokens: Json = v.get("tokensBefore");
                let smart: Json = v.get("smartKeepTail");
                if !o.explicit && keep.is_int() { o.keep = decimal(std::json::stringify(&keep).as_str()); o.explicit = true; }
                if budget.is_int() && o.budget == 0 { o.budget = decimal(std::json::stringify(&budget).as_str()); if o.budget < 1024 { o.budget = 1024; } }
                if tokens.is_int() { s.measured = decimal(std::json::stringify(&tokens).as_str()); }
                if std::json::stringify(&smart) == "false" { o.smart = false; }
                if o.policy.len() == 0 { o.policy = string(&v,"policy"); }
                s.previous = string(&v,"previousSummary");
                for i in 0..entries.len() {
                    let row: Json = entries.at(i);
                    add_row(&mut *s,&row,o.raw);
                }
                return;
            }
        }
    }
    let lines: Vec<String> = text.split("\n");
    for i in 0..lines.len() {
        let line = lines[i].trim();
        if line.len() == 0 { continue; }
        match std::json::parse(line.as_str()) {
            Ok(v) => { let row: Json = v; add_row(&mut *s,&row,o.raw); },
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
        if o.json { println!("{{\"name\":\"ultracompress\",\"version\":\"0.10.0\"}}"); }
        else { println!("ultracompress 0.10.0"); }
        return;
    }
    if o.command != "stats" && o.command != "compact" && o.command != "recall" {
        fail("usage: ultracompress <compact|recall|stats|version> [--session FILE] [--json] [--keep N] [--query TEXT [--regex|--exact] [--raw]]");
    }
    let mut file = o.session.clone();
    if file.len() == 0 || file == "-" { file = "/dev/stdin".to_string(); }
    let input = std::fs::read_to_string(file.as_str());
    if input.is_err() { fail("cannot load session"); }
    let text: String = input.unwrap();
    let mut s = Session { id: String::new(), cwd: String::new(), rows: Vec::new(), warnings: 0, previous: String::new(), measured: 0 };
    load(text.as_str(),&mut o,&mut s);
    if s.warnings > 0 { eprintln!("ultracompress: skipped {} malformed transcript lines",s.warnings); }
    let order = lineage(&s,&o);
    if o.command == "stats" { println!("{}",stats(&s,&order)); }
    else if o.command == "recall" { println!("{}",recall(&s,&order,&o)); }
    else { println!("{}",compact(&s,&order,&o)); }
}

// Search only original message evidence, never the compacted representation.
// --raw includes the entire original entry (including edit arguments) as JSON.
fn snippet(text: &str, pos: usize, budget: usize) -> String {
    if text.len() <= budget { return text.to_string(); }
    if budget < 8 { return String::new(); }
    let start = boundary(text,excess(pos,budget/4));
    let mut prefix = String::new();
    if start > 0 { prefix = "…".to_string(); }
    let tail = text.slice(start,text.len());
    if tail.len()+prefix.len() <= budget { return format!("{}{}",prefix,tail); }
    format!("{}{}…",prefix,clip(tail.as_str(),budget-prefix.len()-3))
}
fn recall(s: &Session, order: &Vec<usize>, o: &Options) -> String {
    if o.query.trim().len() == 0 || o.query.len() > 512 { fail("query must be 1..512 bytes"); }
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
    let mut searched: usize = 0;
    let mut total: usize = 0;
    let mut indices: Vec<usize> = Vec::new();
    let mut offsets: Vec<usize> = Vec::new();
    let mut evidence: Vec<String> = Vec::new();
    let mut terms: Vec<String> = Vec::new();
    let mut tools: Map<String,String> = Map::new();
    let query = o.query.to_lowercase();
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
        else { pos = text.to_lowercase().find(query.as_str()).unwrap_or(pos); term = query.clone(); }
        if pos > text.len() { continue; }
        total += 1;
        if total > (o.page-1)*o.per && indices.len() < o.per {
            indices.push(order[i]); offsets.push(pos); evidence.push(text); terms.push(term);
        }
    }
    let mut pages = (total+o.per-1)/o.per;
    if pages == 0 { pages = 1; }
    if o.page > pages { fail("page exceeds available result pages"); }
    let mut budget = o.snippet;
    while true {
        let mut hits: Vec<String> = Vec::new();
        for i in 0..indices.len() {
            let row = &s.rows[indices[i]];
            let sample = snippet(evidence[i].as_str(),offsets[i],budget);
            let mut raw = String::new();
            if o.raw { raw = format!(",\"raw\":{}",row.raw); }
            hits.push(format!("{{\"entry_id\":{},\"role\":{},\"score\":1.0,\"snippet\":{},\"timestamp\":{},\"matched_terms\":[{}]{}}}",quote(row.id.as_str()),quote(row.role.as_str()),quote(sample.as_str()),row.timestamp,quote(terms[i].as_str()),raw));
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
        let text = row.text.trim();
        if row.role == "user" && text.len() > 0 {
            if b.goal.len() == 0 { b.goal.push(clip(text.as_str(),1400)); }
            let lower = text.to_lowercase();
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
                let lower = line.trim().to_lowercase();
                if lower.contains("error:") || lower.contains("error[") || lower.contains("fatal:") || lower.starts_with("warn") || lower.contains("failed") || lower.contains("exit code") {
                    touch(&mut b.facts,line.trim().as_str(),10); hits += 1;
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
fn compact(s: &Session, order: &Vec<usize>, o: &Options) -> String {
    let mut policy = o.policy.clone();
    if policy.len() == 0 { policy = "auto".to_string(); }
    if policy != "vcc" && policy != "auto" { fail("expected --policy auto|vcc"); }
    let mut start: usize = 0;
    let mut prev = s.previous.clone();
    for i in 0..order.len() {
        let r = &s.rows[order[i]];
        if r.compaction {
            start = i+1;
            if r.text.len() > 0 { prev = r.text.clone(); }
            for j in 0..i { if s.rows[order[j]].id == r.first { start = j; } }
        }
    }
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
    let mut summary = core.trim().to_string();
    while omitted < b.lines.len() {
        let mut body = String::new();
        if omitted > 0 { body.push_str(format!("- ({} earlier lines omitted; full history recoverable via ultracompress_recall)\n",omitted)); }
        for j in omitted..b.lines.len() { body.push_str(b.lines[j].as_str()); body.push_str("\n"); }
        let candidate = format!("{}[Transcript]\n{}",core,body.trim());
        if o.budget == 0 || candidate.len() <= o.budget {
            summary = candidate; names.push(quote("Transcript")); break;
        }
        let mut drop = candidate.len()-o.budget+96;
        while drop > 0 && omitted < b.lines.len() { drop = excess(drop,b.lines[omitted].len()+1); omitted += 1; }
    }
    let after = tokens(summary.len(),ratio)+costs[n]-costs[cut];
    let mut savings: f64 = 0.0;
    if before > 0 { savings = (1.0-(after as f64)/(before as f64))*100.0; }
    let details = format!("{{\"compactor\":\"ultracompress\",\"version\":\"0.10.0\",\"policy\":\"{}\",\"sections\":[{}],\"sourceMessageCount\":{},\"previousSummaryUsed\":{},\"transcriptLines\":{},\"transcriptOmitted\":{},\"budgetCut\":{},\"imageTokensEst\":{},\"explicitKeep\":{}}}",policy,names.join(","),cut,prev.len()>0,b.lines.len()-omitted,omitted,reason,images,o.explicit);
    let metrics = format!("{{\"tokens_before_est\":{},\"tokens_after_est\":{},\"savings_pct\":{},\"summarized_messages\":{},\"kept_messages\":{},\"keep_user_turns_resolved\":{},\"smart_keep_adjusted\":{},\"snap_blocks\":0,\"snap_frames\":0,\"snap_chars_archived\":0,\"chars_per_token\":{},\"calibrated\":{}}}",before,after,savings,cut,n-cut,keep,keep!=o.keep,ratio,calibrated);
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
