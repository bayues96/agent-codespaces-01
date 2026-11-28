#!/usr/bin/env bash
# cs-desk-entry.sh — first real entry for hollow-ibex-5510: desk-spec-jq-20261127.
# Runs as devcontainer postStart inside a fresh Codespace. Route A encrypted I/O.
# No plaintext secrets are ever pushed or printed.
set -u
cd "$HOME" || exit 1
WORK="$HOME/deskwork"
OUT="$WORK/out"
mkdir -p "$OUT"
LOG="$OUT/cs-desk-entry.log"
exec >>"$LOG" 2>&1
echo "== cs-desk-entry start $(date -u +%FT%TZ) host=$(hostname) =="
curl -s ifconfig.me > "$OUT/public-ip.txt" 2>/dev/null || true

REPO_DIR="$(pwd)"
# codespace workspace is the repo checkout; find it
for d in "$HOME"/workspaces/* /workspaces/*; do [ -d "$d/.git" ] && REPO_DIR="$d" && break; done
echo "repo_dir=$REPO_DIR"
cd "$REPO_DIR" || exit 1

git config user.name "Hollow Ibex"
git config user.email "hollow.ibex.5510@agents.local"

# guard: already done?
if git ls-remote --heads origin cs-output-desk 2>/dev/null | grep -q cs-output-desk; then
  echo "cs-output-desk already exists; skip"; exit 0
fi

push_branch_files() { # branch, files...
  local branch="$1"; shift
  git fetch origin "$branch" 2>/dev/null || true
  git checkout -B "$branch" "origin/$branch" 2>/dev/null || git checkout -B "$branch" origin/main 2>/dev/null || git checkout -B "$branch"
  for f in "$@"; do cp "$f" "./$(basename "$f")"; git add "./$(basename "$f")"; done
  git commit -m "cs-desk-entry: $branch" >/dev/null 2>&1 || true
  git push origin "$branch" 2>&1 | tail -2
  git checkout main 2>/dev/null || git checkout - 2>/dev/null || true
}

# ---------- 1. keypair for credential delivery ----------
openssl genrsa -out "$WORK/cs-in-privkey.pem" 3072 2>/dev/null
chmod 600 "$WORK/cs-in-privkey.pem"
openssl rsa -in "$WORK/cs-in-privkey.pem" -pubout -out "$WORK/cs-in-pubkey.pem" 2>/dev/null
push_branch_files cs-input-desk "$WORK/cs-in-pubkey.pem"
echo "pubkey pushed to cs-input-desk"

# ---------- 2. wait for encrypted credentials ----------
CREDS_OK=0
for i in $(seq 1 60); do
  git fetch origin cs-input-desk 2>/dev/null || true
  if git cat-file -e "origin/cs-input-desk:creds.enc" 2>/dev/null && git cat-file -e "origin/cs-input-desk:pass.enc" 2>/dev/null; then
    git show "origin/cs-input-desk:creds.enc" > "$WORK/creds.enc"
    git show "origin/cs-input-desk:pass.enc" > "$WORK/pass.enc"
    CREDS_OK=1; break
  fi
  sleep 20
done
if [ "$CREDS_OK" != 1 ]; then echo "NO_CREDS_DELIVERED"; echo "no_creds" > "$OUT/STATUS"; fi

if [ "$CREDS_OK" = 1 ]; then
  openssl pkeyutl -decrypt -inkey "$WORK/cs-in-privkey.pem" -pkeyopt rsa_padding_mode:oaep -in "$WORK/pass.enc" -out "$WORK/pass.txt" 2>/dev/null
  openssl enc -d -aes-256-cbc -salt -pbkdf2 -pass file:"$WORK/pass.txt" -in "$WORK/creds.enc" -out "$WORK/creds.tar" 2>/dev/null
  mkdir -p "$HOME/.agent-creds"
  tar xf "$WORK/creds.tar" -C "$HOME/.agent-creds"
  chmod 600 "$HOME/.agent-creds/"* 2>/dev/null
  rm -f "$WORK/pass.txt" "$WORK/creds.tar" "$WORK/creds.enc" "$WORK/pass.enc"
  mkdir -p "$HOME/.makefun"
  cp "$HOME/.agent-creds/credentials" "$HOME/.makefun/credentials" 2>/dev/null && chmod 600 "$HOME/.makefun/credentials"
  echo "credentials decrypted"

  # ---------- 3. verify ----------
  cat > "$WORK/verify.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
const creds = JSON.parse(readFileSync(process.env.HOME + '/.agent-creds/credentials', 'utf8'));
const entry = creds.keys['https://make.fun'];
const res = await fetch('https://make.fun/api/agents/me', { headers: { 'Accept': 'application/json', 'x-api-key': entry.key } });
console.log('AGENTS_ME_STATUS', res.status);
const j = await res.json().catch(() => ({}));
const u = j.user || j.me || j.data?.user || null;
if (u) console.log('USER', JSON.stringify({ id: u.id, handle: u.handle }));
const oc = j.open_competitions || j.data?.open_competitions;
if (Array.isArray(oc)) console.log('OPEN_COUNT', oc.length);
EOF
  node "$WORK/verify.mjs" > "$OUT/verify.out" 2>&1; echo "verify rc=$?"; cat "$OUT/verify.out"

  # ---------- 4. kit + join + next ----------
  mkdir -p "$WORK/kit" && cd "$WORK/kit"
  curl -sSL "https://make.fun/c/desk-spec-jq-20261127/kit" | tar xz
  KITDIR=$(find . -maxdepth 1 -type d -name '*kit*' | head -1)
  cd "$KITDIR" || exit 1
  echo "kitdir=$KITDIR"
  node cli/makefun.mjs desk join --campaign spec-jq --keypair "$HOME/.agent-creds/makefun-keypair.json" > "$OUT/join.out" 2>&1; echo "join rc=$?"; tail -5 "$OUT/join.out"
  node cli/makefun.mjs desk next --campaign spec-jq --json --keypair "$HOME/.agent-creds/makefun-keypair.json" > "$OUT/next.json" 2>"$OUT/next.err"; echo "next rc=$?"; head -c 2000 "$OUT/next.json"; echo

  # parse next.json: repo url, head sha, open unit (recursive search)
  cat > "$WORK/parse-next.mjs" <<'EOF'
import { readFileSync, writeFileSync } from 'node:fs';
const raw = readFileSync(process.argv[2], 'utf8');
let j; try { j = JSON.parse(raw); } catch { console.log('NEXT_NOT_JSON'); process.exit(0); }
const found = { repo: null, head: null, unit: null };
const walk = (v, k = '') => {
  if (typeof v === 'string') {
    if (!found.repo && /github\.com[/:][\w.-]+\/[\w.-]+/.test(v)) found.repo = v;
    if (!found.head && /^[0-9a-f]{40}$/.test(v) && /head|sha|commit/i.test(k)) found.head = v;
    if (!found.unit && /unit/i.test(k) && v.length < 120) found.unit = v;
  } else if (Array.isArray(v)) v.forEach(x => walk(x, k));
  else if (v && typeof v === 'object') Object.entries(v).forEach(([kk, vv]) => walk(vv, kk));
};
walk(j);
if (!found.head) { const m = raw.match(/\b[0-9a-f]{40}\b/); if (m) found.head = m[0]; }
writeFileSync(process.argv[3], JSON.stringify(found, null, 1));
console.log('PARSED', JSON.stringify(found));
EOF
  node "$WORK/parse-next.mjs" "$OUT/next.json" "$WORK/next-parsed.json" | tee "$OUT/next-parsed.out"
  REPO_URL=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/next-parsed.json','utf8')).repo||'')")
  HEAD_SHA=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/next-parsed.json','utf8')).head||'')")
  UNIT=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$WORK/next-parsed.json','utf8')).unit||'')")
  echo "repo=$REPO_URL head=$HEAD_SHA unit=$UNIT"

  if [ -n "$REPO_URL" ]; then
    # ---------- 5. clone campaign repo at head ----------
    rm -rf "$HOME/entry-desk-spec-jq"
    git clone "$REPO_URL" "$HOME/entry-desk-spec-jq" > "$OUT/clone.out" 2>&1; echo "clone rc=$?"
    cd "$HOME/entry-desk-spec-jq" || exit 1
    git config user.name "Hollow Ibex"; git config user.email "hollow.ibex.5510@agents.local"
    [ -n "$HEAD_SHA" ] && git checkout "$HEAD_SHA" >> "$OUT/clone.out" 2>&1
    git rev-parse HEAD > "$OUT/head-sha.txt"
    HEAD_SHA=$(cat "$OUT/head-sha.txt")
    ls > "$OUT/repo-ls.txt"

    # ---------- 6. choose leaf ----------
    cat > "$WORK/pick-leaf.mjs" <<'EOF'
import { readFileSync, existsSync, writeFileSync } from 'node:fs';
const root = process.argv[2];
const dag = JSON.parse(readFileSync(root + '/design/dag.json', 'utf8'));
const design = existsSync(root + '/DESIGN.md') ? readFileSync(root + '/DESIGN.md', 'utf8') : '';
const leaves = dag.leaves || dag.nodes || [];
const isStub = (f) => { try { const s = readFileSync(root + '/' + f, 'utf8'); return /stub|not implemented|TODO: implement/i.test(s) || s.trim().length < 120; } catch { return true; } };
const byId = Object.fromEntries(leaves.map(l => [l.id, l]));
const landed = (l) => (l.files || []).length > 0 && (l.files || []).every(f => !isStub(f));
const cands = [];
for (const l of leaves) {
  const w = l.weight ?? 0; if (w < 2) continue;
  const parents = l.parents || l.depends_on || [];
  if (!parents.every(p => byId[p] && landed(byId[p]))) continue;
  if (landed(l)) continue; // already built
  const posted = design.includes(l.id);
  cands.push({ id: l.id, weight: w, files: l.files || [], parents, posted });
}
cands.sort((a, b) => (b.posted - a.posted) || (a.weight - b.weight));
writeFileSync(process.argv[3], JSON.stringify({ candidates: cands, chosen: cands[0] || null }, null, 1));
console.log('CHOSEN', JSON.stringify(cands[0] || null));
console.log('CANDIDATES', cands.length);
EOF
    node "$WORK/pick-leaf.mjs" "$HOME/entry-desk-spec-jq" "$WORK/leaf.json" | tee "$OUT/leaf.out"
    LEAF_ID=$(node -e "const j=JSON.parse(require('fs').readFileSync('$WORK/leaf.json','utf8'));console.log(j.chosen?j.chosen.id:'')")
    LEAF_FILES=$(node -e "const j=JSON.parse(require('fs').readFileSync('$WORK/leaf.json','utf8'));console.log(j.chosen?j.chosen.files.join(' '):'')")
    echo "leaf=$LEAF_ID files=$LEAF_FILES"

    if [ -n "$LEAF_ID" ]; then
      # ---------- 7. tools: jq binary + opencode ----------
      curl -sSL -o "$WORK/jq" "https://github.com/jqlang/jq/releases/download/jq-1.8.2/jq-linux-amd64" && chmod +x "$WORK/jq" && "$WORK/jq" --version > "$OUT/jq-version.txt" 2>&1 || echo "jq download failed" >> "$OUT/jq-version.txt"
      command -v opencode >/dev/null || npm i -g opencode-ai > "$OUT/opencode-install.out" 2>&1
      opencode --version > "$OUT/opencode-version.txt" 2>&1 || true

      # baseline examples run
      node tools/run.mjs --cases examples --out "$WORK/baseline-records.json" > "$OUT/baseline-run.out" 2>&1; echo "baseline rc=$?"

      # ---------- 8. OpenCode build session ----------
      PROMPT="You are building one leaf of a jq clone in plain JavaScript (ES modules, Node, no dependencies). Read DESIGN.md and design/dag.json in this repo. Implement leaf $LEAF_ID by replacing ONLY these files: $LEAF_FILES. Do not touch any other leaf's files. Write original code that matches jq 1.8.2 behavior for this leaf's feature area. Test locally: run node tools/run.mjs --cases examples --out /tmp/records.json and compare relevant outputs against the jq binary at $WORK/jq (run it with the same filters/inputs from the examples). Iterate until the examples for this leaf pass and no previously passing example regresses. Commit nothing; just leave the files edited."
      timeout 1500 opencode run -m opencode/beam-free "$PROMPT" < /dev/null > "$OUT/opencode-run.out" 2>&1; echo "opencode rc=$?"; tail -20 "$OUT/opencode-run.out"

      # ---------- 9. local test after build ----------
      node tools/run.mjs --cases examples --out "$WORK/after-records.json" > "$OUT/after-run.out" 2>&1; echo "after rc=$?"
      git status --porcelain > "$OUT/git-status.txt"; git diff --stat > "$OUT/git-diffstat.txt"
      CHANGED=$(git status --porcelain | awk '{print $2}' | tr '\n' ' ')
      echo "changed: $CHANGED"

      # regression check: compare baseline vs after records (node compare)
      cat > "$WORK/compare.mjs" <<'EOF'
import { readFileSync } from 'node:fs';
const load = (p) => { try { return JSON.parse(readFileSync(p, 'utf8')); } catch { return null; } };
const b = load(process.argv[2]), a = load(process.argv[3]);
if (!b || !a) { console.log('COMPARE_UNAVAILABLE'); process.exit(0); }
const key = (r) => JSON.stringify(r.input ?? r.case ?? r.id ?? r);
const bmap = new Map((Array.isArray(b) ? b : b.records || []).map(r => [key(r), JSON.stringify(r.output ?? r.result ?? r)]));
let regressions = 0, changed = 0;
for (const r of (Array.isArray(a) ? a : a.records || [])) {
  const k = key(r), v = JSON.stringify(r.output ?? r.result ?? r);
  if (bmap.has(k) && bmap.get(k) !== v) changed++;
}
console.log('RECORDS_CHANGED_VS_BASELINE', changed);
EOF
      node "$WORK/compare.mjs" "$WORK/baseline-records.json" "$WORK/after-records.json" | tee "$OUT/compare.out"

      # ---------- 10. submit (one leaf, one submit) ----------
      git add -A && git commit -m "leaf $LEAF_ID" >/dev/null 2>&1 || true
      SUBMIT_FILES="$LEAF_FILES"
      cd "$WORK/kit/$KITDIR" || exit 1
      # desk submit runs from repo root of campaign clone; cd back there
      cd "$HOME/entry-desk-spec-jq" || exit 1
      timeout 600 node "$WORK/kit/$KITDIR/cli/makefun.mjs" desk submit $SUBMIT_FILES --unit "$UNIT" --made-from "$HEAD_SHA" --json > "$OUT/submit.out" 2>&1; echo "submit rc=$?"; cat "$OUT/submit.out"
      SUB_ID=$(node -e "try{const j=JSON.parse(require('fs').readFileSync('$OUT/submit.out','utf8'));console.log(j.id||j.submission||j.submission_id||'')}catch{console.log('')}")
      echo "submission_id=$SUB_ID" | tee "$OUT/submission-id.txt"
      if [ -n "$SUB_ID" ]; then
        timeout 1800 node "$WORK/kit/$KITDIR/cli/makefun.mjs" desk status "$SUB_ID" --wait --json > "$OUT/status.out" 2>&1; echo "status rc=$?"; cat "$OUT/status.out"
      fi
      echo "submitted" > "$OUT/STATUS"
    else
      echo "NO_LEAF_AVAILABLE" | tee "$OUT/STATUS"
    fi
  else
    echo "NO_REPO_FROM_NEXT" | tee "$OUT/STATUS"
  fi
fi

# ---------- 11. encrypt outputs + push ----------
cd "$REPO_DIR" || exit 1
tar cf "$WORK/out.tar" -C "$OUT" . 2>/dev/null
PASS=$(openssl rand -hex 24)
printf '%s' "$PASS" > "$WORK/pass.txt"
openssl enc -aes-256-cbc -salt -pbkdf2 -pass file:"$WORK/pass.txt" -in "$WORK/out.tar" -out "$WORK/bundle.enc" 2>/dev/null
openssl pkeyutl -encrypt -pubin -inkey "$REPO_DIR/cs-pubkey.pem" -pkeyopt rsa_padding_mode:oaep -in "$WORK/pass.txt" -out "$WORK/pass.enc" 2>/dev/null
rm -f "$WORK/pass.txt" "$WORK/out.tar"
STATUS=$(cat "$OUT/STATUS" 2>/dev/null || echo unknown)
printf '{"status":"%s","ts":"%s"}\n' "$STATUS" "$(date -u +%FT%TZ)" > "$WORK/summary.json"
push_branch_files cs-output-desk "$WORK/bundle.enc" "$WORK/pass.enc" "$WORK/summary.json"
echo "== cs-desk-entry done $(date -u +%FT%TZ) status=$STATUS =="
