import { describe, expect, it } from "vite-plus/test";

import { classifyProviderError, friendlyProviderError } from "./friendlyProviderError";

describe("classifyProviderError", () => {
  it.each([
    [{ message: "Google 503 UNAVAILABLE: The model is overloaded." }, "busy"],
    [{ message: "Error: 503 Service Unavailable" }, "busy"],
    [{ message: "HTTP 502 Bad Gateway" }, "busy"],
    [{ message: "HTTP 504 Gateway Timeout" }, "busy"],
    [
      {
        message: "You have reached your Antigravity quota for this period.",
        errorClass: "usage_limit" as const,
        code: "QUOTA_EXHAUSTED",
      },
      "quota",
    ],
    [{ message: "You have reached your Antigravity quota for this period." }, "quota"],
    [{ message: "429 RESOURCE_EXHAUSTED: Too many requests" }, "quota"],
    [{ message: "SQLITE_BUSY: database is locked" }, "databaseBusy"],
    [{ message: "Request failed with HTTP 413" }, "tooLarge"],
    [{ message: "EPERM: operation not permitted, open '/Users/me/file'" }, "permission"],
    [
      {
        message:
          'messages.1.content.0: Invalid `signature` in `thinking` block (request_id: "req_1")',
      },
      "staleThinking",
    ],
    [
      {
        message:
          "Antigravity's saved conversation can no longer be sent to the model. The next message starts a fresh Antigravity session with this thread's context.",
        code: "INVALID_THINKING_SIGNATURE",
      },
      "staleThinking",
    ],
    [
      {
        message: "Verify your Google account, then retry this turn.",
        errorClass: "permission_error" as const,
        code: "VALIDATION_REQUIRED",
      },
      "verifyAccount",
    ],
    [{ message: "read ECONNRESET" }, "network"],
    [{ message: "401 Unauthorized" }, "signIn"],
  ])("reads %j as %s", (input, kind) => {
    expect(classifyProviderError(input)).toBe(kind);
  });

  it("leaves unknown errors alone", () => {
    expect(classifyProviderError({ message: "Something odd happened." })).toBeNull();
    expect(friendlyProviderError({ message: "Something odd happened." })).toBeNull();
  });

  it("does not read the word unavailable in a sentence as a busy server", () => {
    expect(classifyProviderError({ message: "Antigravity is unavailable on this machine." })).toBe(
      null,
    );
  });

  it("does not read a port or path number as a status code", () => {
    expect(classifyProviderError({ message: "listen failed on port 25030" })).toBeNull();
  });
});

describe("friendlyProviderError", () => {
  it("gives a summary and a next step in English by default", () => {
    expect(friendlyProviderError({ message: "Google 503 UNAVAILABLE" })).toEqual({
      summary: "The model's servers are too busy right now.",
      nextStep: "Wait a minute and send again, or switch to another model for now.",
    });
  });
});
