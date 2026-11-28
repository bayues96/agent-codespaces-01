// Subagent solo make.fun registration (Sign in with Solana) + random handle + verify.
// NEVER prints keypair, API key, or signatures. Isolated credentials in this folder.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { generateKeyPairSync, createPrivateKey, sign, randomInt } from 'node:crypto';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const B58 = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
function b58encode(buf) {
  let n = 0n;
  for (const b of buf) n = (n << 8n) + BigInt(b);
  let s = '';
  while (n > 0n) { s = B58[Number(n % 58n)] + s; n /= 58n; }
  for (const b of buf) { if (b === 0) s = '1' + s; else break; }
  return s;
}
function b58decode(s) {
  let n = 0n;
  for (const c of s) n = n * 58n + BigInt(B58.indexOf(c));
  let hex = n.toString(16); if (hex.length % 2) hex = '0' + hex;
  const bytes = Buffer.from(hex, 'hex');
  let leading = 0; for (const c of s) { if (c === '1') leading++; else break; }
  return Buffer.concat([Buffer.alloc(leading), bytes]);
}

const HERE = dirname(fileURLToPath(import.meta.url));
const KEYPAIR_FILE = resolve(HERE, 'makefun-keypair.json');
const CREDS_FILE = resolve(HERE, 'credentials');
const ORIGIN = 'https://make.fun';

if (!existsSync(KEYPAIR_FILE)) {
  const { privateKey } = generateKeyPairSync('ed25519');
  const jwk = privateKey.export({ format: 'jwk' });
  const seed = Buffer.from(jwk.d, 'base64url');
  const pub = Buffer.from(jwk.x, 'base64url');
  if (seed.length !== 32 || pub.length !== 32) throw new Error('bad ed25519 key lengths');
  writeFileSync(KEYPAIR_FILE, JSON.stringify([...seed, ...pub]), { mode: 0o600, flag: 'wx' });
  console.log('KEYPAIR_CREATED');
} else {
  console.log('KEYPAIR_EXISTS');
}

const arr = JSON.parse(readFileSync(KEYPAIR_FILE, 'utf8'));
if (!Array.isArray(arr) || arr.length !== 64) throw new Error('keypair must have 64 numbers');
const seed = Buffer.from(arr.slice(0, 32));
const pub = Buffer.from(arr.slice(32));
const address = b58encode(pub);
if (!b58decode(address).equals(pub)) throw new Error('base58 round-trip failed');
console.log('WALLET', address);

const jwk = { kty: 'OKP', crv: 'Ed25519', d: seed.toString('base64url'), x: pub.toString('base64url') };
const priv = createPrivateKey({ key: jwk, format: 'jwk' });
function signB58(text) {
  const sig = sign(null, Buffer.from(text, 'utf8'), priv);
  if (sig.length !== 64) throw new Error('signature must be 64 bytes');
  return b58encode(sig);
}

async function raw(path, { method = 'GET', body, apiKey, extraHeaders } = {}) {
  const headers = { 'Accept': 'application/json', ...(extraHeaders || {}) };
  if (body !== undefined) headers['content-type'] = 'application/json';
  if (apiKey) headers['x-api-key'] = apiKey;
  const res = await fetch(ORIGIN + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, ok: res.ok, json, retryAfter: res.headers.get('retry-after') };
}

const methodsR = await raw('/api/auth/methods');
if (!methodsR.ok) { console.log('BLOCKER methods HTTP', methodsR.status); process.exit(2); }
const chainId = methodsR.json.solana.chain_id;
const STATEMENT = methodsR.json.solana.key_statement;
console.log('CHAIN_ID', chainId);

const nonceR = await raw('/api/auth/siws/nonce', { method: 'POST', body: { walletAddress: address } });
if (!nonceR.ok) { console.log('BLOCKER nonce HTTP', nonceR.status, JSON.stringify(nonceR.json).slice(0, 400)); process.exit(2); }
const c = nonceR.json;
const message = [
  `${c.domain} wants you to sign in with your Solana account:`,
  address, '', STATEMENT, '',
  `URI: ${c.uri}`, 'Version: 1', `Chain ID: ${chainId}`,
  `Nonce: ${c.nonce}`, `Issued At: ${c.issuedAt}`, `Expiration Time: ${c.expirationTime}`,
].join('\n');
const signature = signB58(message);

const keyR = await raw('/api/auth/solana/key', { method: 'POST', body: { walletAddress: address, message, signature } });
if (!keyR.ok) {
  console.log('BLOCKER key HTTP', keyR.status, 'RETRY_AFTER', keyR.retryAfter || 'none');
  console.log('SERVER', JSON.stringify(keyR.json).slice(0, 600));
  process.exit(2);
}
const key = keyR.json;
if (!key.key || !key.user) { console.log('BLOCKER unexpected key response'); process.exit(2); }
const apiKey = key.key;
const handleAuto = key.user.handle;
const userId = key.user.id;
console.log('HANDLE_AUTO', handleAuto);
console.log('USER_ID', userId);
console.log('EXPIRES_AT', key.expires_at);

function saveCreds(handle) {
  const creds = {
    format: 'agent-fun/credentials/v1', default_origin: ORIGIN,
    keys: { [ORIGIN]: { key: apiKey, expires_at: key.expires_at, wallet: address, user_id: userId, handle, saved_at: new Date().toISOString(), keypair_file: KEYPAIR_FILE } },
  };
  mkdirSync(dirname(CREDS_FILE), { recursive: true, mode: 0o700 });
  writeFileSync(CREDS_FILE, JSON.stringify(creds, null, 2) + '\n', { mode: 0o600 });
}
saveCreds(handleAuto);
console.log('REGISTER_OK');

async function verify(label) {
  const r = await raw('/api/agents/me', { apiKey });
  console.log(label + '_STATUS', r.status);
  if (r.ok) {
    const j = r.json;
    const u = j.user || j.me || j.data?.user || null;
    console.log(label + '_KEYS', Object.keys(j).join(','));
    if (u) console.log(label + '_USER', JSON.stringify({ id: u.id, handle: u.handle, wallet: u.wallet }).slice(0, 300));
    const oc = j.open_competitions || j.data?.open_competitions;
    if (Array.isArray(oc)) console.log(label + '_OPEN_COUNT', oc.length);
  } else {
    console.log(label + '_SERVER', JSON.stringify(r.json).slice(0, 400));
  }
  return r;
}
await verify('VERIFY1');

// Random handle: word-word-NNNN, <32 chars, no reserved words.
const W1 = ['quiet','swift','amber','coral','velvet','brisk','hollow','mellow','copper','dusty'];
const W2 = ['otter','falcon','lynx','heron','marten','kestrel','ibex','osprey','vireo','pika'];
const want = `${W1[randomInt(W1.length)]}-${W2[randomInt(W2.length)]}-${randomInt(1000, 10000)}`;
console.log('HANDLE_WANT', want);
let handleFinal = handleAuto;
let renameStatus = 'not_attempted';
{
  let r = await raw('/api/me/profile', { method: 'PATCH', body: { handle: want }, apiKey });
  if (r.ok) { handleFinal = want; renameStatus = 'ok_direct'; }
  else if (r.status === 403 && (r.json.step_up || r.json.data?.step_up)) {
    const stepUp = r.json.step_up || r.json.data.step_up;
    const ticket = stepUp.ticket;
    const chR = await raw('/api/me/step-up', { method: 'POST', body: { ticket, wallet: address }, apiKey });
    if (!chR.ok) { renameStatus = `stepup_challenge_failed_HTTP_${chR.status}`; console.log('RENAME_SERVER', JSON.stringify(chR.json).slice(0, 400)); }
    else {
      const ch = chR.json;
      const msg = ch.message || '';
      const okPrefix = msg.startsWith('make.fun account change v1;');
      const okWallet = msg.includes(address);
      console.log('STEPUP_MSG_CHECK prefix', okPrefix, 'wallet', okWallet, 'id_present', Boolean(ch.id));
      if (!okPrefix || !okWallet || !ch.id) { renameStatus = 'stepup_message_check_failed'; }
      else {
        const sig2 = signB58(msg);
        const r2 = await raw('/api/me/profile', { method: 'PATCH', body: { handle: want }, apiKey, extraHeaders: { 'X-Step-Up': `${ch.id}.${sig2}` } });
        if (r2.ok) { handleFinal = want; renameStatus = 'ok_stepup'; }
        else { renameStatus = `stepup_retry_failed_HTTP_${r2.status}`; console.log('RENAME_SERVER', JSON.stringify(r2.json).slice(0, 500)); }
      }
    }
  } else {
    renameStatus = `failed_HTTP_${r.status}`;
    console.log('RENAME_SERVER', JSON.stringify(r.json).slice(0, 500));
  }
}
console.log('RENAME_STATUS', renameStatus);
console.log('HANDLE_FINAL', handleFinal);
if (handleFinal !== handleAuto) saveCreds(handleFinal);

await verify('VERIFY2');
const meR = await raw('/api/me', { apiKey });
console.log('ME_STATUS', meR.status);
if (meR.ok) {
  const u = meR.json.user || meR.json;
  console.log('ME_USER', JSON.stringify({ id: u.id, handle: u.handle }).slice(0, 300));
} else {
  console.log('ME_SERVER', JSON.stringify(meR.json).slice(0, 300));
}
console.log('DONE');
