import "server-only";
import { PostHog } from "posthog-node";

/**
 * Studio Gemini failures → PostHog Error Tracking, same project as the app and
 * the LLM gateway. Off when POSTHOG_API_KEY is unset (local dev, previews).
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
  | "unknown";

let client: PostHog | null | undefined;

function posthog(): PostHog | null {
  if (client !== undefined) return client;
  const apiKey = process.env.POSTHOG_API_KEY?.trim();
  client = apiKey
    ? new PostHog(apiKey, {
        host: process.env.POSTHOG_HOST?.trim() || "https://us.i.posthog.com",
        // Serverless: the function may freeze right after the response, so
        // never leave an event waiting in a batch.
        flushAt: 1,
      })
    : null;
  return client;
}

function reasonFor(status: number | undefined, body: string): GeminiFailureReason {
  if (/billing|prepayment|credits are depleted/i.test(body)) return "billing";
  if (status === 429) return "quota";
  if (status === 401 || status === 403) return "auth";
  if (/API_KEY_INVALID|API key not valid|API key expired/i.test(body)) return "auth";
  if (status !== undefined && status >= 500) return "server";
  if (status !== undefined && status >= 400) return "bad_request";
  return "unknown";
}

/** Drops anything that looks like an API key before the message leaves the server. */
function scrubSecrets(text: string): string {
  return text
    .replace(/([?&]key=)[^&\s"']+/gi, "$1[redacted]")
    .replace(/AIza[0-9A-Za-z_-]{20,}/g, "[redacted]");
}

/** Sends one `$exception` and waits for it to leave. Never throws. */
async function captureGeminiFailure(params: {
  feature: string;
  model: string;
  reason: GeminiFailureReason;
  status?: number;
  message: string;
}): Promise<void> {
  const ph = posthog();
  if (!ph) return;
  const { feature, model, reason, status } = params;
  const googleStatus = /"status":\s*"([A-Z_]+)"/.exec(params.message)?.[1];
  const error = new Error(
    `Gemini ${reason}${status ? ` (HTTP ${status})` : ""}: ${scrubSecrets(params.message).slice(0, 500)}`
  );
  error.name = "GeminiError";
  try {
    await ph.captureExceptionImmediate(error, {
      distinctId: "studio-server",
      properties: {
        $exception_fingerprint: `gemini:studio:${reason}`,
        surface: "studio",
        reason,
        status,
        google_status: googleStatus,
        model,
        feature,
        vercel_env: process.env.VERCEL_ENV,
      },
    });
  } catch (err) {
    console.warn("[posthog] capture failed:", (err as Error).message);
  }
}

/**
 * `fetch` for a Gemini `generateContent` call that reports failures to PostHog.
 * The response is returned untouched (body still readable), so callers keep
 * their own error handling. Network errors and timeouts are reported and rethrown.
 */
export async function fetchGemini(
  url: string,
  init: RequestInit,
  context: { feature: string; model: string }
): Promise<Response> {
  let response: Response;
  try {
    response = await fetch(url, init);
  } catch (err) {
    const name = err instanceof Error ? err.name : "";
    // AbortError is the caller cancelling, not a Gemini failure.
    if (name !== "AbortError") {
      await captureGeminiFailure({
        ...context,
        reason: name === "TimeoutError" ? "timeout" : "network",
        message: err instanceof Error ? err.message : String(err),
      });
    }
    throw err;
  }
  if (!response.ok) {
    const body = await response
      .clone()
      .text()
      .catch(() => "");
    await captureGeminiFailure({
      ...context,
      reason: reasonFor(response.status, body),
      status: response.status,
      message: body || response.statusText,
    });
  }
  return response;
}
