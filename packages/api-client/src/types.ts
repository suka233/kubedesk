/** Wire types for the server HTTP API v1. Timestamps are RFC 3339 UTC strings. */

export type Role = "admin" | "user";

export type Scope =
  | "devices:read"
  | "devices:write"
  | "sessions:create"
  | "sessions:read"
  | "addressbook:read"
  | "addressbook:write"
  | "audit:read"
  | "admin";

export const ALL_SCOPES: readonly Scope[] = [
  "devices:read",
  "devices:write",
  "sessions:create",
  "sessions:read",
  "addressbook:read",
  "addressbook:write",
  "audit:read",
  "admin",
];

export interface Page<T> {
  items: T[];
  next_cursor: string | null;
}

export interface PageParams {
  limit?: number | undefined;
  cursor?: string | undefined;
}

// ---------------------------------------------------------------- auth

export interface User {
  id: string;
  username: string;
  display_name: string;
  role: Role;
  disabled: boolean;
  totp_enabled: boolean;
  /** Present on the current session's account when the server reports its trust. */
  admin_trusted?: boolean;
  /** True for the current session issued via a one-time administrator sign-in link. */
  admin_login_link?: boolean;
  created_at: string;
  last_login_at: string | null;
}

export interface Tokens {
  access_token: string;
  refresh_token: string;
  /** Access token lifetime in seconds. */
  expires_in: number;
}

export interface LoginRequest {
  username: string;
  password: string;
  totp?: string | undefined;
}

export interface LoginResponse extends Tokens {
  user: User;
}

export interface TotpSetup {
  secret: string;
  otpauth_url: string;
}

export interface SetupStatus {
  needs_admin: boolean;
}

// ---------------------------------------------------------------- users

export interface CreateUserRequest {
  username: string;
  password: string;
  role: Role;
  display_name: string;
}

export interface UpdateUserRequest {
  role?: Role;
  display_name?: string;
  disabled?: boolean;
  /** Resets the password when present. */
  password?: string;
}

// ---------------------------------------------------------------- devices

export type Platform = "windows" | "macos" | "linux" | "android" | "ios" | "web" | (string & {});

export interface DeviceOwner {
  id: string;
  username: string;
}

export interface Device {
  id: string;
  name: string;
  alias: string | null;
  platform: Platform;
  os_version: string;
  app_version: string;
  fingerprint: string;
  online: boolean;
  pending_approval: boolean;
  last_seen_at: string | null;
  owner: DeviceOwner | null;
  group_id: string | null;
  tags: string[];
  created_at: string;
}

export interface DeviceFilter extends PageParams {
  q?: string | undefined;
  online?: boolean | undefined;
  pending?: boolean | undefined;
  group_id?: string | undefined;
  tag?: string | undefined;
  owner_id?: string | undefined;
}

export interface UpdateDeviceRequest {
  alias?: string | null;
  group_id?: string | null;
  tags?: string[];
  /** Admin only. */
  owner_id?: string | null;
}

// ---------------------------------------------------------------- groups & tags

export interface Group {
  id: string;
  name: string;
  description: string;
  device_count: number;
}

export interface GroupInput {
  name: string;
  description: string;
}

export interface TagCount {
  tag: string;
  count: number;
}

// ---------------------------------------------------------------- address books

export interface AddressBook {
  id: string;
  name: string;
  shared_with: string[];
}

export interface AddressBookInput {
  name: string;
  shared_with: string[];
}

export interface AddressBookEntry {
  id: string;
  device_id: string;
  alias: string;
  tags: string[];
  note: string;
  /** The server never stores passwords. */
  password_hint: null;
}

export interface AddressBookEntryInput {
  device_id: string;
  alias: string;
  tags: string[];
  note: string;
}

// ---------------------------------------------------------------- policies

/** Device permissions for casting, using a second screen and sharing input. Default to allowed. */
export const NEARBY_PERMISSION_KEYS = [
  "cast_send",
  "cast_receive",
  "second_screen",
  "kvm",
] as const;

/** A nearby permission key inside a policy's permissions object. */
export type NearbyPermissionKey = (typeof NEARBY_PERMISSION_KEYS)[number];

export type PermissionKey =
  | "view"
  | "input"
  | "clipboard"
  | "file"
  | "audio"
  | "voice"
  | "camera"
  | "terminal"
  | "tunnel"
  | "restart"
  | "agent"
  | NearbyPermissionKey;

/** Permissions for remote control sessions. */
export const PERMISSION_KEYS: readonly PermissionKey[] = [
  "view",
  "input",
  "clipboard",
  "file",
  "audio",
  "voice",
  "camera",
  "terminal",
  "tunnel",
  "restart",
  "agent",
];

export type RecordingMode = "off" | "ask" | "always";

export interface Policy {
  allow_password_auth: boolean;
  require_approval: boolean;
  allow_unattended: boolean;
  /**
   * Warn at the device when a controller it has never seen asks to connect, and hold the Allow
   * button for a few seconds. Defaults to true.
   */
  fraud_warnings: boolean;
  permissions: Record<PermissionKey, boolean>;
  /** Minutes of inactivity before a session is dropped; 0 disables the timeout. */
  idle_disconnect_minutes: number;
  recording: RecordingMode;
}

// ---------------------------------------------------------------- sessions & audit

export type ConnectionPath = "direct" | "relay";

export interface Session {
  id: string;
  controller: { device_id?: string; user?: DeviceOwner };
  device_id: string;
  path: ConnectionPath;
  started_at: string;
  ended_at?: string | null;
  bytes: number;
}

export interface SessionFilter extends PageParams {
  active?: boolean | undefined;
}

export type AuditType =
  | "login"
  | "login_failed"
  | "session_start"
  | "session_end"
  | "file_transfer"
  | "device_registered"
  | "id_conflict"
  | "policy_changed"
  | "agent_action"
  | "admin_action";

export const AUDIT_TYPES: readonly AuditType[] = [
  "login",
  "login_failed",
  "session_start",
  "session_end",
  "file_transfer",
  "device_registered",
  "id_conflict",
  "policy_changed",
  "agent_action",
  "admin_action",
];

export interface AuditEvent {
  id: string;
  at: string;
  type: AuditType;
  actor: { user_id?: string; device_id?: string; agent_token_id?: string };
  device_id?: string;
  detail: Record<string, unknown>;
}

export interface AuditFilter extends PageParams {
  type?: AuditType | undefined;
  actor?: string | undefined;
  device_id?: string | undefined;
  /** RFC 3339 lower bound. */
  from?: string | undefined;
  /** RFC 3339 upper bound. */
  to?: string | undefined;
}

// ---------------------------------------------------------------- webhooks & agent tokens

export interface Webhook {
  id: string;
  url: string;
  events: AuditType[];
  /** Present only in the response that creates the webhook. */
  secret?: string;
}

export interface WebhookInput {
  url: string;
  events: AuditType[];
  secret?: string | undefined;
}

export interface AgentToken {
  id: string;
  name: string;
  scopes: Scope[];
  device_ids: string[];
  expires_at: string | null;
  created_at: string;
  last_used_at: string | null;
}

export interface AgentTokenInput {
  name: string;
  scopes: Scope[];
  device_ids: string[];
  expires_at: string | null;
}

/** The plaintext `token` is returned exactly once, when the token is created. */
export interface CreatedAgentToken extends AgentToken {
  token: string;
}

// ---------------------------------------------------------------- settings & server info

export type RegistrationMode = "open" | "approval" | "closed";

export interface TrustedIssuer {
  issuer: string;
  jwks_url: string;
}

export interface ServerSettings {
  server_name: string;
  public_url: string;
  relay_bandwidth_kbps: number;
  registration_mode: RegistrationMode;
  trusted_issuers: TrustedIssuer[];
}

export interface ServerInfo {
  version: string;
  server_key: string;
  fingerprint: string;
}
