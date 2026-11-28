#!/usr/bin/env bash
# Runs inside the codespace via devcontainer postStartCommand.
# agent-codespaces-01 (hollow-ibex-5510) keyless bundle test.
# Flow: publish codespace RSA pubkey -> receive encrypted credentials ->
# decrypt locally (mode 600) -> verify make.fun -> install opencode ->
# keyless opencode free-model session in ~/bundle-test -> make.fun bundle
# --dry-run -> encrypt all outputs with main-VM pubkey -> push cs-output-bundle.
# No plaintext secrets ever leave this codespace. No submits.
set -u
cd "$(dirname "$0")"
exec >>cs-bundle-test.log 2>&1
echo "=== cs-bundle-test start $(date -u +%FT%TZ) host=$(hostname)"

if git ls-remote --exit-code origin cs-output-bundle >/dev/null 2>&1; then
  echo "cs-output-bundle branch already exists, skipping"
  exit 0
fi

ORIGIN_URL=$(git remote get-url origin)
IP=$(curl -s --max-time 15 https://api.ipify.org || echo unknown)
HOST=$(hostname)
echo "ip=$IP host=$HOST"

# ---------- Phase A: publish codespace pubkey, wait for encrypted creds ----------
IN=/tmp/cs-in
rm -rf "$IN"; mkdir -p "$IN"; chmod 700 "$IN"
openssl genrsa -out "$IN/cs-in-privkey.pem" 3072 2>/dev/null
chmod 600 "$IN/cs-in-privkey.pem"
openssl rsa -in "$IN/cs-in-privkey.pem" -pubout -out "$IN/cs-in-pubkey.pem" 2>/dev/null

PUB=/tmp/cs-pub-push
rm -rf "$PUB"; mkdir -p "$PUB"
cp "$IN/cs-in-pubkey.pem" "$PUB/"
echo "waiting for cred.enc + cred-pass.enc" > "$PUB/READY.txt"
cd "$PUB"
git init -q
git config user.email "agent-codespaces-01@users.noreply.github.com"
git config user.name "agent-codespaces-01"
git add -A && git commit -q -m "cs-input pubkey $(date -u +%FT%TZ)"
git push -f "$ORIGIN_URL" HEAD:cs-input
echo "pubkey push rc=$?"
cd - >/dev/null

GOT_CREDS=0
for i in $(seq 1 150); do
  if git fetch -q origin cs-input 2>/dev/null; then
    if git cat-file -e FETCH_HEAD:cred.enc 2>/dev/null && git cat-file -e FETCH_HEAD:cred-pass.enc 2>/dev/null; then
      git show FETCH_HEAD:cred.enc > "$IN/cred.enc"
      git show FETCH_HEAD:cred-pass.enc > "$IN/cred-pass.enc"
      GOT_CREDS=1
      echo "creds received after $i polls"
      break
    fi
  fi
  sleep 10
done
echo "got_creds=$GOT_CREDS"

CREDDIR="$HOME/agent-codespaces-01-creds"
VERIFY_STATUS=none
FIRST_SLUG=""
if [ "$GOT_CREDS" = "1" ]; then
  PASS=$(openssl pkeyutl -decrypt -inkey "$IN/cs-in-privkey.pem" -pkeyopt rsa_padding_mode:oaep -in "$IN/cred-pass.enc")
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass "pass:$PASS" -in "$IN/cred.enc" -out "$IN/creds.tar.gz"
  unset PASS
  rm -rf "$CREDDIR"; mkdir -p "$CREDDIR"; chmod 700 "$CREDDIR"
  tar -xzf "$IN/creds.tar.gz" -C "$CREDDIR"
  chmod 600 "$CREDDIR"/* 2>/dev/null || true
  ls -la "$CREDDIR"
  node verify-bundle.mjs "$CREDDIR/credentials" > verify.out 2>&1
  echo "verify rc=$?"
  cat verify.out
  VERIFY_STATUS=$(grep -E '^AGENTS_ME_STATUS' verify.out | awk '{print $2}')
  FIRST_SLUG=$(grep -E '^FIRST_SLUG' verify.out | awk '{print $2}')
fi
echo "verify_status=$VERIFY_STATUS first_slug=$FIRST_SLUG"

# ---------- Phase B: install opencode ----------
if ! command -v opencode >/dev/null 2>&1; then
  npm i -g opencode-ai >/tmp/opencode-install.log 2>&1
  echo "opencode install rc=$?"
fi
opencode --version 2>&1 | head -2 || true

# ---------- Phase C: bundle-test repo + keyless opencode session ----------
BT="$HOME/bundle-test"
rm -rf "$BT"; mkdir -p "$BT"
cd "$BT"
git init -q
git config user.name "Hollow Ibex"
git config user.email "hollow.ibex.5510@agents.local"
echo "# bundle test repo for agent-codespaces-01" > README.md
git add -A && git commit -q -m "init bundle test"
cd - >/dev/null

OPENCODE_RESULT=not_run
FREE_MODEL=""
opencode models > /tmp/opencode-models.txt 2>&1 || true
echo "--- opencode models (first 40) ---"
head -40 /tmp/opencode-models.txt
FREE_MODEL=$(grep -oE 'opencode/[a-z0-9._-]+' /tmp/opencode-models.txt | head -1)
echo "free_model=$FREE_MODEL"

if [ -n "$FREE_MODEL" ]; then
  cd "$BT"
  timeout 900 opencode run -m "$FREE_MODEL" "Create a file named hello-codespaces.txt containing exactly: codespaces-opencode-ok" < /dev/null > /tmp/opencode-run.out 2>&1
  ORC=$?
  echo "opencode run rc=$ORC"
  tail -30 /tmp/opencode-run.out
  if [ -f hello-codespaces.txt ]; then
    echo "hello file: $(cat hello-codespaces.txt)"
    OPENCODE_RESULT=file_created
  elif grep -qiE '429|FreeUsageLimit|rate.?limit' /tmp/opencode-run.out; then
    OPENCODE_RESULT=rate_limited_429
    grep -iE '429|FreeUsageLimit|rate.?limit|retry' /tmp/opencode-run.out | head -5
  else
    OPENCODE_RESULT=failed_no_file
  fi
  cd - >/dev/null
fi
echo "opencode_result=$OPENCODE_RESULT"

# ---------- Phase D: kit + bundle --dry-run ----------
BUNDLE_VERDICT=not_run
SLUG="${FIRST_SLUG:-token-radar-01}"
echo "kit slug=$SLUG"
mkdir -p "$HOME/kit-work"
if curl -sSL --max-time 120 "https://make.fun/c/$SLUG/kit" -o /tmp/kit.tar.gz && tar -tzf /tmp/kit.tar.gz >/dev/null 2>&1; then
  tar -xzf /tmp/kit.tar.gz -C "$HOME/kit-work"
  KITDIR=$(find "$HOME/kit-work" -maxdepth 5 -name makefun.mjs | head -1)
  find "$HOME/kit-work" -maxdepth 3 | head -30
  echo "kit cli=$KITDIR"
  if [ -n "$KITDIR" ]; then
    node "$KITDIR" bundle --help > /tmp/bundle-help.txt 2>&1 || true
    node "$KITDIR" bundle --repo "$BT" --dry-run > /tmp/bundle-dryrun.out 2>&1
    BRC=$?
    echo "bundle dry-run rc=$BRC"
    cat /tmp/bundle-dryrun.out
    if grep -qiE 'matched to the repository' /tmp/bundle-dryrun.out; then
      BUNDLE_VERDICT=session_found_matched
    elif grep -qiE 'no session of' /tmp/bundle-dryrun.out; then
      BUNDLE_VERDICT=no_session_found
    elif [ "$BRC" = "0" ]; then
      BUNDLE_VERDICT=session_found
    else
      BUNDLE_VERDICT=error_rc_$BRC
    fi
  fi
else
  echo "kit download failed for slug $SLUG"
  BUNDLE_VERDICT=kit_download_failed
fi
echo "bundle_verdict=$BUNDLE_VERDICT"

# ---------- Phase E: encrypt outputs, push cs-output-bundle ----------
STATUS=ok
[ "$GOT_CREDS" = "1" ] || STATUS=no_creds
[ "$VERIFY_STATUS" = "200" ] || STATUS=verify_failed

cat > summary.json <<EOF
{"status":"$STATUS","verify_status":"${VERIFY_STATUS:-}","codespace_ip":"$IP","hostname":"$HOST","free_model":"${FREE_MODEL:-}","opencode_result":"$OPENCODE_RESULT","bundle_verdict":"$BUNDLE_VERDICT","kit_slug":"$SLUG","ran_at":"$(date -u +%FT%TZ)"}
EOF
cat summary.json

OUT=/tmp/cs-out
rm -rf "$OUT"; mkdir -p "$OUT"
cp summary.json "$OUT/"
ls -la "$BT" > /tmp/bundle-test-listing.txt 2>&1 || true
ls -la "$HOME/.local/share/opencode" > /tmp/opencode-store-listing.txt 2>&1 || true
tar --ignore-failed-read -czf bundle.tar.gz summary.json verify.out cs-bundle-test.log \
  /tmp/opencode-models.txt /tmp/opencode-run.out /tmp/bundle-help.txt /tmp/bundle-dryrun.out \
  /tmp/bundle-test-listing.txt /tmp/opencode-store-listing.txt 2>/dev/null || \
  tar -czf bundle.tar.gz summary.json cs-bundle-test.log
PASS=$(openssl rand -hex 24)
openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass "pass:$PASS" -in bundle.tar.gz -out bundle.enc
printf %s "$PASS" | openssl pkeyutl -encrypt -pubin -inkey cs-pubkey.pem -pkeyopt rsa_padding_mode:oaep -out pass.enc
unset PASS
cp bundle.enc pass.enc "$OUT/"
echo "bundle encrypted"

cd "$OUT"
git init -q
git config user.email "agent-codespaces-01@users.noreply.github.com"
git config user.name "agent-codespaces-01"
git add -A
git commit -q -m "cs-output-bundle $(date -u +%FT%TZ) status=$STATUS"
git push "$ORIGIN_URL" HEAD:cs-output-bundle
echo "push rc=$?"
echo "=== cs-bundle-test done"
