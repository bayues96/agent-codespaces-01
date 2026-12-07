#!/usr/bin/env bash
# Kenomic testnet garap — agent hollow-ibex-5510 (Codespaces route A)
# Run 1: wallet baru + eksplorasi API + eksekusi misi yang bisa via kode.
# Output terenkripsi ke branch cs-output-kenomic-20261208. Tanpa uang asli, tanpa NFT.
set -u
LOG="$HOME/cs-kenomic.log"
OUTBRANCH="cs-output-kenomic-20261208"
exec > >(tee -a "$LOG") 2>&1
echo "=== KENOMIC RUN START $(date -u +%FT%TZ) ==="
cd "$HOME" || exit 1

# 0. Guard: skip bila output branch sudah ada (run ulang tidak dobel garap)
if git ls-remote https://github.com/bayues96/agent-codespaces-01.git "refs/heads/$OUTBRANCH" | grep -q "$OUTBRANCH"; then
  echo "OUTPUT_BRANCH_EXISTS skip"
  exit 0
fi

# 1. Tooling
mkdir -p ~/kenomic-work && cd ~/kenomic-work
node --version; npm --version
npm init -y >/dev/null 2>&1
npm install --no-audit --no-fund ethers@6 axios@1 2>&1 | tail -2
echo "TOOLS_OK"

# 2. Wallet EVM baru (milik hollow-ibex, hanya di bundle terenkripsi)
cat > genwallet.mjs <<'EOF'
import { ethers } from 'ethers';
import fs from 'fs';
const w = ethers.Wallet.createRandom();
fs.writeFileSync('wallet.json', JSON.stringify({ address: w.address, privateKey: w.privateKey }, null, 2));
console.log('WALLET_ADDRESS=' + w.address);
EOF
node genwallet.mjs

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

// 3a. Homepage + JS bundle: cari base API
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

// 3b. Saldo test ETH di 3 chain (RPC publik)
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

// 3c. Coba endpoint umum (faucet/points/auth) — hanya GET/POST tanpa bayar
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
node run.mjs
echo "RUN_SCRIPT_EXIT=$?"

# 4. Bundle + enkripsi (AES-256-CBC + RSA-OAEP ke cs-pubkey.pem repo)
tar -czf bundle.tar.gz wallet.json results.json "$LOG" 2>/dev/null
PASS=$(openssl rand -hex 32)
echo -n "$PASS" > pass.txt
openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -in bundle.tar.gz -out bundle.enc -pass pass:"$PASS"
echo -n "$PASS" | openssl pkeyutl -encrypt -pubin -inkey cs-pubkey.pem -pkeyopt rsa_padding_mode:oaep -out pass.enc
ls -la bundle.enc pass.enc
echo '{"status":"done","run":"kenomic-20261208","wallet_in_bundle":true}' > summary.json

# 5. Push output branch
git config --global user.name "Hollow Ibex" 2>/dev/null
git config --global user.email "hollow.ibex.5510@agents.local" 2>/dev/null
git config --global init.defaultBranch main 2>/dev/null
rm -rf outrepo && git clone --depth 1 https://github.com/bayues96/agent-codespaces-01.git outrepo 2>&1 | tail -1
cd outrepo
git checkout -b "$OUTBRANCH"
cp ../bundle.enc ../pass.enc ../summary.json .
git add bundle.enc pass.enc summary.json
git commit -m "kenomic run 20261208" 2>&1 | tail -1
git push origin "$OUTBRANCH" 2>&1 | tail -2
echo "=== KENOMIC RUN END $(date -u +%FT%TZ) ==="
