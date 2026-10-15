// Synthetic Google-Play-style claim -> verify (HMAC-signed double) -> atomic DB fulfilment. EXPERIMENTAL.
import { authUser, BINDING_KEY, FAKE_STORE_SECRET, hmacHex, json, pgMessage, resolveAccount, sha256Hex, sql } from "../_shared/common.ts";

function b64uDecode(s: string): string {
  s = s.replace(/-/g, "+").replace(/_/g, "/");
  return atob(s + "=".repeat((4 - (s.length % 4)) % 4));
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "METHOD" });
  const user = await authUser(req);
  if (!user) return json(401, { state: "REJECTED", error: "UNAUTHENTICATED" });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json(400, { state: "REJECTED", error: "BAD_JSON" }); }
  const account = await resolveAccount(user.id);
  if (!account) return json(403, { state: "REJECTED", error: "DEVICE_REVOKED" });

  if (body.account_id && body.account_id !== account && body.account_id !== user.id)
    return json(403, { state: "REJECTED", error: "ACCOUNT_ID_MISMATCH" });

  // --- verify the receipt (the store double): payload.signature, signed with a local-only key ---
  const receipt = String(body.receipt ?? "");
  const [p64, sig] = receipt.split(".");
  if (!p64 || !sig || (await hmacHex(FAKE_STORE_SECRET, p64)) !== sig)
    return json(422, { state: "REJECTED", error: "RECEIPT_SIGNATURE_INVALID" });
  let rc: { token: string; product_id: string; binding: string; order_id: string; quantity: number; state: string };
  try { rc = JSON.parse(b64uDecode(p64)); } catch { return json(422, { state: "REJECTED", error: "RECEIPT_MALFORMED" }); }
  const tokenHash = await sha256Hex(rc.token ?? "");
  const rec = (result: string, err: string | null) =>
    sql`select app.record_verification_attempt(${account}::uuid, 'google_play', ${tokenHash}, ${result}, ${err}, 1, 0)`;

  if (rc.state === "PENDING") { await rec("pending", "PENDING"); return json(202, { state: "PENDING" }); }
  if (rc.state === "REFUNDED" || rc.state === "CANCELLED") { await rec("refunded", rc.state); return json(409, { state: "REFUNDED" }); }
  if (rc.state !== "PURCHASED") { await rec("invalid", "STATE"); return json(422, { state: "REJECTED", error: "BAD_STATE" }); }
  const expectedBinding = (await hmacHex(BINDING_KEY, account)).slice(0, 32);
  if (rc.binding !== expectedBinding) { await rec("invalid", "ACCOUNT_BINDING_FAILED"); return json(403, { state: "REJECTED", error: "ACCOUNT_BINDING_FAILED" }); }
  if (body.product_id && body.product_id !== rc.product_id) return json(422, { state: "REJECTED", error: "PRODUCT_MISMATCH" });

  // A client-sent gem count is never used; a mismatch with the catalog is treated as tampering.
  if (body.claimed_gems !== undefined) {
    const g = await sql`select gems from gem.products where product_id = ${rc.product_id}`;
    if (!g.length || g[0].gems !== body.claimed_gems) return json(422, { state: "REJECTED", error: "GEM_QUANTITY_MISMATCH" });
  }
  await rec("ok", null);
  try {
    const r = await sql`select app.fulfill_purchase(${account}::uuid, 'google_play', null, ${tokenHash}, ${rc.order_id},
      ${rc.product_id}, 'test', ${rc.quantity}::int, true) as r`;
    return json(200, { state: "FULFILLED", ...r[0].r });
  } catch (e) {
    const m = pgMessage(e);
    return json(m === "PURCHASE_OWNED_BY_OTHER_ACCOUNT" ? 409 : 422, { state: "REJECTED", error: m, verified: true });
  }
});
