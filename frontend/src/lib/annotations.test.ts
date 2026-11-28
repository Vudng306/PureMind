import { describe, expect, it } from "vitest";

import { CATEGORIES, CATEGORY_FOR_COLOR, hasNote } from "./annotations";
import { HIGHLIGHT_COLORS } from "./preferences";

describe("CATEGORY_FOR_COLOR", () => {
  it("gives every highlight color a category", () => {
    for (const color of HIGHLIGHT_COLORS) {
      expect(CATEGORIES).toContain(CATEGORY_FOR_COLOR[color]);
    }
  });

  // One colour per category: the reader picks a colour and the AI gets the category, with nothing left over.
  it("uses each category exactly once", () => {
    const used = HIGHLIGHT_COLORS.map((c) => CATEGORY_FOR_COLOR[c]);
    expect(new Set(used).size).toBe(HIGHLIGHT_COLORS.length);
    expect([...used].sort()).toEqual([...CATEGORIES].sort());
  });
});

// A highlight with a note is underlined in the reader instead of tinted; blank space is no note.
describe("hasNote", () => {
  it("is true only for a note with words in it", () => {
    expect(hasNote({ note: "Xem lại chương 3" })).toBe(true);
    expect(hasNote({ note: "" })).toBe(false);
    expect(hasNote({ note: "  \n " })).toBe(false);
  });
});
