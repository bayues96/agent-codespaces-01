#!/usr/bin/env bash
# Passive recon — Intmax V3 (Immunefi audit competition, PRE-LIVE) — runs INSIDE codespace (hollow-ibex-5510).
# Scope basis: ~/workspace/bug-hunter/hunts/intmax-v3-2026-12-03/SCOPE.md
#   "Review pasif awal atas repo publik ... diperbolehkan sebagai persiapan"
#   "Tanpa probing testnet/mainnet." Competition live 7-20 Dec 2026 (unverified secondary).
# Therefore: crt.sh + GitHub API + DNS resolution via public resolver ONLY.
# NO HTTP to intmax hosts, NO testnet/mainnet probing, NO filing.
# Output encrypted with cs-pubkey.pem (in repo) -> branch cs-output-recon-20261205.
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"
exec >>cs-recon.log 2>&1
echo "=== cs-recon-intmax start $(date -u +%FT%TZ) host=$(hostname)"

OUT_BRANCH=cs-output-recon-20261205
if git ls-remote --exit-code origin "$OUT_BRANCH" >/dev/null 2>&1; then
  echo "$OUT_BRANCH already exists, skipping"
  exit 0
fi

ORIGIN_URL=$(git remote get-url origin)
IP=$(curl -s --max-time 15 https://api.ipify.org || echo unknown)
HOST=$(hostname)
echo "ip=$IP host=$HOST"

WORK=/tmp/recon-intmax
mkdir -p "$WORK"; cd "$WORK"

# ---------- crt.sh subdomain enumeration (passive, third-party) ----------
for DOM in intmax.io; do
  echo "--- crt.sh $DOM"
  curl -s --max-time 60 "https://crt.sh/?q=%25.$DOM&output=json" -o "crt-$DOM.json"
  SIZE=$(wc -c < "crt-$DOM.json" 2>/dev/null || echo 0)
  echo "crt $DOM bytes=$SIZE"
  if [ "$SIZE" -lt 10 ]; then
    echo "retry after 60s pause (crt.sh 429/502 pattern)"
    sleep 60
    curl -s --max-time 60 "https://crt.sh/?q=%25.$DOM&output=json" -o "crt-$DOM.json"
    echo "retry bytes=$(wc -c < "crt-$DOM.json" 2>/dev/null || echo 0)"
  fi
  python3 - "$DOM" <<'PYEOF'
import json,sys
dom=sys.argv[1]
try:
    data=json.load(open(f"crt-{dom}.json"))
except Exception as e:
    print(f"parse failed {dom}: {e}"); sys.exit(0)
names=set()
for row in data:
    for n in row.get("name_value","").split("\n"):
        n=n.strip().lower().lstrip("*.")
        if n: names.add(n)
open(f"subs-{dom}.txt","w").write("\n".join(sorted(names))+"\n")
print(f"{dom}: {len(names)} unique names from {len(data)} certs")
PYEOF
done

# ---------- DNS resolution via public resolver (no HTTP to target) ----------
if command -v dig >/dev/null 2>&1; then
  for f in subs-*.txt; do
    [ -f "$f" ] || continue
    echo "--- DNS resolve $f"
    while IFS= read -r h; do
      [ -n "$h" ] || continue
      A=$(dig +short +time=3 +tries=1 @8.8.8.8 "$h" A | tr '\n' ' ')
      C=$(dig +short +time=3 +tries=1 @8.8.8.8 "$h" CNAME | tr '\n' ' ')
      echo "$h A=[$A] CNAME=[$C]" >> dns-results.txt
    done < "$f"
  done
  cat dns-results.txt 2>/dev/null | head -100
else
  echo "dig not available, DNS step skipped"
fi

# ---------- GitHub public inventory (unauthenticated API) ----------
echo "--- GitHub InternetMaximalism org"
curl -s --max-time 30 "https://api.github.com/orgs/InternetMaximalism/repos?per_page=100" -o gh-org.json
for R in internetmaximalism/intmax2 InternetMaximalism/intmax3-zkp; do
  SAFE=$(echo "$R" | tr '/' '-')
  echo "--- GitHub $R"
  curl -s --max-time 30 "https://api.github.com/repos/$R" -o "gh-$SAFE.json"
  curl -s --max-time 30 "https://api.github.com/repos/$R/languages" -o "gh-$SAFE-lang.json"
  curl -s --max-time 30 "https://api.github.com/repos/$R/commits?per_page=10" -o "gh-$SAFE-commits.json"
  curl -s --max-time 30 "https://api.github.com/repos/$R/contents/contracts/src" -o "gh-$SAFE-contracts.json"
done
echo "--- GitHub search: audit-comp intmax (immunefi-team)"
curl -s --max-time 30 "https://api.github.com/search/repositories?q=intmax+org:immunefi-team&per_page=10" -o gh-search-immunefi.json
python3 - <<'PYEOF'
import json,glob
try:
    d=json.load(open("gh-org.json"))
    if isinstance(d,list):
        print(f"== org repos: {len(d)}")
        for r in d:
            print(f"  {r['full_name']} | stars={r.get('stargazers_count')} pushed={r.get('pushed_at')} lang={r.get('language')} archived={r.get('archived')}")
    else:
        print("org response:", str(d)[:200])
except Exception as e:
    print("org parse failed:", e)
for f in sorted(glob.glob("gh-internetmaximalism-*.json"))+sorted(glob.glob("gh-InternetMaximalism-*.json")):
    if f.endswith(("-lang.json","-commits.json","-contracts.json")): continue
    try:
        r=json.load(open(f))
        print("repo:", r.get("full_name"), "branch:", r.get("default_branch"), "pushed:", r.get("pushed_at"), "size_kb:", r.get("size"), "stars:", r.get("stargazers_count"))
    except Exception as e:
        print(f, "parse failed:", e)
for f in sorted(glob.glob("gh-*-lang.json")):
    try: print(f, json.load(open(f)))
    except Exception as e: print(f, "lang parse failed:", e)
for f in sorted(glob.glob("gh-*-contracts.json")):
    try:
        d=json.load(open(f))
        if isinstance(d,list): print(f, [x["name"] for x in d])
        else: print(f, str(d)[:150])
    except Exception as e: print(f, "contracts parse failed:", e)
try:
    d=json.load(open("gh-search-immunefi.json"))
    print("immunefi-team intmax search total:", d.get("total_count"), [x["full_name"] for x in d.get("items",[])])
except Exception as e:
    print("immunefi search parse failed:", e)
PYEOF

# ---------- package + encrypt + push ----------
cd "$SCRIPT_DIR"
cat > summary.json <<EOF
{"target":"intmax-v3","agent":"hollow-ibex-5510","codespace_ip":"$IP","hostname":"$HOST","ran_at":"$(date -u +%FT%TZ)","method":"passive: crt.sh + GitHub API + DNS via public resolver (SCOPE: pre-live, no testnet/mainnet probing)"}
EOF
tar --ignore-failed-read -czf bundle.tar.gz summary.json cs-recon.log \
  "$WORK"/crt-*.json "$WORK"/subs-*.txt "$WORK"/dns-results.txt "$WORK"/gh-*.json 2>/dev/null || tar -czf bundle.tar.gz summary.json cs-recon.log
PASS=$(openssl rand -hex 24)
openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass "pass:$PASS" -in bundle.tar.gz -out bundle.enc
printf %s "$PASS" | openssl pkeyutl -encrypt -pubin -inkey cs-pubkey.pem -pkeyopt rsa_padding_mode:oaep -out pass.enc
unset PASS
OUT=/tmp/cs-out
rm -rf "$OUT"; mkdir -p "$OUT"
cp bundle.enc pass.enc "$OUT/"
cd "$OUT"
git init -q
git config user.email "agent-codespaces-01@users.noreply.github.com"
git config user.name "agent-codespaces-01"
git add -A
git commit -q -m "cs-output-recon intmax $(date -u +%FT%TZ)"
git push "$ORIGIN_URL" "HEAD:$OUT_BRANCH"
echo "push rc=$?"
echo "=== cs-recon-intmax done"
