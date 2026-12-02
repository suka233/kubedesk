/** One socket with bounded outgoing browser buffering. */
export class SocketPort {
  private readonly socket: WebSocket;
  private expectedClose = false;
  private blockedSince: number | undefined;

  constructor(
    url: string,
    open: () => void,
    receive: (bytes: Uint8Array) => void,
    private readonly failure: (error: Error) => void,
  ) {
    this.socket = new WebSocket(url);
    this.socket.binaryType = "arraybuffer";
    this.socket.onopen = () => this.guard(open);
    this.socket.onmessage = ({ data }: MessageEvent<unknown>) =>
      this.guard(() => {
        if (!(data instanceof ArrayBuffer))
          throw new Error("Server sent a non-binary WebSocket message");
        receive(new Uint8Array(data));
      });
    this.socket.onerror = () => failure(new Error("WebSocket connection failed"));
    this.socket.onclose = () => {
      if (!this.expectedClose) failure(new Error("WebSocket ended without authenticated Close"));
    };
  }

  private guard(action: () => void): void {
    try {
      action();
    } catch (error) {
      this.failure(asError(error));
    }
  }

  pump(take: () => Uint8Array | undefined, now: number): void {
    if (this.expectedClose || this.socket.readyState !== WebSocket.OPEN) return;
    if (this.socket.bufferedAmount > 512 * 1024) {
      this.blockedSince ??= now;
      if (now - this.blockedSince > 5000)
        this.failure(new Error("WebSocket output remained blocked"));
      return;
    }
    this.blockedSince = undefined;
    for (let i = 0; i < 64 && this.socket.bufferedAmount <= 512 * 1024; i++) {
      const bytes = take();
      if (!bytes) break;
      this.socket.send(new Uint8Array(bytes));
    }
  }

  close(): void {
    if (this.expectedClose) return;
    this.expectedClose = true;
    this.socket.onopen = null;
    this.socket.onmessage = null;
    this.socket.onerror = null;
    this.socket.onclose = null;
    this.socket.close(1000, "closed");
  }
}

export function asError(value: unknown): Error {
  return value instanceof Error ? value : new Error(String(value));
}
