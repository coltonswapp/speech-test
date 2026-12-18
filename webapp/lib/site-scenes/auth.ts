import { timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";

/**
 * GET /api/site/* accepts only `Authorization: Bearer <SITE_EXPORT_TOKEN>`:
 * the shizenapp.com build. Studio sessions, the agent bearer and app users
 * are deliberately not accepted (unlike requirePublicContentAccess).
 *
 * 503 when the env var is unset, 401 for a missing or wrong token, null when
 * the request may proceed.
 */
export function requireSiteExportAccess(
  authorization: string | null,
  expected: string | undefined = process.env.SITE_EXPORT_TOKEN
): NextResponse | null {
  const token = expected?.trim();
  if (!token) {
    return NextResponse.json(
      { error: "Site export is not configured" },
      { status: 503, headers: { "Cache-Control": "private, no-store" } }
    );
  }
  const given = authorization?.startsWith("Bearer ")
    ? authorization.slice(7).trim()
    : "";
  const a = Buffer.from(given);
  const b = Buffer.from(token);
  if (!given || a.length !== b.length || !timingSafeEqual(a, b)) {
    return NextResponse.json(
      { error: "Unauthorized" },
      { status: 401, headers: { "Cache-Control": "private, no-store" } }
    );
  }
  return null;
}
