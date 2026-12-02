/**
 * Folds a reply's closing source list ("依據", "來源", "Sources"...) into a collapsed
 * `<details>`, so a long citation tail does not bury the answer above it.
 * Plain closing sentences after the list (a sign-off, a follow-up question) stay visible.
 */

// The heading line alone: `## 依據`, `**依據：**`, `依據：`, `Sources:`.
const SOURCES_HEADING =
  /^\s{0,3}(?:#{1,6}\s+)?(?:\*\*|__)?\s*(依據|來源|參考來源|資料來源|參考資料|Sources|References)\s*(?:\*\*|__)?\s*[：:]?\s*(?:\*\*|__)?\s*$/i;
const LIST_ITEM = /^\s*(?:[-*+]|\d+[.)])\s+/;
// An indented line continues the list item above it.
const CONTINUATION = /^\s{2,}\S/;
const BLOCK_START = /^\s{0,3}(?:#{1,6}\s|```|~~~|<details|\|)/i;
const FENCE_OPEN = /^\s{0,3}(`{3,}|~{3,})/;
const FENCE_CLOSE = /^\s{0,3}(`{3,}|~{3,})\s*$/;
// Shorter lists stay open: folding them saves little.
const MIN_ITEMS = 3;

/** Whether `lines` end inside an unclosed code fence (``` or ~~~, any length ≥ 3). */
function endsInsideFence(lines: ReadonlyArray<string>): boolean {
  let open: { readonly char: string; readonly length: number } | null = null;
  for (const line of lines) {
    if (open === null) {
      const fence = FENCE_OPEN.exec(line);
      if (fence) open = { char: fence[1]![0]!, length: fence[1]!.length };
      continue;
    }
    const close = FENCE_CLOSE.exec(line);
    if (close && close[1]![0] === open.char && close[1]!.length >= open.length) open = null;
  }
  return open !== null;
}

/** Index just past the list that starts at `start`, allowing blank lines between items. */
function listEnd(lines: ReadonlyArray<string>, start: number): number {
  let end = start;
  let index = start;
  while (index < lines.length) {
    const line = lines[index]!;
    if (LIST_ITEM.test(line) || (end > start && CONTINUATION.test(line))) {
      index += 1;
      end = index;
    } else if (line.trim() === "") {
      index += 1;
    } else {
      break;
    }
  }
  return end;
}

const cache = new Map<string, string>();
const CACHE_LIMIT = 200;

export function foldTrailingSources(markdown: string): string {
  const cached = cache.get(markdown);
  if (cached !== undefined) return cached;
  const folded = fold(markdown);
  if (cache.size >= CACHE_LIMIT) cache.delete(cache.keys().next().value!);
  cache.set(markdown, folded);
  return folded;
}

function fold(markdown: string): string {
  const lines = markdown.trimEnd().split("\n");
  let heading = -1;
  for (let index = lines.length - 1; index >= 0; index -= 1) {
    if (SOURCES_HEADING.test(lines[index]!)) {
      heading = index;
      break;
    }
  }
  if (heading < 0) return markdown;

  // A heading inside an open code fence is code, not a heading.
  if (endsInsideFence(lines.slice(0, heading))) return markdown;

  let start = heading + 1;
  while (start < lines.length && lines[start]!.trim() === "") start += 1;
  const end = listEnd(lines, start);
  const body = lines.slice(start, end);
  const tail = lines.slice(end);
  while (tail.length > 0 && tail[0]!.trim() === "") tail.shift();
  // More sections after the list mean it is not the closing source list.
  if (tail.some((line) => BLOCK_START.test(line) || LIST_ITEM.test(line))) return markdown;
  const items = body.filter((line) => LIST_ITEM.test(line)).length;
  if (items < MIN_ITEMS) return markdown;

  const label = lines[heading]!.match(SOURCES_HEADING)![1];
  return [
    ...lines.slice(0, heading),
    "",
    "<details>",
    `<summary>${label}（${items} 筆）</summary>`,
    "",
    ...body,
    "",
    "</details>",
    "",
    ...(tail.length > 0 ? [...tail, ""] : []),
  ].join("\n");
}
