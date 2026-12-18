import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import { requireSiteExportAccess } from "./auth";
import { morphologyForTokens } from "./morphology";
import { isPublicPath } from "@/lib/studio-auth";

const TOKEN = "site-export-token-aaaaaaaa";

describe("requireSiteExportAccess", () => {
  it("returns 503 when SITE_EXPORT_TOKEN is unset", async () => {
    const response = requireSiteExportAccess(`Bearer ${TOKEN}`, undefined);
    assert.equal(response?.status, 503);
    assert.equal(response?.headers.get("Cache-Control"), "private, no-store");
    assert.equal(requireSiteExportAccess(`Bearer ${TOKEN}`, "  ")?.status, 503);
  });

  it("returns 401 for a missing or wrong token", () => {
    assert.equal(requireSiteExportAccess(null, TOKEN)?.status, 401);
    assert.equal(requireSiteExportAccess("Bearer ", TOKEN)?.status, 401);
    assert.equal(requireSiteExportAccess(`Bearer ${TOKEN}x`, TOKEN)?.status, 401);
    assert.equal(requireSiteExportAccess(TOKEN, TOKEN)?.status, 401);
  });

  it("lets the right token through", () => {
    assert.equal(requireSiteExportAccess(`Bearer ${TOKEN}`, TOKEN), null);
  });
});

describe("/api/site route files", () => {
  const root = join(process.cwd(), "app/api/site");
  const routes: string[] = [];
  const walk = (dir: string) => {
    for (const name of readdirSync(dir)) {
      const full = join(dir, name);
      if (statSync(full).isDirectory()) walk(full);
      else if (name === "route.ts") routes.push(full);
    }
  };
  walk(root);

  it("are past the Studio session gate", () => {
    assert.equal(isPublicPath("/api/site/scenes"), true);
  });

  it("every route checks SITE_EXPORT_TOKEN itself", () => {
    assert.ok(routes.length > 0);
    for (const file of routes) {
      assert.match(readFileSync(file, "utf8"), /requireSiteExportAccess\(/, file);
    }
  });
});

describe("morphologyForTokens", () => {
  const lineMorphemes = [
    { surface: "一", pos: "名詞", posDetail1: "数", basicForm: "一", reading: "イチ", start: 0, end: 1 },
    { surface: "個", pos: "名詞", posDetail1: "接尾", basicForm: "個", reading: "コ", start: 1, end: 2 },
    { surface: "食べ", pos: "動詞", posDetail1: "自立", basicForm: "食べる", reading: "タベ", start: 2, end: 4 },
    { surface: "よ", pos: "助動詞", posDetail1: "*", basicForm: "う", reading: "ヨ", start: 4, end: 5 },
  ];

  it("groups morphemes under tokens and joins their readings", () => {
    const out = morphologyForTokens({ text: "一個食べよ", tokens: ["一個", "食べよ"], lineMorphemes });
    assert.equal(out?.[0].morphemes.length, 2);
    assert.equal(out?.[1].reading, "たべよ");
  });

  it("offers no reading when a morpheme straddles the token edge", () => {
    const out = morphologyForTokens({ text: "一個食べよ", tokens: ["一個食", "べよ"], lineMorphemes });
    assert.equal(out?.[0].reading, null);
  });

  it("is null when a token is not in the line", () => {
    assert.equal(morphologyForTokens({ text: "一個", tokens: ["二個"], lineMorphemes }), null);
  });
});
