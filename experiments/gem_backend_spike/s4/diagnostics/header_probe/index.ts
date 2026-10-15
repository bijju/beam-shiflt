// CONTROLLED, TEMPORARY hosted-validation diagnostic (template). NOT part of the deployable package: it lives OUTSIDE supabase/functions,
// and tests/test_s4_package.py fails if a function with this purpose is ever found there. Procedure + mandatory removal: diagnostics/README.md.
// Guard rails: (1) bearer must equal the one-time DIAG_TOKEN function secret (constant-time compare); (2) it self-expires at DIAG_EXPIRES_AT
// (epoch seconds, <= 1 h after deploy); (3) it NEVER echoes any header value, cookie, token, key or the caller's IP - it reports only
// counts, booleans and the hop index at which the tester's OWN known IP (sent in the body) appears.
const enc = new TextEncoder();
function safeEqual(a: string, b: string): boolean {
  const x = enc.encode(a), y = enc.encode(b);
  let d = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) d |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return d === 0;
}
Deno.serve(async (req) => {
  const tok = Deno.env.get("DIAG_TOKEN") ?? "", exp = Number(Deno.env.get("DIAG_EXPIRES_AT") ?? 0);
  const bearer = (req.headers.get("authorization") ?? "").replace(/^Bearer /, "");
  const nope = () => new Response(JSON.stringify({ error: "NOT_FOUND" }), { status: 404 });
  if (!tok || tok.length < 32 || !exp || Date.now() / 1000 > exp || !safeEqual(bearer, tok)) return nope();
  let mine = "";
  try { mine = String((await req.json()).my_ip ?? "").trim(); } catch { /* ignore */ }
  const hops = (req.headers.get("x-forwarded-for") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  const fromRight = mine ? hops.slice().reverse().findIndex((h) => h === mine) : -1;
  return new Response(JSON.stringify({
    xff_hop_count: hops.length,
    my_ip_hop_index_from_right: fromRight,               // 0 = last hop, -1 = not present
    x_real_ip_present: req.headers.has("x-real-ip"),
    x_real_ip_equals_last_hop: hops.length > 0 && req.headers.get("x-real-ip") === hops[hops.length - 1],
    x_real_ip_equals_my_ip: !!mine && req.headers.get("x-real-ip") === mine,
    forwarded_present: req.headers.has("forwarded"),
    cf_connecting_ip_present: req.headers.has("cf-connecting-ip"),
    true_client_ip_present: req.headers.has("true-client-ip"),
    x_forwarded_proto: req.headers.get("x-forwarded-proto") ?? null,
    expires_in_s: Math.round(exp - Date.now() / 1000),
  }), { headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
});
