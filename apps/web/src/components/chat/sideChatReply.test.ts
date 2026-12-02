import { describe, expect, it } from "vite-plus/test";

import { appendSnippetToPrompt, sideChatReplySnippet } from "./sideChatReply";

describe("sideChatReplySnippet", () => {
  it("quotes every line of the reply under the header", () => {
    expect(sideChatReplySnippet("From side chat (Plan):", "First line\n\nSecond line")).toBe(
      "From side chat (Plan):\n> First line\n> \n> Second line",
    );
  });
});

describe("appendSnippetToPrompt", () => {
  it("starts an empty draft with the snippet", () => {
    expect(appendSnippetToPrompt("  \n", "> hi")).toBe("> hi\n");
  });

  it("keeps the existing draft and separates the snippet with a blank line", () => {
    expect(appendSnippetToPrompt("Draft text \n", "> hi")).toBe("Draft text\n\n> hi\n");
  });
});
