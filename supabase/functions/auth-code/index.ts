import nodemailer from "npm:nodemailer@6.9.16";
import { createClient } from "npm:@supabase/supabase-js@2";

const URL_ = Deno.env.get("SUPABASE_URL")!;
const sb = createClient(URL_, Deno.env.get("LAMMA_SERVICE_KEY")!, { auth: { persistSession: false } });
const PEPPER = Deno.env.get("CODE_PEPPER")!;
const CAP = Number(Deno.env.get("DAILY_CAP") ?? "500");
const day = () => new Date(Date.now() + 2 * 3600e3).toISOString().slice(0, 10);
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "access-control-allow-origin": "*", "access-control-allow-headers": "authorization, x-client-info, apikey, content-type" } });

const SUBJ = "Lamma - رمز التحقق / verification code";
const html = (t: string) => {
  const boxes = t.split("").map((d) => `<td style="width:44px;height:56px;background:#F3DCE4;border:2px solid #9D174D;border-radius:10px;text-align:center;font:700 28px/56px Arial,sans-serif;color:#6B2B41">${d}</td><td style="width:8px"></td>`).join("");
  return `<!doctype html><html><body style="margin:0;background:#FDF4F6"><div style="display:none;max-height:0;overflow:hidden">Lamma verification code ${t}</div><table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF4F6"><tr><td align="center" style="padding:28px 12px"><table width="420" cellpadding="0" cellspacing="0" style="max-width:420px;background:#FFFFFF;border-radius:16px;overflow:hidden"><tr><td style="background:#9D174D;padding:18px 24px;color:#fff;font:700 22px Arial,sans-serif">Lamma</td></tr><tr><td style="padding:24px 24px 8px;font:16px/1.6 Tahoma,Arial,sans-serif;color:#6B2B41" dir="rtl">رمز التحقق الخاص بك لتأكيد بريدك الإلكتروني:</td></tr><tr><td style="padding:4px 24px 8px;font:15px/1.5 Arial,sans-serif;color:#6B2B41" dir="ltr">Your Lamma verification code:</td></tr><tr><td align="center" style="padding:12px 24px"><table dir="ltr" cellpadding="0" cellspacing="0"><tr>${boxes}</tr></table></td></tr><tr><td align="center" style="padding:4px 24px 2px;font:700 20px Arial,sans-serif;color:#6B2B41;letter-spacing:3px" dir="ltr">${t}</td></tr><tr><td align="center" style="padding:2px 24px 4px;font:13px Arial,sans-serif;color:#6B5661"><div dir="rtl">اضغط مطولاً على الرمز أعلاه لنسخه</div><div dir="ltr">Press and hold the code above to copy</div></td></tr><tr><td align="center" style="padding:14px 24px"><span style="display:inline-block;background:#FB923C;color:#9A3412;font:700 14px Arial,sans-serif;padding:10px 22px;border-radius:999px"><span dir="rtl">ينتهي بعد 10 دقائق</span> &nbsp;|&nbsp; <span dir="ltr">Expires in 10 minutes</span></span></td></tr><tr><td style="padding:10px 24px 22px;font:12px/1.6 Arial,sans-serif;color:#6B5661;border-top:1px solid #F3DCE4"><div dir="rtl">إذا لم تطلب هذا الرمز، تجاهل هذه الرسالة.</div><div dir="ltr">If you did not request this code, ignore this email.</div></td></tr></table></td></tr></table></body></html>`;
};

async function hash(email: string, code: string) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(PEPPER), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(email + "|" + code));
  return Array.from(new Uint8Array(sig)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
function newCode() {
  const a = new Uint32Array(1);
  crypto.getRandomValues(a);
  return String(a[0] % 1000000).padStart(6, "0");
}

async function sendMail(to: string, code: string): Promise<boolean> {
  const { data: rows, error } = await sb.rpc("mail_pick", { p_day: day(), p_cap: CAP });
  if (error) return false;
  for (const r of rows as any[]) {
    const user = (r.secret_user_name ? Deno.env.get(r.secret_user_name) : null) ?? r.smtp_user;
    const pass = Deno.env.get(r.secret_pass_name);
    if (!pass) continue;
    try {
      const tr = nodemailer.createTransport({ host: r.host, port: r.port, secure: r.port === 465, requireTLS: r.port === 587, auth: { user, pass }, connectionTimeout: 8000, greetingTimeout: 8000, socketTimeout: 15000 });
      await tr.sendMail({ from: `Lamma <${r.from_email}>`, to, subject: SUBJ, html: html(code) });
      await sb.rpc("mail_ok", { p_name: r.name, p_day: day() });
      return true;
    } catch (_) {
      await sb.rpc("mail_fail", { p_name: r.name });
    }
  }
  return false;
}

async function userFromAuth(req: Request): Promise<{ id: string; email: string } | null> {
  const h = req.headers.get("authorization") ?? "";
  const jwt = h.replace(/^Bearer\s+/i, "");
  if (!jwt) return null;
  const { data } = await sb.auth.getUser(jwt);
  const u = data?.user;
  return u ? { id: u.id, email: u.email ?? "" } : null;
}

const okEmail = (e: string) => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e) && e.length <= 254;

async function request(req: Request, b: any) {
  const email = String(b.email ?? "").trim().toLowerCase();
  const purpose = String(b.purpose ?? "");
  if (!okEmail(email)) return J({ error: "bad_email" }, 400);
  if (!["signup", "login", "email_change"].includes(purpose)) return J({ error: "bad_purpose" }, 400);
  let userId: string | null = null;
  if (purpose === "email_change") {
    const u = await userFromAuth(req);
    if (!u) return J({ error: "not_signed_in" }, 401);
    userId = u.id;
    const taken = await sb.rpc("auth_user_id_by_email", { p_email: email });
    if (taken.data && taken.data !== u.id) return J({ error: "email_exists" }, 409);
  }
  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() || "unknown";
  const { data: rate } = await sb.rpc("auth_code_rate", { p_email: email, p_ip: ip });
  if (rate && (rate.minute >= 1 || rate.hour >= 5 || rate.ip >= 20)) return J({ error: "too_many" }, 429);
  // reset or confirm for an address that has no account: say "sent", send nothing
  if (purpose === "login") {
    const id = await sb.rpc("auth_user_id_by_email", { p_email: email });
    if (!id.data) {
      await sb.from("email_codes").insert({ email, purpose, code_hash: "none", expires_at: new Date(Date.now() + 600e3).toISOString(), ip, used: true });
      return J({ sent: true });
    }
  }
  const code = newCode();
  await sb.from("email_codes").update({ used: true }).eq("email", email).eq("used", false);
  const meta: Record<string, unknown> = {};
  if (b.phone) meta.phone = String(b.phone).slice(0, 20);
  const ins = await sb.from("email_codes").insert({ email, purpose, code_hash: await hash(email, code), meta, user_id: userId, ip, expires_at: new Date(Date.now() + 600e3).toISOString() });
  if (ins.error) return J({ error: "server" }, 500);
  const sent = await sendMail(email, code);
  if (!sent) return J({ error: "mail_failed" }, 502);
  return J({ sent: true });
}

async function verify(req: Request, b: any) {
  const email = String(b.email ?? "").trim().toLowerCase();
  const code = String(b.code ?? "").trim();
  if (!okEmail(email) || !/^\d{6}$/.test(code)) return J({ status: "bad" });
  const { data, error } = await sb.rpc("auth_code_check", { p_email: email, p_hash: await hash(email, code) });
  if (error || !data) return J({ error: "server" }, 500);
  if (data.s !== "ok") return J({ status: data.s === "none" ? "bad" : data.s, left: data.left ?? null });
  if (data.purpose === "email_change") {
    const u = await userFromAuth(req);
    if (!u || u.id !== data.user_id) return J({ status: "bad" });
    const up = await sb.auth.admin.updateUserById(u.id, { email, email_confirm: true });
    if (up.error) return J({ status: "email_exists" });
    return J({ status: "ok" });
  }
  let id = (await sb.rpc("auth_user_id_by_email", { p_email: email })).data as string | null;
  if (!id) {
    if (data.purpose !== "signup") return J({ status: "bad" });
    const cu = await sb.auth.admin.createUser({ email, email_confirm: true, user_metadata: data.meta ?? {} });
    if (cu.error || !cu.data.user) return J({ error: "server" }, 500);
    id = cu.data.user.id;
  }
  const gl = await sb.auth.admin.generateLink({ type: "magiclink", email });
  const th = gl.data?.properties?.hashed_token;
  if (gl.error || !th) return J({ error: "server" }, 500);
  return J({ status: "ok", token_hash: th });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return J({});
  try {
    const b = await req.json();
    if (b.action === "request") return await request(req, b);
    if (b.action === "verify") return await verify(req, b);
    return J({ error: "bad_action" }, 400);
  } catch (e) {
    console.error("fatal", String((e as Error).message));
    return J({ error: "server" }, 500);
  }
});
