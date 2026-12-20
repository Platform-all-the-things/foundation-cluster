// Trust-domain keys fetched from a JWKS URL (the SPIRE OIDC discovery provider's /keys), cached, and refreshed when
// the cache is old or a token names a key id we have not seen (key rotation needs no restart). A fetch failure keeps
// serving the last good keys for at most maxStaleMs, then the service refuses everything (fail closed).
export function jwksFromUrl(url, { fetchImpl = fetch, ttlMs = 300_000, minRefreshMs = 10_000, maxStaleMs = 3_600_000, now = () => Date.now() } = {}) {
  let keys = null, fetchedAt = 0, lastTry = -Infinity;
  async function refresh() {
    lastTry = now();
    const r = await fetchImpl(url, { signal: AbortSignal.timeout(5000) });
    if (!r.ok) throw new Error(`jwks endpoint answered ${r.status}`);
    const body = await r.json();
    if (!Array.isArray(body.keys) || !body.keys.length) throw new Error("jwks endpoint returned no keys");
    keys = body; fetchedAt = now();
  }
  return {
    refresh,
    // Call before exchange(): refreshes when there are no keys, they are old, or kid is unknown (rate limited).
    async ensure(kid) {
      const stale = !keys || now() - fetchedAt > ttlMs;
      const unknown = kid && keys && !keys.keys.some((k) => k.kid === kid);
      if ((stale || unknown) && now() - lastTry >= minRefreshMs) { try { await refresh(); } catch { /* keep serving the last good keys until maxStale */ } }
    },
    get() {
      if (!keys || now() - fetchedAt > maxStaleMs) throw Object.assign(new Error("no current trust keys"), { error: "temporarily_unavailable", status: 503 });
      return keys;
    },
  };
}
