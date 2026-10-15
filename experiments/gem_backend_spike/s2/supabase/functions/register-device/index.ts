// EXPERIMENTAL (M2C-S2.1). Independent, server-enforced device sign-up gate: the ONLY way to create an account once Auth's own
// public sign-up/anonymous endpoints are closed. Creates a throwaway password user (synthetic address, no PII) with the
// Auth admin API, signs it in and returns the session; the password is never returned or stored.
import { ANON_KEY, json, originKey, pgMessage, SUPABASE_URL, sql } from "../_shared/common.ts";

const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const CLIENT_MAX = Number(Deno.env.get("SIGNUP_CLIENT_MAX") ?? 10);
const GLOBAL_MAX = Number(Deno.env.get("SIGNUP_GLOBAL_MAX") ?? 300);

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "METHOD" });
  const key = await originKey(req);
  let gate: { allowed: boolean; reason?: string; retry_after_s?: number };
  try {
    gate = (await sql`select app.signup_gate(${key}, ${CLIENT_MAX}, ${GLOBAL_MAX}) as g`)[0].g;
  } catch (e) { console.error(pgMessage(e)); return json(503, { error: "GATE_UNAVAILABLE" }); }   // fail closed
  if (!gate.allowed) {
    return new Response(JSON.stringify({ error: "SIGNUP_LIMITED", reason: gate.reason, retry_after_s: gate.retry_after_s }),
      { status: 429, headers: { "Content-Type": "application/json", "Retry-After": String(gate.retry_after_s) } });
  }
  const password = crypto.randomUUID() + crypto.randomUUID();
  const email = `${crypto.randomUUID()}@device.invalid`;
  const admin = { apikey: SERVICE_KEY, Authorization: `Bearer ${SERVICE_KEY}`, "Content-Type": "application/json" };
  const c = await fetch(`${SUPABASE_URL}/auth/v1/admin/users`, { method: "POST", headers: admin,
    body: JSON.stringify({ email, password, email_confirm: true }) });
  if (!c.ok) return json(502, { error: "CREATE_FAILED" });
  const uid = (await c.json()).id as string;
  const t = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=password`, { method: "POST",
    headers: { apikey: ANON_KEY, "Content-Type": "application/json" }, body: JSON.stringify({ email, password }) });
  if (!t.ok) {
    await fetch(`${SUPABASE_URL}/auth/v1/admin/users/${uid}`, { method: "DELETE", headers: admin });   // no orphan on failure
    return json(502, { error: "SESSION_FAILED" });
  }
  const s = await t.json();
  return json(200, { access_token: s.access_token, refresh_token: s.refresh_token, user: { id: s.user.id } });
});
