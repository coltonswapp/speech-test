import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { requirePublicContentAccess } from "@/lib/client-auth";
import {
  listPublicCurriculumUnits,
  listPublicDialogueCollections,
} from "@/lib/dialogue/public-api";

export async function GET(request: NextRequest) {
  const denied = await requirePublicContentAccess(request);
  if (denied) return denied;

  const [units, collections] = await Promise.all([
    listPublicCurriculumUnits(),
    listPublicDialogueCollections(),
  ]);
  return NextResponse.json(
    { units, collections },
    {
      // Per-account now, so no shared CDN caching (a cached 200 could reach an
      // unauthenticated caller).
      headers: { "Cache-Control": "private, no-store" },
    }
  );
}
