/// <reference lib="esnext.disposable" />

/** The web SDK package version. */
export const VERSION = "0.1.0";

export { initializeWasm, KubeDeskWeb } from "./client";
export { WebSession } from "./session";
export { IndexedDbKeyStorage } from "./storage";
export type {
  AnnotationDelta,
  AnnotationPoint,
  AnnotationState,
  AnnotationStroke,
  AnnotationStyle,
  AnnotationUpdate,
  ClosedInfo,
  CollaborationNotice,
  CollaborationParticipant,
  CollaborationPoint,
  CollaborationPointer,
  CollaborationState,
  ConnectOptions,
  CreateOptions,
  Display,
  GroupChatJoin,
  GroupChatMessage,
  GroupChatState,
  KeyStorage,
  QualityOptions,
  SasInfo,
  SessionEvents,
  SessionState,
  Statistics,
} from "./types";
