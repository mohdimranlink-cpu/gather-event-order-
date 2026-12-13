import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS"
};

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" }
  });
}

Deno.serve(async request => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const vapidPublicKey = Deno.env.get("VAPID_PUBLIC_KEY");
  if (request.method === "GET") {
    if (!vapidPublicKey) return jsonResponse({ error: "Push notifications are not configured." }, 503);
    return jsonResponse({ publicKey: vapidPublicKey });
  }

  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed." }, 405);

  const webhookSecret = Deno.env.get("PUSH_WEBHOOK_SECRET");
  if (!webhookSecret || request.headers.get("authorization") !== `Bearer ${webhookSecret}`) {
    return jsonResponse({ error: "Unauthorized." }, 401);
  }

  const vapidPrivateKey = Deno.env.get("VAPID_PRIVATE_KEY");
  const vapidSubject = Deno.env.get("VAPID_SUBJECT");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!vapidPublicKey || !vapidPrivateKey || !vapidSubject || !supabaseUrl || !serviceRoleKey) {
    console.error("Order push notification secrets are incomplete.");
    return jsonResponse({ error: "Push notifications are not configured." }, 503);
  }

  let event;
  try {
    event = await request.json();
  } catch (error) {
    console.error("Could not parse the order database webhook:", error);
    return jsonResponse({ error: "Invalid webhook payload." }, 400);
  }

  if (!event || typeof event !== "object") {
    return jsonResponse({ error: "Invalid webhook payload." }, 400);
  }

  if (event.schema !== "public" || event.table !== "event_orders" ||
      !["INSERT", "UPDATE"].includes(event.type)) {
    return jsonResponse({ ignored: true });
  }

  const record = event.record;
  if (!record || !record.id || !record.data || record.data._deleted || record.data._notifyTeam !== true) {
    return jsonResponse({ ignored: true });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false }
  });
  const { data: subscriptions, error } = await supabase
    .from("event_push_subscriptions")
    .select("endpoint, p256dh, auth, language");
  if (error) {
    console.error("Could not load team push subscriptions:", error);
    return jsonResponse({ error: "Could not load push subscriptions." }, 500);
  }

  webpush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey);
  const order = record.data;
  const results = await Promise.allSettled((subscriptions || []).map(async subscription => {
    const isArabic = subscription.language === "ar";
    const customer = String(order.customer || (isArabic ? "عميل" : "Customer")).slice(0, 100);
    const eventName = String(order.partyType || (isArabic ? "مناسبة" : "Event")).slice(0, 100);
    const payload = JSON.stringify({
      title: isArabic ? "Gather Orders: طلب جديد للفريق" : "Gather Orders: New team order",
      body: `${customer}: ${eventName}`,
      tag: `order-${record.id}-${record.updated_at || Date.now()}`
    });

    try {
      await webpush.sendNotification({
        endpoint: subscription.endpoint,
        keys: { p256dh: subscription.p256dh, auth: subscription.auth }
      }, payload, { TTL: 86400 });
      return true;
    } catch (error) {
      const statusCode = error && typeof error === "object" && "statusCode" in error
        ? error.statusCode
        : undefined;
      if (statusCode === 404 || statusCode === 410) {
        const { error: deleteError } = await supabase
          .from("event_push_subscriptions")
          .delete()
          .eq("endpoint", subscription.endpoint);
        if (deleteError) console.error("Could not remove an expired push subscription:", deleteError);
        return false;
      }
      throw error;
    }
  }));

  const sent = results.filter(result => result.status === "fulfilled" && result.value).length;
  const expired = results.filter(result => result.status === "fulfilled" && !result.value).length;
  const failures = results.flatMap((result, index) => {
    if (result.status !== "rejected") return [];
    const reason = result.reason;
    const statusCode = reason && typeof reason === "object" && "statusCode" in reason
      ? reason.statusCode
      : undefined;
    const message = reason && typeof reason === "object" && "message" in reason
      ? reason.message
      : String(reason);
    return [{ subscription: index + 1, statusCode, message }];
  });
  console.log(JSON.stringify({
    event: "order-push-delivery",
    subscriptions: results.length,
    sent,
    expired,
    failed: failures.length
  }));
  if (failures.length) console.error("Order push delivery failures:", failures);
  return jsonResponse({
    subscriptions: results.length,
    sent,
    expired,
    failed: failures.length
  });
});
