"use client";

import { useRouter } from "next/navigation";
import { useMemo, useState } from "react";
import { ExternalLinkIcon, Loader2Icon, RefreshCwIcon } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button, buttonVariants } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { IssuePanel } from "./scene-issue";
import { LocalTime } from "./local-time";
import { WORD_REASON_LABELS } from "@/lib/content-issues/labels";
import { cn } from "@/lib/utils";
import type { wordDetail } from "@/lib/content-issues/words";

type Detail = Awaited<ReturnType<typeof wordDetail>>;

const SMALL = new Set(["ゃ", "ゅ", "ょ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゎ", "ャ", "ュ", "ョ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ヮ"]);

/** Kana → morae: small ゃゅょ join the previous kana; っ, ん and ー count on their own. */
function morae(kana: string): string[] {
  const out: string[] = [];
  for (const ch of kana) {
    if (SMALL.has(ch) && out.length) out[out.length - 1] += ch;
    else out.push(ch);
  }
  return out;
}

/** Every Tokyo accent pattern for a reading, as Chirp Yomigana. */
function accentPatterns(reading: string) {
  const parts = morae(reading);
  if (!parts.length || parts.length > 14) return [];
  const patterns = [{ label: `${parts.join("")} (flat)`, hint: "Heiban [0]: rises, never drops", yomigana: "^" + parts.join("") }];
  for (let drop = 1; drop <= parts.length; drop++) {
    const head = parts.slice(0, drop).join("");
    const tail = parts.slice(drop).join("");
    const kind = drop === 1 ? "Atamadaka" : drop === parts.length ? "Odaka" : "Nakadaka";
    patterns.push({ label: `${head}↘${tail}`, hint: `${kind} [${drop}]`, yomigana: `^${head}!${tail}` });
  }
  return patterns;
}

function display(yomigana: string | null) {
  return yomigana ? yomigana.replaceAll("^", "").replaceAll("!", "↘") : null;
}

function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <>
      <dt className="text-sm text-muted-foreground">{label}</dt>
      <dd className="min-w-0 text-sm break-words">{children}</dd>
    </>
  );
}

export function WordIssue({ issue }: { issue: Detail }) {
  const router = useRouter();
  const [text, setText] = useState(issue.override?.text ?? "");
  const [yomigana, setYomigana] = useState(issue.override?.yomigana ?? "");
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState("");
  const patterns = useMemo(() => accentPatterns(issue.reading), [issue.reading]);
  const notes = issue.reports.filter((report) => report.note);
  const lookup = issue.expression || issue.reading;

  async function patch(body: unknown, label: string) {
    setBusy(label);
    setError("");
    try {
      const response = await fetch(`/api/content/issues/word-${issue.key}`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      if (!response.ok) throw new Error((await response.json().catch(() => ({}))).error ?? `HTTP ${response.status}`);
      router.refresh();
    } catch (e) {
      setError(e instanceof Error ? e.message : "Update failed");
    } finally {
      setBusy(null);
    }
  }

  const canSave = Boolean(text.trim() || yomigana.trim());
  const hasFix = Boolean(issue.override?.text || issue.override?.yomigana);
  const take = issue.override?.take ?? 0;

  return (
    <div className="grid items-start gap-6 lg:grid-cols-[minmax(0,1fr)_22rem]">
      <div className="flex min-w-0 flex-col gap-6">
        <IssuePanel title="What learners reported">
          <div className="flex flex-wrap items-center gap-2">
            <span className="text-sm font-medium">
              {issue.reportCount === 1 ? "1 report" : `${issue.reportCount} reports`}
            </span>
            {Object.entries(issue.reasonCounts).map(([reason, count]) => (
              <Badge key={reason} variant="secondary">
                {WORD_REASON_LABELS[reason] ?? reason} × {count}
              </Badge>
            ))}
          </div>
          {notes.length ? (
            <ul className="flex flex-col gap-2">
              {notes.slice(0, 10).map((report) => (
                <li key={report.id} className="border-l-2 border-border pl-3 text-sm whitespace-pre-wrap">
                  “{report.note}”{" "}
                  <span className="text-xs text-muted-foreground">
                    <LocalTime iso={report.createdAt} />
                  </span>
                </li>
              ))}
            </ul>
          ) : (
            <p className="text-sm text-muted-foreground">No notes, only reasons.</p>
          )}
        </IssuePanel>

        <IssuePanel title="What Chirp was sent">
          <dl className="grid grid-cols-[9rem_minmax(0,1fr)] gap-x-4 gap-y-2">
            <Row label="Word">
              <span lang="ja" className="text-base">{issue.expression || "—"}</span>
            </Row>
            <Row label="Reading">
              <span lang="ja">{issue.reading}</span>
            </Row>
            <Row label="Text sent">
              <span lang="ja">{issue.lastSentText ?? "—"}</span>
            </Row>
            <Row label="Pitch sent">
              <span lang="ja">{display(issue.lastSentYomigana) ?? "none (Chirp guessed)"}</span>
            </Row>
            <Row label="Voice">{issue.lastVoice?.replace("ja-JP-Chirp3-HD-", "") ?? "—"}</Row>
          </dl>
          <a
            href={`https://www.gavo.t.u-tokyo.ac.jp/ojad/search/index/word:${encodeURIComponent(lookup)}`}
            target="_blank"
            rel="noreferrer"
            className="inline-flex w-fit items-center gap-1 text-xs text-muted-foreground hover:text-foreground"
          >
            Look up the standard accent on OJAD <ExternalLinkIcon className="size-3" />
          </a>
        </IssuePanel>

        <IssuePanel title="Reports">
          <ul className="divide-y divide-border/60">
            {issue.reports.map((report) => (
              <li key={report.id} className="flex flex-wrap items-center gap-2 py-2 text-sm">
                <LocalTime iso={report.createdAt} className="text-xs tabular-nums text-muted-foreground" />
                {report.reasons.map((reason) => (
                  <Badge key={reason} variant="outline">
                    {WORD_REASON_LABELS[reason] ?? reason}
                  </Badge>
                ))}
                {report.sentYomigana ? (
                  <span className="text-xs text-muted-foreground" lang="ja">
                    pitch {display(report.sentYomigana)}
                  </span>
                ) : null}
                {report.appVersion ? (
                  <span className="text-xs text-muted-foreground">iOS app {report.appVersion}</span>
                ) : null}
              </li>
            ))}
          </ul>
        </IssuePanel>
      </div>

      <aside className="flex flex-col gap-4 lg:sticky lg:top-20">
        <IssuePanel title="Fix">
          <p className="text-xs text-muted-foreground">
            Saving makes a new clip for everyone within about a minute. Phones that already have the old
            clip pick up the new one on a later tap.
          </p>
          {issue.override ? (
            <p className="rounded-md bg-muted/40 px-3 py-2 text-sm" lang="ja">
              Live override (rev {issue.override.revision}):{" "}
              {[issue.override.text, display(issue.override.yomigana), take ? `take ${take + 1}` : null]
                .filter(Boolean)
                .join(" · ")}
            </p>
          ) : null}

          <label className="flex flex-col gap-1">
            <span className="text-xs font-medium">Pitch (Yomigana)</span>
            <Input lang="ja" value={yomigana} onChange={(e) => setYomigana(e.target.value)} placeholder="^びょ!ういん" />
            <span className="text-xs text-muted-foreground">^ starts the phrase, ! goes right after the mora where pitch drops. No ! = flat.</span>
          </label>
          {patterns.length ? (
            <div className="flex flex-wrap gap-1.5">
              {patterns.map((pattern) => (
                <button
                  key={pattern.yomigana}
                  type="button"
                  title={pattern.hint}
                  onClick={() => setYomigana(pattern.yomigana)}
                  className={cn(
                    buttonVariants({ size: "sm", variant: yomigana === pattern.yomigana ? "default" : "outline" }),
                    "h-auto px-2 py-1 text-xs"
                  )}
                  lang="ja"
                >
                  {pattern.label}
                </button>
              ))}
            </div>
          ) : null}

          <label className="flex flex-col gap-1">
            <span className="text-xs font-medium">Text to send (optional)</span>
            <Input lang="ja" value={text} onChange={(e) => setText(e.target.value)} placeholder={issue.lastSentText ?? issue.reading} />
            <span className="text-xs text-muted-foreground">Leave empty to keep sending the reading. Pitch applies to this text.</span>
          </label>

          {error ? <p className="text-sm text-destructive">{error}</p> : null}

          <div className="flex flex-col gap-2">
            <Button
              disabled={!canSave || busy !== null}
              onClick={() => patch({ override: { text: text.trim(), yomigana: yomigana.trim() }, status: "resolved" }, "save")}
            >
              {busy === "save" ? <Loader2Icon className="animate-spin" /> : null}
              Save fix and resolve
            </Button>
            {hasFix ? (
              <Button variant="outline" disabled={busy !== null} onClick={() => patch({ override: null }, "clear")}>
                {busy === "clear" ? <Loader2Icon className="animate-spin" /> : null}
                Remove override
              </Button>
            ) : null}
          </div>
        </IssuePanel>

        <IssuePanel title="Regenerate take">
          <p className="text-xs text-muted-foreground">
            Same text and pitch, new recording. Use it when the input is right but Chirp&apos;s read sounds off.
            {take ? ` This word is on take ${take + 1}.` : ""}
          </p>
          <Button variant="outline" disabled={busy !== null} onClick={() => patch({ regenerate: true }, "regenerate")}>
            {busy === "regenerate" ? <Loader2Icon className="animate-spin" /> : <RefreshCwIcon />}
            Regenerate take
          </Button>
        </IssuePanel>

        <IssuePanel title="Status">
          <div className="flex flex-wrap gap-2">
            {(issue.status === "open"
              ? [["resolved", "Resolve without a fix"], ["wontfix", "Won’t fix"], ["duplicate", "Duplicate"]]
              : [["open", "Reopen"]]
            ).map(([status, label]) => (
              <Button key={status} size="sm" variant="outline" disabled={busy !== null} onClick={() => patch({ status }, status)}>
                {busy === status ? <Loader2Icon className="animate-spin" /> : null}
                {label}
              </Button>
            ))}
          </div>
          <p className="text-xs text-muted-foreground">
            A resolved word that gets reported again reopens on its own.
          </p>
        </IssuePanel>
      </aside>
    </div>
  );
}
