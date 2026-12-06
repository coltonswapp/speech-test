import { PostHog } from "posthog-node";

import { log } from "./log.js";

/**
 * Gemini failures sent to PostHog Error Tracking so an outage (billing, quota,
 * revoked key) alerts instead of failing quietly. Off when POSTHOG_API_KEY is unset.
 *
 * Each reason code gets its own issue via `$exception_fingerprint`, so a billing
 * outage doesn't hide inside an older, still-open quota issue.
 */

export type GeminiFailureReason =
  | "billing"
  | "auth"
  | "quota"
  | "timeout"
  | "network"
  | "server"
  | "bad_request"
  | "empty_output"
  | "bad_output"
  | "unknown";

export type GeminiFailureDetails = {
  /** HTTP status from Google, when known. */
  status?: number;
  /** Google RPC status, e.g. PERMISSION_DENIED or RESOURCE_EXHAUSTED. */
  googleStatus?: string;
  reason: GeminiFailureReason;
};

const apiKey = process.env.POSTHOG_API_KEY?.trim();
const client = apiKey
  ? new PostHog(apiKey, {
      host: process.env.POSTHOG_HOST?.trim() || "https://us.i.posthog.com",
      // Errors are rare; send each one now rather than waiting for a batch.
      flushAt: 1,
    })
  : undefined;

/** Reads status and reason from an @google/genai ApiError, a timeout, or a fetch failure. */
export function describeGeminiFailure(err: unknown): GeminiFailureDetails {
  const name = err instanceof Error ? err.name : "";
  if (name === "TimeoutError" || name === "AbortError") return { reason: "timeout" };

  const rawStatus = (err as { status?: unknown } | null)?.status;
  const status = typeof rawStatus === "number" ? rawStatus : undefined;
  const message = err instanceof Error ? err.message : String(err ?? "");
  const googleStatus = /"status":\s*"([A-Z_]+)"/.exec(message)?.[1];
  return { status, googleStatus, reason: reasonFor(status, message, err instanceof TypeError) };
}

function reasonFor(status: number | undefined, message: string, isFetchError: boolean): GeminiFailureReason {
  if (/billing|prepayment|credits are depleted/i.test(message)) return "billing";
  if (status === 429) return "quota";
  if (status === 401 || status === 403) return "auth";
  if (/API_KEY_INVALID|API key not valid|API key expired/i.test(message)) return "auth";
  if (status !== undefined && status >= 500) return "server";
  if (status !== undefined && status >= 400) return "bad_request";
  if (isFetchError) return "network";
  return "unknown";
}

/** Drops anything that looks like an API key before the message leaves the server. */
export function scrubSecrets(text: string): string {
  return text.replace(/([?&]key=)[^&\s"']+/gi, "$1[redacted]").replace(/AIza[0-9A-Za-z_-]{20,}/g, "[redacted]");
}

/**
 * Sends one `$exception` and waits for it to leave, so Cloud Run's CPU throttling
 * after the response can't strand it. Never throws.
 */
export async function captureGeminiFailure(
  err: unknown,
  context: {
    details: GeminiFailureDetails;
    model: string;
    feature: string;
    route: string;
    /** Hashed user id, never the raw uid. */
    distinctId: string;
    latencyMs?: number;
  },
): Promise<void> {
  if (!client) return;
  const { details, model, feature, route, distinctId, latencyMs } = context;
  const cause = err instanceof Error && err.cause !== undefined ? err.cause : err;
  const message = scrubSecrets(cause instanceof Error ? cause.message : String(cause ?? "Gemini failure"));
  const error = new Error(`Gemini ${details.reason}${details.status ? ` (HTTP ${details.status})` : ""}: ${message.slice(0, 500)}`);
  error.name = "GeminiError";
  try {
    await client.captureExceptionImmediate(error, {
      distinctId,
      properties: {
        $exception_fingerprint: `gemini:gateway:${details.reason}`,
        surface: "gateway",
        reason: details.reason,
        status: details.status,
        google_status: details.googleStatus,
        model,
        feature,
        route,
        latency_ms: latencyMs,
      },
    });
  } catch (captureErr) {
    log("WARNING", "posthog capture failed", { error: (captureErr as Error).message });
  }
}

export async function shutdownErrorTracking(): Promise<void> {
  await client?.shutdown(2000).catch(() => {});
}
