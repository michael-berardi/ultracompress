import type { UltraCompressCompactResult } from "./compact-hook";
import type { AgentLikeMessage } from "./transforms";

export interface AutoCompressSettings {
  enabled: boolean;
  minPriorTokens: number;
  minPriorTurns: number;
  threshold: number;
  minNewPromptTokens: number;
  maxWeightedContainment: number;
  minSavingsPct: number;
  summaryMaxBytes: number;
}

export const DEFAULT_AUTO_COMPRESS: AutoCompressSettings = {
  enabled: true,
  minPriorTokens: 1500,
  minPriorTurns: 1,
  threshold: 0.65,
  minNewPromptTokens: 3,
  maxWeightedContainment: 0.20,
  minSavingsPct: 25,
  summaryMaxBytes: 8192,
};

export interface TopicShiftDecision {
  should_compress: boolean;
  confidence: number;
  reason: string;
  similarity: number;
  prior_tokens_est: number;
  prior_turns: number;
  keep_user_turns: number;
}

export interface AutoCompressCliResult {
  should_compress: boolean;
  decision: TopicShiftDecision;
  compacted: UltraCompressCompactResult | null;
}

export interface VirtualCompactionState {
  summary: string;
  /** Number of non-system messages folded away at the time of the shift. */
  priorNonSystemCount: number;
  /** Number of raw branch entries (message/compaction) already accounted for. */
  priorBranchEntryCount: number;
  tokensBefore: number;
  tokensAfter: number;
  savingsPct: number;
  reason: string;
  createdAt: number;
}

export const AUTO_COMPRESS_EVENT = "ultracompress:auto_compact";
export const VIRTUAL_COMPACT_HEADER =
  "[Context compacted by UltraCompress on topic shift — earlier unrelated turns folded. Use ultracompress_recall if any earlier detail is needed.]";

export function normalizeAutoCompressSettings(raw: unknown): AutoCompressSettings {
  const out: AutoCompressSettings = { ...DEFAULT_AUTO_COMPRESS };
  if (raw === null || typeof raw !== "object") return out;
  const obj = raw as Record<string, unknown>;
  if (typeof obj.enabled === "boolean") out.enabled = obj.enabled;
  if (typeof obj.minPriorTokens === "number" && Number.isFinite(obj.minPriorTokens)) {
    out.minPriorTokens = Math.max(200, Math.floor(obj.minPriorTokens));
  }
  if (typeof obj.minPriorTurns === "number" && Number.isFinite(obj.minPriorTurns)) {
    out.minPriorTurns = Math.max(1, Math.floor(obj.minPriorTurns));
  }
  if (typeof obj.threshold === "number" && Number.isFinite(obj.threshold)) {
    out.threshold = Math.max(0.1, Math.min(0.99, obj.threshold));
  }
  if (typeof obj.minNewPromptTokens === "number" && Number.isFinite(obj.minNewPromptTokens)) {
    out.minNewPromptTokens = Math.max(1, Math.floor(obj.minNewPromptTokens));
  }
  if (typeof obj.maxWeightedContainment === "number" && Number.isFinite(obj.maxWeightedContainment)) {
    out.maxWeightedContainment = Math.max(0.05, Math.min(0.8, obj.maxWeightedContainment));
  }
  if (typeof obj.minSavingsPct === "number" && Number.isFinite(obj.minSavingsPct)) {
    out.minSavingsPct = Math.max(0, Math.min(95, obj.minSavingsPct));
  }
  if (typeof obj.summaryMaxBytes === "number" && Number.isFinite(obj.summaryMaxBytes)) {
    out.summaryMaxBytes = Math.max(1024, Math.min(65536, Math.floor(obj.summaryMaxBytes)));
  }
  return out;
}

export function isAutoCompressEnvDisabled(env: NodeJS.ProcessEnv = process.env): boolean {
  const raw = env.ULTRACOMPRESS_AUTO_COMPRESS?.trim().toLowerCase();
  return raw === "0" || raw === "false" || raw === "off" || raw === "no";
}

export interface BranchEntryLike {
  type?: string;
  id?: string;
  summary?: string;
  firstKeptEntryId?: string;
  message?: { role?: string; content?: unknown; timestamp?: number };
}

/** Count active non-system messages in the branch after the newest compaction. */
export function countActiveNonSystemMessages(branchEntries: readonly BranchEntryLike[]): number {
  let lastCompaction = -1;
  for (let i = branchEntries.length - 1; i >= 0; i--) {
    if (branchEntries[i]?.type === "compaction") {
      lastCompaction = i;
      break;
    }
  }
  if (lastCompaction < 0) {
    return branchEntries.filter(
      (e) => e?.type === "message" && e.message?.role !== "system",
    ).length;
  }
  const comp = branchEntries[lastCompaction];
  const firstKept = comp?.firstKeptEntryId ?? "";
  // Compaction itself projects 1 non-system summary message.
  let count = 1;
  if (firstKept) {
    let found = false;
    for (let i = 0; i < lastCompaction; i++) {
      const e = branchEntries[i];
      if (e?.id === firstKept) found = true;
      if (found && e?.type === "message" && e.message?.role !== "system") count++;
    }
  }
  for (let i = lastCompaction + 1; i < branchEntries.length; i++) {
    const e = branchEntries[i];
    if (e?.type === "message" && e.message?.role !== "system") count++;
  }
  return count;
}

/** Build stdin payload for `ultracompress auto-compress`, honoring any active virtual compaction boundary. */
export function buildAutoCompressStdin(
  branchEntries: readonly BranchEntryLike[],
  newPrompt: string,
  opts: {
    settings: AutoCompressSettings;
    virtualState: VirtualCompactionState | null;
    tokensBefore?: number;
  },
): Record<string, unknown> {
  const filtered = branchEntries.filter((e) => e?.type === "message" || e?.type === "compaction");
  const sliceStart = opts.virtualState ? Math.min(opts.virtualState.priorBranchEntryCount, filtered.length) : 0;
  const activeEntries = filtered.slice(sliceStart);

  let previousSummary: string | undefined = opts.virtualState?.summary;
  if (!previousSummary) {
    for (let i = filtered.length - 1; i >= 0; i--) {
      if (filtered[i]?.type === "compaction" && typeof filtered[i]?.summary === "string") {
        previousSummary = filtered[i].summary;
        break;
      }
    }
  }

  return {
    entries: activeEntries,
    newPrompt,
    ...(typeof opts.tokensBefore === "number" && !opts.virtualState ? { tokensBefore: opts.tokensBefore } : {}),
    ...(previousSummary ? { previousSummary } : {}),
    policy: "vcc",
    vision: "off",
    summaryMaxBytes: opts.settings.summaryMaxBytes,
    autoCompress: {
      enabled: opts.settings.enabled,
      minPriorTokens: opts.settings.minPriorTokens,
      minPriorTurns: opts.settings.minPriorTurns,
      threshold: opts.settings.threshold,
      minNewPromptTokens: opts.settings.minNewPromptTokens,
      maxWeightedContainment: opts.settings.maxWeightedContainment,
      minSavingsPct: opts.settings.minSavingsPct,
    },
  };
}

/**
 * Replace folded pre-shift messages in `event.messages` with the compact VCC
 * brief while keeping all system messages and all post-shift messages intact.
 */
export function applyVirtualCompaction(
  messages: readonly AgentLikeMessage[],
  state: VirtualCompactionState | null,
): AgentLikeMessage[] | null {
  if (!state || !state.summary || state.priorNonSystemCount <= 0) return null;

  const systems: AgentLikeMessage[] = [];
  const nonSystems: AgentLikeMessage[] = [];
  for (const m of messages) {
    if (m.role === "system") systems.push(m);
    else nonSystems.push(m);
  }
  if (nonSystems.length <= state.priorNonSystemCount) return null;

  const briefMsg: AgentLikeMessage = {
    role: "user",
    content: [{ type: "text", text: `${VIRTUAL_COMPACT_HEADER}\n\n${state.summary}` }],
  };
  const kept = nonSystems.slice(state.priorNonSystemCount);
  return [...systems, briefMsg, ...kept];
}

export function formatAutoCompressNotice(rc: UltraCompressCompactResult, reason: string): string {
  const s = rc.stats;
  const k = (n: number) => (n >= 1000 ? `${(n / 1000).toFixed(1)}k` : String(n));
  const label =
    reason === "explicit_topic_switch"
      ? "topic switch"
      : reason === "project_switch"
        ? "project switch"
        : "unrelated task";
  return `ultracompress: auto-compressed prior context (${label}) · ${k(s.tokens_before_est)} → ${k(s.tokens_after_est)} tok (-${s.savings_pct.toFixed(0)}%)`;
}
