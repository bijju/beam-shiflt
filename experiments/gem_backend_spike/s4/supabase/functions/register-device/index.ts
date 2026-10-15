// STAGING CANDIDATE sign-up door. With Auth's public sign-up AND anonymous sign-ins CLOSED (config / dashboard), this is the only way an
// account is created. Order: independent gate (fails CLOSED) -> Auth admin create (secret key) -> password sign-in -> session.
// The throwaway password is never returned, stored or logged; the request body and every client header except the two read in
// _shared/common.ts are ignored (no attacker-chosen email / uid / password / role).
import { installKey, json, originKey, pgMessage, PUBLISHABLE_KEY, readJson, secretKey, SUPABASE_URL, sql } from "../_shared/common.ts";

const num = (k: string, d: number) => { const n = Number(Deno.env.get(k)); return Number.isFinite(n) && n > 0 ? Math.floor(n) : d; };
const ORIGIN_MAX = num("SIGNUP_ORIGIN_MAX", 10), DEVICE_MAX = num("SIGNUP_DEVICE_MAX", 5), GLOBAL_MAX = num("SIGNUP_GLOBAL_MAX", 300);

Deno.serve(async (req) => {
  const body = await readJson(req, 1024);                      // must be tiny JSON; its content is ignored
  if (body instanceof Response) return body;
  let key: string;
  try { key = secretKey(); } catch { console.error("register-device misconfigured"); return json(503, { error: "UNAVAILABLE" }); }
  const origin = await originKey(req), install = await installKey(req);
  let gate: { allowed: boolean; reason?: string; retry_after_s?: number };
  try {
    gate = (await sql`select app.signup_gate(${origin}, ${install}, ${ORIGIN_MAX}, ${DEVICE_MAX}, ${GLOBAL_MAX}) as g`)[0].g;
  } catch (e) { console.error("gate unavailable", pgMessage(e)); return json(503, { error: "UNAVAILABLE" }); }   // fail closed
  if (!gate.allowed) {
    return json(429, { error: "SIGNUP_LIMITED", reason: gate.reason, retry_after_s: gate.retry_after_s }, { "Retry-After": String(gate.retry_after_s ?? 60) });
  }
  const password = crypto.randomUUID() + crypto.randomUUID();
  const email = `${crypto.randomUUID()}@device.invalid`;
  const admin = { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" };
  const t8 = () => AbortSignal.timeout(8000);
  try {
    const c = await fetch(`${SUPABASE_URL}/auth/v1/admin/users`, { method: "POST", headers: admin, signal: t8(),
      body: JSON.stringify({ email, password, email_confirm: true }) });
    if (!c.ok) return json(502, { error: "CREATE_FAILED" });
    const uid = (await c.json()).id as string;
    const t = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, { method: "POST", signal: t8(),
      headers: { apikey: PUBLISHABLE_KEY, "Content-Type": "application/json" }, body: JSON.stringify({ email, password }) });
    if (!t.ok) {
      await fetch(`${SUPABASE_URL}/auth/v1/admin/users/${uid}`, { method: "DELETE", headers: admin, signal: t8() });   // no orphan on failure
      return json(502, { error: "SESSION_FAILED" });
    }
    const s = await t.json();
    return json(200, { access_token: s.access_token, refresh_token: s.refresh_token, expires_in: s.expires_in, user: { id: s.user.id } });
  } catch (e) { console.error("register failed", (e as Error).name); return json(502, { error: "UNAVAILABLE" }); }
});
