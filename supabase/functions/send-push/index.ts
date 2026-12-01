// Supabase Edge Function: send-push
// Dispatches encrypted wake-up notifications (APNs / FCM HTTP v1) to a paired
// partner WITHOUT ever inspecting plaintext message or location content.
//
// Android clients in mainland China rely primarily on the foreground service's
// persistent Supabase Realtime WebSocket (zero-GMS, zero-cost) and use this
// function as an optional wake-up fallback for iOS APNs or killed processes.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const ALLOWED_CATEGORIES = new Set([
  "auto_report",
  "chat",
  "emergency",
  "sensitive",
  "plugin_ext",
] as const);

type AllowedCategory =
  | "auto_report"
  | "chat"
  | "emergency"
  | "sensitive"
  | "plugin_ext";

interface PushRequest {
  couple_id: string;
  category: AllowedCategory;
  event_id: string;
  ciphertext_b64?: string;
  nonce_b64?: string;
  mac_b64?: string;
}

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_PUSH_CIPHERTEXT_LEN = 4096;
const MAX_PUSH_META_LEN = 128;

function jsonResponse(payload: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function extractBearerJwt(authHeader: string | null): string | null {
  if (!authHeader) return null;
  const match = /^Bearer\s+(\S+)$/i.exec(authHeader.trim());
  return match ? match[1] : null;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return jsonResponse({ error: "Method Not Allowed" }, 405);
  }

  const jwt = extractBearerJwt(req.headers.get("Authorization"));
  if (!jwt) {
    return jsonResponse({ error: "Missing or malformed Bearer token" }, 401);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!supabaseUrl || !supabaseAnonKey) {
    return jsonResponse({ error: "Server Supabase env misconfigured" }, 500);
  }

  const supabase = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: `Bearer ${jwt}` } },
  });

  // Explicitly pass extracted JWT to avoid relying solely on ambient session state
  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser(jwt);

  if (userError || !user) {
    return jsonResponse({ error: "Unauthorized" }, 401);
  }

  // Safely parse & validate JSON request body
  let rawBody: unknown;
  try {
    rawBody = await req.json();
  } catch {
    return jsonResponse({ error: "Invalid JSON request body" }, 400);
  }

  if (!rawBody || typeof rawBody !== "object" || Array.isArray(rawBody)) {
    return jsonResponse({ error: "Request body must be a JSON object" }, 400);
  }

  const candidate = rawBody as Record<string, unknown>;
  const coupleId = typeof candidate.couple_id === "string"
    ? candidate.couple_id.trim()
    : "";
  const eventId = typeof candidate.event_id === "string"
    ? candidate.event_id.trim()
    : "";
  const category = typeof candidate.category === "string"
    ? candidate.category.trim()
    : "";

  if (!UUID_RE.test(coupleId) || !UUID_RE.test(eventId)) {
    return jsonResponse({ error: "Invalid couple_id or event_id" }, 400);
  }

  if (!ALLOWED_CATEGORIES.has(category as AllowedCategory)) {
    return jsonResponse({ error: "Unsupported push category" }, 400);
  }

  const ciphertextB64 = candidate.ciphertext_b64 === undefined
    ? ""
    : candidate.ciphertext_b64;
  const nonceB64 = candidate.nonce_b64 === undefined ? "" : candidate.nonce_b64;
  const macB64 = candidate.mac_b64 === undefined ? "" : candidate.mac_b64;

  if (
    typeof ciphertextB64 !== "string" ||
    ciphertextB64.length > MAX_PUSH_CIPHERTEXT_LEN
  ) {
    return jsonResponse(
      {
        error:
          `ciphertext_b64 must be a string <= ${MAX_PUSH_CIPHERTEXT_LEN} chars`,
      },
      400,
    );
  }

  if (
    typeof nonceB64 !== "string" ||
    nonceB64.length > MAX_PUSH_META_LEN ||
    typeof macB64 !== "string" ||
    macB64.length > MAX_PUSH_META_LEN
  ) {
    return jsonResponse({ error: "Invalid nonce_b64 or mac_b64" }, 400);
  }

  const body: PushRequest = {
    couple_id: coupleId,
    category: category as AllowedCategory,
    event_id: eventId,
    ciphertext_b64: ciphertextB64,
    nonce_b64: nonceB64,
    mac_b64: macB64,
  };

  // Verify caller is an active member of couple_id via RLS
  const { data: couple, error: coupleError } = await supabase
    .from("couples")
    .select("id, user_a, user_b, status")
    .eq("id", body.couple_id)
    .eq("status", "active")
    .maybeSingle();

  if (coupleError || !couple) {
    return jsonResponse({ error: "Couple not active" }, 403);
  }

  if (couple.user_a !== user.id && couple.user_b !== user.id) {
    return jsonResponse({ error: "Caller is not a couple member" }, 403);
  }

  // Verify event_id genuinely exists in encrypted_events and belongs to caller & couple_id
  const { data: eventRow, error: eventError } = await supabase
    .from("encrypted_events")
    .select("id, couple_id, sender_id, category")
    .eq("id", body.event_id)
    .eq("couple_id", body.couple_id)
    .eq("sender_id", user.id)
    .eq("category", body.category)
    .maybeSingle();

  if (eventError || !eventRow) {
    return jsonResponse(
      { error: "Referenced event does not exist or is not owned by caller" },
      403,
    );
  }

  const partnerId = couple.user_a === user.id ? couple.user_b : couple.user_a;
  if (!partnerId) {
    return jsonResponse({ status: "no_partner" }, 200);
  }

  const { data: partnerProfile } = await supabase
    .from("profiles")
    .select("device_platform, push_token")
    .eq("id", partnerId)
    .maybeSingle();

  if (!partnerProfile?.push_token) {
    return jsonResponse({
      status: "skipped",
      reason: "partner_uses_realtime_only",
    });
  }

  // Note: Only opaque ciphertext + category metadata are forwarded.
  // iOS UNNotificationServiceExtension decrypts locally using App Group Keychain.
  const isEmergency = body.category === "emergency";
  const payloadSummary = {
    target_platform: partnerProfile.device_platform,
    priority: isEmergency ? "high" : "normal",
    mutable_content: true,
    fallback_title: isEmergency ? "紧急联系！" : "绿了么",
    fallback_body: isEmergency
      ? "另一半正在紧急联系你，请立即查看"
      : "另一半有一条加密动态",
    encrypted_data: {
      event_id: body.event_id,
      category: body.category,
      ciphertext_b64: body.ciphertext_b64 ?? "",
      nonce_b64: body.nonce_b64 ?? "",
      mac_b64: body.mac_b64 ?? "",
    },
  };

  // Real FCM HTTP v1 relay (requires explicit FCM_PROJECT_ID + FCM_ACCESS_TOKEN).
  const fcmProjectId = Deno.env.get("FCM_PROJECT_ID")?.trim() ?? "";
  const fcmAccessToken = Deno.env.get("FCM_ACCESS_TOKEN")?.trim() ?? "";
  if (
    partnerProfile.device_platform === "android" &&
    fcmProjectId.length > 0 &&
    fcmAccessToken.length > 0
  ) {
    try {
      const fcmRes = await fetch(
        `https://fcm.googleapis.com/v1/projects/${
          encodeURIComponent(fcmProjectId)
        }/messages:send`,
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${fcmAccessToken}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            message: {
              token: partnerProfile.push_token,
              android: { priority: isEmergency ? "HIGH" : "NORMAL" },
              notification: {
                title: payloadSummary.fallback_title,
                body: payloadSummary.fallback_body,
              },
              data: payloadSummary.encrypted_data,
            },
          }),
        },
      );
      if (!fcmRes.ok) {
        return jsonResponse(
          {
            status: "dispatch_failed",
            provider: "fcm_v1",
            upstream_status: fcmRes.status,
          },
          502,
        );
      }
      return jsonResponse({
        status: "dispatched",
        provider: "fcm_v1",
        preview: {
          target_platform: payloadSummary.target_platform,
          priority: payloadSummary.priority,
          category: body.category,
        },
      });
    } catch {
      return jsonResponse(
        { status: "dispatch_failed", provider: "fcm_v1" },
        502,
      );
    }
  }

  // Never spoof "dispatched" when real FCM HTTP v1 / APNs credentials are absent.
  return jsonResponse({
    status: "dry_run_unconfigured",
    reason: "push_provider_credentials_not_configured",
    preview: {
      target_platform: payloadSummary.target_platform,
      priority: payloadSummary.priority,
      category: body.category,
      event_id: body.event_id,
    },
  });
});
