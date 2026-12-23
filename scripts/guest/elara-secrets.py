#!/usr/bin/env python3
# elara-secrets.py — probe and rotate the assistant's keys in the SecretRef file. Runs AS the runtime user in the guest.
# Install: /home/<runtime-user>/.local/libexec/elara-secrets.py (owner runtime user, 700; folder 700).
# Never prints a value; a new key comes on stdin only (use elara-key-set.sh, which reads it with a hidden prompt).
#   probe   <secrets> [name...] ask each provider whether its key is accepted. exit 0 = all OK, 1 = a key REJECTED
#                               (401/403), 3 = no clear answer after retries (timeout, 429, 5xx) = UNKNOWN, never "bad"
#   set     <name> [--generate] rotate ONE key: test the new value FIRST (a rejected key changes nothing), then store,
#                               record the rotation, reload/restart, re-check. Telegram: a revoked token is never restored.
# Secrets file layout: see templates/secrets.example.json. Adjust NAMES / check_one for your own providers.
# Test hooks (fake data only): ES_SECRETS, ES_RB (paths); ES_FAKE_HTTP=<code|timeout> or ES_FAKE_HTTP_SEQ="429,200";
#   ES_FAKE_ACTIVATE=ok|fail; ES_RETRY_WAIT, ES_RUN_TIMEOUT (seconds).
# Testing: the ORIGINAL (with more subcommands) ran on the author's guest. THIS trimmed version is stub-tested only
# (tests/stub-test.sh keyset: K1-K9).
import json, os, sys, time, secrets as rnd, subprocess, urllib.request, urllib.error
HOME = os.path.expanduser("~")
SECRETS = os.environ.get("ES_SECRETS", HOME + "/.config/openclaw-secrets/secrets.json")
RB = os.environ.get("ES_RB", HOME + "/.config/openclaw-secrets")   # rotated.log lives next to the secrets file
WAIT = float(os.environ.get("ES_RETRY_WAIT", "10"))
RUN_TIMEOUT = float(os.environ.get("ES_RUN_TIMEOUT", "180"))
UA = "Mozilla/5.0 (X11; Ubuntu; Linux aarch64) elara-secrets/1.1"
NAMES = {"googleai": ("providers", "googleai"), "nvidia": ("providers", "nvidia"), "zai": ("providers", "zai"),
         "groq": ("providers", "groq"), "tavily": ("tavily", "apiKey"),
         "telegram": ("telegram", "botToken"), "gateway": ("gateway", "token")}
REVOKE = {"googleai": "https://aistudio.google.com/apikey", "nvidia": "https://build.nvidia.com (profile > API Keys)",
          "zai": "https://z.ai (API keys page)", "groq": "https://console.groq.com/keys",
          "tavily": "https://app.tavily.com (API Keys)"}

def die(m, rc=1): print("!! " + m); sys.exit(rc)
def load(p): return json.load(open(p))
def write_private(path, data, excl=False):
    d = os.path.dirname(path); os.makedirs(d, mode=0o700, exist_ok=True); os.chmod(d, 0o700)
    if excl:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    else:  # atomic replace -> always a fresh single-link 600 file
        tmp = path + ".tmp-%d" % os.getpid(); fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.write(fd, (json.dumps(data, indent=1) + "\n").encode()); os.fsync(fd); os.close(fd)
    if not excl: os.replace(tmp, path)
def ptr(S, p):
    for k in p.strip("/").split("/"): S = S[k]
    return S

def mark(name, what):  # rotation log: names + UTC times only
    os.makedirs(RB, mode=0o700, exist_ok=True)
    with open(os.path.join(RB, "rotated.log"), "a") as f: f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {name} {what}\n")

_seq = []
def http(url, key=None, body=None):
    fake = os.environ.get("ES_FAKE_HTTP_SEQ") or os.environ.get("ES_FAKE_HTTP")
    if fake:
        global _seq
        if not _seq: _seq = fake.split(",")
        x = _seq.pop(0) if len(_seq) > 1 else _seq[0]
        return "ERR:timeout" if x == "timeout" else int(x)
    h = {"Content-Type": "application/json", "User-Agent": UA, "Accept": "application/json"}
    if key: h["Authorization"] = "Bearer " + key
    r = urllib.request.Request(url, data=json.dumps(body).encode() if body else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=40) as x: return x.status
    except urllib.error.HTTPError as e: return e.code
    except Exception as e: return "ERR:" + type(e).__name__

def check_one(name, value):  # -> ("OK"|"REJECTED"|"UNKNOWN", code). Retries UNKNOWN 3 times.
    chat = lambda base, model, extra={}: http(base + "/chat/completions", value, dict(
        {"model": model, "messages": [{"role": "user", "content": "ping"}], "max_tokens": 1}, **extra))
    T = {"googleai": lambda: http("https://generativelanguage.googleapis.com/v1beta/openai/models", value),
         "nvidia": lambda: chat("https://integrate.api.nvidia.com/v1", "nvidia/nemotron-3.5-super-vl-120b-a12b"),
         "zai": lambda: chat("https://api.z.ai/api/paas/v4", "glm-4.5-flash", {"thinking": {"type": "disabled"}}),
         "groq": lambda: http("https://api.groq.com/openai/v1/models", value),
         "tavily": lambda: http("https://api.tavily.com/usage", value),
         "telegram": lambda: http("https://api.telegram.org/bot" + value + "/getMe")}
    for attempt in range(3):
        c = T[name]()
        if c == 200: return "OK", c
        if c in (401, 403): return "REJECTED", c
        if attempt < 2: time.sleep(WAIT)
    return "UNKNOWN", c

def probe(sp, names):
    S = load(sp); worst = 0
    for n in (names or [k for k in NAMES if k != "gateway"]):
        v, c = check_one(n, ptr(S, "/".join(("",) + NAMES[n])))
        print(f"  probe {n:10s} HTTP {c} -> {v}")
        worst = max(worst, {"OK": 0, "UNKNOWN": 1, "REJECTED": 2}[v])
    return {0: 0, 1: 3, 2: 1}[worst]

def run(cmd):   # a hang is a failure (124), never a crash halfway through a rotation
    try: return subprocess.run(cmd, capture_output=True, text=True, timeout=RUN_TIMEOUT).returncode
    except subprocess.TimeoutExpired: print(f"  timed out after {RUN_TIMEOUT:g}s: {' '.join(cmd)}"); return 124
def activate(name):   # telegram + gateway token need a restart; API keys: atomic `secrets reload`
    if os.environ.get("ES_FAKE_ACTIVATE"): return os.environ["ES_FAKE_ACTIVATE"] == "ok"
    if name in ("telegram", "gateway"):
        if run(["systemctl", "--user", "restart", "openclaw-gateway"]): return False
        for _ in range(45):
            if run(["systemctl", "--user", "is-active", "-q", "openclaw-gateway"]) == 0: break
            time.sleep(2)
        time.sleep(10)
    return run(["openclaw", "secrets", "reload"]) == 0   # also proves the CLI can authenticate with the (new) gateway token

def setkey(name, generate):
    if name not in NAMES: die("unknown name; one of: " + " ".join(NAMES), 2)
    if generate != (name == "gateway"): die("use --generate for the gateway token, and only for it", 2)
    a, b = NAMES[name]
    S = load(SECRETS) if os.path.exists(SECRETS) else {"gateway": {}, "telegram": {}, "tavily": {}, "providers": {}}
    old = S.get(a, {}).get(b)
    new = rnd.token_hex(24) if generate else sys.stdin.read().strip()
    if len(new) < 16 or any(ch.isspace() for ch in new): die("input empty, too short or contains spaces - nothing changed")
    if new == old: die("that is the current value - nothing changed")
    if name == "telegram" and old and new.split(":")[0] != old.split(":")[0]:
        die("that token belongs to a DIFFERENT bot (numeric id differs) - nothing changed")
    if name != "gateway":   # 1. test the NEW value before touching anything
        v, c = check_one(name, new)
        print(f"  pre-test of the new {name} key: HTTP {c} -> {v}")
        if v == "REJECTED": die(f"the provider REJECTED the new {name} key - nothing changed, the old key is still in use")
        if v == "UNKNOWN":
            die(f"no clear answer from the provider - nothing changed, the old key is still in use. "
                f"Do NOT revoke yet; try again later.", 3)
    # 2. store + record (recorded at once: a plain rollback must never delete the only copy of a new key)
    S.setdefault(a, {})[b] = new; write_private(SECRETS, S); mark(name, "stored")
    print(f"  {name}: new value stored (length {len(new)}) and recorded as rotated")
    # 3. activate + re-check through the stored file
    act = activate(name)
    v, c = ("OK", 0) if name == "gateway" and act else ("REJECTED", 0) if not act else check_one(name, new)
    if v == "OK":
        if name == "gateway": print("OK: new gateway token active (generated, local only: nothing to revoke or store)."); return 0
        if name == "telegram": print("OK: the bot runs on the NEW token. Store it in your password manager, then send her a message."); return 0
        print(f"OK: {name} works with the NEW key. Now (and only now): revoke the OLD key at {REVOKE[name]},")
        print("    then store the new key in your password manager."); return 0
    if v == "UNKNOWN":
        print(f"?? {name}: new key stored and active, but the provider gave no clear answer after it was loaded.")
        print(f"   Do NOT revoke the old key yet. Re-check later: python3 {sys.argv[0]} probe {SECRETS} {name}"); return 3
    if name == "telegram":   # never restore a token that BotFather has revoked
        print("!! telegram: the gateway did not come up cleanly on the new token. The new token is KEPT (the old one is")
        print("   revoked). Check `systemctl --user status openclaw-gateway`; do not paste the old token back."); return 1
    if old is None: print("!! check failed and there was no old value to restore"); return 1
    S[a][b] = old; write_private(SECRETS, S); mark(name, "reverted")
    if activate(name): print(f"!! {name}: the new value failed after loading -> old value restored and reloaded. Do NOT revoke the old key.")
    else:
        print(f"!! {name}: the new value failed after loading -> old value restored in the file, but the gateway did not reload it.")
        print("   Do NOT revoke the old key. Restart the gateway, then check: systemctl --user restart openclaw-gateway")
    return 1


if __name__ == "__main__":
    a = sys.argv[1:] or ["-h"]
    if a[0] == "probe" and len(a) >= 2: sys.exit(probe(a[1], a[2:]))
    elif a[0] == "set" and len(a) in (2, 3): sys.exit(setkey(a[1], "--generate" in a))
    else: print(open(__file__).read().split("\nimport")[0]); sys.exit(2)
