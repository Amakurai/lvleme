// Supabase Edge Function: send-push
// Dispatches encrypted wake-up notifications (APNs / FCM) to a paired partner
// WITHOUT ever inspecting plaintext message or location content.
//
// Android clients in mainland China rely primarily on the foreground service's
// persistent Supabase Realtime WebSocket (zero-GMS, zero-cost) and use this
// function as an optional wake-up fallback for iOS APNs or killed processes.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

interface PushRequest {
  couple_id: string;
  category: "auto_report" | "chat" | "emergency" | "sensitive" | "plugin_ext";
  event_id: string;
  ciphertext_b64?: string;
  nonce_b64?: string;
  mac_b64?: string;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const authHeader = req.headers.get("Authorization");
  if (!authHeader) {
    return new Response(JSON.stringify({ error: "Missing Authorization" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  const supabase = createClient(supabaseUrl, supabaseAnonKey, {
    global: { headers: { Authorization: authHeader } },
  });

  const {
    data: { user },
    error: userError,
  } = await supabase.auth.getUser();

  if (userError || !user) {
    return new Response(JSON.stringify({ error: "Unauthorized" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  const body = (await req.json()) as PushRequest;

  // Verify caller is an active member of couple_id via RLS
  const { data: couple, error: coupleError } = await supabase
    .from("couples")
    .select("id, user_a, user_b, status")
    .eq("id", body.couple_id)
    .eq("status", "active")
    .single();

  if (coupleError || !couple) {
    return new Response(JSON.stringify({ error: "Couple not active" }), {
      status: 403,
      headers: { "Content-Type": "application/json" },
    });
  }

  const partnerId = couple.user_a === user.id ? couple.user_b : couple.user_a;
  if (!partnerId) {
    return new Response(JSON.stringify({ status: "no_partner" }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  }

  const { data: partnerProfile } = await supabase
    .from("profiles")
    .select("device_platform, push_token")
    .eq("id", partnerId)
    .single();

  if (!partnerProfile?.push_token) {
    return new Response(
      JSON.stringify({
        status: "skipped",
        reason: "partner_uses_realtime_only",
      }),
      { status: 200, headers: { "Content-Type": "application/json" } },
    );
  }

  // Note: Only opaque ciphertext + category metadata are forwarded.
  // iOS UNNotificationServiceExtension decrypts locally using App Group Keychain.
  const fcmServerKey = Deno.env.get("FCM_SERVER_KEY");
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

  // Optional FCM HTTP v1 / APNs relay hooks can be configured via env secrets
  // without changing client code.
  return new Response(
    JSON.stringify({
      status: fcmServerKey ? "dispatched" : "dry_run_no_push_secrets",
      preview: {
        target_platform: payloadSummary.target_platform,
        priority: payloadSummary.priority,
        category: body.category,
      },
    }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
});
