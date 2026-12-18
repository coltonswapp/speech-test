/** Katakana → hiragana. Leaves ー, kanji and everything else untouched. */
export function toHiragana(text: string): string {
  let out = "";
  for (const char of text) {
    const code = char.codePointAt(0)!;
    // ァ (U+30A1) … ヶ (U+30F6) map 0x60 down; ヷ-ヺ have no hiragana twin.
    out +=
      code >= 0x30a1 && code <= 0x30f6
        ? String.fromCodePoint(code - 0x60)
        : char;
  }
  return out;
}

const KANA_ONLY_RE = /^[ぁ-ゟァ-ヿー〜]+$/u;

/** True when every character is hiragana, katakana or a long-vowel mark. */
export function isKanaOnly(text: string): boolean {
  return KANA_ONLY_RE.test(text);
}
