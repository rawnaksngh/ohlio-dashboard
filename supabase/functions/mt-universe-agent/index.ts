// MT Universe Agent: finds named grocery shops on OpenStreetMap for one area, stores them in
// mt_universe_stores and matches each one against the latest DCR outlet list (in_dcr / not in DCR).
// Call it once per area: POST { "city": "Delhi" }. Admins only (their sign-in token), or the service key.
import { createClient } from "npm:@supabase/supabase-js@2";

const OVERPASS = [
  "https://overpass-api.de/api/interpreter",
  "https://overpass.kumi.systems/api/interpreter",
  "https://overpass.private.coffee/api/interpreter",
];
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });

type El = { type: string; id: number; lat?: number; lon?: number; center?: { lat: number; lon: number }; tags?: Record<string, string> };

async function overpass(bbox: number[]): Promise<El[]> {
  const [s, w, n, e] = bbox;
  const q = `[out:json][timeout:120];(nwr["shop"~"^(supermarket|department_store|convenience|general)$"](${s},${w},${n},${e}););out center tags;`;
  let last = "";
  for (const url of OVERPASS) {
    try {
      const r = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded", "User-Agent": "oliohh-dashboard-universe-agent" },
        body: "data=" + encodeURIComponent(q),
      });
      if (!r.ok) { last = `${url} ${r.status}`; continue; }
      const d = await r.json();
      return (d.elements ?? []) as El[];
    } catch (err) {
      last = `${url} ${err}`;
    }
  }
  throw new Error("OpenStreetMap did not answer: " + last);
}

function address(t: Record<string, string>): string | null {
  const parts = [
    [t["addr:housenumber"], t["addr:street"]].filter(Boolean).join(" "),
    t["addr:place"], t["addr:suburb"] ?? t["addr:neighbourhood"], t["addr:city"], t["addr:postcode"],
  ].filter((x) => x && String(x).trim());
  return parts.length ? parts.join(", ") : (t["addr:full"] ?? null);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const url = Deno.env.get("SUPABASE_URL")!;
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
  const auth = req.headers.get("Authorization") ?? "";

  if (auth !== `Bearer ${service}`) {
    const asUser = createClient(url, anon, { global: { headers: { Authorization: auth } } });
    const { data: ok } = await asUser.rpc("is_admin");
    if (ok !== true) return json({ error: "Admins only. Sign in on the Admin page first." }, 403);
  }

  const db = createClient(url, service, { auth: { persistSession: false } });
  let body: { city?: string } = {};
  try { body = await req.json(); } catch { /* empty body */ }
  if (!body.city) return json({ error: "Pass { city } — one of mt_universe_cities." }, 400);

  const { data: city, error: cErr } = await db.from("mt_universe_cities").select("*").eq("city", body.city).maybeSingle();
  if (cErr || !city) return json({ error: "Unknown area: " + body.city }, 404);

  try {
    const els = await overpass((city.bbox as number[]).map(Number));
    const seen = new Set<string>();
    const rows = [];
    for (const el of els) {
      const t = el.tags ?? {};
      const name = (t.name ?? t["name:en"] ?? "").trim();
      if (!name) continue;
      const key = `${el.type}/${el.id}`;
      if (seen.has(key)) continue;
      seen.add(key);
      rows.push({
        osm_key: key, city: city.city, region: city.region, name,
        brand: t.brand ?? t.operator ?? null, shop: t.shop ?? null, address: address(t),
        lat: el.lat ?? el.center?.lat ?? null, lon: el.lon ?? el.center?.lon ?? null,
        seen_at: new Date().toISOString(),
      });
    }
    // replace this area's list with what the map shows today
    const del = await db.from("mt_universe_stores").delete().eq("city", city.city);
    if (del.error) throw del.error;
    for (let i = 0; i < rows.length; i += 500) {
      const ins = await db.from("mt_universe_stores").upsert(rows.slice(i, i + 500), { onConflict: "osm_key" });
      if (ins.error) throw ins.error;
    }
    const m = await db.rpc("mt_universe_match", { p_city: city.city });
    if (m.error) throw m.error;
    await db.from("mt_universe_runs").insert({ city: city.city, found: rows.length });
    return json({ city: city.city, found: rows.length, matched: m.data });
  } catch (err) {
    const msg = err instanceof Error ? err.message : JSON.stringify(err);
    await db.from("mt_universe_runs").insert({ city: city.city, found: 0, error: msg });
    return json({ error: msg }, 502);
  }
});
