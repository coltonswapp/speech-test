import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { assembleSiteScenes } from "@/lib/site-scenes/assemble";
import { requireSiteExportAccess } from "@/lib/site-scenes/auth";
import type { SiteScenesResponse } from "@/lib/site-scenes/build";
import {
  fetchJmdictRows,
  isJmdictLoaded,
  loadSiteSceneSources,
} from "@/lib/site-scenes/load";

// Read-only export of web-free scenes for the shizenapp.com build. Never
// writes to Postgres, R2 or Firebase.

const NO_STORE = { "Cache-Control": "private, no-store" };

export async function GET(request: NextRequest) {
  const denied = requireSiteExportAccess(request.headers.get("authorization"));
  if (denied) return denied;

  if (!(await isJmdictLoaded())) {
    return NextResponse.json(
      { error: "jmdict_entry is empty; run pnpm db:load-jmdict" },
      { status: 503, headers: NO_STORE }
    );
  }

  const now = new Date();
  const sources = await loadSiteSceneSources(now);
  const assembled = await assembleSiteScenes({
    sources,
    fetchRows: fetchJmdictRows,
    now,
  });
  // Allowlist the envelope too: per-scene stats stay server-side.
  const body: SiteScenesResponse = {
    generatedAt: assembled.generatedAt,
    scenes: assembled.scenes,
    skipped: assembled.skipped,
  };
  return NextResponse.json(body, { headers: NO_STORE });
}
