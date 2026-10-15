// M2C-S4 STAGING CANDIDATE. Shared Edge helpers. Synthetic store double only; no real store, billing or credentials.
// Fail-closed by construction: a missing secret or an unreachable limiter/JWKS is a 5xx, never an "allow".
import postgres from "npm:postgres@3.4.5";
import { createRemoteJWKSet, jwtVerify } from "npm:jose@5.9.6";

const need = (k: string): string => {
  const v = Deno.env.get(k);
  if (!v) throw new Error(`MISSING_SECRET:${k}`);   // names only, never values
  return v;
};
const opt = (k: string): string | undefined => Deno.env.get(k) || undefined;

export const SUPABASE_URL = need("SUPABASE_URL");                 // auto-injected, internal base URL of the project
export const PUBLISHABLE_KEY = need("GEM_PUBLISHABLE_KEY");       // sb_publishable_... (public by design, NOT a secret)
export const JWT_ISSUER = need("GEM_JWT_ISSUER");                 // the externally visible https://<ref>.supabase.co/auth/v1
const DB_URL = need("GEM_DB_URL");                                // gem_edge login (never postgres / service_role)
export const ORIGIN_PEPPER = need("ORIGIN_PEPPER");               // keyed HMAC pepper for network-origin / install-id subjects
export const RECOVERY_PEPPER = need("RECOVERY_PEPPER");
export const FAKE_STORE_SECRET = opt("FAKE_STORE_SECRET") ?? "";  // synthetic store double only
export const BINDING_KEY = opt("BINDING_KEY") ?? "";
/** Secret API key (sb_secret_...): ONLY register-device reads it, lazily, for the Auth admin API. */
export const secretKey = (): string => need("GEM_SECRET_KEY");

export const sql = postgres(DB_URL, { max: 8, prepare: false, idle_timeout: 20, connect_timeout: 10 });

export const json = (status: number, body: unknown, extra: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...extra } });

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
export async function hmacHex(key: string, msg: string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", k, enc.encode(msg)));
}
export async function sha256Hex(msg: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", enc.encode(msg)));
}

/** Method + content-type + size guard. Returns a parsed JSON object or a ready Response. Unknown fields are ignored by callers. */
export async function readJson(req: Request, maxBytes = 8192): Promise<Record<string, unknown> | Response> {
  if (req.method !== "POST") return json(405, { error: "METHOD" });
  if (!(req.headers.get("content-type") ?? "").toLowerCase().startsWith("application/json")) return json(415, { error: "CONTENT_TYPE" });
  const text = await req.text();
  if (text.length > maxBytes) return json(413, { error: "TOO_LARGE" });
  try {
    const v = JSON.parse(text || "{}");
    return v && typeof v === "object" && !Array.isArray(v) ? v : json(400, { error: "BAD_JSON" });
  } catch { return json(400, { error: "BAD_JSON" }); }
}

const jwks = createRemoteJWKSet(new URL(`${SUPABASE_URL}/auth/v1/.well-known/jwks.json`), {
  headers: { apikey: PUBLISHABLE_KEY }, cooldownDuration: 30_000, cacheMaxAge: 600_000, timeoutDuration: 5_000,
});

export type AuthResult = { ok: true; id: string; sid: string } | { ok: false; status: 401 | 503 };

/** Asymmetric-only session authentication, with NO network hop to /auth/v1/user:
 *  1. the bearer must verify against the project's JWKS with an ASYMMETRIC algorithm (HS256 / none are refused, so a leaked or legacy
 *     shared secret cannot mint a token this function accepts, whatever the project's legacy-key setting is);
 *  2. issuer, audience and expiry are checked; `role` must be authenticated (never anon / service keys);
 *  3. the token's `session_id` must be a live auth.sessions row of that same user and the device must not be revoked.
 *  JWKS unreachable => 503 (fail closed), never "allow". */
export async function authUser(req: Request): Promise<AuthResult> {
  const h = req.headers.get("Authorization") ?? "";
  if (!h.startsWith("Bearer ") || h.length > 4096) return { ok: false, status: 401 };
  let payload;
  try {
    ({ payload } = await jwtVerify(h.slice(7), jwks, { algorithms: ["ES256", "RS256"], issuer: JWT_ISSUER, audience: "authenticated" }));
  } catch (e) {
    const code = (e as { code?: string })?.code ?? "";
    console.error("jwt verify failed", code, (e as Error)?.name);   // error class only; never the token
    if (code === "ERR_JWKS_TIMEOUT" || code === "ERR_JOSE_GENERIC" || (e as Error)?.name === "TypeError") return { ok: false, status: 503 };
    return { ok: false, status: 401 };
  }
  const uid = String(payload.sub ?? ""), sid = String(payload.session_id ?? "");
  const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  if (payload.role !== "authenticated" || !uuid.test(uid) || !uuid.test(sid)) return { ok: false, status: 401 };
  try {
    const live = await sql`select app.session_is_live(${uid}::uuid, ${sid}::uuid) as ok`;
    return live[0].ok ? { ok: true, id: uid, sid } : { ok: false, status: 401 };
  } catch (e) { console.error("session lookup failed", pgMessage(e)); return { ok: false, status: 503 }; }
}

/** null = the device was revoked (lost-device recovery with revoke-others). */
export async function resolveAccount(uid: string): Promise<string | null> {
  const r = await sql`select app.resolve_account(${uid}::uuid) as a`;
  return (r[0].a as string | null) ?? null;
}

/** Network-origin subject: HMAC(ORIGIN_PEPPER, ip) — the raw address never leaves this function and is never stored or logged.
 *  Only the LAST X-Forwarded-For hop is used (the local gateway APPENDS the TCP peer; every earlier hop is client-controlled).
 *  Hosted proxy-chain behaviour is UNVERIFIED: a missing header maps to ONE shared bucket (fail closed, never "unlimited"). */
export async function originKey(req: Request): Promise<string> {
  const xff = req.headers.get("x-forwarded-for") ?? "";
  const ip = xff.split(",").pop()!.trim() || "no-origin";
  return "o1:" + (await hmacHex(ORIGIN_PEPPER, "ip|" + ip));        // "o1" = pepper version, lets a rotation drop old keys
}
/** Optional install-id subject. A client-chosen random UUID: forgeable and resettable by design — a soft, third dimension only. */
export async function installKey(req: Request): Promise<string | null> {
  const v = req.headers.get("x-install-id") ?? "";
  return /^[0-9a-f-]{36}$/i.test(v) ? "i1:" + (await hmacHex(ORIGIN_PEPPER, "install|" + v.toLowerCase())) : null;
}
export const pgMessage = (e: unknown) => (e as { message?: string })?.message ?? "UNKNOWN";
