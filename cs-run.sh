#!/usr/bin/env bash
# Runs inside the codespace via devcontainer postStartCommand.
# Registers a solo make.fun account (Sign in with Solana), encrypts the
# resulting keypair+credentials, and pushes ONLY the encrypted bundle +
# a public summary to branch cs-output. No plaintext secrets leave here.
set -u
cd "$(dirname "$0")"
exec >>cs-run.log 2>&1
echo "=== cs-run start $(date -u +%FT%TZ) host=$(hostname)"

if git ls-remote --exit-code origin cs-output >/dev/null 2>&1; then
  echo "cs-output branch already exists, skipping"
  exit 0
fi

node cs-register.mjs > register.out 2>&1
RC=$?
echo "register rc=$RC"
grep -E '^(KEYPAIR|WALLET|CHAIN_ID|HANDLE|USER_ID|EXPIRES_AT|REGISTER_OK|VERIFY|ME_STATUS|RENAME_STATUS|DONE|BLOCKER)' register.out || true

get() { grep -E "^$1 " register.out | tail -n 1 | cut -d' ' -f2-; }
WALLET=$(get WALLET); HANDLE=$(get HANDLE_FINAL); UID_=$(get USER_ID); EXP=$(get EXPIRES_AT)
IP=$(curl -s --max-time 15 https://api.ipify.org || echo unknown)
HOST=$(hostname)
STATUS=failed
if [ "$RC" -eq 0 ] && grep -q '^DONE' register.out; then STATUS=ok; fi

cat > summary.json <<EOF
{"status":"$STATUS","register_rc":$RC,"wallet":"${WALLET:-}","handle":"${HANDLE:-}","user_id":"${UID_:-}","expires_at":"${EXP:-}","codespace_ip":"$IP","hostname":"$HOST","ran_at":"$(date -u +%FT%TZ)"}
EOF

OUT=/tmp/cs-out
rm -rf "$OUT"; mkdir -p "$OUT"
cp summary.json "$OUT/"
if [ -f makefun-keypair.json ] && [ -f credentials ]; then
  tar -czf bundle.tar.gz makefun-keypair.json credentials summary.json register.out
  PASS=$(openssl rand -hex 24)
  openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass "pass:$PASS" -in bundle.tar.gz -out bundle.enc
  printf %s "$PASS" | openssl pkeyutl -encrypt -pubin -inkey cs-pubkey.pem -pkeyopt rsa_padding_mode:oaep -out pass.enc
  unset PASS
  cp bundle.enc pass.enc "$OUT/"
  echo "bundle encrypted"
fi

ORIGIN_URL=$(git remote get-url origin)
cd "$OUT"
git init -q
git config user.email "agent-codespaces-01@users.noreply.github.com"
git config user.name "agent-codespaces-01"
git add -A
git commit -q -m "cs-output $(date -u +%FT%TZ) status=$STATUS"
git push "$ORIGIN_URL" HEAD:cs-output
echo "push rc=$?"
echo "=== cs-run done"
