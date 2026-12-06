import { Webhook } from "npm:standardwebhooks@1.0.0";
import nodemailer from "npm:nodemailer@6.9.16";
import { createClient } from "npm:@supabase/supabase-js@2";

const sb = createClient("https://ihrpcuwryvsozqrgzvsf.supabase.co", Deno.env.get("LAMMA_SERVICE_KEY")!);
const CAP = Number(Deno.env.get("DAILY_CAP") ?? "500");
const day = () => new Date(Date.now() + 2 * 3600e3).toISOString().slice(0, 10); // Cairo day (UTC+2)

const SUBJ = "Lamma - رمز التحقق / verification code";
const html = (t: string) => {
  const boxes = t.split("").map((d) => `<td style="width:44px;height:56px;background:#F3DCE4;border:2px solid #9D174D;border-radius:10px;text-align:center;font:700 28px/56px Arial,sans-serif;color:#6B2B41">${d}</td><td style="width:8px"></td>`).join("");
  return `<!doctype html><html><body style="margin:0;background:#FDF4F6"><div style="display:none;max-height:0;overflow:hidden">Lamma verification code ${t}</div><table width="100%" cellpadding="0" cellspacing="0" style="background:#FDF4F6"><tr><td align="center" style="padding:28px 12px"><table width="420" cellpadding="0" cellspacing="0" style="max-width:420px;background:#FFFFFF;border-radius:16px;overflow:hidden"><tr><td style="background:#9D174D;padding:18px 24px;color:#fff;font:700 22px Arial,sans-serif">Lamma</td></tr><tr><td style="padding:24px 24px 8px;font:16px/1.6 Tahoma,Arial,sans-serif;color:#6B2B41" dir="rtl">رمز التحقق الخاص بك لتأكيد بريدك الإلكتروني:</td></tr><tr><td style="padding:4px 24px 8px;font:15px/1.5 Arial,sans-serif;color:#6B2B41" dir="ltr">Your Lamma verification code:</td></tr><tr><td align="center" style="padding:12px 24px"><table dir="ltr" cellpadding="0" cellspacing="0"><tr>${boxes}</tr></table></td></tr><tr><td align="center" style="padding:4px 24px 2px;font:700 20px Arial,sans-serif;color:#6B2B41;letter-spacing:3px" dir="ltr">${t}</td></tr><tr><td align="center" style="padding:2px 24px 4px;font:13px Arial,sans-serif;color:#6B5661"><div dir="rtl">اضغط مطولاً على الرمز أعلاه لنسخه</div><div dir="ltr">Press and hold the code above to copy</div></td></tr><tr><td align="center" style="padding:14px 24px"><span style="display:inline-block;background:#FB923C;color:#9A3412;font:700 14px Arial,sans-serif;padding:10px 22px;border-radius:999px"><span dir="rtl">ينتهي بعد 10 دقائق</span> &nbsp;|&nbsp; <span dir="ltr">Expires in 10 minutes</span></span></td></tr><tr><td style="padding:10px 24px 22px;font:12px/1.6 Arial,sans-serif;color:#6B5661;border-top:1px solid #F3DCE4"><div dir="rtl">إذا لم تطلب هذا الرمز، تجاهل هذه الرسالة.</div><div dir="ltr">If you did not request this code, ignore this email.</div></td></tr></table></td></tr></table></body></html>`;
};

async function handle(req: Request): Promise<Response> {
  const body = await req.text();
  let ev: any;
  try {
    const secret = Deno.env.get("SEND_EMAIL_HOOK_SECRET")!.replace("v1,whsec_", "");
    ev = new Webhook(secret).verify(body, Object.fromEntries(req.headers));
  } catch (_) { return new Response(JSON.stringify({ error: { http_code: 401, message: "bad signature" } }), { status: 401 }); }
  const to = ev.user.email; const ed = ev.email_data; const type = ed.email_action_type;
  const token = ed.token ?? ed.token_new ?? "";
  const url = `https://ihrpcuwryvsozqrgzvsf.supabase.co/auth/v1/verify?token=${ed.token_hash}&type=${type}&redirect_to=${encodeURIComponent(ed.redirect_to ?? "")}`;
  const T: Record<string, [string, string]> = {
    signup: ["Confirm your email address", `<h2>Confirm your email address</h2>\n\n<p>Follow the link below to confirm this email address and finish signing up.</p>\n<p><a href="${url}">Confirm email address</a></p>`],
    recovery: ["Reset your password", `<h2>Reset your password</h2>\n\n<p>We received a request to reset your password. Follow the link below to choose a new one.</p>\n<p><a href="${url}">Reset password</a></p>\n\n<p>If you didn't request this, you can safely ignore this email.</p>`],
    magiclink: ["Your sign-in link", `<h2>Your sign-in link</h2>\n\n<p>Follow the link below to sign in.</p>\n<p><a href="${url}">Sign in</a></p>`],
    email_change: ["Confirm your new email address", `<h2>Confirm your new email address</h2>\n\n<p><a href="${url}">Confirm new email address</a></p>`],
    invite: ["You've been invited", `<h2>You've been invited</h2>\n\n<p><a href="${url}">Accept invitation</a></p>`],
  };
  const tpl = T[type] ?? ["Lamma", `<p>${token ? token : `<a href="${url}">Continue</a>`}</p>`];
  const code = !!token && (type === "signup" || type === "email" || type === "magiclink");
  const subject = code ? "Lamma - رمز التحقق / verification code" : tpl[0]; const content = code ? html(token) : tpl[1];
  const { data: rows, error } = await sb.rpc("mail_pick", { p_day: day(), p_cap: CAP });
  if (error) return new Response(JSON.stringify({ error: { http_code: 500, message: error.message } }), { status: 500 });
  const errs: string[] = [];
  for (const r of rows as any[]) {
    const user = (r.secret_user_name ? Deno.env.get(r.secret_user_name) : null) ?? r.smtp_user;
    const pass = Deno.env.get(r.secret_pass_name);
    if (!pass) { errs.push(r.name + ":nosecret"); continue; }
    try {
      const tr = nodemailer.createTransport({ host: r.host, port: r.port, secure: r.port === 465, requireTLS: r.port === 587, auth: { user, pass }, connectionTimeout: 8000, greetingTimeout: 8000, socketTimeout: 15000 });
      const info = await tr.sendMail({ from: `Lamma <${r.from_email}>`, to, subject, html: content });
      await sb.rpc("mail_ok", { p_name: r.name, p_day: day() });
      console.log("sent via", r.name, info.messageId);
      return new Response("{}", { status: 200, headers: { "content-type": "application/json" } });
    } catch (e) {
      errs.push(r.name + ":" + String((e as Error).message).slice(0, 80));
      await sb.rpc("mail_fail", { p_name: r.name });
    }
  }
  return new Response(JSON.stringify({ error: { http_code: 500, message: "all senders failed " + errs.join("|") } }), { status: 500 });
}
Deno.serve(async (req) => {
  try { return await handle(req); }
  catch (e) { console.error("fatal", String(e)); return new Response(JSON.stringify({ error: { http_code: 500, message: "fatal " + String((e as Error).message).slice(0, 120) } }), { status: 500 }); }
});
