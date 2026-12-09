
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

async function rateKey(value: string, secret: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value));
  return Array.from(new Uint8Array(signature)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
function trustedClientIp(req: Request): string | null {
  const value = req.headers.get("cf-connecting-ip") || req.headers.get("x-real-ip");
  return value && value.length <= 100 ? value.trim() : null;
}

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "content-type, apikey, x-client-info, x-test-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

async function matchesSecret(
  supplied: string,
  expected: string
): Promise<boolean> {
  const encoder = new TextEncoder();

  const suppliedHash = new Uint8Array(
    await crypto.subtle.digest("SHA-256", encoder.encode(supplied))
  );

  const expectedHash = new Uint8Array(
    await crypto.subtle.digest("SHA-256", encoder.encode(expected))
  );

  let difference = 0;

  for (let i = 0; i < suppliedHash.length; i++) {
    difference |= suppliedHash[i] ^ expectedHash[i];
  }

  return difference === 0;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return Response.json(
      { error: "POST requests only." },
      { status: 405, headers: corsHeaders }
    );
  }

  try {
    const testSecret = Deno.env.get("RESEND_TEST_SECRET");
    const resendKey = Deno.env.get("RESEND_API_KEY");
    const suppliedSecret = req.headers.get("x-test-secret") || "";

    if (!testSecret || !resendKey) {
      return Response.json(
        { error: "Required test configuration is missing." },
        { status: 500, headers: corsHeaders }
      );
    }

    if (!(await matchesSecret(suppliedSecret, testSecret))) {
      return Response.json(
        { error: "Invalid test authorization." },
        { status: 401, headers: corsHeaders }
      );
    }

    if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
      return Response.json({ error: "Rate-limit service is not configured." },
        { status: 503, headers: corsHeaders });
    }
    const ip = trustedClientIp(req) || "unavailable";
    const ipHash = await rateKey("test-resend-email:" + ip, SUPABASE_SERVICE_ROLE_KEY);
    const admin = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY,
      { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: allowed, error: limitError } = await admin.rpc("consume_frosttech_edge_rate_limit", {
      p_endpoint: "test_resend_email", p_key_hash: ipHash, p_limit: 5, p_window_seconds: 900
    });
    if (limitError || typeof allowed !== "boolean") {
      console.error("Test email rate limit unavailable:", limitError?.message);
      return Response.json({ error: "Test email service is temporarily unavailable." },
        { status: 503, headers: corsHeaders });
    }
    if (!allowed) {
      return Response.json({ error: "Too many test email requests. Please wait 15 minutes before trying again." },
        { status: 429, headers: corsHeaders });
    }

    const emailResponse = await fetch(
      "https://api.resend.com/emails",
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${resendKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          from: "FrostTech Notifications <onboarding@resend.dev>",
          to: ["unajite2@gmail.com"],
          subject: "FrostTech Email Notification Test",
          text:
            "Congratulations! Your FrostTech email notification test was successful. Resend is communicating with Supabase.",
        }),
      }
    );

    const result = await emailResponse.json();

    if (!emailResponse.ok) {
      console.error("Resend rejected test email:", result);

      return Response.json(
        { error: "Resend could not send the test email." },
        { status: 502, headers: corsHeaders }
      );
    }

    return Response.json(
      {
        success: true,
        message: "Test email accepted by Resend.",
        email_id: result.id,
        recipient: "unajite2@gmail.com",
      },
      { headers: corsHeaders }
    );

  } catch (error) {
    console.error("Test email error:", error);

    return Response.json(
      { error: "Test email failed. Check the function logs." },
      { status: 500, headers: corsHeaders }
    );
  }
});
