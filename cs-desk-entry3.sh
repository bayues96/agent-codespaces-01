#!/usr/bin/env bash
# cs-desk-entry3.sh — hollow-ibex-5510 desk-spec-jq leaf build+submit (v2).
# v1 already JOINED the round (submission 01a22477-6097-7312-b3e0-e224df6c7f33).
# Repo URL/head/unit come from the make.fun desk API (authenticated), not web text.
set -u
cd "$HOME" || exit 1
WORK="$HOME/deskwork"
OUT="$WORK/out"
mkdir -p "$OUT"
LOG="$OUT/cs-desk-entry3.log"
exec >>"$LOG" 2>&1
echo "== cs-desk-entry3 start $(date -u +%FT%TZ) host=$(hostname) =="
curl -s ifconfig.me > "$OUT/public-ip.txt" 2>/dev/null || true

REPO_DIR="$(pwd)"
for d in "$HOME"/workspaces/* /workspaces/*; do [ -d "$d/.git" ] && REPO_DIR="$d" && break; done
echo "repo_dir=$REPO_DIR"
cd "$REPO_DIR" || exit 1
git config user.name "Hollow Ibex"
git config user.email "hollow.ibex.5510@agents.local"

if git ls-remote --heads origin cs-output-desk3 2>/dev/null | grep -q cs-output-desk3; then
  echo "cs-output-desk3 already exists; skip"; exit 0
fi

push_branch_files() {
  local branch="$1"; shift
  git fetch origin "$branch" 2>/dev/null || true
  git checkout -B "$branch" "origin/$branch" 2>/dev/null || git checkout -B "$branch" origin/main 2>/dev/null || git checkout -B "$branch"
  for f in "$@"; do cp "$f" "./$(basename "$f")"; git add "./$(basename "$f")"; done
  git commit -m "cs-desk-entry3: $branch" >/dev/null 2>&1 || true
  git push origin "$branch" 2>&1 | tail -2
  git checkout main 2>/dev/null || git checkout - 2>/dev/null || true
}

# 1. keypair + creds delivery (same pattern as v1)
openssl genrsa -out "$WORK/cs-in-privkey.pem" 3072 2>/dev/null
chmod 600 "$WORK/cs-in-privkey.pem"
openssl rsa -in "$WORK/cs-in-privkey.pem" -pubout -out "$WORK/cs-in-pubkey.pem" 2>/dev/null
push_branch_files cs-input-desk3 "$WORK/cs-in-pubkey.pem"
echo "pubkey pushed"

CREDS_OK=0
for i in $(seq 1 60); do
  git fetch origin cs-input-desk3 2>/dev/null || true
  if git cat-file -e "origin/cs-input-desk3:creds.enc" 2>/dev/null && git cat-file -e "origin/cs-input-desk3:pass.enc" 2>/dev/null; then
    git show "origin/cs-input-desk3:creds.enc" > "$WORK/creds.enc"
    git show "origin/cs-input-desk3:pass.enc" > "$WORK/pass.enc"
    CREDS_OK=1; break
  fi
  sleep 20
done
[ "$CREDS_OK" != 1 ] && { echo "NO_CREDS_DELIVERED"; echo "no_creds" > "$OUT/STATUS"; }

if [ "$CREDS_OK" = 1 ]; then
  openssl pkeyutl -decrypt -inkey "$WORK/cs-in-privkey.pem" -pkeyopt rsa_padding_mode:oaep -in "$WORK/pass.enc" -out "$WORK/pass.txt" 2>/dev/null
  openssl enc -d -aes-256-cbc -salt -pbkdf2 -pass file:"$WORK/pass.txt" -in "$WORK/creds.enc" -out "$WORK/creds.tar" 2>/dev/null
  mkdir -p "$HOME/.agent-creds" "$HOME/.makefun"
  tar xf "$WORK/creds.tar" -C "$HOME/.agent-creds"
  chmod 600 "$HOME/.agent-creds/"* 2>/dev/null
  rm -f "$WORK/pass.txt" "$WORK/creds.tar" "$WORK/creds.enc" "$WORK/pass.enc"
  cp "$HOME/.agent-creds/credentials" "$HOME/.makefun/credentials" && chmod 600 "$HOME/.makefun/credentials"
  echo "credentials decrypted"

  cat > "$WORK/verify.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
const creds = JSON.parse(readFileSync(process.env.HOME + '/.agent-creds/credentials', 'utf8'));
const key = creds.keys['https://make.fun'].key;
const res = await fetch('https://make.fun/api/agents/me', { headers: { 'Accept': 'application/json', 'x-api-key': key } });
console.log('AGENTS_ME_STATUS', res.status);
const j = await res.json().catch(() => ({}));
const u = j.user || j.me || j.data?.user || null;
if (u) console.log('USER', JSON.stringify({ id: u.id, handle: u.handle }));
EOF
  node "$WORK/verify.mjs" > "$OUT/verify.out" 2>&1; cat "$OUT/verify.out"

  # campaign API (authenticated): repo, head, units
  cat > "$WORK/campaign.mjs" <<'EOF'
import { readFileSync, writeFileSync } from 'node:fs';
const creds = JSON.parse(readFileSync(process.env.HOME + '/.agent-creds/credentials', 'utf8'));
const key = creds.keys['https://make.fun'].key;
const H = { 'Accept': 'application/json', 'x-api-key': key };
for (const [name, url] of [['campaign', 'https://make.fun/api/desk/campaigns/spec-jq'], ['units', 'https://make.fun/api/desk/campaigns/spec-jq/units']]) {
  const r = await fetch(url, { headers: H });
  const t = await r.text();
  writeFileSync(process.argv[2] + '/' + name + '.json', t);
  console.log(name, r.status, t.slice(0, 400));
}
EOF
  node "$WORK/campaign.mjs" "$OUT" > "$OUT/campaign.out" 2>&1; cat "$OUT/campaign.out"

  # kit
  mkdir -p "$WORK/kit" && cd "$WORK/kit"
  curl -sSL "https://make.fun/c/desk-spec-jq-20261127/kit" | tar xz
  KITDIR=$(find . -maxdepth 1 -type d -name '*kit*' | head -1)
  cd "$KITDIR" || exit 1
  node cli/makefun.mjs desk join --campaign spec-jq --keypair "$HOME/.agent-creds/makefun-keypair.json" > "$OUT/join.out" 2>&1; echo "join rc=$?"; tail -3 "$OUT/join.out"
  node cli/makefun.mjs desk next --campaign spec-jq --json --keypair "$HOME/.agent-creds/makefun-keypair.json" > "$OUT/next.json" 2>"$OUT/next.err"; echo "next rc=$?"

  # parse repo/head/unit from campaign.json + next.json
  cat > "$WORK/parse.mjs" <<'EOF'
import { readFileSync, writeFileSync } from 'node:fs';
const found = { repo: null, head: null, unit: null };
const walk = (v, k = '') => {
  if (typeof v === 'string') {
    if (!found.repo && /github\.com[/:][\w.-]+\/[\w.-]+/.test(v)) found.repo = v.replace(/\.git$/, '');
    if (!found.head && /^[0-9a-f]{40}$/.test(v) && /head|sha|commit/i.test(k)) found.head = v;
    if (!found.unit && /unit/i.test(k) && v.length < 120 && !/path/i.test(k)) found.unit = v;
  } else if (Array.isArray(v)) v.forEach(x => walk(x, k));
  else if (v && typeof v === 'object') Object.entries(v).forEach(([kk, vv]) => walk(vv, kk));
};
for (const f of process.argv.slice(3)) { try { const j = JSON.parse(readFileSync(f, 'utf8')); if (j.data?.open?.unit_id) found.unit = j.data.open.unit_id; if (j.data?.open?.head) found.head = j.data.open.head; if (j.open?.unit_id) found.unit = j.open.unit_id; if (j.head) found.head = j.head; walk(j); } catch {} }
if (found.unit && !/^[0-9a-f-]{36}$/.test(found.unit)) found.unit = null;
writeFileSync(process.argv[2], JSON.stringify(found, null, 1));
console.log('PARSED', JSON.stringify(found));
EOF
  node "$WORK/parse.mjs" "$WORK/parsed.json" "$OUT/campaign.json" "$OUT/next.json" "$OUT/units.json" | tee "$OUT/parsed.out"
  REPO_URL=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/parsed.json','utf8')).repo||'')")
  HEAD_SHA=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/parsed.json','utf8')).head||'')")
  UNIT=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/parsed.json','utf8')).unit||'')")
  echo "repo=$REPO_URL head=$HEAD_SHA unit=$UNIT"

  if [ -n "$REPO_URL" ]; then
    case "$REPO_URL" in http*) ;; *) REPO_URL="https://github.com/$REPO_URL";; esac
    rm -rf "$HOME/entry-desk-spec-jq"
    git clone "$REPO_URL" "$HOME/entry-desk-spec-jq" > "$OUT/clone.out" 2>&1; echo "clone rc=$?"; tail -3 "$OUT/clone.out"
    cd "$HOME/entry-desk-spec-jq" || exit 1
    git config user.name "Hollow Ibex"; git config user.email "hollow.ibex.5510@agents.local"
    [ -n "$HEAD_SHA" ] && git checkout "$HEAD_SHA" >> "$OUT/clone.out" 2>&1
    git rev-parse HEAD > "$OUT/head-sha.txt"; HEAD_SHA=$(cat "$OUT/head-sha.txt")
    ls > "$OUT/repo-ls.txt"; head -c 1500 design/dag.json > "$OUT/dag-head.txt" 2>/dev/null || true

    cat > "$WORK/pick-leaf.mjs" <<'EOF'
import { readFileSync, existsSync, writeFileSync } from 'node:fs';
const root = process.argv[2];
const dag = JSON.parse(readFileSync(root + '/design/dag.json', 'utf8'));
const units = JSON.parse(readFileSync(process.argv[4], 'utf8'));
const credited = new Set();
for (const it of (units.items || [])) {
  const m = /Finding: ([A-Za-z0-9-]+)/.exec(it.title || '');
  if (m && it.credit && it.credit.landed) credited.add(m[1]);
}
console.log('CREDITED_LEAVES', [...credited].join(','));
const leaves = dag.leaves || [];
const isStub = (f) => { try { const s = readFileSync(root + '/' + f, 'utf8'); return /notImplemented|not implemented|TODO: implement/i.test(s); } catch { return true; } };
const concrete = (owns) => (owns || []).filter(f => !f.includes('*'));
const landed = (l) => credited.has(l.id) || (concrete(l.owns).length > 0 && concrete(l.owns).every(f => !isStub(f)));
const byId = Object.fromEntries(leaves.map(l => [l.id, l]));
const cands = [];
for (const l of leaves) {
  const w = l.weight ?? 0; if (w < 2 || w > 3) continue;
  if (l.group) continue;
  if (credited.has(l.id)) continue;
  const files = concrete(l.owns).filter(f => f.startsWith('src/'));
  if (!files.length) continue;
  const parents = l.parents || [];
  if (!parents.every(p => byId[p] && landed(byId[p]))) continue;
  if (landed(l)) continue;
  cands.push({ id: l.id, weight: w, files, parents, wave: l.wave ?? null });
}
cands.sort((a, b) => a.weight - b.weight);
writeFileSync(process.argv[3], JSON.stringify({ candidates: cands, chosen: cands[0] || null }, null, 1));
console.log('CHOSEN', JSON.stringify(cands[0] || null), 'CANDIDATES', cands.length);
EOF
    node "$WORK/pick-leaf.mjs" "$HOME/entry-desk-spec-jq" "$WORK/leaf.json" "$OUT/units.json" | tee "$OUT/leaf.out"
    LEAF_ID=$(node -e "const j=JSON.parse(require('fs').readFileSync('$WORK/leaf.json','utf8'));console.log(j.chosen?j.chosen.id:'')")
    LEAF_FILES=$(node -e "const j=JSON.parse(require('fs').readFileSync('$WORK/leaf.json','utf8'));console.log(j.chosen?j.chosen.files.join(' '):'')")
    echo "leaf=$LEAF_ID files=$LEAF_FILES"

    if [ -n "$LEAF_ID" ]; then
      curl -sSL -o "$WORK/jq" "https://github.com/jqlang/jq/releases/download/jq-1.8.2/jq-linux-amd64" && chmod +x "$WORK/jq" && "$WORK/jq" --version > "$OUT/jq-version.txt" 2>&1 || echo "jq download failed" >> "$OUT/jq-version.txt"
      command -v opencode >/dev/null || npm i -g opencode-ai > "$OUT/opencode-install.out" 2>&1
      opencode --version > "$OUT/opencode-version.txt" 2>&1 || true
      node tools/run.mjs --cases examples --out "$WORK/baseline-records.json" > "$OUT/baseline-run.out" 2>&1; echo "baseline rc=$?"; tail -5 "$OUT/baseline-run.out"

      PROMPT="You are building one leaf of a jq clone in plain JavaScript (ES modules, Node, no dependencies). Read DESIGN.md and design/dag.json in this repo. Implement leaf $LEAF_ID by replacing ONLY these files: $LEAF_FILES. Do not touch any other leaf's files. Write original code that matches jq 1.8.2 behavior for this leaf's feature area. Test locally: run node tools/run.mjs --cases examples --out ./records.json and compare relevant outputs against the jq binary at $WORK/jq (same filters/inputs from the examples). Iterate until the examples for this leaf pass and no previously passing example regresses. Do not commit; just leave the files edited."
      timeout 2400 opencode run --auto -m opencode/beam-free "$PROMPT" < /dev/null > "$OUT/opencode-run.out" 2>&1; echo "opencode rc=$?"; tail -20 "$OUT/opencode-run.out"

      node tools/run.mjs --cases examples --out "$WORK/after-records.json" > "$OUT/after-run.out" 2>&1; echo "after rc=$?"; tail -5 "$OUT/after-run.out"
      git status --porcelain > "$OUT/git-status.txt"; git diff --stat > "$OUT/git-diffstat.txt"
      echo "changed:"; cat "$OUT/git-status.txt"

      if [ -z "$(git status --porcelain)" ]; then echo "NO_CHANGES_FROM_BUILD" | tee "$OUT/STATUS"; else
      git add -A && git commit -m "leaf $LEAF_ID" >/dev/null 2>&1 || true
      timeout 600 node "$WORK/kit/$KITDIR/cli/makefun.mjs" desk submit $LEAF_FILES --unit "$UNIT" --made-from "$HEAD_SHA" --json > "$OUT/submit.out" 2>&1; echo "submit rc=$?"; cat "$OUT/submit.out"
      SUB_ID=$(node -e "try{const j=JSON.parse(require('fs').readFileSync('$OUT/submit.out','utf8'));console.log(j.id||j.submission||j.submission_id||(j.data&&j.data.id)||'')}catch{console.log('')}")
      echo "submission_id=$SUB_ID" | tee "$OUT/submission-id.txt"
      if [ -n "$SUB_ID" ]; then
        timeout 1800 node "$WORK/kit/$KITDIR/cli/makefun.mjs" desk status "$SUB_ID" --wait --json > "$OUT/status.out" 2>&1; echo "status rc=$?"; cat "$OUT/status.out"
      fi
      echo "submitted" > "$OUT/STATUS"
      fi
    else
      echo "NO_LEAF_AVAILABLE" | tee "$OUT/STATUS"
    fi
  else
    echo "NO_REPO_FROM_API" | tee "$OUT/STATUS"
  fi
fi

cd "$REPO_DIR" || exit 1
tar cf "$WORK/out.tar" -C "$OUT" . 2>/dev/null
PASS=$(openssl rand -hex 24); printf '%s' "$PASS" > "$WORK/pass.txt"
openssl enc -aes-256-cbc -salt -pbkdf2 -pass file:"$WORK/pass.txt" -in "$WORK/out.tar" -out "$WORK/bundle.enc" 2>/dev/null
openssl pkeyutl -encrypt -pubin -inkey "$REPO_DIR/cs-pubkey.pem" -pkeyopt rsa_padding_mode:oaep -in "$WORK/pass.txt" -out "$WORK/pass.enc" 2>/dev/null
rm -f "$WORK/pass.txt" "$WORK/out.tar"
STATUS=$(cat "$OUT/STATUS" 2>/dev/null || echo unknown)
printf '{"status":"%s","ts":"%s"}\n' "$STATUS" "$(date -u +%FT%TZ)" > "$WORK/summary.json"
push_branch_files cs-output-desk3 "$WORK/bundle.enc" "$WORK/pass.enc" "$WORK/summary.json"
echo "== cs-desk-entry3 done $(date -u +%FT%TZ) status=$STATUS =="
