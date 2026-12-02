import { afterEach, expect, test, vi } from "vitest";
import type { VideoPacket } from "./types";
import { supportedCodecs, VideoPipeline } from "./video";

afterEach(() => vi.unstubAllGlobals());

test("decoder negotiation offers only formats the browser actually accepts", async () => {
  vi.stubGlobal("VideoDecoder", {
    isConfigSupported: async ({ codec }: VideoDecoderConfig) => ({ supported: codec === "vp8" }),
  });
  expect([...(await supportedCodecs())]).toEqual([3]);
});

test("decoder saturation discards the prediction chain and waits for a keyframe", () => {
  const decoders: FakeDecoder[] = [];
  class FakeDecoder {
    state: CodecState = "unconfigured";
    decodeQueueSize = 0;
    chunks: EncodedVideoChunk[] = [];
    constructor(_options: VideoDecoderInit) {
      decoders.push(this);
    }
    configure() {
      this.state = "configured";
    }
    decode(chunk: EncodedVideoChunk) {
      this.chunks.push(chunk);
      this.decodeQueueSize++;
    }
    close() {
      this.state = "closed";
    }
  }
  vi.stubGlobal("VideoDecoder", FakeDecoder);
  vi.stubGlobal(
    "EncodedVideoChunk",
    class {
      constructor(readonly options: EncodedVideoChunkInit) {}
    },
  );
  const dropped = vi.fn(),
    keyframe = vi.fn(),
    failure = vi.fn();
  const pipeline = new VideoPipeline(vi.fn(), dropped, keyframe, failure);
  const packet: VideoPacket = {
    displayId: "1",
    codec: 2,
    keyframe: true,
    ptsUs: 0,
    width: 320,
    height: 180,
  };
  for (let i = 0; i < 5; i++)
    pipeline.push({ ...packet, keyframe: i === 0, ptsUs: i }, new Uint8Array([1]));
  expect(decoders[0]?.state).toBe("closed");
  expect(keyframe).toHaveBeenCalledOnce();
  pipeline.push({ ...packet, keyframe: false, ptsUs: 5 }, new Uint8Array([1]));
  expect(decoders).toHaveLength(1);
  pipeline.push({ ...packet, ptsUs: 6 }, new Uint8Array([1]));
  expect(decoders).toHaveLength(2);
  expect(decoders[1]?.chunks).toHaveLength(1);
  expect(failure).not.toHaveBeenCalled();
  pipeline.close();
});
