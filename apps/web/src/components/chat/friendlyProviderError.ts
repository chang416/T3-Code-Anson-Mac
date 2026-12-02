import type { OrchestrationV2ProviderFailureClass } from "@t3tools/contracts";
import { msg } from "gt-react";

import { m, type MessageResolver } from "../../i18n/messages";

/** A plain-language reading of a provider or server error: what happened, then what to do. */
export interface FriendlyProviderError {
  readonly summary: string;
  readonly nextStep: string;
}

interface FriendlyErrorInput {
  readonly message: string;
  readonly errorClass?: OrchestrationV2ProviderFailureClass | null | undefined;
  readonly code?: string | null | undefined;
}

type FriendlyErrorKind =
  | "verifyAccount"
  | "staleThinking"
  | "quota"
  | "busy"
  | "databaseBusy"
  | "tooLarge"
  | "permission"
  | "network"
  | "signIn";

/**
 * Which known failure an error is. The server keeps its English text, so this reads the class,
 * code and message as they arrive; the order decides overlaps (a quota 429 is not "busy").
 */
export function classifyProviderError(input: FriendlyErrorInput): FriendlyErrorKind | null {
  const text = input.message;
  const code = input.code ?? "";
  if (code === "VALIDATION_REQUIRED" || /verify your google account/i.test(text)) {
    return "verifyAccount";
  }
  if (
    code === "INVALID_THINKING_SIGNATURE" ||
    /invalid\s+[`'"]?signature[`'"]?\s+in\s+[`'"]?thinking[`'"]?\s+block/i.test(text) ||
    /saved conversation can no longer be sent/i.test(text)
  ) {
    return "staleThinking";
  }
  if (
    input.errorClass === "usage_limit" ||
    /QUOTA_EXHAUSTED|RESOURCE_EXHAUSTED/.test(code) ||
    /reached your .{0,40}quota|quota (?:exceeded|exhausted)|usage limit|rate[ -]?limit|too many requests|RESOURCE_EXHAUSTED|\b429\b/i.test(
      text,
    )
  ) {
    return "quota";
  }
  if (/SQLITE_BUSY|database is locked/i.test(text) || code === "SQLITE_BUSY") {
    return "databaseBusy";
  }
  if (
    /\b50[234]\b|\b529\b|\bUNAVAILABLE\b/.test(text) ||
    /bad gateway|gateway timeout|service unavailable|overloaded|high demand/i.test(text) ||
    code === "UNAVAILABLE"
  ) {
    return "busy";
  }
  if (
    /\b413\b|payload too large|request entity too large|prompt is too long|context length|context window exceeded|maximum context/i.test(
      text,
    )
  ) {
    return "tooLarge";
  }
  if (/\bEPERM\b|\bEACCES\b|operation not permitted/i.test(text)) {
    return "permission";
  }
  if (
    /\bECONNRESET\b|\bETIMEDOUT\b|\bECONNREFUSED\b|\bENOTFOUND\b|\bEAI_AGAIN\b|socket hang up|fetch failed|network error/i.test(
      text,
    )
  ) {
    return "network";
  }
  if (
    /\b401\b|unauthori[sz]ed|unauthenticated|invalid api key|not logged in|please (?:log|sign) in/i.test(
      text,
    )
  ) {
    return "signIn";
  }
  return null;
}

/** The plain-language summary and next step for a known error, or null to show it as it came. */
export function friendlyProviderError(
  input: FriendlyErrorInput,
  resolve: MessageResolver = m,
): FriendlyProviderError | null {
  switch (classifyProviderError(input)) {
    case "verifyAccount":
      return {
        summary: resolve(msg("Google wants you to verify this account before it keeps working.")),
        nextStep: resolve(
          msg("Open the verification link, finish signing in, then send your message again."),
        ),
      };
    case "staleThinking":
      return {
        summary: resolve(msg("The saved conversation could not be sent to the model again.")),
        nextStep: resolve(
          msg(
            "Send your message again. A fresh session starts and keeps this conversation's context.",
          ),
        ),
      };
    case "quota":
      return {
        summary: resolve(msg("This account has used up its quota for now.")),
        nextStep: resolve(
          msg("Wait for it to reset, or switch to another account or model to keep going."),
        ),
      };
    case "busy":
      return {
        summary: resolve(msg("The model's servers are too busy right now.")),
        nextStep: resolve(msg("Wait a minute and send again, or switch to another model for now.")),
      };
    case "databaseBusy":
      return {
        summary: resolve(msg("T3 Code's database was busy with another task.")),
        nextStep: resolve(
          msg("Wait a few seconds and try again. If it keeps happening, restart T3 Code."),
        ),
      };
    case "tooLarge":
      return {
        summary: resolve(msg("What was sent is too large for the model to accept.")),
        nextStep: resolve(
          msg("Remove large attachments or compact the conversation, then try again."),
        ),
      };
    case "permission":
      return {
        summary: resolve(msg("The system blocked access to a file or folder.")),
        nextStep: resolve(
          msg(
            "Allow T3 Code to access that folder (on a Mac: System Settings, Privacy & Security, Full Disk Access), then try again.",
          ),
        ),
      };
    case "network":
      return {
        summary: resolve(msg("The connection dropped before the reply finished.")),
        nextStep: resolve(msg("Check your internet connection, then send again.")),
      };
    case "signIn":
      return {
        summary: resolve(msg("This provider's sign-in is missing or has expired.")),
        nextStep: resolve(msg("Sign in to this provider again in Settings, then retry.")),
      };
    case null:
      return null;
  }
}
