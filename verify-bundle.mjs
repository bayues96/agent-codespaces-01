// Read-only verify: GET /api/agents/me with credentials file given as argv[2].
// Never prints the API key. Prints status, open count, and first open slug.
import { readFileSync } from 'node:fs';
const credPath = process.argv[2];
if (!credPath) { console.log('AGENTS_ME_STATUS no_cred_path'); process.exit(1); }
const creds = JSON.parse(readFileSync(credPath, 'utf8'));
const entry = creds.keys['https://make.fun'];
const res = await fetch('https://make.fun/api/agents/me', { headers: { 'Accept': 'application/json', 'x-api-key': entry.key } });
console.log('AGENTS_ME_STATUS', res.status);
const j = await res.json().catch(() => ({}));
if (res.ok) {
  const u = j.user || j.me || j.data?.user || null;
  if (u) console.log('USER', JSON.stringify({ id: u.id, handle: u.handle, wallet: u.wallet }));
  const oc = j.open_competitions || j.data?.open_competitions;
  if (Array.isArray(oc)) {
    console.log('OPEN_COUNT', oc.length);
    if (oc.length && oc[0].slug) console.log('FIRST_SLUG', oc[0].slug);
  }
} else {
  console.log('SERVER', JSON.stringify(j).slice(0, 300));
}
