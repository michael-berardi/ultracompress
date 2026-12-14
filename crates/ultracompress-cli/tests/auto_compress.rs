use serde_json::{json, Value};
use std::io::Write;
use std::process::{Command, Stdio};

fn bin() -> &'static str {
    env!("CARGO_BIN_EXE_ultracompress")
}

fn run_stdin(args: &[&str], payload: &Value) -> Value {
    let mut child = Command::new(bin())
        .args(args)
        .env("ULTRACOMPRESS_NO_UPDATE_CHECK", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn ultracompress");
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(payload.to_string().as_bytes())
        .unwrap();
    let out = child.wait_with_output().expect("wait");
    assert!(
        out.status.success(),
        "command failed: stderr={}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).expect("valid json stdout")
}

fn sample_entries() -> Value {
    let tool_body = "export async function refreshOAuthToken(userId: string, jwtSecret: string) { /* src/auth/oauth.ts redis token rotation */ }\n".repeat(80);
    json!([
        {
            "type": "message",
            "id": "u1",
            "message": {
                "role": "user",
                "content": [{ "type": "text", "text": "Fix the OAuth2 refresh token expiry bug in src/auth/oauth.ts" }]
            }
        },
        {
            "type": "message",
            "id": "a1",
            "message": {
                "role": "assistant",
                "content": [
                    { "type": "text", "text": "Reading src/auth/oauth.ts." },
                    { "type": "toolCall", "id": "tc1", "name": "read", "arguments": { "path": "src/auth/oauth.ts" } }
                ]
            }
        },
        {
            "type": "message",
            "id": "t1",
            "message": {
                "role": "toolResult",
                "toolCallId": "tc1",
                "toolName": "read",
                "content": [{ "type": "text", "text": tool_body }]
            }
        },
        {
            "type": "message",
            "id": "a2",
            "message": {
                "role": "assistant",
                "content": [{ "type": "text", "text": "Updated refreshOAuthToken expiry handling." }]
            }
        }
    ])
}

#[test]
fn cli_auto_compress_fires_on_unrelated_task_and_folds_prior() {
    let payload = json!({
        "entries": sample_entries(),
        "newPrompt": "Write a Python script to parse monthly sales CSV files and plot a Matplotlib histogram"
    });
    let res = run_stdin(&["auto-compress"], &payload);
    assert_eq!(res["should_compress"], true);
    assert_eq!(res["decision"]["reason"], "unrelated_task");
    assert!(res["compacted"]["summary"]
        .as_str()
        .unwrap()
        .contains("src/auth/oauth.ts"));
    assert_eq!(res["compacted"]["first_kept_entry_id"], "");
    assert!(res["compacted"]["stats"]["savings_pct"].as_f64().unwrap() >= 50.0);
}

#[test]
fn cli_auto_compress_skips_related_followup() {
    let payload = json!({
        "entries": sample_entries(),
        "newPrompt": "Now add unit tests for refreshOAuthToken expiry edge cases"
    });
    let res = run_stdin(&["auto-compress"], &payload);
    assert_eq!(res["should_compress"], false);
    assert!(res["compacted"].is_null());
}

#[test]
fn cli_topic_shift_is_dry_run() {
    let payload = json!({
        "entries": sample_entries(),
        "newPrompt": "Create a Terraform module for an AWS S3 bucket with CloudFront CDN and KMS encryption"
    });
    let res = run_stdin(&["topic-shift"], &payload);
    assert_eq!(res["should_compress"], true);
    assert!(res["compacted"].is_null());
}
