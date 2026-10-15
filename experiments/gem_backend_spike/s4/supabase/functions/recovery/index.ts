// Recovery codes, two SEPARATE flows (S4):
//   lost_device : issue_lost_device (pre-issued, 365 d)  / redeem_lost_device (explicit acknowledgement, revokes other devices by default)
//   add_device  : issue_add_device  (15 min, optional consent to keep sessions) / redeem_add_device
// 160-bit codes, HMAC-peppered hash (plaintext shown once, never stored), single use. Every redeem is ONE database transaction.
import { authUser, hmacHex, json, originKey, pgMessage, readJson, RECOVERY_PEPPER, resolveAccount, sql } from "../_shared/common.ts";

const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
function genCode(): string {
  const b = crypto.getRandomValues(new Uint8Array(20));
  let bits = 0, val = 0, out = "";
  for (const x of b) {
    val = ((val << 8) | x) & 0xfffff;
    bits += 8;
    while (bits >= 5) { out += B32[(val >>> (bits - 5)) & 31]; bits -= 5; }
  }
  return out.match(/.{4}/g)!.join("-");
}
const normalise = (c: string) => c.toUpperCase().replace(/\s+/g, "").replace(/-/g, "");
const hashCode = (c: string) => hmacHex(RECOVERY_PEPPER, normalise(c));
const CODE_RE = /^[A-Z2-7]{32}$/;
const STATUS: Record<string, number> = { RATE_LIMITED: 429, INVALID_CODE: 400, ACK_REQUIRED: 400, CONSENT_REQUIRED: 409, DEVICE_REVOKED: 403 };

Deno.serve(async (req) => {
  const body = await readJson(req, 2048);
  if (body instanceof Response) return body;
  const a = await authUser(req);
  if (!a.ok) return json(a.status, { error: a.status === 401 ? "UNAUTHENTICATED" : "UNAVAILABLE" });
  const action = String(body.action ?? "");

  try {
    if (action === "issue_lost_device" || action === "issue_add_device") {
      const account = await resolveAccount(a.id);
      if (!account) return json(403, { error: "DEVICE_REVOKED" });
      const purpose = action === "issue_lost_device" ? "lost_device" : "add_device";
      const code = genCode();
      const r = (await sql`select app.issue_recovery_code(${account}::uuid, ${a.id}::uuid, ${purpose}, ${await hashCode(code)},
        null, ${purpose === "add_device" && body.keep_other_sessions === true}) as r`)[0].r as { ok: boolean; error?: string; retry_after_s?: number; expires_in_s?: number };
      if (!r.ok) return json(429, { ok: false, error: r.error, retry_after_s: r.retry_after_s });
      return json(200, { code, purpose, expires_in_s: r.expires_in_s });     // plaintext shown once; only the hash is stored
    }
    if (action === "redeem_lost_device" || action === "redeem_add_device") {
      const raw = normalise(String(body.code ?? ""));
      const origin = await originKey(req);
      const keep = body.keep_other_sessions === true;
      let r: { ok: boolean; error?: string; consumed: boolean };
      let newCode: string | null = null;
      // A malformed code is still routed through the DB so the attempt is counted against the limits.
      const h = CODE_RE.test(raw) ? await hashCode(raw) : "malformed";
      if (action === "redeem_lost_device") {
        newCode = genCode();
        r = (await sql`select app.redeem_lost_device(${h}, ${await hashCode(newCode)}, ${origin}, ${a.id}::uuid,
          ${body.acknowledge === true}, ${keep}) as r`)[0].r;
      } else {
        r = (await sql`select app.redeem_add_device(${h}, ${origin}, ${a.id}::uuid, ${keep}) as r`)[0].r;
      }
      if (!r.ok) return json(STATUS[r.error ?? ""] ?? 409, { ok: false, error: r.error, consumed: false });
      return json(200, newCode ? { ok: true, new_code: newCode } : { ok: true });
    }
    return json(400, { error: "UNKNOWN_ACTION" });
  } catch (e) {
    // Unexpected failure: the single transaction rolled back, so no code is consumed and no link/revocation exists.
    console.error("recovery failed", pgMessage(e));
    return json(500, { ok: false, error: "RECOVERY_FAILED", consumed: false });
  }
});
