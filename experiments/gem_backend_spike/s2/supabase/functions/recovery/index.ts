// Recovery-code issue/redeem. 160-bit code, HMAC-peppered hash, single use + rotation. EXPERIMENTAL.
// S2.1: redeem is ONE database transaction (app.redeem_and_link): eligibility, consume, rotate and link commit together.
import { authUser, hmacHex, json, originKey, pgMessage, RECOVERY_PEPPER, resolveAccount, sql } from "../_shared/common.ts";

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
const STATUS: Record<string, number> = { RATE_LIMITED: 429, INVALID_CODE: 400 };

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "METHOD" });
  const user = await authUser(req);
  if (!user) return json(401, { error: "UNAUTHENTICATED" });
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json(400, { error: "BAD_JSON" }); }

  if (body.action === "issue") {
    const account = await resolveAccount(user.id);
    if (!account) return json(403, { error: "DEVICE_REVOKED" });
    const code = genCode();
    await sql`select app.create_recovery_code(${account}::uuid, ${await hashCode(code)})`;
    return json(200, { code }); // plaintext shown once; only the hash is stored
  }
  if (body.action === "redeem") {
    const clientKey = await originKey(req);
    const newCode = genCode();
    try {
      const r = await sql`select app.redeem_and_link(${await hashCode(String(body.code ?? ""))}, ${await hashCode(newCode)},
        ${clientKey}, ${user.id}::uuid, ${body.revoke_others === true}) as r`;
      const res = r[0].r as { ok: boolean; error?: string; consumed: boolean };
      if (!res.ok) return json(STATUS[res.error ?? ""] ?? 409, { ok: false, error: res.error, consumed: false });
      return json(200, { ok: true, new_code: newCode });
    } catch (e) {
      // Unexpected failure: the single transaction rolled back, so the code is NOT consumed and no link exists.
      console.error("redeem failed", pgMessage(e));
      return json(500, { ok: false, error: "RECOVERY_FAILED", consumed: false });
    }
  }
  return json(400, { error: "UNKNOWN_ACTION" });
});
