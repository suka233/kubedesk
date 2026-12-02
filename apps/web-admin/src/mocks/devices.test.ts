import { createClient } from "@kubedesk/api-client";
import { expect, test } from "vitest";
import { db } from "./db";
import { issueTokens } from "./handlers";

test("approval clears the mock pending filter without assigning an owner", async () => {
  const admin = db.users.find((user) => user.role === "admin");
  const member = db.users.find((user) => user.role === "user");
  if (!admin || !member) throw new Error("Expected seeded accounts");

  const client = createClient({ baseUrl: new URL("/api/v1", window.location.href).href });
  client.tokens.set(issueTokens(admin));
  const { items: pending } = await client.devices.list({ pending: true });
  const [device] = pending;
  if (!device) throw new Error("Expected a pending device");
  expect(pending.every((item) => item.pending_approval)).toBe(true);
  expect(device.owner).toBeNull();

  client.tokens.set(issueTokens(member));
  await expect(client.approveDevice(device.id)).rejects.toMatchObject({ status: 403 });

  client.tokens.set(issueTokens(admin));
  await client.approveDevice(device.id);
  await expect(client.devices.get(device.id)).resolves.toMatchObject({
    owner: null,
    pending_approval: false,
  });
  const approved = await client.devices.list({ pending: false });
  expect(approved.items.map((item) => item.id)).toContain(device.id);
  expect(db.audit[0]?.detail.action).toBe("device_approved");
});
