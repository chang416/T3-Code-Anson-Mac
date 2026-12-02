import { describe, expect, it } from "vite-plus/test";

import { foldTrailingSources } from "./foldTrailingSources";

describe("foldTrailingSources", () => {
  it("folds a closing source list into details", () => {
    const folded = foldTrailingSources(
      "答案。\n\n**依據：**\n- https://a.example/1\n- https://a.example/2\n- 憑記憶，未查證\n",
    );
    expect(folded).toBe(
      "答案。\n\n\n<details>\n<summary>依據（3 筆）</summary>\n\n- https://a.example/1\n- https://a.example/2\n- 憑記憶，未查證\n\n</details>\n",
    );
  });

  it("accepts a markdown heading", () => {
    expect(foldTrailingSources("x\n\n## Sources\n1. a\n2. b\n3. c")).toContain(
      "<summary>Sources（3 筆）</summary>",
    );
  });

  it("leaves short lists open", () => {
    const text = "x\n\n依據：\n- a\n- b";
    expect(foldTrailingSources(text)).toBe(text);
  });

  it("leaves an inline 依據 paragraph alone", () => {
    const text = "**依據**：年報寫穩懋可做磊晶。\n\n- a\n- b\n- c";
    expect(foldTrailingSources(text)).toBe(text);
  });

  it("does not fold when more sections follow", () => {
    const text = "依據：\n- a\n- b\n- c\n\n## 下一步\n- d";
    expect(foldTrailingSources(text)).toBe(text);
  });

  it("ignores a heading inside a code fence", () => {
    const text = "```\n依據：\n- a\n- b\n- c";
    expect(foldTrailingSources(text)).toBe(text);
  });

  it("keeps a closing sentence after the list visible", () => {
    const folded = foldTrailingSources("答案。\n\n依據：\n- a\n- b\n- c\n\n還需要我查別的嗎？");
    expect(folded).toContain("<summary>依據（3 筆）</summary>");
    expect(folded.trimEnd().endsWith("</details>\n\n還需要我查別的嗎？")).toBe(true);
  });

  it("counts four-backtick and tilde fences as code", () => {
    expect(foldTrailingSources("````\n```\n依據：\n- a\n- b\n- c")).toBe(
      "````\n```\n依據：\n- a\n- b\n- c",
    );
    const closed = "~~~\ncode\n~~~\n\n依據：\n- a\n- b\n- c";
    expect(foldTrailingSources(closed)).toContain("<details>");
  });

  it("keeps wrapped continuation lines inside the fold", () => {
    const folded = foldTrailingSources("依據：\n- a\n  續行\n- b\n- c");
    expect(folded).toContain("- a\n  續行\n- b");
  });
});
