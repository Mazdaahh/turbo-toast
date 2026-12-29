#!/bin/bash
# Turbo Toast Server for Ubuntu. Run it again any time to repair the install: settings and bans stay.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Start it with sudo."; exit 1; }
echo "1/4  Installing Node.js"
export DEBIAN_FRONTEND=noninteractive; apt-get update -qq; apt-get install -y -qq nodejs curl >/dev/null
V=$(/usr/bin/node -p 'process.versions.node.split(".")[0]'); [ "$V" -ge 20 ] || { echo "Node.js $V is too old. Send this line to Claude."; exit 1; }
echo "2/4  Installing the server"
id turbotoast >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin turbotoast
install -d -m 755 /opt/turbo-toast
cat > /opt/turbo-toast/toast.cjs <<'TOAST_END'
// Turbo Toast Server for Linux, the part that never changes: runs the newest signed version and fetches the next one.
// Nothing runs unless it carries the owner's signature (Ed25519). The private key is not in here and not on the internet.
const path = require('node:path'), fs = require('node:fs'), crypto = require('node:crypto'), Module = require('node:module');
const SHELL = 1, KEY = crypto.createPublicKey({ key: Buffer.from('MCowBQYDK2VwAyEAJmbftPzsc+q/8sv22HnuV/QT+GcoJsNNoVQsCEGw+AQ=', 'base64'), format: 'der', type: 'spki' });
const HOST = process.env.TT_UPDATE_URL || 'https://raw.githubusercontent.com/Mazdaahh/turbo-toast/main', DATA = process.env.STATE_DIRECTORY || process.env.TT_DATA; if (!DATA) { console.error('No data folder'); process.exit(1) }
const UP = path.join(DATA, 'update'), at = n => path.join(UP, n), sha = b => crypto.createHash('sha256').update(b).digest('hex'), read = f => { try { return JSON.parse(fs.readFileSync(f, 'utf8')) } catch { return null } }, write = (f, s) => { fs.writeFileSync(f + '.new', s); fs.renameSync(f + '.new', f) };
fs.mkdirSync(UP, { recursive: true }); let st = { trial: 0, starts: 0, bad: 0, ...read(at('state.json')) }; const keep = () => { try { write(at('state.json'), JSON.stringify(st)) } catch { } }, wait = ms => new Promise(f => setTimeout(f, ms));
function open(env) {
  try {
    if (typeof env?.m !== 'string' || typeof env.s !== 'string') return null; const b = Buffer.from(env.m, 'base64'); if (!crypto.verify(null, b, KEY, Buffer.from(env.s, 'base64'))) return null;
    const m = JSON.parse(b.toString('utf8')), F = Object.entries(m.files || {}); if (m.app !== 'server' || !Number.isSafeInteger(m.seq) || F.length > 200 || !m.files['app/headless.js']) return null;
    let sum = 0; for (const [p, [h, n]] of F) { if (!/^app(\/[A-Za-z0-9_ -][A-Za-z0-9_. -]*)+$/.test(p) || !/^[0-9a-f]{64}$/.test(h) || !(n >= 0 && n < 6e7)) return null; sum += n } return sum < 2e8 ? m : null;
  } catch { return null }
}
const dir = m => at('app-' + m.seq), whole = m => { try { return Object.entries(m.files).every(([p, [h]]) => sha(fs.readFileSync(path.join(dir(m), p.slice(4)))) === h) } catch { return false } };
function pick() {
  let cur = open(read(at('current.json')));
  if (cur && st.trial === cur.seq && st.starts >= 3) { console.log(`Version ${cur.v} did not start properly. Going back to the one before`); st.bad = cur.seq; st.trial = 0; keep(); fs.rmSync(at('current.json'), { force: true }); try { fs.renameSync(at('previous.json'), at('current.json')) } catch { } cur = open(read(at('current.json'))) }
  if (cur && !whole(cur)) cur = null; if (cur && st.trial === cur.seq) { st.starts++; keep() } return cur;
}
async function get(url, max, ms) { const r = await fetch(url, { signal: AbortSignal.timeout(ms), cache: 'no-store', credentials: 'omit', redirect: 'error' }); if (!r.ok) throw Error('http ' + r.status); const L = []; let n = 0; for await (const c of r.body) { n += c.length; if (n > max) throw Error('too big'); L.push(Buffer.from(c)) } return Buffer.concat(L) }
let now = null, busy = false;
const B = {
  get v() { return now?.v }, get seq() { return now?.seq || 0 }, data: DATA,
  good() { if (st.trial === now.seq) { st.trial = st.starts = 0; keep() } try { const use = [now, open(read(at('current.json'))), open(read(at('previous.json')))].filter(Boolean).map(m => 'app-' + m.seq); for (const f of fs.readdirSync(UP)) if (/^app-\d+$/.test(f) && !use.includes(f)) fs.rmSync(at(f), { recursive: true, force: true }) } catch { } },
  async check(ms = 8000) { try { const env = JSON.parse(String(await get(`${HOST}/server/latest.json?t=${Date.now() / 6e4 | 0}`, 2e6, ms))), m = open(env); if (!m || m.seq <= B.seq || m.seq === st.bad) return null; return m.shell > SHELL ? { v: m.v, seq: m.seq, installer: true } : { v: m.v, seq: m.seq, m, env } } catch { return null } },
  async fetch(u) {
    if (busy || !u?.m) return null; busy = true; const m = u.m, D = dir(m); try {
      fs.rmSync(D, { recursive: true, force: true }); for (const [p, [h, n]] of Object.entries(m.files)) for (let k = 0; ; k++) try { const b = await get(`${HOST}/files/${h.slice(0, 2)}/${h}`, n, 90000); if (b.length !== n || sha(b) !== h) throw Error('damaged'); const to = path.join(D, p.slice(4)); fs.mkdirSync(path.dirname(to), { recursive: true }); fs.writeFileSync(to, b); break } catch (e) { if (k >= 3) throw e; await wait(1000 * (k + 1)) }
      if (!whole(m)) return null; try { fs.copyFileSync(at('current.json'), at('previous.json')) } catch { } write(at('current.json'), JSON.stringify({ m: u.env.m, s: u.env.s })); st.trial = m.seq; st.starts = 0; keep(); return 'restart';
    } catch (e) { console.log('Download failed: ' + e.message); return null } finally { busy = false }
  },
  restart: () => process.exit(0), // systemd starts it again right away
};
(async () => {
  now = pick(); for (let k = 0; !now; k++) { if (!k) console.log('Getting the newest version'); const u = await B.check(); if (u?.installer) { console.log('This version needs the newer installer'); process.exit(1) } if (u && await B.fetch(u)) now = pick(); if (!now) await wait(Math.min(60000, 5000 * (k + 1))) }
  console.log(`Turbo Toast Server ${now.v}`); const f = path.join(dir(now), 'headless.js'), m = new Module(f, module); m.filename = f; m.paths = []; m._compile(fs.readFileSync(f, 'utf8'), f); m.exports(B);
})().catch(e => { console.error(e); process.exit(1) });
TOAST_END
cat > /etc/systemd/system/turbo-toast.service <<'TOAST_END'
[Unit]
Description=Turbo Toast game server
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
ExecStart=/usr/bin/node /opt/turbo-toast/toast.cjs
User=turbotoast
Group=turbotoast
StateDirectory=turbo-toast
StateDirectoryMode=0700
Restart=always
RestartSec=3
TimeoutStopSec=10
Nice=-5
MemoryMax=2G
TasksMax=64
UMask=0077
NoNewPrivileges=yes
CapabilityBoundingSet=
AmbientCapabilities=
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectProc=invisible
ProtectClock=yes
ProtectHostname=yes
ProtectKernelLogs=yes
ProtectKernelModules=yes
ProtectKernelTunables=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
RemoveIPC=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
SystemCallFilter=~@privileged @resources
SystemCallErrorNumber=EPERM

[Install]
WantedBy=multi-user.target
TOAST_END
cat > /usr/share/applications/turbo-toast-server.desktop <<'TOAST_END'
[Desktop Entry]
Type=Application
Name=Turbo Toast Server
Comment=See who is online, kick, ban
Exec=xdg-open http://localhost:27580
Icon=applications-games
Categories=Game;
TOAST_END
chmod 644 /opt/turbo-toast/toast.cjs /etc/systemd/system/turbo-toast.service /usr/share/applications/turbo-toast-server.desktop
echo "3/4  Letting your home network in (not the internet)"
if command -v ufw >/dev/null; then ufw allow from 192.168.0.0/16 to any port 27500 proto udp >/dev/null; fi
echo "4/4  Starting it"
systemctl daemon-reload; systemctl enable turbo-toast >/dev/null 2>&1; systemctl restart turbo-toast
for i in $(seq 60); do curl -fs -o /dev/null http://localhost:27580/ && { echo; echo "Done! Open the app called Turbo Toast Server, or go to http://localhost:27580"; exit 0; }; sleep 2; done
echo; echo "It did not start. Send this to Claude:"; journalctl -u turbo-toast -n 25 --no-pager; exit 1
