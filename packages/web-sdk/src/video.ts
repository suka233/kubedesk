import type { VideoPacket } from "./types";

export const CODECS: Readonly<Record<number, string>> = {
  2: "vp09.00.10.08",
  3: "vp8",
  1: "av01.0.04M.08",
  4: "avc1.42E01E",
};

/** Probes actual browser support before offering any codec to the peer. */
export async function supportedCodecs(): Promise<Uint32Array> {
  if (typeof VideoDecoder === "undefined")
    throw new Error("This browser needs WebCodecs in a secure context");
  const supported: number[] = [];
  for (const id of [2, 3, 1, 4]) {
    try {
      const result = await VideoDecoder.isConfigSupported({
        codec: CODECS[id] as string,
        codedWidth: 320,
        codedHeight: 180,
        optimizeForLatency: true,
      });
      if (result.supported) supported.push(id);
    } catch {
      /* This codec is unavailable in the current browser. */
    }
  }
  if (supported.length === 0) throw new Error("No supported video decoder is available");
  return new Uint32Array(supported);
}

/** Keeps at most four queued decode requests and recovers only on a keyframe. */
export class VideoPipeline {
  private decoder: VideoDecoder | undefined;
  private configuration = "";
  private waitingForKeyframe = true;
  private requestedKeyframe = false;
  private generation = 0;
  private readonly pending = new Map<number, { started: number; packet: VideoPacket }>();
  private errors = 0;
  private stopped = false;

  constructor(
    private readonly output: (frame: VideoFrame, packet: VideoPacket, decodeMs: number) => void,
    private readonly dropped: (count: number) => void,
    private readonly keyframe: () => void,
    private readonly failure: (error: Error) => void,
  ) {}

  push(packet: VideoPacket, data: Uint8Array): void {
    if (this.stopped) return;
    const configuration = `${packet.displayId}/${packet.codec}/${packet.width}/${packet.height}`;
    if (configuration !== this.configuration) {
      this.reset();
      this.configuration = configuration;
    }
    if (this.decoder && this.decoder.decodeQueueSize >= 4) this.reset();
    if (this.waitingForKeyframe && !packet.keyframe) {
      this.dropped(1);
      if (!this.requestedKeyframe) {
        this.requestedKeyframe = true;
        this.keyframe();
      }
      return;
    }
    if (!this.decoder) {
      const generation = this.generation;
      this.decoder = new VideoDecoder({
        output: (frame) => {
          if (generation !== this.generation || this.stopped) {
            frame.close();
            return;
          }
          const pending = this.pending.get(frame.timestamp);
          this.pending.delete(frame.timestamp);
          if (
            !pending ||
            frame.displayWidth !== pending.packet.width ||
            frame.displayHeight !== pending.packet.height
          ) {
            frame.close();
            this.failure(new Error("Decoded dimensions differ from the authenticated frame"));
            return;
          }
          this.errors = 0;
          try {
            this.output(frame, pending.packet, performance.now() - pending.started);
          } catch (error) {
            this.failure(error instanceof Error ? error : new Error(String(error)));
          }
        },
        error: () => {
          if (generation !== this.generation || this.stopped) return;
          this.errors++;
          this.reset();
          if (this.errors >= 3)
            this.failure(new Error("Video decoder repeatedly rejected the stream"));
          else this.keyframe();
        },
      });
      try {
        this.decoder.configure({
          codec: CODECS[packet.codec] as string,
          codedWidth: packet.width,
          codedHeight: packet.height,
          optimizeForLatency: true,
        });
      } catch (error) {
        this.failure(error instanceof Error ? error : new Error(String(error)));
        return;
      }
    }
    if (this.pending.has(packet.ptsUs) || this.pending.size >= 8) {
      this.dropped(1);
      this.reset();
      this.keyframe();
      return;
    }
    this.waitingForKeyframe = false;
    this.requestedKeyframe = false;
    this.pending.set(packet.ptsUs, { started: performance.now(), packet });
    try {
      this.decoder.decode(
        new EncodedVideoChunk({
          type: packet.keyframe ? "key" : "delta",
          timestamp: packet.ptsUs,
          data: new Uint8Array(data),
        }),
      );
    } catch {
      this.reset();
      this.keyframe();
    }
  }

  reset(): void {
    this.generation++;
    if (this.decoder && this.decoder.state !== "closed") this.decoder.close();
    this.decoder = undefined;
    this.dropped(this.pending.size);
    this.pending.clear();
    this.waitingForKeyframe = true;
    this.requestedKeyframe = false;
  }

  close(): void {
    this.stopped = true;
    this.reset();
  }
}
