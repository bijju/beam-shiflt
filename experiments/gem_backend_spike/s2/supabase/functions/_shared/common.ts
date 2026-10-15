// EXPERIMENTAL (M2C-S2). Local only. Synthetic store double; no real store, billing or credentials.
import postgres from "npm:postgres@3.4.5";

export const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
export const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
// Dedicated least-privilege login role (member of service_role, NOT bypassrls, NOT postgres).
const _base = new URL(Deno.env.get("SUPABASE_DB_URL") ?? "postgresql://postgres:x@db:5432/postgres");
const DB_URL = Deno.env.get("GEM_DB_URL") ?? `postgresql://gem_edge:gem_edge_local@${_base.host}${_base.pathname}`;
export const FAKE_STORE_SECRET = Deno.env.get("FAKE_STORE_SECRET") ?? "";
export const BINDING_KEY = Deno.env.get("BINDING_KEY") ?? "";
export const RECOVERY_PEPPER = Deno.env.get("RECOVERY_PEPPER") ?? "";

export const sql = postgres(DB_URL, { max: 8, prepare: false, idle_timeout: 20, connect_timeout: 10 });

export const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
export async function hmacHex(key: string, msg: string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", k, enc.encode(msg)));
}
export async function sha256Hex(msg: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", enc.encode(msg)));
}

/** Real Supabase Auth check (revocation-aware): resolves the bearer token to a user, or null.
 *  S2.1: /auth/v1/user also accepts a token forged with the LEGACY shared secret that carries no session, so the token must
 *  additionally name a live session of that same user (looked up locally in auth.sessions). */
export async function authUser(req: Request): Promise<{ id: string; is_anonymous: boolean } | null> {
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return null;
  const r = await fetch(`${SUPABASE_URL}/auth/v1/user`, { headers: { apikey: ANON_KEY, Authorization: auth } });
  if (!r.ok) return null;
  const u = await r.json();
  if (!u?.id) return null;
  let sid: string | undefined;
  try {
    const p = auth.slice(7).split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    sid = JSON.parse(atob(p + "=".repeat((4 - (p.length % 4)) % 4))).session_id;   // signature already verified by Auth above
  } catch { return null; }
  if (!sid || !/^[0-9a-f-]{36}$/i.test(sid)) return null;
  const live = await sql`select app.session_is_live(${u.id}::uuid, ${sid}::uuid) as ok`;
  if (!live[0].ok) return null;
  return { id: u.id, is_anonymous: !!u.is_anonymous };
}

/** null = the device was revoked by a recovery with revoke-others. */
export async function resolveAccount(uid: string): Promise<string | null> {
  const r = await sql`select app.resolve_account(${uid}::uuid) as a`;
  return (r[0].a as string | null) ?? null;
}

/** Rate-limit origin key. Kong APPENDS the TCP peer to a client-supplied X-Forwarded-For, so only the LAST hop is gateway-set
 *  (== x-real-ip locally). Every earlier hop, and forwarded / cf-connecting-ip, is client-controlled and ignored.
 *  Hosted Supabase may add further trusted hops: UNVERIFIED until staging. */
export async function originKey(req: Request): Promise<string> {
  const ip = (req.headers.get("x-forwarded-for") ?? "unknown").split(",").pop()!.trim();
  return "ip:" + (await sha256Hex(ip)).slice(0, 16);
}
export const pgMessage = (e: unknown) => (e as { message?: string })?.message ?? "UNKNOWN";
