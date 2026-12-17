import { createClient, NEARBY_PERMISSION_KEYS } from "@kubedesk/api-client";
import { expect, test } from "vitest";
import { db } from "./db";
import { issueTokens } from "./handlers";

function asAdmin() {
  const admin = db.users.find((user) => user.role === "admin");
  if (!admin) throw new Error("Expected a seeded administrator");
  const baseUrl = new URL("/api/v1", window.location.href).href;
  const tokens = issueTokens(admin);
  const client = createClient({ baseUrl });
  client.tokens.set(tokens);
  return { client, baseUrl, tokens };
}

test("nearby permissions round-trip on global and group policies and appear in audit records", async () => {
  const { client } = asAdmin();
  const initial = await client.policies.getGlobal();
  for (const key of NEARBY_PERMISSION_KEYS) expect(initial.permissions[key]).toBe(true);

  const global = {
    ...initial,
    permissions: { ...initial.permissions, cast_send: false, second_screen: false },
  };
  await expect(client.policies.putGlobal(global)).resolves.toEqual(global);
  await expect(client.policies.getGroup("g_hq")).rejects.toMatchObject({ status: 404 });

  const group = {
    ...initial,
    permissions: { ...initial.permissions, cast_receive: false, kvm: false },
  };
  await expect(client.policies.putGroup("g_hq", group)).resolves.toEqual(group);
  await expect(client.policies.getGroup("g_hq")).resolves.toEqual(group);
  await expect(client.policies.getGlobal()).resolves.toEqual(global);

  const { items } = await client.audit.list({ type: "policy_changed" });
  expect(items.map((event) => event.detail)).toEqual(
    expect.arrayContaining([
      { group_id: null, policy: global },
      { group_id: "g_hq", policy: group },
    ]),
  );
});

test("an older policy request gets nearby defaults and keeps an explicit denial", async () => {
  const { client, baseUrl, tokens } = asAdmin();
  const initial = await client.policies.getGlobal();
  const {
    cast_receive: _receive,
    second_screen: _screen,
    kvm: _kvm,
    ...permissions
  } = initial.permissions;
  const response = await fetch(`${baseUrl}/policies/global`, {
    method: "PUT",
    headers: {
      Authorization: `Bearer ${tokens.access_token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ ...initial, permissions: { ...permissions, cast_send: false } }),
  });
  expect(response.status).toBe(200);
  const expected = { ...initial, permissions: { ...initial.permissions, cast_send: false } };
  await expect(response.json()).resolves.toEqual(expected);
  await expect(client.policies.getGlobal()).resolves.toEqual(expected);
});
