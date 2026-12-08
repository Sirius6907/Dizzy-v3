// imagekit-usage — live ImageKit quota + poster-CDN kill switch state.
//
// Deploy: supabase functions deploy imagekit-usage
// Env: SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (auto),
//      IMAGEKIT_PRIVATE_KEY (secret — set via `supabase secrets set`, never
//      committed), IMAGEKIT_BANDWIDTH_LIMIT_BYTES (optional, default 20GB),
//      IMAGEKIT_CRON_TOKEN (optional: lets a DB cron call this like
//      push-send's cron path).
//
// Auth: service-role/cron bearer, or a signed-in admin user's JWT
// (is_admin must be true). The private key never leaves the server.
//
// GET/POST -> {
//   configured, flagOn, autoDisabled, endpoint, periodStart, periodEnd,
//   bandwidthBytes, storageBytes, requests, limitBytes, percentUsed,
//   alertLevel: "ok" | "warn" (>=75%) | "critical" (>=95%)
// }
// Auto-off: at >=95% of the bandwidth quota the function flips
// features.imagekit_posters=false in remote_config itself (and says so),
// so a runaway proxy stops even if nobody is watching the dashboard.

import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type, apikey",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

const DEFAULT_LIMIT_BYTES = 20 * 1024 * 1024 * 1024; // free-tier bandwidth

function isoDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: cors });
  }

  const url = Deno.env.get("SUPABASE_URL") ?? "";
  const anon = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const svcKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (!url || !anon || !svcKey) {
    return json({ error: "server_env_missing" }, 500);
  }

  const auth = req.headers.get("Authorization") ?? "";
  const cronToken = Deno.env.get("IMAGEKIT_CRON_TOKEN") ?? "";
  const isCron = cronToken.length > 0 && auth === `Bearer ${cronToken}`;
  const isService = auth === `Bearer ${svcKey}` || isCron;
  if (!isService) {
    const userClient = createClient(url, anon, {
      global: { headers: { Authorization: auth } },
    });
    const { data } = await userClient.auth.getUser();
    if (!data?.user) return json({ error: "unauthorized" }, 401);
    const { data: adminFlag } = await userClient.rpc("is_admin");
    if (adminFlag !== true) return json({ error: "admin_only" }, 403);
  }

  const svc = createClient(url, svcKey);

  // Current flag + endpoint from remote_config (the same rows the app and
  // the admin dashboard read/write).
  const { data: cfgRows } = await svc
    .from("remote_config")
    .select("key,value")
    .in("key", ["features", "imagekit_endpoint"]);
  const cfg = Object.fromEntries(
    (cfgRows ?? []).map((r: { key: string; value: string }) => [r.key, r.value]),
  );
  const endpoint = String(cfg["imagekit_endpoint"] ?? "dizzyapp");
  let features: Record<string, unknown> = {};
  try {
    features = JSON.parse(String(cfg["features"] ?? "{}"));
  } catch (_) {
    features = {};
  }
  let flagOn = features["imagekit_posters"] === true;

  const privateKey = Deno.env.get("IMAGEKIT_PRIVATE_KEY") ?? "";
  if (!privateKey) {
    return json({
      configured: false,
      flagOn,
      endpoint,
      message:
        "IMAGEKIT_PRIVATE_KEY secret is not set on the server yet. " +
        "Add it with: supabase secrets set IMAGEKIT_PRIVATE_KEY=<your key> --project-ref <ref>",
    });
  }

  const now = new Date();
  const periodStart = isoDate(new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1)));
  const periodEnd = isoDate(now);

  let usage: Record<string, unknown> = {};
  try {
    const resp = await fetch(
      `https://api.imagekit.io/v1/accounts/usage?startDate=${periodStart}&endDate=${periodEnd}`,
      {
        headers: {
          Authorization: `Basic ${btoa(privateKey + ":")}`,
          "Content-Type": "application/json",
        },
      },
    );
    const text = await resp.text();
    if (!resp.ok) {
      return json({
        configured: true,
        flagOn,
        endpoint,
        upstreamError: `ImageKit usage API ${resp.status}: ${text.slice(0, 200)}`,
      });
    }
    usage = JSON.parse(text) as Record<string, unknown>;
  } catch (e) {
    return json({
      configured: true,
      flagOn,
      endpoint,
      upstreamError: `ImageKit usage fetch failed: ${String(e).slice(0, 200)}`,
    });
  }

  const num = (...vals: unknown[]): number | null => {
    for (const v of vals) {
      if (typeof v === "number" && Number.isFinite(v)) return v;
      if (typeof v === "string" && v.trim() !== "") {
        const n = Number(v);
        if (Number.isFinite(n)) return n;
      }
    }
    return null;
  };

  const bandwidthBytes = num(
    usage.bandwidth_bytes,
    usage.bandwidthBytes,
    usage.bandwidth,
  );
  const storageBytes = num(
    usage.media_library_storage_bytes,
    usage.mediaLibraryStorageBytes,
    usage.storage_bytes,
    usage.storageBytes,
  );
  const requests = num(
    usage.requests,
    usage.total_requests,
    usage.requests_count,
    usage.request_count,
  );

  const limitParsed = Number(
    Deno.env.get("IMAGEKIT_BANDWIDTH_LIMIT_BYTES") ?? "",
  );
  const limitBytes =
    Number.isFinite(limitParsed) && limitParsed > 0
      ? limitParsed
      : DEFAULT_LIMIT_BYTES;
  const percentUsed =
    bandwidthBytes != null ? (bandwidthBytes / limitBytes) * 100 : null;
  const alertLevel =
    percentUsed == null ? "ok" : percentUsed >= 95 ? "critical" : percentUsed >= 75 ? "warn" : "ok";

  // Auto-off safety net: at >=95% quota, flip the poster CDN off server-side
  // so a runaway proxy stops even with nobody watching the dashboard.
  let autoDisabled = false;
  if (alertLevel === "critical" && flagOn) {
    try {
      const next = { ...features, imagekit_posters: false };
      await svc
        .from("remote_config")
        .update({ value: JSON.stringify(next) })
        .eq("key", "features");
      flagOn = false;
      autoDisabled = true;
    } catch (e) {
      console.error("[imagekit-usage] auto-off failed:", e);
    }
  }

  return json({
    configured: true,
    flagOn,
    autoDisabled,
    endpoint,
    periodStart,
    periodEnd,
    bandwidthBytes,
    storageBytes,
    requests,
    limitBytes,
    percentUsed: percentUsed == null ? null : Math.round(percentUsed * 10) / 10,
    alertLevel,
    checkedAt: new Date().toISOString(),
  });
});
