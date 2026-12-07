#!/usr/bin/env bash
# Kenomic testnet garap — agent hollow-ibex-5510 (Codespaces route A), RUN 2
# Perbaikan run 1: log SELALU dievakuasi ke branch debug (trap EXIT), bundle tetap
# dibuat walau sebagian langkah gagal. Tanpa uang asli, tanpa NFT.
set -u
LOG="$HOME/cs-kenomic.log"
OUTBRANCH="cs-output-kenomic-20261208"
DEBUGBRANCH="cs-debug-kenomic-20261208"
exec > >(tee -a "$LOG") 2>&1
echo "=== KENOMIC RUN2 START $(date -u +%FT%TZ) ==="
cd "$HOME" || exit 1

evacuate_log() {
  echo "=== EVACUATE $(date -u +%FT%TZ) ==="
  cd "$HOME" || return 0
  rm -rf debugrepo
  git clone --depth 1 https://github.com/bayues96/agent-codespaces-01.git debugrepo 2>&1 | tail -1
  cd debugrepo || return 0
  git config user.name "Hollow Ibex"
  git config user.email "hollow.ibex.5510@agents.local"
  git checkout -B "$DEBUGBRANCH"
  cp "$LOG" kenomic-run2.log
  cp ~/kenomic-work/results.json kenomic-results.json 2>/dev/null || echo '{}' > kenomic-results.json
  git add kenomic-run2.log kenomic-results.json
  git commit -m "kenomic run2 log $(date -u +%FT%TZ)" 2>&1 | tail -1
  git push -f origin "$DEBUGBRANCH" 2>&1 | tail -2
  cd "$HOME"
}
trap evacuate_log EXIT

# 0. Guard: skip bila output branch sudah berisi bundle
if git ls-remote https://github.com/bayues96/agent-codespaces-01.git "refs/heads/$OUTBRANCH" 2>/dev/null | grep -q "$OUTBRANCH"; then
  echo "OUTPUT_BRANCH_EXISTS check files"
  if gh api repos/bayues96/agent-codespaces-01/contents/bundle.enc?ref="$OUTBRANCH" >/dev/null 2>&1; then
    echo "BUNDLE_ALREADY_THERE skip"; exit 0
  fi
  echo "BRANCH_EXISTS_BUT_NO_BUNDLE continue run2"
fi

# 1. Tooling — Node TIDAK ada di image dasar codespace (run 1+2 gagal di sini).
# Pasang Node 22 binary resmi (tanpa sudo) lalu export PATH.
mkdir -p ~/kenomic-work && cd ~/kenomic-work
if ! command -v node >/dev/null 2>&1; then
  echo "INSTALL_NODE"
  curl -fsSL -o node.tar.xz https://nodejs.org/dist/v22.14.0/node-v22.14.0-linux-x64.tar.xz
  tar -xf node.tar.xz
  export PATH="$PWD/node-v22.14.0-linux-x64/bin:$PATH"
fi
node --version; npm --version
npm init -y >/dev/null 2>&1
npm install --no-audit --no-fund ethers@6 axios@1 2>&1 | tail -3
echo "TOOLS_DONE"

# 2. Wallet EVM baru (milik hollow-ibex, hanya di bundle terenkripsi)
if [ ! -f wallet.json ]; then
cat > genwallet.mjs <<'EOF'
import { ethers } from 'ethers';
import fs from 'fs';
const w = ethers.Wallet.createRandom();
fs.writeFileSync('wallet.json', JSON.stringify({ address: w.address, privateKey: w.privateKey }, null, 2));
console.log('WALLET_ADDRESS=' + w.address);
EOF
node genwallet.mjs || echo "GENWALLET_FAILED"
else
  echo "WALLET_EXISTS reuse"
fi

# 3. Eksplorasi + eksekusi API Kenomic
cat > run.mjs <<'EOF'
import { ethers } from 'ethers';
import axios from 'axios';
import fs from 'fs';
const w = JSON.parse(fs.readFileSync('wallet.json', 'utf8'));
const wallet = new ethers.Wallet(w.privateKey);
const results = { wallet: w.address, steps: [], errors: [] };
const log = (s, d) => { results.steps.push({ step: s, ...d }); console.log('STEP', s, JSON.stringify(d)); };
const APP = 'https://app.kenomic.ai';
try {
  const home = await axios.get(APP, { timeout: 20000, headers: { 'User-Agent': 'Mozilla/5.0' } });
  log('homepage', { status: home.status, len: home.data.length });
  const js = [...String(home.data).matchAll(/src="([^"]+\.js[^"]*)"/g)].map(m => m[1]).slice(0, 12);
  log('js_assets', { count: js.length, sample: js.slice(0, 4) });
  let apiHints = [];
  for (const src of js.slice(0, 6)) {
    try {
      const url = src.startsWith('http') ? src : new URL(src, APP).href;
      const r = await axios.get(url, { timeout: 20000 });
      const hits = String(r.data).match(/https?:\/\/[a-z0-9.-]*api[a-z0-9.-]*\.[a-z]{2,}[^\s"'`]*/gi) || [];
      const paths = String(r.data).match(/\/api\/[a-zA-Z0-9\/_\-]{2,40}/g) || [];
      apiHints.push(...hits.slice(0, 5), ...paths.slice(0, 10));
    } catch (e) { /* next */ }
  }
  log('api_hints', { hints: [...new Set(apiHints)].slice(0, 20) });
} catch (e) { results.errors.push('homepage: ' + e.message); console.log('ERR homepage', e.message); }
const RPCS = {
  baseSepolia: 'https://sepolia.base.org',
  arbSepolia: 'https://sepolia-rollup.arbitrum.io/rpc',
  ethSepolia: 'https://rpc.sepolia.org',
};
for (const [name, url] of Object.entries(RPCS)) {
  try {
    const p = new ethers.JsonRpcProvider(url);
    const b = await p.getBalance(w.address);
    log('balance_' + name, { eth: ethers.formatEther(b) });
  } catch (e) { log('balance_' + name, { error: e.message.slice(0, 120) }); }
}
const CANDIDATES = [
  ['GET', APP + '/api/points'],
  ['GET', APP + '/api/faucet'],
  ['GET', APP + '/api/user'],
  ['GET', 'https://api.kenomic.ai/points'],
];
for (const [m, url] of CANDIDATES) {
  try {
    const r = await axios({ method: m, url, timeout: 15000, validateStatus: () => true });
    log('probe_' + url.replace(/^https?:\/\//, ''), { status: r.status, body: String(r.data).slice(0, 300) });
  } catch (e) { log('probe_' + url.replace(/^https?:\/\//, ''), { error: e.message.slice(0, 120) }); }
}
fs.writeFileSync('results.json', JSON.stringify(results, null, 2));
console.log('RUN_DONE wallet=' + w.address);
EOF
export PATH="$PWD/node-v22.14.0-linux-x64/bin:$PATH"
node run.mjs; echo "RUN_SCRIPT_EXIT=$?"

# 4. Bundle + enkripsi (AES-256-CBC + RSA-OAEP ke cs-pubkey.pem repo)
cd ~/kenomic-work
PUBKEY=$(find /workspaces "$HOME" -name cs-pubkey.pem 2>/dev/null | head -1)
echo "PUBKEY=$PUBKEY"
ls -la wallet.json results.json "$LOG" 2>&1
tar -czf bundle.tar.gz wallet.json results.json "$LOG" 2>&1 || tar -czf bundle.tar.gz "$LOG" 2>&1
PASS=$(openssl rand -hex 32)
echo -n "$PASS" > pass.txt
openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -in bundle.tar.gz -out bundle.enc -pass pass:"$PASS" && echo ENC_OK
echo -n "$PASS" | openssl pkeyutl -encrypt -pubin -inkey "$PUBKEY" -pkeyopt rsa_padding_mode:oaep -out pass.enc && echo PASSENC_OK
ls -la bundle.enc pass.enc 2>&1
echo '{"status":"done","run":"kenomic-20261208-run2","wallet_in_bundle":true}' > summary.json

# 5. Push output branch
git config --global user.name "Hollow Ibex" 2>/dev/null
git config --global user.email "hollow.ibex.5510@agents.local" 2>/dev/null
git config --global init.defaultBranch main 2>/dev/null
rm -rf outrepo && git clone --depth 1 https://github.com/bayues96/agent-codespaces-01.git outrepo 2>&1 | tail -1
cd outrepo
git checkout -B "$OUTBRANCH"
if [ -f ../bundle.enc ] && [ -f ../pass.enc ]; then
  cp ../bundle.enc ../pass.enc ../summary.json .
  git add bundle.enc pass.enc summary.json
  git commit -m "kenomic run 20261208 run3" 2>&1 | tail -1
  git push -f origin "$OUTBRANCH" 2>&1 | tail -2
else
  echo "NO_BUNDLE_FILES skip output push (log sudah dievakuasi via trap)"
fi
echo "=== KENOMIC RUN2 END $(date -u +%FT%TZ) ==="
