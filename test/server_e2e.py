"""End-to-end check of the Lamma server (Supabase) with three real accounts.

Run:  python3 test/server_e2e.py
Reads the project URL and public anon key from lib/api.dart, signs up three
throw-away accounts, then checks direct chat and group visibility rules.
"""
import json, re, sys, time, urllib.request, urllib.error

src = open("lib/api.dart", encoding="utf-8").read()
URL = re.search(r"supabaseUrl\s*=\s*'([^']+)'", src).group(1)
KEY = re.search(r"supabaseAnonKey\s*=\s*'([^']+)'", src).group(1)


def call(method, path, body=None, token=None, prefer=None):
    req = urllib.request.Request(URL + path, method=method)
    req.add_header("apikey", KEY)
    req.add_header("Content-Type", "application/json")
    req.add_header("Authorization", "Bearer " + (token or KEY))
    if prefer:
        req.add_header("Prefer", prefer)
    data = json.dumps(body).encode() if body is not None else None
    try:
        with urllib.request.urlopen(req, data) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, (json.loads(raw) if raw else None)


def account(phone, name):
    email = phone.replace("+", "") + "@phone.lamma.app"
    pw = "e2e-" + phone[-4:] + "-pass"
    call("POST", "/auth/v1/signup", {"email": email, "password": pw})
    st, d = call("POST", "/auth/v1/token?grant_type=password", {"email": email, "password": pw})
    assert st == 200, f"sign-in failed {st} {d}"
    token, uid = d["access_token"], d["user"]["id"]
    call("POST", "/rest/v1/profiles", {"id": uid, "phone_e164": phone, "display_name": name},
         token, "resolution=ignore-duplicates,return=minimal")
    return token, uid


stamp = str(int(time.time()))[-6:]
users = [account("+2010" + stamp + "1", "اختبار 1"),
         account("+2010" + stamp + "2", "اختبار 2"),
         account("+2010" + stamp + "3", "اختبار 3")]
(ta, ua), (tb, ub), (tc, uc) = users

checks = []


def check(name, ok):
    checks.append(ok)
    print(("PASS " if ok else "FAIL ") + name)


# direct chat
st, d = call("POST", "/rest/v1/conversations", {"kind": "direct", "created_by": ua}, ta, "return=representation")
direct = d[0]["id"]
st, _ = call("POST", "/rest/v1/conversation_members",
             [{"conversation_id": direct, "user_id": ua, "role": "admin"},
              {"conversation_id": direct, "user_id": ub, "role": "member"}], ta, "return=minimal")
check("members can be added to a direct chat", st == 201)
st, _ = call("POST", "/rest/v1/messages", {"conversation_id": direct, "sender_id": ua, "body": "hi"}, ta, "return=minimal")
check("member can send", st == 201)
st, rows = call("GET", f"/rest/v1/messages?conversation_id=eq.{direct}&select=body", token=tb)
check("other member can read it", st == 200 and len(rows) == 1)
st, rows = call("GET", f"/rest/v1/messages?conversation_id=eq.{direct}&select=body", token=tc)
check("non-member cannot read it", st == 200 and rows == [])
st, _ = call("POST", "/rest/v1/messages", {"conversation_id": direct, "sender_id": uc, "body": "x"}, tc, "return=minimal")
check("non-member cannot send", st in (401, 403))
st, _ = call("POST", "/rest/v1/messages", {"conversation_id": direct, "sender_id": ub, "body": "spoof"}, ta, "return=minimal")
check("cannot send as someone else", st in (401, 403))

# group of three
st, d = call("POST", "/rest/v1/conversations", {"kind": "group", "title": "e2e", "created_by": ua}, ta, "return=representation")
group = d[0]["id"]
st, _ = call("POST", "/rest/v1/conversation_members",
             [{"conversation_id": group, "user_id": u, "role": r} for u, r in ((ua, "admin"), (ub, "member"), (uc, "member"))],
             ta, "return=minimal")
check("creator can add two members to a group", st == 201)
for t, u, text in ((ta, ua, "a"), (tb, ub, "b"), (tc, uc, "c")):
    st, _ = call("POST", "/rest/v1/messages", {"conversation_id": group, "sender_id": u, "body": text}, t, "return=minimal")
    check(f"member {text} can post in the group", st == 201)
for t, label in ((ta, "a"), (tb, "b"), (tc, "c")):
    st, rows = call("GET", f"/rest/v1/messages?conversation_id=eq.{group}&select=body", token=t)
    check(f"member {label} sees all 3 group messages", st == 200 and len(rows) == 3)

print(f"\n{sum(checks)}/{len(checks)} checks passed")
sys.exit(0 if all(checks) else 1)
