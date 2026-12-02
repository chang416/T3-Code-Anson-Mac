/** The side chat's reply as a Markdown quote under `header`, for the main thread's composer. */
export function sideChatReplySnippet(header: string, reply: string): string {
  const quoted = reply
    .split("\n")
    .map((line) => `> ${line}`)
    .join("\n");
  return `${header}\n${quoted}`;
}

/** A draft prompt with `snippet` appended after a blank line, ending on a fresh line. */
export function appendSnippetToPrompt(existing: string, snippet: string): string {
  return existing.trim().length > 0 ? `${existing.trimEnd()}\n\n${snippet}\n` : `${snippet}\n`;
}
