// EXPERIMENTAL (M2C-S2.1). Echoes the request headers the gateway forwards, to learn which are trustworthy. Local only; never deploy.
Deno.serve((req) => {
  const h: Record<string, string> = {};
  req.headers.forEach((v, k) => { if (!/^(authorization|apikey|cookie)$/i.test(k)) h[k] = v; });
  return new Response(JSON.stringify(h), { headers: { "Content-Type": "application/json" } });
});
