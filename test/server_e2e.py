"""End-to-end check of the Lamma server (Supabase) with three real accounts.

Run:  SUPABASE_URL=... SUPABASE_ANON_KEY=... python3 test/server_e2e.py
Reads the project URL and public anon key from the environment, the same two
values a build gets from --dart-define, signs up three throw-away accounts, then
checks direct chat and group visibility rules.
"""
import json, os, sys, time, urllib.request, urllib.error

URL = os.environ.get("SUPABASE_URL", "")
KEY = os.environ.get("SUPABASE_ANON_KEY", "")
if not URL or not KEY:
    sys.exit(
        "Set SUPABASE_URL and SUPABASE_ANON_KEY first. They are the same two values "
        "a build takes from --dart-define, for example:\n"
        "  SUPABASE_URL=https://<project-ref>.supabase.co SUPABASE_ANON_KEY=<anon key> \\\n"
        "  python3 test/server_e2e.py"
    )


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

# --- security: the three holes the stage 2 peer review found ---
def upload(path, data, token):
    req = urllib.request.Request(URL + "/storage/v1/object/media/" + path, method="POST", data=data)
    req.add_header("apikey", KEY)
    req.add_header("Authorization", "Bearer " + token)
    req.add_header("Content-Type", "text/plain")
    try:
        with urllib.request.urlopen(req) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code


# 1. nobody promotes themselves
st, _ = call("PATCH", f"/rest/v1/conversation_members?conversation_id=eq.{group}&user_id=eq.{ub}", {"role": "admin"}, tb)
st, rows = call("GET", f"/rest/v1/conversation_members?conversation_id=eq.{group}&user_id=eq.{ub}&select=role", token=tb)
check("a member cannot make themselves admin", st == 200 and rows and rows[0]["role"] == "member")
st, _ = call("POST", "/rest/v1/conversation_members", {"conversation_id": direct, "user_id": uc, "role": "admin"}, tc, "return=minimal")
check("an outsider cannot insert themselves as admin", st in (400, 403, 409))

# 2. a message belongs to its sender
st, rows = call("GET", f"/rest/v1/messages?conversation_id=eq.{group}&sender_id=eq.{ua}&select=id,body", token=ta)
mid = rows[0]["id"]
call("PATCH", f"/rest/v1/messages?id=eq.{mid}", {"body": "hacked"}, tb)
st, rows = call("GET", f"/rest/v1/messages?id=eq.{mid}&select=body", token=ta)
check("another member cannot rewrite someone's message", st == 200 and rows and rows[0]["body"] == "a")
st, _ = call("PATCH", f"/rest/v1/messages?id=eq.{mid}", {"conversation_id": direct}, ta)
st, rows = call("GET", f"/rest/v1/messages?id=eq.{mid}&select=conversation_id", token=ta)
check("the sender cannot move their message into another chat", st == 200 and rows and rows[0]["conversation_id"] == group)
st, _ = call("PATCH", f"/rest/v1/messages?id=eq.{mid}", {"sender_id": ub}, ta)
st, rows = call("GET", f"/rest/v1/messages?id=eq.{mid}&select=sender_id", token=ta)
check("the sender cannot hand their message to someone else", st == 200 and rows and rows[0]["sender_id"] == ua)
st, d = call("PATCH", f"/rest/v1/messages?id=eq.{mid}", {"deleted_for_all": True, "body": ""}, ta, "return=representation")
check("the sender can still delete their own message for everyone", st == 200 and d and d[0]["deleted_for_all"] is True)

# 3. storage is per conversation
spath = f"{direct}/{int(time.time())}000.txt"
check("a member can upload into their chat folder", upload(spath, b"hello", ta) == 200)
st, rows = call("POST", "/storage/v1/object/list/media", {"prefix": direct, "limit": 5}, tb)
check("the other member sees that file", st == 200 and len(rows) == 1)
st, rows = call("POST", "/storage/v1/object/list/media", {"prefix": direct, "limit": 5}, tc)
check("a non-member sees nothing in that folder", st == 200 and rows == [])
st, _ = call("POST", "/storage/v1/object/sign/media/" + spath, {"expiresIn": 60}, tc)
check("a non-member cannot sign a url for it", st in (400, 403, 404))
check("a non-member cannot upload into that folder", upload(f"{direct}/evil.txt", b"x", tc) in (400, 403))
st, rows = call("POST", "/storage/v1/object/list/media", {"prefix": "avatars", "limit": 5}, tc)
check("profile pictures stay readable to signed-in accounts", st == 200)

print(f"\n{sum(checks)}/{len(checks)} checks passed")
sys.exit(0 if all(checks) else 1)
