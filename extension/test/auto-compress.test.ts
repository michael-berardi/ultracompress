import { describe, it, expect, vi, afterEach } from "vitest";
import * as path from "node:path";
import * as fs from "node:fs";
import {
  AUTO_COMPRESS_EVENT,
  DEFAULT_AUTO_COMPRESS,
  VIRTUAL_COMPACT_HEADER,
  applyVirtualCompaction,
  buildAutoCompressStdin,
  countActiveNonSystemMessages,
  normalizeAutoCompressSettings,
} from "../src/auto-compress";
import { mergeSettings } from "../src/settings";

const RELEASE_BIN = path.resolve(import.meta.dirname, "..", "..", "target", "release", "ultracompress");

function makeSampleBranch() {
  const body =
    "export async function refreshOAuthToken(userId: string, jwtSecret: string) { /* src/auth/oauth.ts redis token rotation */ }\n".repeat(
      80,
    );
  return [
    {
      type: "message",
      id: "u1",
      message: {
        role: "user",
        content: [{ type: "text", text: "Fix the OAuth2 refresh token expiry bug in src/auth/oauth.ts" }],
      },
    },
    {
      type: "message",
      id: "a1",
      message: {
        role: "assistant",
        content: [
          { type: "text", text: "Reading src/auth/oauth.ts." },
          { type: "toolCall", id: "tc1", name: "read", arguments: { path: "src/auth/oauth.ts" } },
        ],
      },
    },
    {
      type: "message",
      id: "t1",
      message: {
        role: "toolResult",
        toolCallId: "tc1",
        toolName: "read",
        content: [{ type: "text", text: body }],
      },
    },
    {
      type: "message",
      id: "a2",
      message: {
        role: "assistant",
        content: [{ type: "text", text: "Updated refreshOAuthToken expiry handling." }],
      },
    },
  ];
}

describe("auto-compress helpers", () => {
  afterEach(() => {
    delete process.env.ULTRACOMPRESS_BIN;
    delete process.env.ULTRACOMPRESS_AUTO_COMPRESS;
  });

  it("normalizes settings and clamps bounds", () => {
    const merged = mergeSettings({ autoCompress: { enabled: false, minPriorTokens: 50, threshold: 2.5 } });
    expect(merged.autoCompress.enabled).toBe(false);
    expect(merged.autoCompress.minPriorTokens).toBe(200);
    expect(merged.autoCompress.threshold).toBe(0.99);
    expect(normalizeAutoCompressSettings(null)).toEqual(DEFAULT_AUTO_COMPRESS);
  });

  it("counts active non-system messages across compactions", () => {
    const branch = [
      { type: "message", id: "s0", message: { role: "system", content: "sys" } },
      ...makeSampleBranch(),
    ];
    expect(countActiveNonSystemMessages(branch)).toBe(4);
    const withCompact = [
      ...branch,
      { type: "compaction", id: "c1", firstKeptEntryId: "", summary: "brief" },
      { type: "message", id: "u2", message: { role: "user", content: "next" } },
    ];
    expect(countActiveNonSystemMessages(withCompact)).toBe(2);
  });

  it("applies virtual compaction while preserving system and post-shift messages", () => {
    const messages = [
      { role: "system", content: "sys prompt" },
      { role: "user", content: "old task" },
      { role: "assistant", content: "old reply" },
      { role: "user", content: "brand new python csv task" },
    ];
    const folded = applyVirtualCompaction(messages, {
      summary: "[Session Goal]\n- old task",
      priorNonSystemCount: 2,
      priorBranchEntryCount: 2,
      tokensBefore: 2400,
      tokensAfter: 200,
      savingsPct: 91.6,
      reason: "unrelated_task",
      createdAt: 1,
    });
    expect(folded).not.toBeNull();
    expect(folded!.length).toBe(3);
    expect(folded![0].role).toBe("system");
    expect(JSON.stringify(folded![1].content)).toContain(VIRTUAL_COMPACT_HEADER);
    expect(folded![2]).toEqual(messages[3]);
  });

  it("slices active entries after an active virtual compaction boundary", () => {
    const branch = makeSampleBranch();
    const stdin = buildAutoCompressStdin(
      [...branch, { type: "message", id: "u2", message: { role: "user", content: "new" } }],
      "third unrelated task",
      {
        settings: DEFAULT_AUTO_COMPRESS,
        virtualState: {
          summary: "[Session Goal]\n- old",
          priorNonSystemCount: 4,
          priorBranchEntryCount: 4,
          tokensBefore: 2500,
          tokensAfter: 200,
          savingsPct: 92,
          reason: "unrelated_task",
          createdAt: 1,
        },
      },
    );
    expect((stdin.entries as unknown[]).length).toBe(1);
    expect(stdin.previousSummary).toBe("[Session Goal]\n- old");
  });

  it.skipIf(!fs.existsSync(RELEASE_BIN))(
    "extension triggers virtual auto-compress on unrelated task and skips related follow-up",
    async () => {
      process.env.ULTRACOMPRESS_BIN = RELEASE_BIN;
      const { default: ultraCompressExtension } = await import("../index");

      const handlers = new Map<string, Array<(...args: any[]) => any>>();
      const emitted: Array<{ event: string; data: unknown }> = [];
      const pi = {
        on(event: string, handler: (...args: any[]) => any) {
          const list = handlers.get(event) ?? [];
          list.push(handler);
          handlers.set(event, list);
        },
        registerCommand: vi.fn(),
        registerTool: vi.fn(),
        events: {
          emit(event: string, data: unknown) {
            emitted.push({ event, data });
          },
        },
      };

      ultraCompressExtension(pi as any);

      const branch = makeSampleBranch();
      const notifications: string[] = [];
      const ctx = {
        mode: "print",
        sessionManager: { getBranch: () => branch, getEntries: () => branch },
        getContextUsage: () => ({ tokens: 2500 }),
        compact: ({ onError }: { onError?: (err: Error) => void }) => {
          // Simulate Pi core rejecting below keepRecentTokens (20k)
          onError?.(new Error("Nothing to compact (session too small)"));
        },
        ui: { notify: (msg: string) => notifications.push(msg) },
      };

      const beforeStart = handlers.get("before_agent_start")![0];
      // 1. Related follow-up MUST NOT compress
      await beforeStart({ prompt: "Now add unit tests for refreshOAuthToken expiry" }, ctx);
      expect(emitted.length).toBe(0);
      expect(notifications.length).toBe(0);

      // 2. Unrelated new task MUST auto-compress virtually
      await beforeStart(
        { prompt: "Write a Python script to parse monthly sales CSV files and plot a Matplotlib histogram" },
        ctx,
      );
      expect(emitted.length).toBe(1);
      expect(emitted[0].event).toBe(AUTO_COMPRESS_EVENT);
      expect(notifications.some((n) => n.includes("auto-compressed prior context"))).toBe(true);

      // 3. Context hook folds the 4 prior messages into 1 VCC brief and keeps the new prompt
      const contextHandlers = handlers.get("context")!;
      const rawMessages = [
        ...branch.map((b) => b.message),
        { role: "user", content: [{ type: "text", text: "Write a Python script to parse monthly sales CSV files" }] },
      ];
      let current = rawMessages;
      for (const h of contextHandlers) {
        const res = await h({ messages: current }, ctx);
        if (res?.messages) current = res.messages;
      }
      expect(current.length).toBe(2);
      expect(JSON.stringify(current[0])).toContain(VIRTUAL_COMPACT_HEADER);
      expect(JSON.stringify(current[1])).toContain("monthly sales CSV");
    },
  );
});
