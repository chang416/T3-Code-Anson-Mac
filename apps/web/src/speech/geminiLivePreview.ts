import type { SpeechStreamText, SpeechTranscriptionOptions } from "@t3tools/contracts";
import type {
  VoiceStreamingSession,
  VoiceTranscriptionOptions,
} from "@t3tools/client-runtime/voice-input";

/** Anson 版：透過本機 ws://127.0.0.1:27461/ws/live 直連 Gemini Live 即時串流轉錄並於結束時修字。 */
const LIVE_READY_TIMEOUT_MS = 10_000;
const LIVE_FINISH_TIMEOUT_MS = 25_000;
/** 16 kHz mono PCM16 is 32 KB per second; this holds about 30 seconds. */
const MAX_PENDING_AUDIO_BYTES = 1_000_000;
const LIVE_WS_URL = "ws://127.0.0.1:27461/ws/live";

function float32ToPcm16(samples: Float32Array): ArrayBuffer {
  const buffer = new ArrayBuffer(samples.length * 2);
  const view = new DataView(buffer);
  for (let index = 0; index < samples.length; index++) {
    const sample = Math.max(-1, Math.min(1, samples[index]!));
    view.setInt16(index * 2, Math.round(sample * (sample < 0 ? 32768 : 32767)), true);
  }
  return buffer;
}

type LiveServerMessage =
  | { readonly type: "ready" }
  | { readonly type: "update"; readonly committed?: string; readonly tentative?: string }
  | { readonly type: "finished"; readonly text?: string }
  | { readonly type: "error"; readonly message?: string };

export function openGeminiLiveStream(input: {
  readonly options: SpeechTranscriptionOptions;
  readonly signal: AbortSignal;
  readonly canSend: () => boolean;
  readonly onText: (text: SpeechStreamText) => void;
  readonly onError: (error: Error) => void;
}): VoiceStreamingSession & { readonly feed: (pcm: Float32Array) => void } {
  input.signal.throwIfAborted();
  const socket = new WebSocket(LIVE_WS_URL);
  let resolveFinal!: (text: string) => void;
  let rejectFinal!: (error: Error) => void;
  const final = new Promise<string>((resolve, reject) => {
    resolveFinal = resolve;
    rejectFinal = reject;
  });
  void final.catch(() => undefined);

  let ready = false;
  let finishing = false;
  let finishSent = false;
  let closed = false;
  let pending: ArrayBuffer[] = [];
  let pendingBytes = 0;
  let readyTimer: ReturnType<typeof setTimeout> | undefined;
  let finishTimer: ReturnType<typeof setTimeout> | undefined;

  const cleanup = () => {
    pending = [];
    pendingBytes = 0;
    if (readyTimer !== undefined) clearTimeout(readyTimer);
    if (finishTimer !== undefined) clearTimeout(finishTimer);
    input.signal.removeEventListener("abort", abort);
  };

  const fail = (error: Error, notify = true) => {
    if (closed) return;
    closed = true;
    cleanup();
    rejectFinal(error);
    try {
      socket.close();
    } catch {
      // ignore close errors
    }
    if (notify) input.onError(error);
  };

  const abort = () => fail(new Error("語音轉錄已取消。"), false);

  const flush = () => {
    if (!ready || closed || finishSent) return;
    if (!input.canSend()) {
      fail(new Error("語音授權已撤銷。"));
      return;
    }
    while (pending.length > 0 && socket.readyState === WebSocket.OPEN) {
      const chunk = pending.shift()!;
      pendingBytes -= chunk.byteLength;
      socket.send(chunk);
    }
    if (finishing && pending.length === 0 && socket.readyState === WebSocket.OPEN) {
      finishSent = true;
      socket.send(JSON.stringify({ type: "finish" }));
    }
  };

  socket.addEventListener("open", () => {
    if (closed) return;
    if (!input.canSend()) {
      fail(new Error("語音授權已撤銷。"));
      return;
    }
    const keywords = input.options.speechCustomWords.map(({ term }) => term).filter(Boolean);
    socket.send(JSON.stringify({ type: "start", keywords }));
  });

  socket.addEventListener("message", (event) => {
    if (closed) return;
    if (typeof event.data !== "string") return;
    try {
      const message = JSON.parse(event.data) as LiveServerMessage;
      switch (message.type) {
        case "ready":
          ready = true;
          if (readyTimer !== undefined) clearTimeout(readyTimer);
          flush();
          break;
        case "update":
          input.onText({
            committed: message.committed ?? "",
            tentative: message.tentative ?? "",
          });
          break;
        case "finished":
          closed = true;
          cleanup();
          resolveFinal((message.text ?? "").trim());
          socket.close();
          break;
        case "error":
          fail(new Error(message.message || "Gemini 即時語音轉錄失敗。"));
          break;
      }
    } catch (error) {
      fail(error instanceof Error ? error : new Error("無法解析即時語音回應。"));
    }
  });

  socket.addEventListener("close", () => {
    if (!closed) fail(new Error("即時語音連線已中斷，請重新錄音。"));
  });

  socket.addEventListener("error", () => {
    if (!closed) fail(new Error("無法連上本機 Gemini 語音服務（127.0.0.1:27461）。"));
  });

  input.signal.addEventListener("abort", abort, { once: true });
  if (input.signal.aborted) abort();
  // Anson 版：本機語音服務卡住時不要永遠轉圈。
  readyTimer = setTimeout(() => {
    if (!ready) fail(new Error("本機 Gemini 語音服務 10 秒沒有回應，請確認它有在執行後重新錄音。"));
  }, LIVE_READY_TIMEOUT_MS);

  return {
    feed: (pcm: Float32Array) => {
      if (closed || finishing || pcm.length === 0) return;
      const chunk = float32ToPcm16(pcm);
      pending.push(chunk);
      pendingBytes += chunk.byteLength;
      // Keep at most ~30 s of unsent audio; drop the oldest rather than grow without bound.
      while (pendingBytes > MAX_PENDING_AUDIO_BYTES && pending.length > 1) {
        pendingBytes -= pending.shift()!.byteLength;
      }
      flush();
    },
    finish: ({ signal: finishSignal }: VoiceTranscriptionOptions) => {
      finishing = true;
      const onFinishAbort = () => abort();
      finishSignal.addEventListener("abort", onFinishAbort, { once: true });
      finishTimer = setTimeout(() => {
        fail(new Error("Gemini 語音轉錄逾時（25 秒沒有結果），請重新錄音。"));
      }, LIVE_FINISH_TIMEOUT_MS);
      flush();
      return final.finally(() => finishSignal.removeEventListener("abort", onFinishAbort));
    },
  };
}
