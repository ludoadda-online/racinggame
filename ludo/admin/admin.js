// লুডু আড্ডা admin panel. It signs in with an email and password that you make
// in Supabase (Authentication > Users), and works only for accounts listed in
// the admins table. The database itself checks every change (row level
// security), so this page can be public without risk.
import { CONFIG, cloudConfigured } from '../src/config.js?v=130';
import { Board, PAL } from '../src/board.js?v=130';
import { DEFAULT_AI, EVENTS, normalizeAi, speak, canSpeak } from '../src/ai.js?v=130';
import { startLang, loc, tr } from './i18n.js?v=153';
// v55: English by default, Bangla by the switch in the top bar
await startLang();

const $ = s => document.querySelector(s);
const $$ = s => [...document.querySelectorAll(s)];
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const num = n => Number(n || 0).toLocaleString(loc());
const tk = n => '৳' + num(n);
// v55: a player's or admin's own words inside a question stay as written when the panel is in English
const raw = s => '\u2068' + s + '\u2069';
const COLOR_BN = { red: 'লাল', green: 'সবুজ', yellow: 'হলুদ', blue: 'নীল' };
let sb = null, me = null, tab = 'dash';

// ---------------------------------------------------------------- icons and pages
const IC = {
  dash: '<path d="M4 13h6V4H4zM14 20h6v-9h-6zM4 20h6v-4H4zM14 4v4h6V4z"/>',
  players: '<circle cx="9" cy="8" r="3.5"/><path d="M2.5 20c.8-3.6 3.3-5.5 6.5-5.5s5.7 1.9 6.5 5.5"/><circle cx="17" cy="9" r="2.6"/><path d="M16 14.6c2.6-.2 4.6 1.4 5.5 4.4"/>',
  buys: '<path d="M5 7h14l-1.4 11.2a2 2 0 0 1-2 1.8H8.4a2 2 0 0 1-2-1.8z"/><path d="M9 10V6.5a3 3 0 0 1 6 0V10"/>',
  rooms: '<rect x="3" y="3" width="18" height="18" rx="4"/><path d="M3 12h18M12 3v18"/><circle cx="7.5" cy="7.5" r="1.3"/><circle cx="16.5" cy="16.5" r="1.3"/>',
  tables: '<ellipse cx="12" cy="7" rx="7" ry="3"/><path d="M5 7v5c0 1.7 3.1 3 7 3s7-1.3 7-3V7"/><path d="M5 12v5c0 1.7 3.1 3 7 3s7-1.3 7-3v-5"/>',
  events: '<path d="M12 3l2.6 5.4 5.9.8-4.3 4.1 1 5.8L12 16.4 6.8 19.1l1-5.8L3.5 9.2l5.9-.8z"/>',
  challenges: '<circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="5"/><circle cx="12" cy="12" r="1.5"/>',
  tournaments: '<path d="M6 4h12v5a6 6 0 0 1-12 0V4z"/><path d="M6 6H3v2a3 3 0 0 0 3 3M18 6h3v2a3 3 0 0 1-3 3M12 15v5M8 20h8"/>',
  offers: '<path d="M20 12l-8 8-9-9V4h7z"/><circle cx="7.5" cy="7.5" r="1.5"/>',
  history: '<path d="M12 7v5l3 2"/><path d="M3.5 12a8.5 8.5 0 1 0 2.5-6"/><path d="M3 4v4h4"/>',
  notify: '<path d="M6 16V11a6 6 0 0 1 12 0v5l2 2H4z"/><path d="M10 20.5a2.2 2.2 0 0 0 4 0"/>',
  ai: '<rect x="5" y="7" width="14" height="12" rx="3"/><path d="M12 3v4M9 12h.01M15 12h.01M9.5 15.5h5"/>',
  config: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.6 1.6 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.6 1.6 0 0 0-2.7 1.1V21a2 2 0 1 1-4 0v-.1a1.6 1.6 0 0 0-2.7-1.1l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1A1.6 1.6 0 0 0 3.6 15H3a2 2 0 1 1 0-4h.1a1.6 1.6 0 0 0 1.1-2.7l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1A1.6 1.6 0 0 0 9.6 4V3a2 2 0 1 1 4 0v.1a1.6 1.6 0 0 0 2.7 1.1l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.6 1.6 0 0 0 1.1 2.7h.1a2 2 0 1 1 0 4z"/>',
  more: '<circle cx="5" cy="12" r="1.6"/><circle cx="12" cy="12" r="1.6"/><circle cx="19" cy="12" r="1.6"/>',
  online: '<path d="M2 9a15 15 0 0 1 20 0M5.5 12.5a10 10 0 0 1 13 0M9 16a5 5 0 0 1 6 0"/><circle cx="12" cy="19.5" r="1"/>',
  play: '<circle cx="12" cy="12" r="9"/><path d="M10 8.5v7l6-3.5z"/>',
  coin: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5v9M9.5 9.5c0-1 1.1-1.8 2.5-1.8s2.5.8 2.5 1.8-1.1 1.6-2.5 1.9-2.5.9-2.5 1.9 1.1 1.8 2.5 1.8 2.5-.8 2.5-1.8"/>',
  cash: '<rect x="2.5" y="6" width="19" height="12" rx="2.5"/><circle cx="12" cy="12" r="2.6"/><path d="M6 9.5v5M18 9.5v5"/>',
  fee: '<path d="M19 5L5 19"/><circle cx="7" cy="7" r="2.5"/><circle cx="17" cy="17" r="2.5"/>',
  user_plus: '<circle cx="10" cy="8" r="3.5"/><path d="M3.5 20c.8-3.6 3.3-5.5 6.5-5.5 1.6 0 3 .5 4.1 1.3M18 14v6M15 17h6"/>',
  ban: '<circle cx="12" cy="12" r="9"/><path d="M5.6 5.6l12.8 12.8"/>',
  pulse: '<path d="M3 12h4l2.5-6 4 12 2.5-6H21"/>',
  reports: '<path d="M4 5h16v11H9l-5 4z"/><path d="M12 8v4M12 14.5v.5"/>',
  audit: '<path d="M6 3h9l4 4v14H6z"/><path d="M14 3v5h5M9 13l2 2 4-4M9 18h7"/>',
};
const icon = (k, cls = '') => `<svg viewBox="0 0 24 24" class="${cls}">${IC[k] || ''}</svg>`;
const PAGES = [
  { id: 'dash', t: 'ড্যাশবোর্ড', s: 'পুরো খেলার এক নজরে হিসাব', g: 'মূল' },
  { id: 'players', t: 'খেলোয়াড়', s: 'খোঁজো, কয়েন বদলাও, নিষেধ করো' },
  { id: 'buys', t: 'কেনাকাটা', s: 'কে কখন কোন প্যাক কিনেছে' },
  { id: 'rooms', t: 'লাইভ রুম', s: 'এখন চলা অনলাইন খেলা' },
  { id: 'tables', t: 'কয়েনের টেবিল', s: 'প্রবেশ ফির খেলা আর অ্যাডমিন ফি' },
  { id: 'reports', t: 'চ্যাট রিপোর্ট', s: 'খেলায় কে কাকে নিয়ে রিপোর্ট করেছে, আর কার চ্যাট বন্ধ' },
  { id: 'audit', t: 'কয়েনের খাতা', s: 'হিসাব মিলছে কিনা, বড় লেনদেন আর অ্যাডমিনের প্রতিটা কাজ' },
  { id: 'events', t: 'ইভেন্ট', s: 'কয়েন গুণ আর বাড়তি বোনাস', g: 'খেলা চালানো' },
  { id: 'challenges', t: 'ডেইলি চ্যালেঞ্জ', s: 'প্রতিদিনের মিশন, কয়েন ও XP কন্ট্রোল' },
  { id: 'tournaments', t: 'টুর্নামেন্ট', s: 'লিডারবোর্ড, এন্ট্রি ফি, প্রাইজ পুল ও রিফান্ড' },
  { id: 'offers', t: 'দোকান আর পপআপ', s: 'কয়েনের প্যাক, ফ্রি কয়েন আর অ্যাপ খুললে দেখানো পপআপ' },
  { id: 'notify', t: 'নোটিফিকেশন', s: 'সবাইকে বা একজনকে খবর' },
  { id: 'history', t: 'উপহার আর পাঠানোর হিসাব', s: 'কে কাকে কী উপহার দিয়েছে, আর কোন খবর কাকে গেছে' },
  { id: 'ai', t: 'AI খেলোয়াড়', s: 'নাম, ছবি, কঠিনতা আর কথা' },
  { id: 'config', t: 'সেটিংস', s: 'খেলার ধরন, কয়েন, ফি আর সময়' },
];
const BNAV = ['dash', 'players', 'buys', 'rooms'];
function buildNav() {
  $('#tabs').innerHTML = PAGES.map(p => (p.g ? `<div class="grp">${esc(p.g)}</div>` : '')
    + `<button class="nav-btn" data-tab="${p.id}">${icon(p.id)}<span>${esc(p.t)}</span><em class="hidden" id="badge-${p.id}"></em></button>`).join('');
  $('#bnav').innerHTML = BNAV.map(id => `<button data-tab="${id}">${icon(id)}<span>${esc(PAGES.find(p => p.id === id).t)}</span></button>`).join('')
    + `<button id="bn-more">${icon('more')}<span>আরো</span></button>`;
  $$('[data-tab]').forEach(b => b.onclick = () => { menu(false); show(b.dataset.tab); });
  $('#bn-more').onclick = () => menu(true);
}
function menu(on) { document.body.classList.toggle('menu-open', on); $('#scrim').classList.toggle('hidden', !on); }
$('#btn-menu').onclick = () => menu(true);
$('#scrim').onclick = () => menu(false);
function badge(id, n) { const b = $('#badge-' + id); if (!b) return; b.textContent = num(n); b.classList.toggle('hidden', !n); }

// v87: the panel's own question box in place of the browser's confirm(), in the panel's language
function askA(text) {
  return new Promise(res => {
    let ov = document.getElementById('ask-ov');
    if (!ov) {
      ov = document.createElement('div'); ov.id = 'ask-ov'; ov.className = 'ask-ov';
      ov.innerHTML = '<div class="ask-box glass" role="alertdialog" aria-modal="true"><p class="ask-t"></p><div class="acts"><button class="ask-no">বাতিল</button><button class="primary ask-ok">ঠিক আছে</button></div></div>';
      document.body.appendChild(ov);
    }
    // translated here once, as a whole (a news text inside the question stays as it was written)
    const te = ov.querySelector('.ask-t'), sp = document.createElement('span'); sp.setAttribute('data-no-tr', ''); sp.textContent = tr(text); te.replaceChildren(sp);
    const ok = ov.querySelector('.ask-ok'), no = ov.querySelector('.ask-no');
    const done = v => { ov.classList.remove('on'); ok.onclick = no.onclick = ov.onclick = document.onkeydown = null; res(v); };
    ok.onclick = () => done(true); no.onclick = () => done(false);
    ov.onclick = e => { if (e.target === ov) done(false); };
    document.onkeydown = e => { if (e.key === 'Escape') done(false); else if (e.key === 'Enter') done(true); };
    ov.classList.add('on'); setTimeout(() => ok.focus(), 30);
  });
}

function toast(t, bad = false) {
  const el = $('#toast');
  el.textContent = t; el.classList.toggle('bad', bad); el.classList.remove('hidden');
  el.style.animation = 'none'; void el.offsetWidth; el.style.animation = '';
  clearTimeout(toast.t); toast.t = setTimeout(() => el.classList.add('hidden'), 3000);
}
function ago(t) {
  if (!t) return '';
  const s = Math.max(0, (Date.now() - new Date(t)) / 1000);
  if (s < 120) return 'এখন অনলাইনে';
  if (s < 3600) return num(Math.floor(s / 60)) + ' মিনিট আগে';
  if (s < 86400) return num(Math.floor(s / 3600)) + ' ঘণ্টা আগে';
  return num(Math.floor(s / 86400)) + ' দিন আগে';
}
const isOn = t => t && Date.now() - new Date(t) < 120000;
const when = t => t ? new Date(t).toLocaleString(loc(), { dateStyle: 'medium', timeStyle: 'short' }) : '';
const dayBn = d => new Date(d + 'T00:00:00').toLocaleDateString(loc(), { day: 'numeric', month: 'short' });
// <input type=datetime-local> works in the computer's own time
const toLocalInput = t => { if (!t) return ''; const d = new Date(t); d.setMinutes(d.getMinutes() - d.getTimezoneOffset()); return d.toISOString().slice(0, 16); };
const fromLocalInput = v => v ? new Date(v).toISOString() : null;

async function q(p) {
  const { data, error } = await p;
  if (error) { toast(error.message || 'সমস্যা হয়েছে', true); throw error; }
  return data;
}
const rpc = (fn, args) => q(sb.rpc(fn, args));

function modal(html, wire) {
  $('#modal-card').innerHTML = html;
  $('#modal').classList.remove('hidden');
  wire && wire($('#modal-card'));
}
function closeModal() { $('#modal').classList.add('hidden'); $('#modal-card').innerHTML = ''; $('#modal-card').classList.remove('wide'); liveRoom = null; }
$('#modal').addEventListener('click', e => { if (e.target.id === 'modal') closeModal(); });
function drawer(html, wire) {
  $('#drawer-card').innerHTML = html;
  $('#drawer').classList.remove('hidden');
  wire && wire($('#drawer-card'));
}
function closeDrawer() { $('#drawer').classList.add('hidden'); $('#drawer-card').innerHTML = ''; }
$('#drawer').addEventListener('click', e => { if (e.target.id === 'drawer') closeDrawer(); });
document.addEventListener('keydown', e => { if (e.key === 'Escape') { closeModal(); closeDrawer(); menu(false); } });

// numbers that count up when they change
function countUp(el, to, fmt = num) {
  const from = +el.dataset.v || 0;
  el.dataset.v = to;
  if (from === to || matchMedia('(prefers-reduced-motion: reduce)').matches) { el.textContent = fmt(to); return; }
  const t0 = performance.now(), d = 900;
  const step = t => {
    const k = Math.min(1, (t - t0) / d), e = 1 - Math.pow(1 - k, 3);
    el.textContent = fmt(Math.round(from + (to - from) * e));
    if (k < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}

// ---------------------------------------------------------------- sign in
async function boot() {
  if (!cloudConfigured()) { $('#setup').classList.remove('hidden'); $$('#login-form input, #btn-login').forEach(e => { e.disabled = true; }); return; }
  $('#btn-login').disabled = true;
  await new Promise((ok, bad) => { const s = document.createElement('script'); s.src = '../vendor/supabase.min.js?v=130'; s.onload = ok; s.onerror = bad; document.head.appendChild(s); });
  sb = globalThis.supabase.createClient(CONFIG.SUPABASE_URL, CONFIG.SUPABASE_ANON_KEY, { auth: { storageKey: 'ludo-admin', persistSession: true, autoRefreshToken: true } });
  const { data: { session } } = await sb.auth.getSession();
  $('#btn-login').disabled = false;
  if (session && session.user && session.user.email) await enter(session.user);
}
$('#login-form').addEventListener('submit', async e => {
  e.preventDefault();
  $('#login-err').textContent = '';
  $('#btn-login').disabled = true;
  const { data, error } = await sb.auth.signInWithPassword({ email: $('#in-email').value.trim(), password: $('#in-pass').value });
  $('#btn-login').disabled = false;
  if (error) { $('#login-err').textContent = 'লগইন হয়নি: ইমেইল বা পাসওয়ার্ড ভুল।'; return; }
  await enter(data.session.user);
});
async function enter(user) {
  const { data } = await sb.from('admins').select('user_id').eq('user_id', user.id);
  if (!data || !data.length) {
    await sb.auth.signOut();
    $('#login').classList.remove('hidden');
    $('#login-err').textContent = 'এই আইডি অ্যাডমিন হিসেবে যোগ করা নেই। Supabase-এর SQL Editor-এ অ্যাডমিন যোগের লাইনটা চালাও।';
    return;
  }
  me = user;
  $('#login').classList.add('hidden');
  $('#app').classList.remove('hidden');
  $('#who').textContent = user.email || '';
  $('#me-av').textContent = (user.email || 'A')[0].toUpperCase();
  buildNav();
  show(pageFromHash(), false);
  listenRooms();
  setInterval(() => { if (document.hidden) return; if (tab === 'dash') loadStats(); if (tab === 'rooms') loadRooms(); }, 30000);
}
$('#btn-logout').onclick = async () => { await sb.auth.signOut(); location.reload(); };
$('#btn-pass').onclick = () => { menu(false); modal(`<h2>পাসওয়ার্ড বদলাও</h2>
  <label>নতুন পাসওয়ার্ড (অন্তত ১০ অক্ষর)<input id="np1" type="password" autocomplete="new-password"></label>
  <label>আবার লেখো<input id="np2" type="password" autocomplete="new-password"></label>
  <p class="err" id="np-err"></p>
  <div class="acts"><button id="np-cancel">বাতিল</button><button class="primary" id="np-save">বদলাও</button></div>`, card => {
  card.querySelector('#np-cancel').onclick = closeModal;
  card.querySelector('#np-save').onclick = async () => {
    const a = card.querySelector('#np1').value, b = card.querySelector('#np2').value, err = card.querySelector('#np-err');
    if (a.length < 10) { err.textContent = 'পাসওয়ার্ড অন্তত ১০ অক্ষরের দাও।'; return; }
    if (a !== b) { err.textContent = 'দুইবার একই পাসওয়ার্ড লেখো।'; return; }
    const { error } = await sb.auth.updateUser({ password: a });
    if (error) { err.textContent = 'বদলানো যায়নি: ' + (error.message || ''); return; }
    closeModal(); toast('পাসওয়ার্ড বদলেছে। পরের বার নতুনটা দিয়ে লগইন করো।');
  };
}); };

const LOAD = {};
// every page has its own address (#/players, #/buys …), so refresh, back and bookmarks keep you there
function pageFromHash() { const id = (location.hash.match(/^#\/([\w-]+)/) || [])[1]; return PAGES.some(p => p.id === id) ? id : 'dash'; }
window.addEventListener('hashchange', () => { if (me && pageFromHash() !== tab) show(pageFromHash(), false); });
function show(t, push = true) {
  if (!PAGES.some(x => x.id === t)) t = 'dash';
  tab = t;
  const want = '#/' + t;
  if (push && location.hash !== want) history.pushState(null, '', want);
  else if (!push && location.hash !== want) history.replaceState(null, '', want);
  const p = PAGES.find(x => x.id === t);
  document.title = p.t + ' · লুডু আড্ডা অ্যাডমিন';
  $('#page-title').textContent = p.t; $('#page-sub').textContent = p.s;
  $$('[data-tab]').forEach(b => b.classList.toggle('on', b.dataset.tab === t));
  $$('main > section').forEach(s => s.classList.toggle('hidden', s.id !== 'tab-' + t));
  window.scrollTo({ top: 0, behavior: 'smooth' });
  LOAD[t]();
}
function stamp() { $('#updated').textContent = 'লাইভ · ' + new Date().toLocaleTimeString(loc(), { hour: 'numeric', minute: '2-digit' }); }
$('#btn-refresh').onclick = () => { const b = $('#btn-refresh'); b.classList.remove('spin'); void b.offsetWidth; b.classList.add('spin'); LOAD[tab](); };

// ---------------------------------------------------------------- charts (plain SVG, no library)
const SVGNS = 'http://www.w3.org/2000/svg';
function nice(max) {
  if (max <= 0) return 4;
  const p = Math.pow(10, Math.floor(Math.log10(max))), f = max / p;
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p;
}
function smooth(pts) {
  if (pts.length < 2) return '';
  let d = `M${pts[0][0]},${pts[0][1]}`;
  for (let i = 0; i < pts.length - 1; i++) {
    const p0 = pts[i - 1] || pts[i], p1 = pts[i], p2 = pts[i + 1], p3 = pts[i + 2] || p2;
    const c1 = [p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6], c2 = [p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6];
    d += ` C${c1[0].toFixed(1)},${c1[1].toFixed(1)} ${c2[0].toFixed(1)},${c2[1].toFixed(1)} ${p2[0].toFixed(1)},${p2[1].toFixed(1)}`;
  }
  return d;
}
function frame(el, labels, max, H = 190) {
  const W = Math.max(260, el.clientWidth || 300), L = 40, R = 10, T = 10, B = 26, n = labels.length;
  const top = nice(max), y = v => T + (H - T - B) * (1 - v / top), x = i => L + (W - L - R) * (n === 1 ? .5 : i / (n - 1));
  let g = '';
  for (let k = 0; k <= 4; k++) { const v = top * k / 4, yy = y(v); g += `<line class="gridl" x1="${L}" x2="${W - R}" y1="${yy}" y2="${yy}"/><text class="axis" x="${L - 6}" y="${yy + 3.5}" text-anchor="end">${num(Math.round(v))}</text>`; }
  const every = Math.ceil(n / Math.max(2, Math.floor((W - L) / 70)));
  labels.forEach((l, i) => { if (i % every === 0 || i === n - 1) g += `<text class="axis" x="${x(i)}" y="${H - 6}" text-anchor="middle">${dayBn(l)}</text>`; });
  return { W, H, L, R, T, B, n, x, y, g, top };
}
function tipper(el) {
  let t = el.querySelector('.tip');
  if (!t) { t = document.createElement('div'); t.className = 'tip hidden'; el.appendChild(t); }
  return (html, px, py) => { if (!html) { t.classList.add('hidden'); return; } t.innerHTML = html; t.style.left = px + 'px'; t.style.top = py + 'px'; t.classList.remove('hidden'); };
}
function wireHits(el, f, rows) {
  const tip = tipper(el);
  el.querySelectorAll('.hit').forEach(h => {
    const i = +h.dataset.i;
    const on = () => { el.querySelectorAll('.hl').forEach(x => x.classList.toggle('on', x.dataset.i == i)); tip(rows(i), Math.min(Math.max(f.x(i), 60), f.W - 60), +h.dataset.y); };
    h.addEventListener('mouseenter', on); h.addEventListener('touchstart', on, { passive: true }); h.addEventListener('click', on);
    h.addEventListener('mouseleave', () => { el.querySelectorAll('.hl').forEach(x => x.classList.remove('on')); tip(null); });
  });
}
function lineChart(el, labels, vals, { color = '#ffb020', fmt = num, name = '' } = {}) {
  const max = Math.max(0, ...vals);
  const f = frame(el, labels, max);
  const id = 'g' + el.id;
  const pts = vals.map((v, i) => [f.x(i), f.y(v)]);
  const line = smooth(pts);
  const area = line ? `${line} L${f.x(f.n - 1)},${f.y(0)} L${f.x(0)},${f.y(0)} Z` : '';
  let hits = '';
  const w = (f.W - f.L - f.R) / Math.max(1, f.n - 1);
  pts.forEach(([px, py], i) => { hits += `<rect class="hit" data-i="${i}" data-y="${py}" x="${px - w / 2}" y="${f.T}" width="${w}" height="${f.H - f.T - f.B}"/><g class="hl" data-i="${i}"><line x1="${px}" x2="${px}" y1="${f.T}" y2="${f.y(0)}" stroke="${color}" stroke-opacity=".35" stroke-dasharray="3 4"/><circle cx="${px}" cy="${py}" r="5" fill="${color}" stroke="#0b1022" stroke-width="2.5"/></g>`; });
  el.innerHTML = `<svg viewBox="0 0 ${f.W} ${f.H}" height="${f.H}"><defs><linearGradient id="${id}" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="${color}" stop-opacity=".45"/><stop offset="1" stop-color="${color}" stop-opacity="0"/></linearGradient></defs>
    ${f.g}<path class="ar" d="${area}" fill="url(#${id})"/><path class="ln" d="${line}" stroke="${color}" style="filter:drop-shadow(0 4px 10px ${color}66)"/>
    ${pts.map(([px, py], i) => vals[i] ? `<circle class="dot" cx="${px}" cy="${py}" r="3" fill="${color}" style="animation-delay:${.6 + i * .03}s"/>` : '').join('')}${hits}</svg>`
    + (max ? '' : '<div class="empty-chart" style="position:absolute;inset:0">এই সময়ে এখনো কিছু নেই</div>');
  wireHits(el, f, i => `<small>${dayBn(labels[i])}</small><b>${fmt(vals[i])}</b>${esc(name)}`);
}
function barChart(el, labels, sets, colors, names) {
  const tot = labels.map((_, i) => sets.reduce((a, s) => a + (s[i] || 0), 0));
  const max = Math.max(0, ...tot);
  const f = frame(el, labels, max);
  const w = Math.max(4, Math.min(26, (f.W - f.L - f.R) / f.n * .6));
  let bars = '', hits = '';
  labels.forEach((_, i) => {
    let base = 0;
    sets.forEach((s, k) => {
      const v = s[i] || 0; if (!v) return;
      const y1 = f.y(base + v), y0 = f.y(base);
      bars += `<rect class="bar" x="${f.x(i) - w / 2}" y="${y1}" width="${w}" height="${Math.max(1, y0 - y1)}" rx="${Math.min(6, w / 2)}" fill="${colors[k]}" style="animation-delay:${i * 25}ms"/>`;
      base += v;
    });
    const step = (f.W - f.L - f.R) / Math.max(1, f.n - 1);
    hits += `<rect class="hit" data-i="${i}" data-y="${f.y(tot[i])}" x="${f.x(i) - step / 2}" y="${f.T}" width="${step}" height="${f.H - f.T - f.B}"/><rect class="hl" data-i="${i}" x="${f.x(i) - w / 2 - 4}" y="${f.T}" width="${w + 8}" height="${f.y(0) - f.T}" rx="8" fill="#ffffff10"/>`;
  });
  el.innerHTML = `<svg viewBox="0 0 ${f.W} ${f.H}" height="${f.H}">${f.g}${bars}${hits}</svg>` + (max ? '' : '<div class="empty-chart" style="position:absolute;inset:0">এই সময়ে এখনো কিছু নেই</div>');
  wireHits(el, f, i => `<small>${dayBn(labels[i])}</small>` + sets.map((s, k) => `<div><i class="lg" style="background:${colors[k]}"></i> ${esc(names[k])}: <b style="display:inline">${num(s[i] || 0)}</b></div>`).join(''));
}
function donut(el, entries, center) {
  const total = entries.reduce((a, e) => a + e.v, 0);
  if (!total) { el.innerHTML = '<div class="empty-chart">গত ৭ দিনে কাউকে কয়েন দেওয়া হয়নি</div>'; return; }
  const r = 52, C = 2 * Math.PI * r;
  let off = 0, segs = '';
  entries.forEach((e, i) => {
    const len = C * e.v / total;
    segs += `<circle class="seg" cx="75" cy="75" r="${r}" stroke="${e.c}" stroke-dasharray="0 ${C}" data-d="${Math.max(0, len - 2)} ${C}" stroke-dashoffset="${-off}" style="transition-delay:${i * 90}ms"/>`;
    off += len;
  });
  el.innerHTML = `<div class="donut"><svg viewBox="0 0 150 150"><circle cx="75" cy="75" r="${r}" fill="none" stroke="#ffffff0d" stroke-width="18"/>${segs}<text class="ctr" x="75" y="78">${num(total)}</text><text class="ctr2" x="75" y="94">${esc(center)}</text></svg>
    <div class="legend">${entries.map(e => `<div><i style="background:${e.c}"></i>${esc(e.l)}<b>${num(e.v)}</b></div>`).join('')}</div></div>`;
  requestAnimationFrame(() => requestAnimationFrame(() => el.querySelectorAll('circle.seg').forEach(c => c.setAttribute('stroke-dasharray', c.dataset.d))));
}
function spark(vals, color) {
  const n = vals.length, max = Math.max(1, ...vals), W = 160, H = 34;
  const pts = vals.map((v, i) => [W * i / Math.max(1, n - 1), H - 3 - (H - 6) * v / max]);
  const d = smooth(pts);
  return `<svg class="spark" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none"><path class="f" d="${d} L${W},${H} L0,${H} Z"/><path class="l" d="${d}"/></svg>`;
}
let resizeT = null;
addEventListener('resize', () => { clearTimeout(resizeT); resizeT = setTimeout(() => { if (tab === 'dash' && dash) drawCharts(); }, 250); });

// ---------------------------------------------------------------- dashboard
let dash = null, dashDays = 14;
const WHY = { start: 'শুরুর কয়েন', start_coins: 'শুরুর কয়েন', daily: 'ডেইলি বোনাস', game: 'খেলায় জিতে', ad: 'বিজ্ঞাপন দেখে', purchase: 'কিনে', admin: 'অ্যাডমিন দিয়েছে', event: 'ইভেন্ট', table: 'টেবিলের ফি', table_win: 'টেবিলে জিতে', table_refund: 'টেবিলের ফেরত' };
const DONUT_C = ['#ffb020', '#22d3ee', '#8b5cf6', '#22c87a', '#ff6a3d', '#4f8cff', '#f472b6', '#a3e635'];
async function loadStats() {
  if (!$('#stats').children.length) $('#stats').innerHTML = Array.from({ length: 8 }, () => '<div class="skel"></div>').join('');
  const s = await rpc('admin_dashboard', { p_days: dashDays });
  dash = s; stamp();
  badge('rooms', s.games_playing);
  const se = s.series || {};
  const items = [
    ['online', 'এখন অনলাইনে', 'online', '#22c87a', '#10b39a', `এই সপ্তাহে সক্রিয় ${num(s.active_week)}`, null, 'live'],
    ['games_playing', 'এখন খেলা চলছে', 'play', '#22d3ee', '#4f8cff', `খোলা রুম ${num(s.rooms_live)}`],
    ['players', 'মোট খেলোয়াড়', 'players', '#8b5cf6', '#c026d3', `আজ নতুন ${num(s.new_today)}`, se.new_users],
    ['purchase_tk_total', 'মোট বিক্রি (আনুমানিক)', 'cash', '#22c87a', '#0ea5a0', `আজ ${tk(s.purchase_tk_today)}`, se.purchase_tk, null, tk],
    ['purchases_total', 'কয়েন কেনা হয়েছে', 'buys', '#f472b6', '#8b5cf6', `${num(s.buyers)} জন ক্রেতা · আজ ${num(s.purchases_today)}`, se.purchases],
    ['coins_total', 'সবার কাছে মোট কয়েন', 'coin', '#ffb020', '#ff6a3d', `কেনা কয়েন ${num(s.purchase_coins_total)} · টেবিলে আটকে ${num(s.coins_held)}`, se.coins_given],
    ['fee_total', 'মোট অ্যাডমিন ফি (কয়েন)', 'fee', '#ff6a3d', '#ffb020', `আজ ${num(s.fee_today)} · ৭ দিনে ${num(s.fee_week)}`, se.fee],
    ['games_today', 'আজ খেলা হয়েছে', 'pulse', '#4f8cff', '#22d3ee', `৭ দিনে ${num(s.games_week)} · আজ টেবিল ${num(s.tables_today)}`, se.games],
    ['coins_today', 'আজ দেওয়া কয়েন', 'events', '#a3e635', '#22c87a', 'বোনাস, খেলা, বিজ্ঞাপন মিলে', null],
    ['banned', 'নিষেধ করা', 'ban', '#ff5470', '#c026d3', 'খেলোয়াড় পাতায় দেখো', null],
  ];
  const box = $('#stats');
  if (box.querySelector('.skel') || box.children.length !== items.length) {
    box.innerHTML = items.map(([k, l, ic, c1, c2, sub, sp, cls], i) => `<div class="stat ${cls || ''}" data-k="${k}" style="--i:${i};--c1:${c1};--c2:${c2}"><span class="ic">${icon(ic)}</span><b>০</b><span>${l}</span><small class="sub"></small>${sp ? spark(sp, c1) : ''}</div>`).join('');
  }
  items.forEach(([k, , , , , sub, , , fmt]) => {
    const card = box.querySelector(`[data-k="${k}"]`);
    countUp(card.querySelector('b'), +s[k] || 0, fmt || num);
    card.querySelector('.sub').textContent = sub || '';
  });
  drawCharts();
}
function drawCharts() {
  const se = dash.series || {}, days = se.days || [];
  lineChart($('#ch-sales'), days, se.purchase_tk || [], { color: '#22c87a', fmt: tk, name: ' বিক্রি' });
  barChart($('#ch-games'), days, [se.games_online || [], (se.games || []).map((g, i) => g - ((se.games_online || [])[i] || 0))], ['#22d3ee', '#8b5cf6'], ['অনলাইন', 'অন্যান্য']);
  lineChart($('#ch-users'), days, se.new_users || [], { color: '#8b5cf6', name: ' জন নতুন' });
  barChart($('#ch-fee'), days, [se.fee || []], ['#ff9f1c'], ['ফি']);
  const rs = Object.entries(dash.reasons || {}).map(([k, v]) => ({ l: WHY[k] || k, v: +v })).filter(e => e.v > 0).sort((a, b) => b.v - a.v);
  const top = rs.slice(0, 6); if (rs.length > 6) top.push({ l: 'অন্যান্য', v: rs.slice(6).reduce((a, e) => a + e.v, 0) });
  donut($('#ch-donut'), top.map((e, i) => ({ ...e, c: DONUT_C[i % DONUT_C.length] })), 'কয়েন');
  $('#top-list').innerHTML = (dash.top || []).length ? dash.top.map((p, i) => `<div class="top-row" data-id="${esc(p.id)}" style="--i:${i}"><span class="rk">${num(i + 1)}</span><span class="av">${esc(p.avatar)}</span><span class="nm"><bdi data-no-tr>${esc(p.name)}</bdi><br><small class="hint" style="margin:0">${esc(p.code)}</small></span><span class="coinv">${num(p.coins)}</span></div>`).join('') : '<div class="empty-chart">এখনো কেউ নেই</div>';
  $$('#top-list .top-row').forEach(r => r.onclick = () => openPlayer(r.dataset.id));
}
$$('#seg-days button').forEach(b => b.onclick = () => { dashDays = +b.dataset.d; $$('#seg-days button').forEach(x => x.classList.toggle('on', x === b)); loadStats(); });
LOAD.dash = loadStats;

// ---------------------------------------------------------------- live rooms
let rooms = new Map(), liveRoom = null, roomsTimer = null;
function boardSvg(state, cls = '') {
  const svg = document.createElementNS(SVGNS, 'svg');
  if (cls) svg.setAttribute('class', cls);
  const b = new Board(svg);
  if (state && state.colors) b.reset(state);
  svg._b = b;
  return svg;
}
function people(r) {
  return (r.players || []).map(p => `<span class="${p.connected === false ? 'off' : ''}" style="--c:${(PAL[p.color] || {}).main || '#888'}">${esc(p.avatar)} ${esc(p.kind === 'bot' ? 'কম্পিউটার' : p.name)}</span>`).join('');
}
// v34: what the dice actually did at this table. Every player at a table has the same six
// chance (the mode's); a count far above it is worth a look (a changed app, for example).
function diceStats(r) {
  const s = r.state;
  if (!s || !s.colors || !s.stats) return '';
  const p = ((s.opts && s.opts.sixPct) || 100 / 6) / 100;
  const names = Object.fromEntries((r.players || []).map(x => [x.color, x]));
  const rows = s.colors.map(c => {
    const n = (s.stats.rolls || {})[c] || 0, six = (s.stats.sixes || {})[c] || 0, cap = (s.stats.caps || {})[c] || 0;
    const z = n ? (six - n * p) / Math.sqrt(n * p * (1 - p)) : 0, odd = n >= 24 && Math.abs(z) > 3;
    const nm = names[c] ? (names[c].kind === 'bot' ? 'AI ' : '') + (names[c].name || '') : (COLOR_BN[c] || c);
    return `<span class="ds${odd ? ' odd' : ''}" style="--c:${(PAL[c] || {}).main || '#888'}"><b>${esc(nm)}</b> চাল ${num(n)} · ছক্কা ${num(six)}${n ? ` (${num(Math.round(six * 100 / n))}%)` : ''} · কাটা ${num(cap)}${odd ? ' · <em>অস্বাভাবিক</em>' : ''}</span>`;
  }).join('');
  const mode = s.opts && s.opts.variant === 'quick' ? 'দ্রুত লুডু' : 'সাধারণ লুডু';
  return `<div class="dstats"><small>${mode} · এই টেবিলে ছক্কার সম্ভাবনা সবার জন্য ${num(Math.round(p * 100))}%</small>${rows}</div>`;
}
function statusPill(r) {
  if (r.closed) return '<span class="pill closed">বন্ধ করা</span>';
  return { playing: '<span class="pill playing">খেলা চলছে</span>', lobby: '<span class="pill lobby">অপেক্ষায়</span>', ended: '<span class="pill">শেষ হয়েছে</span>' }[r.status] || '';
}
async function loadRooms() {
  let qy = sb.from('rooms').select('*').order('updated_at', { ascending: false }).limit(60);
  if (!$('#chk-ended').checked) qy = qy.neq('status', 'ended');
  const list = await q(qy);
  rooms = new Map(list.map(r => [r.code, r]));
  stamp();
  renderRooms();
}
$('#chk-ended').onchange = loadRooms;
LOAD.rooms = loadRooms;
function renderRooms() {
  const el = $('#room-list');
  const list = [...rooms.values()].filter(r => $('#chk-ended').checked || r.status !== 'ended');
  badge('rooms', list.filter(r => r.status === 'playing').length);
  if (!list.length) { el.innerHTML = '<div class="card glass empty-chart">এখন কোনো অনলাইন রুম খোলা নেই।</div>'; return; }
  el.innerHTML = '';
  list.forEach((r, i) => {
    const d = document.createElement('div');
    d.className = 'room';
    d.style.setProperty('--i', i);
    d.innerHTML = `<div class="rh"><span class="code">${esc(r.code)}</span><span>${r.entry > 0 ? `<span class="pill vio">ফি ${num(r.entry)}</span> ` : ''}${statusPill(r)}</span></div>`;
    d.appendChild(boardSvg(r.state));
    d.insertAdjacentHTML('beforeend', diceStats(r));
    d.insertAdjacentHTML('beforeend', `<div class="ppl">${people(r)}</div><small class="hint" style="margin:0">${esc(r.mode)} · শুরু ${r.started_at ? when(r.started_at) : 'হয়নি'} · শেষ খবর ${ago(r.updated_at)}</small>`);
    d.onclick = () => openRoom(r.code);
    el.appendChild(d);
  });
}
function openRoom(code) {
  const r = rooms.get(code);
  if (!r) return;
  liveRoom = code;
  modal(`<div class="bar" style="margin:0"><h2>রুম ${esc(r.code)}</h2><span id="lr-pill">${statusPill(r)}</span></div>
    <div id="lr-board"></div>
    <div class="ppl" id="lr-ppl">${people(r)}</div>
    <div id="lr-dice">${diceStats(r)}</div>
    <p class="hint" id="lr-turn" style="margin:0"></p>
    <label>রুম বন্ধ করার কারণ (খেলোয়াড়রা দেখবে)<input id="lr-reason" maxlength="120" placeholder="যেমন: নিয়ম ভাঙা হয়েছে"></label>
    <div class="acts"><button id="lr-x">ঠিক আছে</button><button class="danger" id="lr-close" ${r.closed || r.status === 'ended' ? 'disabled' : ''}>রুম বন্ধ করো</button></div>`, c => {
    c.querySelector('#lr-board').appendChild(boardSvg(r.state, 'big'));
    renderTurn(r);
    c.querySelector('#lr-x').onclick = closeModal;
    c.querySelector('#lr-close').onclick = async () => {
      if (!await askA(`রুম ${r.code} বন্ধ করবে? সবার খেলা থেমে যাবে।`)) return;
      await rpc('admin_close_room', { p_code: r.code, p_reason: c.querySelector('#lr-reason').value.trim() });
      toast('রুম বন্ধ করা হয়েছে');
      closeModal(); loadRooms();
    };
  });
}
function renderTurn(r) {
  const el = $('#lr-turn');
  if (!el) return;
  const s = r.state;
  if (!s || !s.colors) { el.textContent = 'খেলা এখনো শুরু হয়নি।'; return; }
  const c = s.colors[s.turn];
  el.textContent = s.phase === 'over' ? 'খেলা শেষ।' : `এখন ${COLOR_BN[c] || c}-এর চাল${s.dice ? `, ছক্কায় উঠেছে ${num(s.dice)}` : ''}।`;
}
function onRoomRow(row) {
  if (!row || !row.code) return;
  rooms.set(row.code, { ...(rooms.get(row.code) || {}), ...row });
  if (tab === 'rooms') {
    clearTimeout(roomsTimer);
    roomsTimer = setTimeout(renderRooms, 400);
  }
  if (liveRoom === row.code) {
    const r = rooms.get(row.code);
    const svg = $('#lr-board svg');
    if (svg && r.state && r.state.colors) svg._b.reset(r.state);
    $('#lr-ppl') && ($('#lr-ppl').innerHTML = people(r));
    $('#lr-dice') && ($('#lr-dice').innerHTML = diceStats(r));
    $('#lr-pill') && ($('#lr-pill').innerHTML = statusPill(r));
    renderTurn(r);
  }
}
function listenRooms() {
  sb.channel('admin-rooms')
    .on('postgres_changes', { event: '*', schema: 'public', table: 'rooms' }, p => onRoomRow(p.new))
    .subscribe();
}

// ---------------------------------------------------------------- players
let searchT = null, plFilter = 'all', plOffset = 0, plRows = [];
const PL_PAGE = 40;
$('#in-search').addEventListener('input', () => { clearTimeout(searchT); searchT = setTimeout(() => loadPlayers(), 300); });
$$('#pl-filter button').forEach(b => b.onclick = () => { plFilter = b.dataset.f; $$('#pl-filter button').forEach(x => x.classList.toggle('on', x === b)); loadPlayers(); });
$('#pl-sort').onchange = () => loadPlayers();
$('#pl-more').onclick = () => loadPlayers(true);
LOAD.players = () => loadPlayers();
async function loadPlayers(more = false) {
  if (!more) { plOffset = 0; plRows = []; if (!$('#player-list').children.length) $('#player-list').innerHTML = '<div class="skel"></div><div class="skel"></div><div class="skel"></div>'; }
  const r = await rpc('admin_users', { p_q: $('#in-search').value.trim(), p_filter: plFilter, p_sort: $('#pl-sort').value, p_limit: PL_PAGE, p_offset: plOffset });
  plRows = plRows.concat(r.rows || []);
  plOffset = plRows.length;
  stamp();
  $('#pl-count').textContent = `${num(r.total)} জন খেলোয়াড়${plRows.length < r.total ? `, দেখাচ্ছে ${num(plRows.length)} জন` : ''}`;
  $('#pl-more').classList.toggle('hidden', plRows.length >= r.total);
  $('#player-list').innerHTML = plRows.length ? plRows.map((p, i) => `<div class="pl${p.banned ? ' banned' : ''}" data-id="${esc(p.id)}" style="--i:${more ? 0 : i}">
      <span class="av${isOn(p.last_seen) ? ' on' : ''}">${esc(p.avatar)}</span>
      <span class="nm"><b><bdi data-no-tr>${esc(p.name)}</bdi> ${p.banned ? '<span class="pill closed">নিষেধ</span>' : ''}${p.buys ? ' <span class="pill good">ক্রেতা</span>' : ''}</b><small>${esc(p.code)} · ${esc(p.platform || 'অ্যাপ')} · ${ago(p.last_seen)}</small></span>
      <span class="cell"><span class="coinv">${num(p.coins)}</span><small>কয়েন</small></span>
      <span class="cell c2">${num(p.played)} / ${num(p.won)}<small>খেলা / জয়</small></span>
      <span class="cell c3">${tk(p.spent_tk)}<small>${num(p.buys)} বার কেনা</small></span>
      <span class="cell c4">${when(p.created_at).split(',')[0]}<small>যোগ দিয়েছে</small></span>
      <span class="go">›</span></div>`).join('') : '<div class="card glass empty-chart">কাউকে পাওয়া যায়নি</div>';
  $$('#player-list .pl').forEach(el => el.onclick = () => openPlayer(el.dataset.id));
}
async function openPlayer(id) {
  drawer('<div class="skel" style="min-height:90px"></div><div class="skel" style="min-height:200px"></div>');
  let d;
  try { d = await rpc('admin_user', { p_user: id }); } catch { closeDrawer(); return; }
  const p = d.profile;
  if (!p) { closeDrawer(); toast('খেলোয়াড় পাওয়া যায়নি', true); return; }
  const spent = (d.purchases || []).reduce((a, x) => a + (+x.tk || 0), 0);
  const winRate = p.played ? Math.min(100, Math.round(100 * p.won / p.played)) : 0;
  const tx = d.tx || [], buys = d.purchases || [], tbl = d.tables || [];
  const lists = {
    tx: tx.length ? tx.map(t => `<div><span>${esc(WHY[t.reason] || t.reason)}${t.ref ? ' · ' + esc(t.ref) : ''}</span><span class="${t.delta >= 0 ? 'plus' : 'minus'}">${t.delta >= 0 ? '+' : ''}${num(t.delta)}</span><small>${when(t.created_at)}</small><small>বাকি ${num(t.balance)}</small></div>`).join('') : '<p class="hint">কিছু নেই</p>',
    buys: buys.length ? buys.map(b => `<div><span>${esc(b.product_id)} · ${num(b.coins)} কয়েন</span><span class="plus">${tk(b.tk)}</span><small>${when(b.created_at)}</small><small>${esc(b.order_id)}</small></div>`).join('') : '<p class="hint">এখনো কিছু কেনেনি</p>',
    tables: tbl.length ? tbl.map(t => `<div><span>টেবিল ${esc(t.room)} · ফি ${num(t.entry)}</span><span class="${t.status === 'won' ? 'plus' : t.status === 'lost' ? 'minus' : ''}">${{ won: 'জিতেছে +' + num(t.paid), lost: 'হেরেছে', refunded: 'ফেরত', held: 'চলছে' }[t.status] || esc(t.status)}</span><small>${when(t.created_at)}</small></div>`).join('') : '<p class="hint">কোনো কয়েনের টেবিলে খেলেনি</p>',
  };
  drawer(`<div class="dr-head"><span class="big-av">${esc(p.avatar)}</span><span class="t"><h2><bdi data-no-tr>${esc(p.name)}</bdi> ${p.banned ? '<span class="pill closed">নিষেধ</span>' : isOn(p.last_seen) ? '<span class="pill playing">অনলাইনে</span>' : ''}</h2>
      <small>কোড ${esc(p.code)} · ${esc(p.platform || 'অ্যাপ')} · শেষ দেখা ${ago(p.last_seen)}</small></span><button class="icon-btn" id="pp-x" aria-label="বন্ধ">✕</button></div>
    <div class="mini">
      <div style="--i:0"><b class="coinv">${num(p.coins)}</b><span>কয়েন</span></div>
      <div style="--i:1"><b>${tk(spent)}</b><span>${num(buys.length)} বার কেনা</span></div>
      <div style="--i:2"><b>${num(p.played)}</b><span>খেলা, জয় ${num(winRate)}%</span></div>
      <div style="--i:3"><b>${num(d.games_week)}</b><span>এই সপ্তাহে খেলা</span></div>
      <div style="--i:4"><b>${num(d.friends)}</b><span>বন্ধু</span></div>
      <div style="--i:5"><b>${num(p.daily_streak)}</b><span>ডেইলি টানা দিন</span></div>
    </div>
    <small class="hint" style="margin:0">যোগ দিয়েছে ${when(p.created_at)} · XP ${num(p.xp)} · আইডি ${esc(p.id)}</small>
    <div class="tabs2" id="pp-tabs"><button data-l="tx" class="on">কয়েনের হিসাব</button><button data-l="buys">কেনাকাটা</button><button data-l="tables">টেবিল</button></div>
    <div class="tx-list" id="pp-list">${lists.tx}</div>
    <div class="box"><b>কয়েন বাড়াও বা কমাও</b>
      <div class="row2"><label>কত (কমাতে মাইনাস, যেমন -100)<input id="pp-delta" type="number" step="1"></label><label>কারণ<input id="pp-reason" maxlength="120" placeholder="যেমন: প্রতিযোগিতার পুরস্কার"></label></div>
      <div class="acts"><button class="primary" id="pp-apply">কয়েন বদলাও</button></div></div>
    <div class="box"><b>শুধু এই খেলোয়াড়কে খবর ও পুশ পাঠাও</b>
      <label>শিরোনাম<input id="pp-nt-title" maxlength="80"></label><label>লেখা<textarea id="pp-nt-body" maxlength="400" rows="2"></textarea></label>
      <label class="chk" style="margin-top:4px"><input type="checkbox" id="pp-nt-push" checked> Android + Browser নেটিভ পুশও পাঠাও</label>
      <div class="acts"><button class="primary" id="pp-nt-send">খবর পাঠাও</button></div></div>
    <div class="acts"><button class="${p.banned ? 'good' : 'danger'}" id="pp-ban">${p.banned ? 'নিষেধ তুলে নাও' : 'নিষেধ করো'}</button></div>
    <div class="box del-box"><b>খেলোয়াড় মুছে ফেলো</b>
      <p class="hint">একাউন্ট, কয়েন, কয়েনের খাতা, খেলা, বন্ধু আর কেনাকাটার হিসাব সব মুছে যাবে। এটা আর ফেরানো যাবে না। শুধু খেলা আটকাতে চাইলে নিষেধ করাই যথেষ্ট।</p>
      <label><span>নিশ্চিত করতে এই খেলোয়াড়ের কোড লেখো: <b data-no-tr>${esc(p.code)}</b></span><input id="pp-del-code" maxlength="12" autocomplete="off" spellcheck="false" data-no-tr></label>
      <div class="acts"><button class="danger" id="pp-del" disabled>চিরতরে মুছে ফেলো</button></div></div>`, c => {
    c.querySelector('#pp-x').onclick = closeDrawer;
    c.querySelectorAll('#pp-tabs button').forEach(b => b.onclick = () => { c.querySelectorAll('#pp-tabs button').forEach(x => x.classList.toggle('on', x === b)); c.querySelector('#pp-list').innerHTML = lists[b.dataset.l]; });
    c.querySelector('#pp-apply').onclick = async () => {
      const dlt = parseInt(c.querySelector('#pp-delta').value, 10);
      if (!dlt) { toast('একটা সংখ্যা লেখো', true); return; }
      if (Math.abs(dlt) > 1000000) { toast('সংখ্যাটা অনেক বড়', true); return; }
      const reason = c.querySelector('#pp-reason').value.trim();
      if (!reason) { toast('কারণ লেখো, সব কয়েন বদল খাতায় কারণসহ থাকে', true); c.querySelector('#pp-reason').focus(); return; }
      if (!await askA(`${raw(p.name)}-এর কয়েন ${dlt > 0 ? '+' : ''}${dlt} করবে?`)) return;
      try { await rpc('admin_adjust_coins', { p_user: p.id, p_delta: dlt, p_reason: reason }); } catch { return; }
      toast('কয়েন বদলানো হয়েছে'); openPlayer(p.id); if (tab === 'players') loadPlayers();
    };
    c.querySelector('#pp-nt-send').onclick = async () => {
      const title = c.querySelector('#pp-nt-title').value.trim(), body = c.querySelector('#pp-nt-body').value.trim();
      if (!title) { toast('শিরোনাম লেখো', true); return; }
      if (!await askA(`${raw(p.name)}-কে এই খবর পাঠাবে?\n\n${raw(title)}\n${raw(body)}`)) return;
      let nid = null;
      try { nid = await rpc('admin_notify', { p_user: p.id, p_title: title, p_body: body, p_kind: 'admin' }); } catch { return; }
      let msg = 'খবর পাঠানো হয়েছে';
      if (c.querySelector('#pp-nt-push').checked) {
        const { data, error } = await sb.functions.invoke('send-push', { body: { user_id: p.id, title, body, kind: 'admin', segment: 'one', channel: 'both', route: 'notes' } });
        if (!error && nid) rpc('admin_notify_push', { p_id: nid, p_sent: (data && data.sent) || 0, p_failed: (data && data.failed) || 0, p_segment: 'one', p_web_sent: (data && data.web_sent) || 0, p_web_failed: (data && data.web_failed) || 0, p_channel: 'both' }).catch(() => {});
        if (data && (data.sent || data.web_sent)) msg += ` (Android: ${num(data.sent || 0)}, Browser: ${num(data.web_sent || 0)})`;
      }
      toast(msg); c.querySelector('#pp-nt-title').value = ''; c.querySelector('#pp-nt-body').value = '';
    };
    // v86: delete for good: the admin types the player's code, then confirms once more
    const delIn = c.querySelector('#pp-del-code'), delBtn = c.querySelector('#pp-del');
    delIn.oninput = () => { delBtn.disabled = delIn.value.trim().toUpperCase() !== String(p.code).toUpperCase(); };
    delBtn.onclick = async () => {
      if (delBtn.disabled) return;
      if (!await askA(`${raw(p.name)} (${raw(p.code)})-কে চিরতরে মুছে ফেলবে? তার ${num(p.coins)} কয়েন আর সব হিসাব মুছে যাবে, ফেরানো যাবে না।`)) return;
      let r;
      try { r = await rpc('admin_delete_player', { p_user: p.id, p_code: delIn.value.trim() }); } catch { return; }
      if (!r || !r.ok) { toast(r && r.reason === 'is_admin' ? 'এডমিনকে এখান থেকে মোছা যায় না' : r && r.reason === 'code_mismatch' ? 'কোড মেলেনি' : 'খেলোয়াড় পাওয়া যায়নি', true); return; }
      toast(`${raw(p.name)}-কে মুছে ফেলা হয়েছে`); closeDrawer(); if (tab === 'players') loadPlayers();
    };
    c.querySelector('#pp-ban').onclick = async () => {
      if (!await askA(p.banned ? `${raw(p.name)}-এর নিষেধ তুলে নেবে?` : `${raw(p.name)}-কে নিষেধ করবে? সে অনলাইন একাউন্ট আর কয়েন ব্যবহার করতে পারবে না, তার খোলা রুম বন্ধ হবে।`)) return;
      await rpc('admin_ban', { p_user: p.id, p_banned: !p.banned });
      toast(p.banned ? 'নিষেধ তোলা হয়েছে' : 'নিষেধ করা হয়েছে'); openPlayer(p.id); if (tab === 'players') loadPlayers();
    };
  });
}

// ---------------------------------------------------------------- purchases
let buyDays = 30, buyT = null;
$('#in-buy-search').addEventListener('input', () => { clearTimeout(buyT); buyT = setTimeout(loadBuys, 300); });
$$('#buy-days button').forEach(b => b.onclick = () => { buyDays = +b.dataset.d; $$('#buy-days button').forEach(x => x.classList.toggle('on', x === b)); loadBuys(); });
LOAD.buys = loadBuys;
function kpis(el, items) {
  el.innerHTML = items.map(([v, l, ic, c1, c2, fmt, sub], i) => `<div class="stat" style="--i:${i};--c1:${c1};--c2:${c2}"><span class="ic">${icon(ic)}</span><b>০</b><span>${l}</span>${sub ? `<small class="sub">${esc(sub)}</small>` : ''}</div>`).join('');
  [...el.querySelectorAll('.stat b')].forEach((b, i) => countUp(b, +items[i][0] || 0, items[i][5] || num));
}
async function loadBuys() {
  const r = await rpc('admin_purchases', { p_q: $('#in-buy-search').value.trim(), p_days: buyDays, p_limit: 150, p_offset: 0 });
  stamp();
  kpis($('#buy-kpis'), [
    [r.tk, 'বিক্রি (আনুমানিক)', 'cash', '#22c87a', '#0ea5a0', tk, '১ কয়েন = ১ টাকা ধরে'],
    [r.count, 'বার কেনা', 'buys', '#f472b6', '#8b5cf6'],
    [r.coins, 'কয়েন দেওয়া হয়েছে', 'coin', '#ffb020', '#ff6a3d', num, 'বোনাসসহ'],
    [r.buyers, 'জন ক্রেতা', 'players', '#8b5cf6', '#22d3ee'],
  ]);
  const packs = r.packs || [], maxN = Math.max(1, ...packs.map(p => p.n));
  $('#pack-bars').innerHTML = packs.length ? packs.map(p => `<div class="hb"><span>${esc(p.product_id)}</span><span class="tr"><i data-w="${100 * p.n / maxN}"></i></span><span>${num(p.n)} বার · ${tk(p.tk)}</span></div>`).join('') : '<div class="empty-chart">এই সময়ে কিছু বিক্রি হয়নি</div>';
  requestAnimationFrame(() => requestAnimationFrame(() => $$('#pack-bars i').forEach(i => { i.style.width = i.dataset.w + '%'; })));
  const rows = r.rows || [];
  $('#buy-list').innerHTML = rows.length ? rows.map((b, i) => `<div class="buy" data-id="${esc(b.user_id)}" style="--i:${i}"><span class="av">${esc(b.avatar)}</span><span><b><bdi data-no-tr>${esc(b.name)}</bdi></b><small>${esc(b.product_id)} · ${num(b.coins)} কয়েন · ${when(b.created_at)}</small><small>অর্ডার ${esc(b.order_id)}</small></span><span class="amt"><b>${tk(b.tk)}</b><small>${esc(b.code)}</small></span></div>`).join('') : '<div class="empty-chart">এই সময়ে কেউ কিছু কেনেনি। Google Play Billing চালু হলে এখানে দেখাবে।</div>';
  $$('#buy-list .buy').forEach(el => el.onclick = () => openPlayer(el.dataset.id));
  loadBkash().catch(() => { $('#bk-list').innerHTML = '<p class="hint">ওয়েবসাইটের পেমেন্টের তালিকা আনা গেল না। Supabase-এ নতুন schema.sql চালানো হয়েছে কিনা দেখো।</p>'; });
}
// v62: bKash payments made on the website (the coins also show in the list above once paid)
let bkStatus = '';
async function loadBkash() {
  const r = await rpc('admin_web_payments', { p_q: $('#in-buy-search').value.trim(), p_status: bkStatus, p_limit: 100, p_offset: 0 });
  $$('#bk-seg button').forEach(b => b.classList.toggle('on', b.dataset.s === bkStatus));
  kpis($('#bk-kpis'), [
    [r.today_tk, 'আজ ওয়েবসাইটে পাওয়া', 'cash', '#e2136e', '#ff6a9a', tk],
    [r.week_tk, '৭ দিনে ওয়েবসাইটে পাওয়া', 'cash', '#22c87a', '#0ea5a0', tk],
    [r.paid, 'সফল পেমেন্ট', 'buys', '#8b5cf6', '#22d3ee'],
    [r.open, 'শেষ হয়নি এমন পেমেন্ট', 'history', '#ffb020', '#ff6a3d'],
  ]);
  const ST = { paid: '<span class="pill good">পাওয়া গেছে</span>', open: '<span class="pill lobby">শেষ হয়নি</span>', cancelled: '<span class="pill">বাতিল</span>', failed: '<span class="pill bad">ব্যর্থ</span>' };
  const rows = r.list || [];
  $('#bk-list').innerHTML = rows.length ? rows.map(w => `<div class="item buy" data-id="${esc(w.user_id)}"><span class="em">💳</span><span class="tx">
      <b>${esc(w.avatar || '🙂')} <bdi data-no-tr>${esc(w.name)}</bdi> <small class="code">${esc(w.code || '')}</small> ${ST[w.status] || esc(w.status)} <span class="pill" data-no-tr>${w.method === 'online' ? 'Online pay' : 'bKash'}</span></b>
      <small>${tk(w.amount_tk)} · ${num(w.coins)} কয়েন · <span data-no-tr>${esc(w.product_id)}</span> · ${when(w.created_at)}</small>
      <small><span data-no-tr>${w.trx_id ? 'TrxID ' + esc(w.trx_id) + ' · ' : ''}${esc(w.invoice)}</span>${w.note && w.status !== 'paid' ? ' · <span data-no-tr>' + esc(w.note) + '</span>' : ''}</small></span></div>`).join('')
    : `<p class="hint">${bkStatus || $('#in-buy-search').value.trim() ? 'এই খোঁজে কোনো পেমেন্ট নেই।' : 'এখনো ওয়েবসাইটে কেউ কয়েন কেনেনি।'}</p>`;
  $$('#bk-list .buy').forEach(el => el.onclick = () => openPlayer(el.dataset.id));
}
$$('#bk-seg button').forEach(b => b.onclick = () => { bkStatus = b.dataset.s; loadBkash(); });

// ---------------------------------------------------------------- coin tables
LOAD.tables = loadTables;
async function loadTables() {
  const list = await rpc('admin_tables', { p_limit: 80 });
  stamp();
  const fee = list.reduce((a, t) => a + (+t.fee || 0), 0), pot = list.reduce((a, t) => a + (+t.pot || 0), 0), held = list.filter(t => t.status === 'held').length;
  kpis($('#table-kpis'), [
    [list.length, 'শেষ টেবিলগুলো', 'tables', '#8b5cf6', '#22d3ee'],
    [held, 'এখন চলছে', 'play', '#22c87a', '#10b39a'],
    [pot, 'মোট পাত্র (কয়েন)', 'coin', '#ffb020', '#ff6a3d'],
    [fee, 'অ্যাডমিন ফি (কয়েন)', 'fee', '#ff6a3d', '#f472b6'],
  ]);
  const st = { held: '<span class="pill lobby">চলছে</span>', paid: '<span class="pill good">জয়ী পেয়েছে</span>', refunded: '<span class="pill">সবাই ফেরত পেয়েছে</span>' };
  $('#table-list').innerHTML = list.length ? list.map((t, i) => `<div class="item tb" style="--i:${i}"><span class="em">🪙</span><span class="tx"><b>টেবিল ${esc(t.code)} ${st[t.status] || ''}</b><small>প্রবেশ ফি ${num(t.entry)} · ${when(t.started)}</small>
      <span class="who">${(t.players || []).map(p => `<span class="${p.status === 'won' ? 'won' : ''}">${esc(p.avatar)} <bdi data-no-tr>${esc(p.name)}</bdi>${p.status === 'won' ? ' +' + num(p.paid) : ''}</span>`).join('')}</span></span>
      <span class="pot"><b class="coinv">${num(t.pot)}</b><small class="hint" style="margin:0">ফি ${num(t.fee)}</small></span></div>`).join('') : '<div class="card glass empty-chart">এখনো কোনো কয়েনের টেবিলে খেলা হয়নি।</div>';
}

// ---------------------------------------------------------------- coin audit
const ACT = { chat_off: 'চ্যাট বন্ধ/চালু', chat_auto_off: 'রিপোর্টে চ্যাট নিজে বন্ধ', cosmetic: 'সাজঘরের দাম', coins: 'কয়েন বদল', ban: 'নিষেধ', unban: 'নিষেধ তোলা', delete_player: 'খেলোয়াড় মুছে ফেলা', delete_empty_guests: 'খালি অতিথি মোছা', close_room: 'রুম বন্ধ', notify: 'খবর পাঠানো', config: 'সেটিংস বদল' };
const REASON = { streak: 'জয়ের ধারা', challenge: 'দিনের চ্যালেঞ্জ', level: 'লেভেল পুরস্কার', start: 'শুরুর কয়েন', daily: 'ডেইলি', game: 'খেলা', ad: 'বিজ্ঞাপন', purchase: 'কেনা', admin: 'অ্যাডমিন', table: 'টেবিলে প্রবেশ', table_win: 'টেবিলে জয়', table_refund: 'টেবিল ফেরত' };
async function loadAudit() {
  const r = await rpc('admin_audit', { p_limit: 100 });
  stamp();
  const mm = r.mismatch || [];
  kpis($('#audit-kpis'), [
    [r.total_coins, 'সবার মোট কয়েন', 'coin', '#ffb020', '#ff6a3d'],
    [r.ledger_rows, 'খাতায় লেনদেন', 'audit', '#8b5cf6', '#22d3ee'],
    [mm.length, 'হিসাব না মেলা', 'ban', mm.length ? '#ff4d6d' : '#22c87a', mm.length ? '#ff6a3d' : '#10b39a'],
    [(r.log || []).length, 'অ্যাডমিনের কাজ', 'players', '#22c87a', '#0ea5a0'],
  ]);
  const today = r.today || {};
  $('#audit-ok').innerHTML = (mm.length
    ? `<b class="bad">${num(mm.length)} জনের কয়েন খাতার সাথে মিলছে না</b><small>এগুলো সাধারণত v29-এর আগের পুরোনো লেনদেন থেকে। নতুন কোনো বদল খাতা ছাড়া হয় না।</small>`
    : `<b class="good">সব খেলোয়াড়ের কয়েন খাতার সাথে মিলছে ✓</b><small>কয়েন শুধু সার্ভারের হিসাবে বদলায়, প্রতিটা বদল খাতায় থাকে, কেউ খাতা বদলাতে পারে না।</small>`)
    + `<div class="today">${Object.keys(today).length ? Object.entries(today).map(([k, v]) => `<span><em>${esc(REASON[k] || k)}</em><b class="${v < 0 ? 'minus' : 'plus'}">${v > 0 ? '+' : ''}${num(v)}</b></span>`).join('') : '<span><em>আজ এখনো কোনো লেনদেন নেই</em></span>'}</div>`;
  $('#audit-mm').innerHTML = mm.map(x => `<div class="item"><span class="em">${esc(x.avatar)}</span><span class="tx"><b><bdi data-no-tr>${esc(x.name)}</bdi></b><small>কয়েন ${num(x.coins)} · খাতায় ${num(x.ledger)}</small></span></div>`).join('');
  $('#audit-big').innerHTML = (r.big || []).length ? r.big.map(x => `<div class="item"><span class="em">${esc(x.avatar)}</span><span class="tx"><b><bdi data-no-tr>${esc(x.name)}</bdi> <span class="${x.delta < 0 ? 'minus' : 'plus'}">${x.delta > 0 ? '+' : ''}${num(x.delta)}</span></b><small>${esc(REASON[x.reason] || x.reason)}${x.ref ? ' · ' + esc(x.ref) : ''} · ${when(x.created_at)}</small></span></div>`).join('') : '<p class="hint">১০০০ বা তার বেশি কয়েনের কোনো লেনদেন নেই।</p>';
  $('#audit-log').innerHTML = (r.log || []).length ? r.log.map(x => {
    const d = x.detail || {};
    const what = x.action === 'coins' ? `${d.delta > 0 ? '+' : ''}${num(d.delta)} কয়েন · ${esc(d.reason || '')}`
      : x.action === 'config' ? `${esc(d.key)}: ${esc(JSON.stringify(d.from))} → ${esc(JSON.stringify(d.to))}`
      : x.action === 'close_room' ? `রুম ${esc(d.room)} · ${esc(d.reason || '')}` : x.action === 'notify' ? esc(d.title || '') : '';
    return `<div class="item"><span class="em">🛡️</span><span class="tx"><b>${esc(ACT[x.action] || x.action)}${x.target_name ? ' · ' + esc(x.target_name) : ''}</b><small>${what}</small><small>${esc(x.admin || '')} · ${when(x.created_at)}</small></span></div>`;
  }).join('') : '<p class="hint">এখনো কোনো অ্যাডমিন কাজ লেখা হয়নি।</p>';
}
LOAD.audit = loadAudit;

// ---------------------------------------------------------------- v43: chat reports
const RREASON = { abuse: 'গালি দিচ্ছে', annoy: 'বিরক্ত করছে', other: 'অন্য কিছু', photo: 'খারাপ ছবি' };
// v54: a player's photo, from its path in the avatars bucket
const PH_RX = /^[0-9a-f-]{36}\/[a-z0-9]{6,24}\.(webp|jpg)$/;
const phSrc = ph => PH_RX.test(ph || '') ? CONFIG.SUPABASE_URL.replace(/\/$/, '') + '/storage/v1/object/public/avatars/' + ph : '';
let reportView = 'open';
async function loadReports() {
  const r = await rpc('admin_chat_reports', { p_status: reportView, p_limit: 120 });
  const b = $('#badge-reports'); if (b) { b.textContent = r.open ? num(r.open) : ''; b.classList.toggle('hidden', !r.open); }
  $$('#rep-seg button').forEach(x => x.classList.toggle('on', x.dataset.v === reportView));
  $('#rep-list').innerHTML = (r.list || []).length ? r.list.map(x => `<div class="item rep" data-id="${x.id}" data-user="${esc(x.reported)}">
      <span class="em">${x.reason === 'photo' && phSrc(x.reported_photo || (x.lines || [])[0]) ? `<img class="rep-ph" src="${esc(phSrc(x.reported_photo || x.lines[0]))}" alt="">` : esc(x.reported_avatar || '🙂')}</span>
      <span class="tx"><b>${esc(x.reported_name)} <small class="code">${esc(x.reported_code || '')}</small>${x.chat_off ? ' <i class="tag bad">চ্যাট বন্ধ</i>' : ''}${x.banned ? ' <i class="tag bad">নিষেধ</i>' : ''}</b>
        <small>${esc(RREASON[x.reason] || x.reason)} · রিপোর্ট করেছে <bdi data-no-tr>${esc(x.reporter_name || 'মুছে ফেলা একাউন্ট')}</bdi> · ${when(x.created_at)}${x.room ? ' · রুম ' + esc(x.room) : ''}</small>
        <small>মোট ${num(x.times)}টা রিপোর্ট, ${num(x.people)} জন খেলোয়াড়ের থেকে</small>
        ${x.reason === 'photo' ? `<small>${x.reported_photo ? 'ছবিটা এখনো দেখা যাচ্ছে' : 'ছবিটা এখন লুকানো (নিজে থেকে বা সরানো হয়েছে)'}${x.photo_off ? ' · ছবি দেওয়া বন্ধ' : ''}</small>` : (x.lines || []).length ? `<span class="lines" data-no-tr>${x.lines.map(l => `<q>${esc(l)}</q>`).join('')}</span>` : '<small class="hint">কোনো লাইন পাঠানো হয়নি</small>'}
      </span>
      <span class="acts">${x.status === 'open' ? '<button class="done">দেখা হয়েছে</button>' : '<i class="tag">দেখা হয়েছে</i>'}${x.reason === 'photo' ? `${x.reported_photo ? '<button class="danger prm">ছবি সরাও</button>' : ''}<button class="${x.photo_off ? '' : 'danger'} poff">${x.photo_off ? 'ছবি দেওয়া চালু করো' : 'ছবি দেওয়া বন্ধ করো'}</button>` : `<button class="${x.chat_off ? '' : 'danger'} coff">${x.chat_off ? 'চ্যাট চালু করো' : 'চ্যাট বন্ধ করো'}</button>`}</span>
    </div>`).join('') : `<p class="hint">${reportView === 'open' ? 'নতুন কোনো রিপোর্ট নেই ✓' : 'কোনো রিপোর্ট নেই।'}</p>`;
  $$('#rep-list .rep').forEach(row => {
    const done = row.querySelector('.done'), off = row.querySelector('.coff');
    if (done) done.onclick = async () => { await rpc('admin_report_done', { p_id: +row.dataset.id }); toast('দেখা হয়েছে'); loadReports(); };
    if (off) off.onclick = async () => { const turnOff = off.classList.contains('danger'); await rpc('admin_chat_off', { p_user: row.dataset.user, p_off: turnOff }); toast(turnOff ? 'এই খেলোয়াড়ের চ্যাট বন্ধ' : 'চ্যাট আবার চালু'); loadReports(); };
    const prm = row.querySelector('.prm'), poff = row.querySelector('.poff');   // v54: photos
    if (prm) prm.onclick = async () => { if (!await askA('এই ছবিটা সরিয়ে দেবে? খেলোয়াড়ের প্রাণীর মুখ দেখাবে।')) return; await rpc('admin_remove_photo', { p_user: row.dataset.user, p_block: false }); toast('ছবি সরানো হয়েছে'); loadReports(); };
    if (poff) poff.onclick = async () => { const turnOff = poff.classList.contains('danger'); if (turnOff) await rpc('admin_remove_photo', { p_user: row.dataset.user, p_block: true }); else await rpc('admin_photo_off', { p_user: row.dataset.user, p_off: false }); toast(turnOff ? 'ছবি সরানো হলো, নতুন ছবিও দিতে পারবে না' : 'আবার ছবি দিতে পারবে'); loadReports(); };
  });
}
$$('#rep-seg button').forEach(x => x.onclick = () => { reportView = x.dataset.v; loadReports(); });
LOAD.reports = loadReports;

// ---------------------------------------------------------------- events
async function loadEvents() {
  const list = await q(sb.from('events').select('*').order('starts_at', { ascending: false }).limit(100));
  const now = Date.now();
  $('#event-list').innerHTML = list.length ? list.map((e, i) => {
    const live = e.active && new Date(e.starts_at) <= now && new Date(e.ends_at) > now;
    return `<div class="item" data-id="${e.id}" style="--i:${i}"><span class="em">${esc(e.emoji)}</span><span class="tx"><b><bdi data-no-tr>${esc(e.title)}</bdi> ${live ? '<span class="pill playing">এখন চলছে</span>' : e.active ? '' : '<span class="pill">বন্ধ</span>'}</b>
      <small><bdi data-no-tr>${esc(e.body)}</bdi></small><small>${when(e.starts_at)} থেকে ${when(e.ends_at)} · কয়েন ${num(e.coin_multiplier)}× · ডেইলি +${num(e.daily_bonus_extra)}</small></span>
      <span class="acts"><button class="small push-ev">📲 পুশ</button><button class="small ed">বদলাও</button><button class="small danger del">মুছে ফেলো</button></span></div>`;
  }).join('') : '<p class="hint">কোনো ইভেন্ট নেই।</p>';
  $$('#event-list .item').forEach(it => {
    const e = list.find(x => String(x.id) === it.dataset.id);
    it.querySelector('.push-ev').onclick = () => openPushPrefill({
      kind: 'event', route: 'online', segment: 'all',
      title: `${e.emoji || '🎉'} ${e.title}`,
      body: e.body || `খেলায় ${e.coin_multiplier}× কয়েন চলছে! এখনই খেলো।`,
    });
    it.querySelector('.ed').onclick = () => editEvent(e);
    it.querySelector('.del').onclick = async () => { if (!await askA(`"${raw(e.title)}" মুছে ফেলবে?`)) return; await q(sb.from('events').delete().eq('id', e.id)); toast('মুছে ফেলা হয়েছে'); loadEvents(); };
  });
}
$('#btn-new-event').onclick = () => editEvent(null);
function editEvent(e) {
  const d = e || { title: '', body: '', emoji: '🎉', starts_at: new Date().toISOString(), ends_at: new Date(Date.now() + 7 * 864e5).toISOString(), coin_multiplier: 2, daily_bonus_extra: 0, active: true };
  modal(`<h2>${e ? 'ইভেন্ট বদলাও' : 'নতুন ইভেন্ট'}</h2>
    <div class="row2"><label>নাম<input id="ev-title" maxlength="60" value="${esc(d.title)}"></label><label>ইমোজি<input id="ev-emoji" maxlength="4" value="${esc(d.emoji)}"></label></div>
    <label>লেখা (খেলোয়াড়রা দেখবে)<input id="ev-body" maxlength="120" value="${esc(d.body)}"></label>
    <div class="row2"><label>শুরু<input id="ev-start" type="datetime-local" value="${toLocalInput(d.starts_at)}"></label><label>শেষ<input id="ev-end" type="datetime-local" value="${toLocalInput(d.ends_at)}"></label></div>
    <div class="row2"><label>খেলার কয়েন কত গুণ (১ থেকে ৫)<input id="ev-mult" type="number" min="1" max="5" step="0.5" value="${d.coin_multiplier}"></label><label>ডেইলি বোনাসে বাড়তি (০ থেকে ১০০০)<input id="ev-extra" type="number" min="0" max="1000" step="10" value="${d.daily_bonus_extra}"></label></div>
    ${trBox([['title', 'নাম', 60], ['body', 'লেখা', 120]], d.tr)}
    <label class="chk"><input type="checkbox" id="ev-active" ${d.active ? 'checked' : ''}> চালু</label>
    <label class="chk"><input type="checkbox" id="ev-notify" ${e ? '' : 'checked'}> সবাইকে খবর পাঠাও</label>
    <div class="acts"><button id="ev-x">বাতিল</button><button class="primary" id="ev-save">সেভ করো</button></div>`, c => {
    c.querySelector('#ev-x').onclick = closeModal;
    $('#modal-card').classList.add('wide');
    trWire(c.querySelector('.tr-box'));
    c.querySelector('#ev-save').onclick = async () => {
      const row = {
        title: c.querySelector('#ev-title').value.trim(), body: c.querySelector('#ev-body').value.trim(), emoji: c.querySelector('#ev-emoji').value.trim() || '🎉',
        starts_at: fromLocalInput(c.querySelector('#ev-start').value), ends_at: fromLocalInput(c.querySelector('#ev-end').value),
        coin_multiplier: Math.min(5, Math.max(1, +c.querySelector('#ev-mult').value || 1)), daily_bonus_extra: Math.min(1000, Math.max(0, parseInt(c.querySelector('#ev-extra').value, 10) || 0)),
        active: c.querySelector('#ev-active').checked, tr: readTr(c.querySelector('.tr-box')),
      };
      if (!row.title || !row.starts_at || !row.ends_at) { toast('নাম, শুরু আর শেষ লাগবে', true); return; }
      if (trMissing(row.tr).length) { toast('এই ভাষায় নামও লেখো: ' + trMissing(row.tr).join(', '), true); return; }
      if (new Date(row.ends_at) <= new Date(row.starts_at)) { toast('শেষের সময় শুরুর পরে হতে হবে', true); return; }
      try { e ? await q(sb.from('events').update(row).eq('id', e.id)) : await q(sb.from('events').insert(row)); } catch { return; }
      const ntr = {}; for (const [l, x] of Object.entries(row.tr)) ntr[l] = { title: `${row.emoji} ${x.title}`, body: x.body || '' };
      if (c.querySelector('#ev-notify').checked) {
        const nid = await rpc('admin_notify', { p_user: null, p_title: `${row.emoji} ${row.title}`, p_body: row.body, p_kind: 'event', p_tr: ntr }).catch(() => null);
        if (nid) {
          sb.functions.invoke('send-push', { body: { title: `${row.emoji} ${row.title}`, body: row.body, kind: 'event', segment: 'all', channel: 'both', route: 'online', tr: ntr } })
            .then(({ data, error }) => {
              if (!error) rpc('admin_notify_push', { p_id: nid, p_sent: (data && data.sent) || 0, p_failed: (data && data.failed) || 0, p_segment: 'all', p_web_sent: (data && data.web_sent) || 0, p_web_failed: (data && data.web_failed) || 0, p_channel: 'both' }).catch(() => {});
            }).catch(() => {});
        }
      }
      toast('সেভ হয়েছে'); closeModal(); loadEvents();
    };
  });
}

// ---------------------------------------------------------------- v57: the same words in English, Hindi and Urdu
// Every piece of text players read (news, packs, pop-ups, events) can carry its own English, Hindi, Urdu and (v87) Arabic.
// A player sees their own language; where it is empty, the English, then the Bangla.
const TR_LANGS = [['en', 'English'], ['hi', 'हिन्दी'], ['ur', 'اردو'], ['ar', 'العربية']];
function trBox(fields, tr) {
  tr = tr || {};
  const has = TR_LANGS.some(([l]) => tr[l] && Object.values(tr[l]).some(Boolean));
  return `<details class="tr-box"${has ? ' open' : ''}><summary>🌐 অন্য ভাষায়: <span data-no-tr>English · हिन्दी · اردو · العربية</span><em class="tr-n"></em></summary>
    <p class="hint">যে ভাষা খালি থাকবে, সেই ভাষার খেলোয়াড় ইংরেজিটা দেখবে, ইংরেজিও খালি থাকলে বাংলা।</p>
    <div class="tr-langs">${TR_LANGS.map(([l, name]) => `<div class="tr-lang" data-l="${l}"><b data-no-tr>${name}</b>${fields.map(([f, lb, max, area]) => {
      const val = esc((tr[l] || {})[f] || ''), dir = l === 'ur' || l === 'ar' ? 'rtl' : 'auto';
      return `<label>${lb}${area ? `<textarea data-tr-l="${l}" data-tr-f="${f}" maxlength="${max}" rows="2" dir="${dir}">${val}</textarea>` : `<input data-tr-l="${l}" data-tr-f="${f}" maxlength="${max}" dir="${dir}" value="${val}">`}</label>`;
    }).join('')}</div>`).join('')}</div></details>`;
}
function readTr(box) {
  const out = {};
  box.querySelectorAll('[data-tr-l]').forEach(i => { const v = i.value.trim(); if (!v) return; const l = i.dataset.trL; out[l] = out[l] || {}; out[l][i.dataset.trF] = v; });
  return out;
}
// a language with other words but no title would show half Bangla: ask for the title
function trMissing(tr) { return TR_LANGS.filter(([l]) => tr[l] && !tr[l].title).map(([, n]) => n); }
function trCount(box) { if (!box) return; const t = readTr(box), n = TR_LANGS.filter(([l]) => t[l] && t[l].title).length; const em = box.querySelector('.tr-n'); if (em) em.textContent = num(n) + '/' + num(TR_LANGS.length); }
function trWire(box) { if (!box) return; box.addEventListener('input', () => trCount(box)); trCount(box); }

// ---------------------------------------------------------------- coin packs (the shop) and the free-coin ad
const BADGES = ['জনপ্রিয়', 'সেরা দাম', 'নতুন', 'সীমিত সময়', 'বোনাস বেশি'];
function packCard(o, i = 0) {
  const n = o.coins < 200 ? 1 : o.coins < 700 ? 2 : o.coins < 1500 ? 3 : o.coins < 3000 ? 4 : 6;
  return `<div class="pk${o.badge ? ' hot' : ''}${o.active === false ? ' off' : ''}" style="--i:${i}">${o.badge ? `<em>${esc(o.badge)}</em>` : ''}
    <span class="pile">${'<i></i>'.repeat(n)}</span><b>${num(o.coins)}</b>
    <span class="bn">${o.bonus ? `+${num(o.bonus)} বোনাস` : esc(o.title || '')}</span>
    <span class="tk">${o.price_tk ? tk(o.price_tk) : 'দাম দাও'}</span>
    ${o.ends_at ? `<span class="ends">শেষ ${when(o.ends_at)}</span>` : ''}
    <span class="pid">${esc(o.product_id || 'product_id')}</span></div>`;
}
async function loadOffers() {
  await loadAdCard();
  const list = (await q(sb.from('offers').select('*').order('sort', { ascending: true }).order('id', { ascending: true }))).sort((a, b) => a.sort - b.sort || a.id - b.id);
  const el = $('#offer-list');
  if (!list.length) { el.innerHTML = '<p class="hint">কোনো প্যাক নেই, তাই দোকানে আগের মতো চারটা ঠিক করা প্যাক দেখায়। "নতুন প্যাক" চেপে নিজের প্যাক বানাও।</p>'; return; }
  el.innerHTML = list.map((o, i) => packCard(o, i).replace('</div>', '') + `<span class="pk-acts">
      <label class="toggle" title="দোকানে দেখাবে কিনা"><input type="checkbox" class="on" ${o.active ? 'checked' : ''}><i></i></label>
      <button class="mv" data-d="-1" title="আগে আনো" ${i === 0 ? 'disabled' : ''}>↑</button><button class="mv" data-d="1" title="পরে নাও" ${i === list.length - 1 ? 'disabled' : ''}>↓</button>
      <button class="push-of" title="অফার পুশ পাঠাও">📲 পুশ</button><button class="ed">বদলাও</button><button class="danger del">মুছো</button></span></div>`).join('');
  [...el.children].forEach((card, i) => {
    const o = list[i];
    card.querySelector('.push-of').onclick = () => openPushPrefill({
      kind: 'offer', route: 'shop', segment: 'all',
      title: `🏷️ ${o.title || `${num(o.coins)} কয়েন প্যাক`}${o.badge ? ` · ${o.badge}` : ''}`,
      body: `${num(o.coins)}${o.bonus > 0 ? ` + ${num(o.bonus)} বোনাস` : ''} কয়েন মাত্র ৳${num(o.price_tk)}! সীমিত সময়ের অফার।`,
    });
    card.querySelector('.ed').onclick = () => editOffer(o);
    card.querySelector('.on').onchange = async e => {
      try { await q(sb.from('offers').update({ active: e.target.checked }).eq('id', o.id)); } catch { e.target.checked = !e.target.checked; return; }
      toast(e.target.checked ? 'দোকানে দেখাচ্ছে' : 'দোকান থেকে লুকানো হয়েছে'); loadOffers();
    };
    card.querySelectorAll('.mv').forEach(b => b.onclick = async () => {
      const j = i + +b.dataset.d; if (j < 0 || j >= list.length) return;
      const order = list.slice(); [order[i], order[j]] = [order[j], order[i]];
      try { for (let k = 0; k < order.length; k++) if (order[k].sort !== k + 1) await q(sb.from('offers').update({ sort: k + 1 }).eq('id', order[k].id)); } catch { return; }
      loadOffers();
    });
    card.querySelector('.del').onclick = async () => { if (!await askA(`${num(o.coins)} কয়েনের প্যাক মুছে ফেলবে? এর বদলে সুইচ দিয়ে লুকিয়েও রাখা যায়।`)) return; await q(sb.from('offers').delete().eq('id', o.id)); toast('মুছে ফেলা হয়েছে'); loadOffers(); };
  });
}
async function loadAdCard() {
  const rows = (await q(sb.from('app_config').select('key,value'))).filter(r => ['ad_coins', 'ads_per_day', 'ads_enabled'].includes(r.key));
  const v = Object.fromEntries(rows.map(r => [r.key, r.value]));
  $('#ad-card').innerHTML = `<span class="ad-ic">▶</span><span class="ad-tx"><b>ফ্রি কয়েন (বিজ্ঞাপন দেখে)</b><small>দোকানের উপরের সারি। পুরো বিজ্ঞাপন দেখলে খেলোয়াড় এই কয়েন পায়।</small></span>
    <label>প্রতিবার কয়েন<input id="ad-coins" type="number" min="0" max="1000" value="${esc(v.ad_coins ?? 30)}"></label>
    <label>দিনে সর্বোচ্চ<input id="ad-max" type="number" min="0" max="100" value="${esc(v.ads_per_day ?? 10)}"></label>
    <label class="toggle"><input type="checkbox" id="ad-on" ${v.ads_enabled !== false ? 'checked' : ''}><i></i>চালু</label>
    <button class="primary" id="ad-save">সেভ করো</button>`;
  $('#ad-save').onclick = async () => {
    const coins = parseInt($('#ad-coins').value, 10), max = parseInt($('#ad-max').value, 10);
    if (!(coins >= 0 && coins <= 1000) || !(max >= 0 && max <= 100)) { toast('কয়েন ০ থেকে ১০০০, দিনে ০ থেকে ১০০', true); return; }
    try {
      await q(sb.from('app_config').update({ value: coins }).eq('key', 'ad_coins'));
      await q(sb.from('app_config').update({ value: max }).eq('key', 'ads_per_day'));
      await q(sb.from('app_config').update({ value: $('#ad-on').checked }).eq('key', 'ads_enabled'));
    } catch { return; }
    toast('ফ্রি কয়েনের নিয়ম সেভ হয়েছে');
  };
}
$('#btn-new-offer').onclick = () => editOffer(null);
function editOffer(o) {
  const d = o || { product_id: '', title: '', coins: 1000, bonus: 0, badge: '', price_tk: 0, starts_at: new Date().toISOString(), ends_at: null, active: true, sort: 99 };
  modal(`<h2>${o ? 'প্যাক বদলাও' : 'নতুন প্যাক'}</h2>
    <div class="pop-ed"><div class="fields">
    <div class="row2"><label>কয়েন<input id="of-coins" type="number" min="1" value="${d.coins}"></label><label>বোনাস কয়েন (ফ্রি)<input id="of-bonus" type="number" min="0" value="${d.bonus}"></label></div>
    <div class="row2"><label>দাম (টাকা)<input id="of-tk" type="number" min="0" value="${d.price_tk || ''}" placeholder="যেমন ১০০০"></label><label>প্রোডাক্ট আইডি (Play Console-এর মতো)<input id="of-pid" maxlength="100" value="${esc(d.product_id)}" placeholder="যেমন coins_1000"></label></div>
    <div class="row2"><label>নাম (বোনাস না থাকলে দেখায়)<input id="of-title" maxlength="40" value="${esc(d.title)}" placeholder="যেমন কয়েনের বাক্স"></label>
      <label>উপরের লেবেল<input id="of-badge" maxlength="16" list="badge-list" value="${esc(d.badge)}" placeholder="খালি = লেবেল নেই"><datalist id="badge-list">${BADGES.map(b => `<option value="${b}">`).join('')}</datalist></label></div>
    <div class="row2"><label>শুরু<input id="of-start" type="datetime-local" value="${toLocalInput(d.starts_at)}"></label><label>শেষ (খালি = শেষ নেই)<input id="of-end" type="datetime-local" value="${toLocalInput(d.ends_at)}"></label></div>
    ${trBox([['title', 'নাম', 40], ['badge', 'উপরের লেবেল', 16]], d.tr)}
    <label class="toggle"><input type="checkbox" id="of-active" ${d.active ? 'checked' : ''}><i></i>দোকানে দেখাও</label>
    <p class="hint" style="margin:0">খেলোয়াড় Play Console-এ বসানো দামই দেয়। এখানের দাম সেখানেও একই রাখো, আর নতুন প্যাক হলে Play Console-এ একই প্রোডাক্ট আইডিতে in-app product বানাও।</p>
    </div><div class="pack-prev"><div id="of-prev"></div></div></div>
    <div class="acts"><button id="of-x">বাতিল</button><button class="primary" id="of-save">সেভ করো</button></div>`, c => {
    $('#modal-card').classList.add('wide');
    const v = id => c.querySelector(id).value.trim();
    const read = () => ({
      product_id: v('#of-pid'), title: v('#of-title'), coins: parseInt(v('#of-coins'), 10) || 0, bonus: Math.max(0, parseInt(v('#of-bonus'), 10) || 0),
      price_tk: Math.max(0, parseInt(v('#of-tk'), 10) || 0), badge: v('#of-badge'),
      starts_at: fromLocalInput(v('#of-start')) || new Date().toISOString(), ends_at: fromLocalInput(v('#of-end')), active: c.querySelector('#of-active').checked,
      tr: readTr(c.querySelector('.tr-box')),
    });
    trWire(c.querySelector('.tr-box'));
    const draw = () => { c.querySelector('#of-prev').innerHTML = packCard(read()); };
    c.querySelectorAll('input').forEach(el => el.addEventListener('input', draw));
    c.querySelector('#of-coins').addEventListener('input', () => { if (!o && !c.querySelector('#of-pid').dataset.touched) { const n = parseInt(v('#of-coins'), 10); c.querySelector('#of-pid').value = n > 0 ? 'coins_' + n : ''; draw(); } });
    c.querySelector('#of-pid').addEventListener('input', e => { e.target.dataset.touched = '1'; });
    draw();
    c.querySelector('#of-x').onclick = closeModal;
    c.querySelector('#of-save').onclick = async () => {
      const row = read();
      if (!/^[a-z0-9][a-z0-9._]{0,99}$/.test(row.product_id)) { toast('প্রোডাক্ট আইডিতে ছোট হাতের ইংরেজি অক্ষর, সংখ্যা, _ আর . চলে', true); return; }
      if (row.coins < 1) { toast('কয়েন লাগবে', true); return; }
      if (row.price_tk < 1) { toast('দাম (টাকা) দাও', true); return; }
      if (row.ends_at && new Date(row.ends_at) <= new Date(row.starts_at)) { toast('শেষের সময় শুরুর পরে হতে হবে', true); return; }
      if (!row.title) row.title = num(row.coins) + ' কয়েন';
      for (const [l, x] of Object.entries(row.tr)) if (!x.title) x.title = row.coins + ({ en: ' coins', hi: ' सिक्के', ur: ' سکے' }[l]);
      if (!o) { const last = await q(sb.from('offers').select('sort').order('sort', { ascending: false }).limit(1)); row.sort = ((last[0] && last[0].sort) || 0) + 1; }
      try { o ? await q(sb.from('offers').update(row).eq('id', o.id)) : await q(sb.from('offers').insert(row)); } catch { return; }
      toast('সেভ হয়েছে। খেলোয়াড়রা দোকান খুললেই নতুনটা দেখবে'); closeModal(); loadOffers();
    };
  });
}

// ---------------------------------------------------------------- app pop-ups
const POP_THEMES = { gold: 'সোনালি', purple: 'বেগুনি', green: 'সবুজ', red: 'লাল', blue: 'নীল' };
const POP_ACTIONS = { shop: 'দোকান খোলে', online: 'অনলাইন খেলা খোলে', ai: 'AI-এর সাথে খেলা খোলে', friends: 'বন্ধুদের তালিকা খোলে', daily: 'ডেইলি বোনাস নেয়', none: 'শুধু বন্ধ হয়' };
const POP_CTA = { shop: 'দোকানে যাও', online: 'খেলতে চলো', ai: 'AI-এর সাথে খেলো', friends: 'বন্ধুদের দেখো', daily: 'বোনাস নাও', none: 'ঠিক আছে' };
const POP_SHOW = { daily: 'দিনে একবার', once: 'একবারই', every: 'প্রতিবার অ্যাপ খুললে' };
const okImg = u => /^https:\/\/[^\s"'<>]{4,500}$/.test(u || '');
function popLeft(end) {
  if (!end) return '';
  const ms = new Date(end).getTime() - Date.now();
  if (ms <= 0) return 'শেষ হয়ে গেছে';
  const d = Math.floor(ms / 864e5);
  return d >= 1 ? `আর ${num(d)} দিন ${num(Math.floor(ms % 864e5 / 36e5))} ঘণ্টা` : `আর ${num(Math.floor(ms / 36e5))} ঘণ্টা ${num(Math.floor(ms % 36e5 / 6e4))} মিনিট`;
}
function popCard(p) {
  const theme = POP_THEMES[p.theme] ? p.theme : 'gold';
  return `<article class="promo t-${theme}"><div class="pr-rays"></div>
    ${p.badge ? `<em class="pr-badge">${esc(p.badge)}</em>` : ''}
    <div class="pr-art">${okImg(p.image_url) ? `<img src="${esc(p.image_url)}" alt="" referrerpolicy="no-referrer">` : `<span class="pr-emoji">${esc(p.emoji || '🎁')}</span>`}</div>
    <h3><bdi data-no-tr>${esc(p.title || 'শিরোনাম')}</bdi></h3>${p.body ? `<p><bdi data-no-tr>${esc(p.body)}</bdi></p>` : ''}
    ${p.ends_at ? `<span class="pr-timer">⏳ ${popLeft(p.ends_at)}</span>` : ''}
    <span class="pr-cta">${esc(p.cta || POP_CTA[p.action] || POP_CTA.none)}</span></article>`;
}
async function loadPopups() {
  const list = await q(sb.from('popups').select('*').order('sort', { ascending: true }).order('id', { ascending: true }));
  const now = Date.now();
  $('#popup-list').innerHTML = list.length ? list.map((p, i) => {
    const live = p.active && new Date(p.starts_at).getTime() <= now && (!p.ends_at || new Date(p.ends_at).getTime() > now);
    const st = !p.active ? '<span class="pill">বন্ধ</span>' : live ? '<span class="pill good">এখন দেখাচ্ছে</span>' : new Date(p.starts_at).getTime() > now ? '<span class="pill lobby">পরে শুরু</span>' : '<span class="pill bad">শেষ</span>';
    return `<div class="item" data-id="${p.id}" style="--i:${i}"><span class="em sw t-${esc(p.theme)}">${esc(p.emoji || '🎁')}</span><span class="tx">
      <b><bdi data-no-tr>${esc(p.title)}</bdi> ${p.badge ? `<span class="pill vio">${esc(p.badge)}</span>` : ''} ${st}</b>
      <small>বোতাম: ${esc(p.cta || POP_CTA[p.action])} → ${esc(POP_ACTIONS[p.action] || '')}${p.product_id ? ' (' + esc(p.product_id) + ')' : ''} · ${esc(POP_SHOW[p.show_mode] || '')} · ক্রম ${num(p.sort)}</small>
      <small>${when(p.starts_at)} থেকে${p.ends_at ? ' ' + when(p.ends_at) + ' পর্যন্ত' : ', শেষের তারিখ নেই'}</small></span>
      <span class="acts"><label class="toggle" title="চালু বা বন্ধ"><input type="checkbox" class="on" ${p.active ? 'checked' : ''}><i></i></label><button class="small push-pop">📲 পুশ</button><button class="small ed">বদলাও</button><button class="small danger del">মুছে ফেলো</button></span></div>`;
  }).join('') : '<p class="hint">কোনো পপআপ নেই। "নতুন পপআপ" চেপে বানাও, যেমন "আজ দ্বিগুণ কয়েন"।</p>';
  $$('#popup-list .item').forEach(it => {
    const p = list.find(x => String(x.id) === it.dataset.id);
    it.querySelector('.push-pop').onclick = () => openPushPrefill({
      kind: 'offer',
      route: p.action === 'online' ? 'online' : p.action === 'friends' ? 'friends' : p.action === 'shop' ? 'shop' : 'home',
      segment: 'all',
      title: `${p.emoji || '🎁'} ${p.title}`,
      body: p.body || '',
    });
    it.querySelector('.ed').onclick = () => editPopup(p);
    it.querySelector('.on').onchange = async e => {
      try { await q(sb.from('popups').update({ active: e.target.checked }).eq('id', p.id)); } catch { e.target.checked = !e.target.checked; return; }
      toast(e.target.checked ? 'চালু হয়েছে' : 'বন্ধ হয়েছে'); loadPopups();
    };
    it.querySelector('.del').onclick = async () => { if (!await askA(`"${raw(p.title)}" পপআপ মুছে ফেলবে? এর বদলে বন্ধ করে রাখাও যায়।`)) return; await q(sb.from('popups').delete().eq('id', p.id)); toast('মুছে ফেলা হয়েছে'); loadPopups(); };
  });
}
$('#btn-new-popup').onclick = () => editPopup(null);
function editPopup(o) {
  const d = o || { title: '', body: '', emoji: '🎁', image_url: '', theme: 'gold', badge: '', cta: '', action: 'shop', product_id: '', show_mode: 'daily', starts_at: new Date().toISOString(), ends_at: null, active: true, sort: 0 };
  const opts = (m, v) => Object.entries(m).map(([k, t]) => `<option value="${k}" ${k === v ? 'selected' : ''}>${esc(t)}</option>`).join('');
  modal(`<h2>${o ? 'পপআপ বদলাও' : 'নতুন পপআপ'}</h2>
    <div class="pop-ed"><div class="fields">
      <div class="row2"><label>শিরোনাম<input id="pp-title" maxlength="60" value="${esc(d.title)}" placeholder="যেমন আজ দ্বিগুণ কয়েন!"></label><label>ছোট লেবেল (কোণে ফিতা)<input id="pp-badge" maxlength="16" value="${esc(d.badge)}" placeholder="যেমন সীমিত"></label></div>
      <label>লেখা<textarea id="pp-body" maxlength="300" rows="3" placeholder="যেমন ১০০০ কয়েনের প্যাকে আজ ৫০০ বোনাস">${esc(d.body)}</textarea></label>
      <div class="row2"><label>ইমোজি<input id="pp-emoji" maxlength="8" value="${esc(d.emoji)}"></label><label>ছবির লিংক (https, ইচ্ছা করলে)<input id="pp-img" maxlength="500" value="${esc(d.image_url)}" placeholder="https://…"></label></div>
      <label>রং<div class="themes" id="pp-themes">${Object.entries(POP_THEMES).map(([k, t]) => `<button type="button" class="sw t-${k}${k === d.theme ? ' on' : ''}" data-t="${k}" title="${t}" aria-label="${t}"></button>`).join('')}</div></label>
      <div class="row2"><label>বোতাম চাপলে<select id="pp-action">${opts(POP_ACTIONS, d.action)}</select></label><label>বোতামের লেখা (খালি = নিজে থেকে)<input id="pp-cta" maxlength="24" value="${esc(d.cta)}"></label></div>
      <label id="pp-pid-row">দোকানে কোন প্যাক জ্বলবে (প্রোডাক্ট আইডি, ইচ্ছা করলে)<input id="pp-pid" maxlength="100" value="${esc(d.product_id)}" placeholder="যেমন coins_1000"></label>
      <div class="row2"><label>কতবার দেখাবে<select id="pp-show">${opts(POP_SHOW, d.show_mode)}</select></label><label>ক্রম (ছোট সংখ্যা আগে)<input id="pp-sort" type="number" value="${d.sort}"></label></div>
      <div class="row2"><label>শুরু<input id="pp-start" type="datetime-local" value="${toLocalInput(d.starts_at)}"></label><label>শেষ (খালি = শেষ নেই)<input id="pp-end" type="datetime-local" value="${toLocalInput(d.ends_at)}"></label></div>
      ${trBox([['title', 'শিরোনাম', 60], ['body', 'লেখা', 300, true], ['badge', 'ছোট লেবেল', 16], ['cta', 'বোতামের লেখা', 24]], d.tr)}
      <label class="toggle"><input type="checkbox" id="pp-active" ${d.active ? 'checked' : ''}><i></i>চালু</label>
    </div><div class="pop-prev"><div id="pp-prev"></div><small>অ্যাপে ঠিক এভাবে দেখাবে</small></div></div>
    <div class="acts"><button id="pp-x">বাতিল</button><button class="primary" id="pp-save">সেভ করো</button></div>`, c => {
    $('#modal-card').classList.add('wide');
    let theme = POP_THEMES[d.theme] ? d.theme : 'gold';
    const v = id => c.querySelector(id).value.trim();
    const read = () => ({
      title: v('#pp-title'), body: v('#pp-body'), emoji: v('#pp-emoji') || '🎁', image_url: v('#pp-img'), theme, badge: v('#pp-badge'), cta: v('#pp-cta'),
      action: v('#pp-action'), product_id: v('#pp-action') === 'shop' ? v('#pp-pid') : '', show_mode: v('#pp-show'), sort: parseInt(v('#pp-sort'), 10) || 0,
      starts_at: fromLocalInput(v('#pp-start')) || new Date().toISOString(), ends_at: fromLocalInput(v('#pp-end')), active: c.querySelector('#pp-active').checked,
      tr: readTr(c.querySelector('.tr-box')),
    });
    trWire(c.querySelector('.tr-box'));
    const draw = () => {
      const r = read();
      c.querySelector('#pp-pid-row').classList.toggle('hidden', r.action !== 'shop');
      c.querySelector('#pp-prev').innerHTML = popCard(r);
      const im = c.querySelector('#pp-prev img'); if (im) im.onerror = () => { im.replaceWith(Object.assign(document.createElement('span'), { className: 'pr-emoji', textContent: r.emoji })); };
    };
    c.querySelectorAll('input, textarea, select').forEach(el => el.addEventListener('input', draw));
    c.querySelectorAll('#pp-themes button').forEach(b => b.onclick = () => { theme = b.dataset.t; c.querySelectorAll('#pp-themes button').forEach(x => x.classList.toggle('on', x === b)); draw(); });
    draw();
    c.querySelector('#pp-x').onclick = closeModal;
    c.querySelector('#pp-save').onclick = async () => {
      const row = read();
      if (!row.title) { toast('শিরোনাম লাগবে', true); return; }
      if (trMissing(row.tr).length) { toast('এই ভাষায় শিরোনামও লেখো: ' + trMissing(row.tr).join(', '), true); return; }
      if (row.image_url && !okImg(row.image_url)) { toast('ছবির লিংক https:// দিয়ে শুরু হতে হবে, ফাঁকা জায়গা ছাড়া', true); return; }
      if (row.product_id && !/^[a-z0-9][a-z0-9._]{0,99}$/.test(row.product_id)) { toast('প্রোডাক্ট আইডিতে ছোট হাতের ইংরেজি অক্ষর, সংখ্যা, _ আর . চলে', true); return; }
      if (row.ends_at && new Date(row.ends_at) <= new Date(row.starts_at)) { toast('শেষের সময় শুরুর পরে হতে হবে', true); return; }
      try { o ? await q(sb.from('popups').update(row).eq('id', o.id)) : await q(sb.from('popups').insert(row)); } catch { return; }
      toast('সেভ হয়েছে। খেলোয়াড়রা অ্যাপ আবার খুললে দেখবে'); closeModal(); loadPopups();
    };
  });
}

// ---------------------------------------------------------------- notifications & dual native push (v110)
const NT_TPLS = {
  tourney_new: { kind: 'tournament', route: 'tournaments', seg: 'all', title: '🏆 নতুন টুর্নামেন্ট শুরু!', body: 'এখনই জয়েন করো ও জিতে নাও দারুণ কয়েন প্রাইজ পুল!' },
  tourney_checkin: { kind: 'tournament', route: 'tournaments', seg: 'tourney_players', title: '⏰ টুর্নামেন্ট চেক-ইন চলছে!', body: 'তোমার ম্যাচ তৈরি! সময় শেষ হওয়ার আগে এখনই রুমে ঢোকো।' },
  offer_sale: { kind: 'offer', route: 'shop', seg: 'nobuy', title: '🏷️ স্পেশাল কয়েন অফার!', body: 'সীমিত সময়ের জন্য দারুণ বোনাস কয়েন চলছে। দোকানে দেখো!' },
  double_coin: { kind: 'event', route: 'online', seg: 'all', title: '⚡ ডাবল কয়েন ঘণ্টা শুরু!', body: 'এখন অনলাইনে খেললেই পাচ্ছ দ্বিগুণ কয়েন!' },
  daily_ch: { kind: 'challenge', route: 'challenges', seg: 'active_today', title: '🎯 আজকের ডেইলি চ্যালেঞ্জ বাকি!', body: 'মিশন পূরণ করে ফ্রি কয়েন ও XP ক্লেইম করো!' },
  comeback: { kind: 'admin', route: 'home', seg: 'inactive3', title: '🎲 লুডু আড্ডা তোমায় মিস করছে!', body: 'ফিরে এসে আজকের ডেইলি বোনাস নিয়ে বন্ধুদের সাথে খেলো।' },
};
function openPushPrefill({ kind = 'admin', title = '', body = '', route = 'home', segment = 'all', tournament_id = '', user_code = '', channel = 'both' } = {}) {
  show('notify');
  $('#nt-push').checked = true;
  $('#nt-channel').value = channel;
  $('#nt-kind').value = kind;
  $('#nt-route').value = route;
  $('#nt-to').value = user_code ? 'one' : 'all';
  if (user_code) $('#nt-code').value = user_code;
  $('#nt-seg').value = segment;
  $('#nt-title').value = title;
  $('#nt-body').value = body;
  $('#nt-code-row').classList.toggle('hidden', $('#nt-to').value !== 'one');
  $('#nt-tid-row').classList.toggle('hidden', segment !== 'tourney_one');
  if (tournament_id) setTimeout(() => { if ($('#nt-tid')) $('#nt-tid').value = tournament_id; }, 250);
  ntPrev();
  window.scrollTo({ top: 0, behavior: 'smooth' });
}
$('#nt-to').onchange = () => { $('#nt-code-row').classList.toggle('hidden', $('#nt-to').value !== 'one'); ntPrev(); };
$('#nt-seg').onchange = () => { $('#nt-tid-row').classList.toggle('hidden', $('#nt-seg').value !== 'tourney_one'); };
$$('#nt-tpls [data-tpl]').forEach(btn => btn.onclick = () => {
  const tp = NT_TPLS[btn.dataset.tpl];
  if (tp) openPushPrefill(tp);
});
// v49/v110: what the notification will look like, and the push choices
function ntPrev() {
  const on = $('#nt-push').checked;
  $('#nt-push-opts').classList.toggle('hidden', !on);
  $('#nt-seg-row').classList.toggle('hidden', $('#nt-to').value === 'one');
  $('#nt-tid-row').classList.toggle('hidden', $('#nt-to').value === 'one' || $('#nt-seg').value !== 'tourney_one');
  $('#nt-prev-t').textContent = $('#nt-title').value.trim() || 'শিরোনাম';
  $('#nt-prev-b').textContent = $('#nt-body').value.trim();
  const img = $('#nt-image').value.trim(), el = $('#nt-prev-img');
  el.hidden = !okImg(img); if (okImg(img) && el.getAttribute('src') !== img) el.src = img;
}
['#nt-push', '#nt-title', '#nt-body', '#nt-image'].forEach(s => $(s).addEventListener('input', ntPrev));
$('#nt-push').addEventListener('change', ntPrev);
$('#nt-tr').innerHTML = trBox([['title', 'শিরোনাম', 80], ['body', 'লেখা', 400, true]]);
trWire($('#nt-tr .tr-box'));
$('#notify-form').addEventListener('submit', async e => {
  e.preventDefault();
  let user = null, who = 'সবাইকে';
  if ($('#nt-to').value === 'one') {
    const code = $('#nt-code').value.trim().toUpperCase();
    const p = await q(sb.from('profiles').select('id,name').eq('code', code).maybeSingle());
    if (!p) { toast('এই কোডে কাউকে পাওয়া যায়নি', true); return; }
    user = p.id; who = raw(p.name) + '-কে';
  }
  const title = $('#nt-title').value.trim(), body = $('#nt-body').value.trim(), kind = $('#nt-kind').value;
  const segment = user ? 'one' : $('#nt-seg').value;
  const tid = segment === 'tourney_one' ? ($('#nt-tid').value || '') : '';
  const channel = $('#nt-channel').value || 'both';
  if (!title) return;
  if (segment === 'tourney_one' && !tid) { toast('একটি টুর্নামেন্ট সিলেক্ট করো', true); return; }
  const tr = readTr($('#nt-tr'));
  if (trMissing(tr).length) { toast('এই ভাষায় শিরোনামও লেখো: ' + trMissing(tr).join(', '), true); return; }
  if (!await askA(`${who} এই পুশ/খবর পাঠাবে?\n\n${raw(title)}\n${raw(body)}`)) return;
  let nid = null;
  try { nid = await rpc('admin_notify', { p_user: user, p_title: title, p_body: body, p_kind: kind, p_tr: tr }); } catch { return; }
  let note = 'অ্যাপের ভেতরে খবর পাঠানো হয়েছে।';
  if ($('#nt-push').checked) {
    const image = $('#nt-image').value.trim();
    const { data, error } = await sb.functions.invoke('send-push', {
      body: { user_id: user, title, body, kind, segment, channel, tournament_id: tid || undefined, route: $('#nt-route').value, image: okImg(image) ? image : '', tr },
    });
    if (!error && nid && data) {
      rpc('admin_notify_push', {
        p_id: nid, p_sent: data.sent || 0, p_failed: data.failed || 0, p_segment: segment,
        p_web_sent: data.web_sent || 0, p_web_failed: data.web_failed || 0, p_channel: channel,
      }).catch(() => {});
    }
    if (error) {
      note += ' পুশ যায়নি: send-push ফাংশন ডিপ্লয় ও সিক্রেট চেক করো।';
    } else {
      const parts = [];
      if (channel === 'both' || channel === 'android') {
        parts.push(data && data.android_error ? `Android ত্রুটি: ${data.android_error}` : `Android: ${num((data && data.sent) || 0)} গেছে${data && data.failed ? ` (${num(data.failed)} যায়নি)` : ''}`);
      }
      if (channel === 'both' || channel === 'web') {
        parts.push(data && data.web_error ? `Browser ত্রুটি: ${data.web_error}` : `Browser: ${num((data && data.web_sent) || 0)} গেছে${data && data.web_failed ? ` (${num(data.web_failed)} যায়নি)` : ''}`);
      }
      note += ' ' + parts.join(' · ') + '।';
    }
  }
  $('#nt-msg').textContent = note;
  toast('পাঠানো হয়েছে');
  $('#nt-title').value = ''; $('#nt-body').value = ''; $('#nt-image').value = ''; $$('#nt-tr [data-tr-l]').forEach(i => { i.value = ''; }); trCount($('#nt-tr .tr-box')); ntPrev();
  loadNotify();
});
async function loadNotify() {
  loadSent();
  try {
    const st = await rpc('admin_push_stats');
    kpis($('#nt-kpis'), [
      [st.android_tokens, 'Android ডিভাইস (FCM)', 'notify', '#22c87a', '#0ea5a0'],
      [st.web_subs, 'Browser সাবস্ক্রাইবার', 'pulse', '#38bdf8', '#2563eb'],
      [(st.offers_on_android || 0) + (st.offers_on_web || 0), 'অফার চালু (মোট)', 'offers', '#ffb020', '#ff6a3d'],
      [st.tourney_players, 'টুর্নামেন্ট প্লেয়ার', 'tournaments', '#a855f7', '#6d28d9'],
    ]);
    const sel = $('#nt-tid');
    const prevVal = sel.value;
    const ots = st.open_tournaments || [];
    sel.innerHTML = ots.length
      ? ots.map(t => `<option value="${esc(t.id)}">${esc(t.title)} (${t.status === 'live' ? 'লাইভ' : 'খোলা'} · ${num(t.joined)} জন)</option>`).join('')
      : '<option value="">কোনো চালু টুর্নামেন্ট নেই</option>';
    if (prevVal && ots.some(t => t.id === prevVal)) sel.value = prevVal;
    if (!st.vapid_ready) {
      $('#nt-msg').textContent = 'টিপস: Browser Web Push চালু করতে Supabase Secret (VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY) ও Settings-এ web_push_vapid_public বসাও।';
    }
  } catch {}
}
// ---------------------------------------------------------------- v55: history of gifts and of news sent
let histView = 'gifts', giftOff = 0, histT = 0;
const KIND_BN = { dice: 'ছক্কার সাজ', token: 'ঘুটি', frame: 'ফ্রেম', pack: 'প্যাক', throws: 'ছোড়ার প্যাক' };
const pRef = (n, code, av) => `<span class="hp">${esc(av || '🙂')} <b${n ? ' data-no-tr' : ''}>${esc(n || 'মুছে ফেলা একাউন্ট')}</b>${code ? ` <small class="code">${esc(code)}</small>` : ''}</span>`;
async function loadGifts(more = false) {
  if (!more) giftOff = 0;
  const r = await rpc('admin_gift_history', { p_q: $('#hist-q').value.trim(), p_limit: 50, p_offset: giftOff });
  if (!more) kpis($('#hist-kpis'), [
    [r.today, 'আজকের উপহার', 'buys', '#f472b6', '#8b5cf6'],
    [r.week, 'এই সপ্তাহের উপহার', 'buys', '#22d3ee', '#4f8cff'],
    [r.coins_week, 'এই সপ্তাহে উপহারে খরচ হওয়া কয়েন', 'coin', '#ffb020', '#ff6a3d'],
    [r.total, 'সব মিলিয়ে উপহার', 'history', '#22c87a', '#0ea5a0'],
  ]);
  const rows = (r.list || []).map(g => `<div class="item gift-row"><span class="em">🎁</span><span class="tx">
      <b>${pRef(g.from_name, g.from_code, g.from_avatar)} <span class="arrow">→</span> ${pRef(g.to_name, g.to_code, g.to_avatar)}</b>
      <small>${esc(g.item_name || g.item)} · ${esc(KIND_BN[g.kind] || g.kind || '')} · ${num(g.price || 0)} কয়েন · ${when(g.created_at)}</small></span></div>`).join('');
  if (more) $('#gift-list').insertAdjacentHTML('beforeend', rows);
  else $('#gift-list').innerHTML = rows || `<p class="hint">${$('#hist-q').value.trim() ? 'এই খোঁজে কোনো উপহার নেই।' : 'এখনো কেউ কাউকে উপহার দেয়নি।'}</p>`;
  giftOff += (r.list || []).length;
  $('#gift-more').classList.toggle('hidden', (r.list || []).length < 50);
  $('#gift-top').innerHTML = (r.top_givers || []).length ? r.top_givers.map((x, i) => `<div class="item"><span class="em">${i + 1}</span><span class="tx"><b>${pRef(x.name, x.code, x.avatar)}</b><small>${num(x.gifts)}টা উপহার · ${num(x.coins || 0)} কয়েন</small></span></div>`).join('') : '<p class="hint">এই সপ্তাহে কোনো উপহার নেই।</p>';
}
async function loadSentHistory() {
  const list = await rpc('admin_sent_history', { p_limit: 120 });
  const qq = $('#hist-q').value.trim().toLowerCase();
  const KN = { admin: 'সাধারণ খবর', event: 'ইভেন্ট', offer: 'অফার', tournament: 'টুর্নামেন্ট', challenge: 'ডেইলি চ্যালেঞ্জ' };
  const K_IC = { offer: '🏷️', event: '🎉', tournament: '🏆', challenge: '🎯', admin: '📣' };
  const rows = (list || []).filter(n => !qq || [n.title, n.body, n.to_name, n.to_code].some(x => String(x || '').toLowerCase().includes(qq)));
  $('#hist-sent-list').innerHTML = rows.length ? rows.map(n => `<div class="item"><span class="em">${K_IC[n.kind] || '📣'}</span><span class="tx">
      <b><bdi data-no-tr>${esc(n.title)}</bdi></b><small><bdi data-no-tr>${esc(n.body || '')}</bdi></small>
      <small>${esc(KN[n.kind] || n.kind)}${n.tr && Object.keys(n.tr).length ? ` · <span data-no-tr>🌐 ${Object.keys(n.tr).map(x => x.toUpperCase()).join(' ')}</span>` : ''} · ${n.user_id ? 'একজনকে: ' + esc(n.to_name || '') + (n.to_code ? ' (' + esc(n.to_code) + ')' : '') : 'সবাইকে'} · ${when(n.created_at)}</small>
      ${n.push ? `<small class="push-st">📲 Android: ${num(n.push.sent || 0)} গেছে${n.push.failed ? ` (${num(n.push.failed)} ব্যর্থ)` : ''}${(n.push.web_sent || n.push.web_failed) ? ` · 🌐 Browser: ${num(n.push.web_sent || 0)} গেছে${n.push.web_failed ? ` (${num(n.push.web_failed)} ব্যর্থ)` : ''}` : ''}</small>` : '<small class="hint">শুধু অ্যাপের ভেতরে খবর, পুশ না</small>'}</span></div>`).join('')
    : `<p class="hint">${qq ? 'এই খোঁজে কিছু নেই।' : 'এখনো কোনো খবর পাঠানো হয়নি।'}</p>`;
}
function loadHistory() {
  $$('#hist-seg button').forEach(b => b.classList.toggle('on', b.dataset.v === histView));
  $('#hist-gifts').classList.toggle('hidden', histView !== 'gifts');
  $('#hist-sent').classList.toggle('hidden', histView !== 'sent');
  return histView === 'gifts' ? loadGifts() : loadSentHistory();
}
$$('#hist-seg button').forEach(b => b.onclick = () => { histView = b.dataset.v; loadHistory(); });
$('#hist-q').addEventListener('input', () => { clearTimeout(histT); histT = setTimeout(loadHistory, 300); });
$('#gift-more').onclick = () => loadGifts(true);
LOAD.history = loadHistory;

async function loadSent() {
  const all = await q(sb.from('notifications').select('*').neq('kind', 'invite').order('id', { ascending: false }).limit(60));
  const list = all.filter(n => ['admin', 'event', 'offer', 'tournament', 'challenge'].includes(n.kind)).slice(0, 30);
  $('#sent-list').innerHTML = list.length ? list.map(n => `<div class="item" data-id="${n.id}"><span class="tx"><b><bdi data-no-tr>${esc(n.title)}</bdi></b><small><bdi data-no-tr>${esc(n.body)}</bdi></small><small>${n.user_id ? 'একজনকে' : 'সবাইকে'} · ${when(n.created_at)}</small></span><span class="acts"><button class="small danger">মুছে ফেলো</button></span></div>`).join('') : '<p class="hint">এখনো কিছু পাঠানো হয়নি।</p>';
  $$('#sent-list .item').forEach(it => it.querySelector('button').onclick = async () => { await q(sb.from('notifications').delete().eq('id', it.dataset.id)); loadSent(); });
}

$('#btn-double-hour') && ($('#btn-double-hour').onclick = async () => {
  if (!await askA('এখন থেকে ১ ঘণ্টা সবার খেলার কয়েন ডাবল হবে। চালু করবে?')) return;
  const now = new Date();
  await q(sb.from('events').insert({ title: 'ডাবল কয়েন ঘণ্টা', body: 'এই এক ঘণ্টা খেলায় কয়েন ডাবল!', emoji: '⚡', starts_at: now.toISOString(), ends_at: new Date(now.getTime() + 3600e3).toISOString(), coin_multiplier: 2, daily_bonus_extra: 0, active: true }));
  toast('ডাবল কয়েন ঘণ্টা চালু হলো'); loadEvents();
});
LOAD.events = loadEvents; LOAD.offers = () => Promise.all([loadOffers(), loadPopups()]); LOAD.notify = loadNotify;

// ---------------------------------------------------------------- settings
const CFG_GROUPS = [
  { t: 'খেলার ধরন: চালু বা বন্ধ', sec: 'game', ic: 'play', keys: ['ai_mode_enabled', 'local_mode_enabled', 'ai_players_enabled', 'voice_enabled', 'throws_enabled'] },
  { t: 'লগইন', sec: 'login', ic: 'players', keys: ['google_client_id', 'google_auto_login', 'phone_login_enabled', 'old_email_login_enabled'] },
  { t: 'অনলাইন খেলার চ্যাট', sec: 'community', ic: 'reports', keys: ['chat_enabled', 'chat_free_text', 'chat_auto_off'] },
  { t: 'খেলা দেখা (দর্শক)', sec: 'community', ic: 'reports', keys: ['watch_enabled', 'watch_chat_enabled'] },
  { t: 'খেলোয়াড়ের নিজের ছবি', sec: 'community', ic: 'players', keys: ['photos_enabled', 'photo_auto_hide'] },
  { t: 'সাজঘর আর বন্ধুকে উপহার', sec: 'coins', ic: 'buys', keys: ['cosmetics_enabled', 'gifts_enabled', 'gift_daily_max'] },
  { t: 'খেলার মোড আর ছক্কা (টেবিলের সবার জন্য এক, নতুন খেলা থেকে)', sec: 'game', ic: 'play', keys: ['quick_mode_enabled', 'six_pct_classic', 'six_pct_quick', 'ai_level_all'] },
  { t: 'পুরস্কার: জয়ের ধারা, দিনের চ্যালেঞ্জ, লেভেল', sec: 'coins', ic: 'coin', keys: ['streak_min', 'streak_bonus', 'challenge_wins', 'challenge_coins', 'level_reward'] },
  { t: 'কয়েন আর কয়েনের টেবিল', sec: 'coins', ic: 'coin', keys: ['coins_online_only', 'stakes_enabled', 'stake_fee_pct', 'stake_min', 'stake_max'] },
  { t: 'বিজ্ঞাপন: কোনটা চালু, কত ঘন ঘন', sec: 'ads', ic: 'buys', to: '#adm-switches', keys: ['ads_enabled', 'ads_testing', 'ad_banner_on', 'ad_game_banner_on', 'ad_win_mrec_on', 'ad_interstitial_on', 'interstitial_every', 'interstitial_gap_sec', 'ad_rewarded_on', 'ad_coins', 'ads_per_day', 'ad_gap_sec'] },
  { t: 'দোকান আর বিজ্ঞাপন', sec: 'coins', ic: 'buys', test: k => /shop|ad_|ads_|purchase|offer|popup|bkash|onlinepay/.test(k) },
  { t: 'অ্যাপ আপডেট (নতুন APK এলে অ্যাপে খবর)', sec: 'app', ic: 'config', keys: ['app_update_on', 'app_update_store'] },
  { t: 'সময়', sec: 'game', ic: 'pulse', test: k => /seconds|_ms$|timeout|time/.test(k) },
  { t: 'বাকি সব', sec: 'app', ic: 'config', test: () => true },
];
LOAD.config = () => Promise.all([loadConfig(), loadTurn(), loadSms(), loadLogins(), loadCosmetics(), loadAdUnits()]);
// v35: Cloudflare TURN keys, kept on the server; the panel only sees whether they are set
function showTurn(st) {
  const line = (x, el) => { $(el).textContent = x && x.set ? `বসানো আছে: ${x.masked} · ${when(x.updated_at)}` : 'এখনো বসানো হয়নি'; };
  line(st && st.cf_turn_key_id, '#turn-id-st');
  line(st && st.cf_turn_key_api_token, '#turn-token-st');
}
async function loadTurn() { try { showTurn(await rpc('admin_secret_status')); } catch (e) { $('#turn-msg').textContent = 'চাবির অবস্থা আনা গেল না: ' + (e.message || e); } }
$('#turn-save').onclick = async () => {
  const id = $('#turn-id').value.trim(), tok = $('#turn-token').value.trim();
  if (!id && !tok) { $('#turn-msg').textContent = 'আগে অন্তত একটা ঘর পূরণ করো।'; return; }
  try {
    let st = null;
    if (id) st = await rpc('admin_set_secret', { p_key: 'cf_turn_key_id', p_value: id });
    if (tok) st = await rpc('admin_set_secret', { p_key: 'cf_turn_key_api_token', p_value: tok });
    $('#turn-id').value = ''; $('#turn-token').value = '';
    showTurn(st); $('#turn-msg').textContent = 'সেভ হয়েছে। এখন "পরীক্ষা করো" চাপো।'; toast('TURN চাবি সেভ হয়েছে');
  } catch (e) { $('#turn-msg').textContent = 'সেভ হলো না: ' + (e.message || e); }
};
$('#turn-clear').onclick = async () => {
  if (!await askA('দুটো TURN চাবিই মুছে ফেলবে? তখন ভয়েস শুধু সরাসরি জোড়ায় চলবে।')) return;
  try {
    await rpc('admin_set_secret', { p_key: 'cf_turn_key_id', p_value: '' });
    showTurn(await rpc('admin_set_secret', { p_key: 'cf_turn_key_api_token', p_value: '' }));
    $('#turn-msg').textContent = 'মুছে ফেলা হয়েছে।';
  } catch (e) { $('#turn-msg').textContent = 'হলো না: ' + (e.message || e); }
};
$('#turn-test').onclick = async () => {
  $('#turn-msg').textContent = 'Cloudflare-এ জিজ্ঞেস করছি…';
  try {
    const { data, error } = await sb.functions.invoke('turn', { body: {} });
    const r = data || {};
    if (r.ok && Array.isArray(r.iceServers)) { $('#turn-msg').textContent = `কাজ করছে: Cloudflare ${r.iceServers.length}টা সার্ভারের ঠিকানা দিয়েছে।`; return; }
    let why = r.reason || (error && error.message) || '';
    if (error && error.context && typeof error.context.json === 'function') { try { why = (await error.context.json()).reason || why; } catch {} }
    $('#turn-msg').textContent = /not set up/.test(why) ? 'চাবি এখনো বসানো হয়নি।'
      : /cloudflare 40[13]/.test(why) ? 'Cloudflare চাবিটা মানেনি: Turn Token ID আর API Token আবার কপি করে বসাও।'
      : /Failed to send|not found|404/i.test(why) ? 'সার্ভারে "turn" ফাংশনটা এখনো চালু হয়নি (supabase functions deploy turn)।'
      : 'কাজ করেনি: ' + why;
  } catch (e) { $('#turn-msg').textContent = 'কাজ করেনি: ' + (e.message || e); }
};

// v39: how players sign in (the app offers only Google and phone number now)
async function loadLogins() {
  const el = $('#login-counts');
  try {
    const r = await rpc('admin_login_counts');
    el.innerHTML = r.known
      ? [[r.google, 'Google'], [r.phone, 'ফোন নম্বর'], [r.guests, 'অতিথি (এখনো লগইন করেনি)'], [r.email_only, 'শুধু আগের ইমেইল']].map(([n, l]) => `<span><b>${num(n)}</b>${l}</span>`).join('')
        + (r.email_only ? `<p class="hint">${num(r.email_only)} জনের শুধু আগের ইমেইল একাউন্ট আছে। এরা এই ফোনে লগইন থাকলে খেলতে পারে; লগআউট হলে ঢুকতে "আগের ইমেইল একাউন্টে ঢোকার লিংক" চালু রাখো, আর ঢোকার পর Google বা ফোন যোগ করতে বলো।</p>` : '<p class="hint">কারো শুধু ইমেইল একাউন্ট নেই, তাই ইমেইলের লিংক বন্ধ রাখা যায়।</p>')
      : `<span><b>${num(r.total)}</b>মোট একাউন্ট</span>`;
  } catch (e) { el.textContent = 'হিসাব আনা গেল না: ' + (e.message || e); }
  loadEmptyGuests();
}
// v94: empty old guests: see how many, then delete exactly those after a second yes
async function loadEmptyGuests() {
  const n = $('#gc-n'), btn = $('#gc-del');
  if (!n || !btn) return;
  btn.disabled = true;
  try {
    const r = await rpc('admin_empty_guests');
    const c = (r && r.count) | 0;
    n.textContent = num(c) + ' জন';
    btn.disabled = !c;
    btn.onclick = async () => {
      if (!await askA(`${num(c)} জন খালি পুরোনো অতিথি একাউন্ট মুছে ফেলবে? এরা কখনো খেলেনি, কিছু কেনেনি, লগইনও করেনি। মুছলে আর ফেরত আনা যাবে না।`)) return;
      btn.disabled = true;
      try {
        const d = await rpc('admin_delete_empty_guests', { p_expect: c });
        if (d && d.ok) toast(`${num(d.deleted)} জন খালি অতিথি মুছে ফেলা হয়েছে`);
        else toast('সংখ্যাটা এর মধ্যে বদলে গেছে, নতুন সংখ্যা দেখে আবার চাপো', true);
      } catch (e) { toast('মোছা গেল না: ' + (e.message || e), true); }
      loadEmptyGuests();
    };
  } catch (e) { n.textContent = /admin_empty_guests|function/i.test(String(e.message)) ? 'schema.sql আবার চালাও' : '—'; }
}

// v42: the dress-up room: each item's price, name, on or off, and how many were bought or given
const CZ_KIND = { dice: '🎲 ছক্কা', token: '♟️ ঘুটি', board: '🎨 বোর্ড', frame: '🖼️ ফ্রেম', throws: '🎉 প্যাক' };
async function loadCosmetics() {
  const box = $('#cz-admin');
  try {
    const r = await rpc('admin_cosmetics');
    $('#cz-admin-sum').innerHTML = `<span><b>${num(r.today_gifts)}</b>আজকের উপহার</span><span><b>${num(r.coins_spent)}</b>মোট খরচ হওয়া কয়েন</span>`;
    box.innerHTML = r.items.map(x => `<div class="cz-row" data-id="${esc(x.id)}"><span class="cz-k">${CZ_KIND[x.kind] || x.kind}</span>
      <input type="text" class="cz-name" maxlength="40" value="${esc(x.name)}" aria-label="নাম" style="min-width:110px;max-width:155px">
      <small>কেনা ${num(x.bought)} · উপহার ${num(x.gifted)}</small>
      <input type="number" min="0" max="100000" value="${x.price}" aria-label="দাম">
      <label class="cz-on"><input type="checkbox" ${x.active ? 'checked' : ''}> চালু</label><button>সেভ</button></div>`).join('');
    box.querySelectorAll('.cz-row').forEach(row => row.querySelector('button').onclick = async () => {
      const price = +row.querySelector('input[type=number]').value;
      const active = row.querySelector('input[type=checkbox]').checked;
      const name = row.querySelector('.cz-name').value.trim();
      try {
        const res = await rpc('admin_set_cosmetic', { p_id: row.dataset.id, p_price: price, p_active: active, p_name: name || null });
        toast(res.ok ? 'সেভ হয়েছে' : res.reason === 'bad_price' ? 'দাম ০ থেকে ১,০০,০০০ কয়েনের মধ্যে রাখো' : 'হলো না', !res.ok);
      } catch (e) { toast(e.message || String(e), true); }
    });
  } catch (e) { box.textContent = 'তালিকা আনা গেল না: ' + (e.message || e); }
}

// v45: AdMob ad unit ids and the content rating, live from here; the app id is built into the app
const AD_UNITS = [['ad_unit_banner', 'ব্যানার'], ['ad_unit_interstitial', 'পুরো পর্দার'], ['ad_unit_rewarded', 'পুরস্কারের']];
const TEST_APP = 'ca-app-pub-3940256099942544~3347511713';
const DEMO_PUB = 'ca-app-pub-3940256099942544/';   // v46: Google's demo ad units, test ads only
async function loadAdUnits() {
  const list = (await q(sb.from('app_config').select('key,value'))).filter(r => r.key === 'ad_max_rating' || r.key === 'ads_testing' || r.key.indexOf('ad_unit_') === 0);
  const val = k => { const r = list.find(x => x.key === k); return r ? r.value : null; };
  for (const [k] of AD_UNITS) $('#' + k).value = val(k) || '';
  $('#adm-demo').classList.toggle('hidden', !AD_UNITS.some(([k]) => String(val(k) || '').indexOf(DEMO_PUB) === 0));
  $('#ad_max_rating').value = val('ad_max_rating') || 'T';
  showAdMode(val('ads_testing') !== false);
  try {
    const b = await rpc('admin_app_builds');
    $('#adm-builds').innerHTML = b.length ? b.map(x => `<span><b>${esc(x.version || '?')} (${num(x.build)})</b>${x.debug ? ' · debug' : ''} · ${x.admob_app === TEST_APP ? '<em class="warn">Google-এর পরীক্ষার App ID</em>' : x.admob_app ? esc(x.admob_app) : '<em class="warn">App ID নেই</em>'} · ${num(x.phones)} বার খোলা · ${when(x.last_seen)}</span>`).join('')
      : '<span>এখনো কোনো ফোনের Android অ্যাপ সার্ভারে নিজের খবর পাঠায়নি (নতুন বিল্ড লাগবে)।</span>';
  } catch (e) { $('#adm-builds').textContent = 'আনা গেল না: ' + (e.message || e); }
}
function showAdMode(testing) {
  const el = $('#adm-test-st');
  el.className = 'adm-pill ' + (testing ? 'test' : 'live');
  el.textContent = testing ? '● পরীক্ষার বিজ্ঞাপন চলছে' : '● আসল বিজ্ঞাপন চলছে';
  el.title = testing ? 'নিচে "পরীক্ষার বিজ্ঞাপন দেখাও" বন্ধ করে সেভ করলে আসল বিজ্ঞাপন যাবে' : '';
}
$('#adm-save').onclick = async () => {
  const rx = /^ca-app-pub-\d{16}\/\d{10}$/;
  const sw = cfgVals('#adm-switches [data-k]');
  if (sw.some(r => typeof r.value === 'number' && (!isFinite(r.value) || r.value < 0))) { toast('সংখ্যাগুলো ঠিক আছে কিনা দেখো', true); return; }
  for (const [k, nm] of AD_UNITS) { const v = $('#' + k).value.trim(); if (v && !rx.test(v)) { toast(nm + ' আইডি ঠিক নেই: ca-app-pub-xxxxxxxxxxxxxxxx/xxxxxxxxxx', true); return; } }
  try {
    for (const [k] of AD_UNITS) await q(sb.from('app_config').update({ value: $('#' + k).value.trim() }).eq('key', k));
    await q(sb.from('app_config').update({ value: $('#ad_max_rating').value }).eq('key', 'ad_max_rating'));
    for (const r of sw) await q(sb.from('app_config').update({ value: r.value }).eq('key', r.key));
    const t = sw.find(r => r.key === 'ads_testing'); if (t) showAdMode(t.value);
    toast('বিজ্ঞাপনের সেটিং সেভ হয়েছে। অ্যাপ খোলা থাকলে এক মিনিটের মধ্যে নতুনটা নেবে');
    $('#adm-demo').classList.toggle('hidden', !AD_UNITS.some(([k]) => $('#' + k).value.trim().indexOf(DEMO_PUB) === 0));
  } catch (e) { toast(e.message || String(e), true); }
};

// v38: your own SMS gateway for phone login codes (set up for BulkSMS Dhaka by default)
const SMS_FIELDS = { sms_api_url: '#sms-url', sms_method: '#sms-method', sms_key_in: '#sms-keyin', sms_number_format: '#sms-fmt',
  sms_param_to: '#sms-p-to', sms_param_msg: '#sms-p-msg', sms_param_sender: '#sms-p-sender', sms_param_key: '#sms-p-key',
  sms_extra: '#sms-extra', sms_sender_id: '#sms-sender', sms_template: '#sms-tpl' };
function showSms(st) {
  if (!st) return;
  for (const [k, el] of Object.entries(SMS_FIELDS)) $(el).value = st[k] == null ? '' : st[k];
  const k = st.sms_api_key || {}, h = st.sms_hook_secret || {};
  $('#sms-key-st').textContent = k.set ? `বসানো আছে: ${k.masked} · ${when(k.updated_at)}` : 'এখনো বসানো হয়নি';
  $('#sms-hook-st').textContent = h.set ? `বসানো আছে · ${when(h.updated_at)}` : 'এখনো বসানো হয়নি (Supabase-এর Hooks পাতা থেকে আসে)';
  smsTplHint();
}
function smsTplHint() {
  const t = $('#sms-tpl').value.replace(/\{code\}/g, '123456'), bn = /[^\x00-\x7f]/.test(t);
  const per = bn ? 70 : 160, parts = Math.max(1, Math.ceil(t.length / per));
  $('#sms-tpl-st').textContent = `দেখতে এমন: "${t}" · ${num(t.length)} অক্ষর, ${bn ? 'বাংলা' : 'ইংরেজি'}, ${num(parts)}টা SMS-এর দাম`;
}
$('#sms-tpl').addEventListener('input', smsTplHint);
async function loadSms() { try { showSms(await rpc('admin_sms_settings')); } catch (e) { $('#sms-msg').textContent = 'SMS সেটিং আনা গেল না: ' + (e.message || e); } }
const SMS_ERR = [
  [/the message must contain \{code\}/, 'মেসেজে {code} লেখাটা রাখতে হবে, সেখানে কোড বসে।'],
  [/must start with https/, 'গেটওয়ের ঠিকানা https:// দিয়ে শুরু হতে হবে।'],
  [/hook secret looks like/, 'Hook secret দেখতে v1,whsec_... এর মতো হয়। Supabase থেকে পুরোটা কপি করো।'],
  [/does not look like a key/, 'API key-তে ফাঁকা জায়গা থাকতে পারে না। আবার কপি করে বসাও।'],
  [/bad parameter name/, 'ঘরের নামে শুধু ইংরেজি অক্ষর, সংখ্যা আর _ থাকতে পারে।'],
];
$('#sms-save').onclick = async () => {
  const p = {};
  for (const [k, el] of Object.entries(SMS_FIELDS)) p[k] = $(el).value.trim();
  const key = $('#sms-key').value.trim(), hook = $('#sms-hook').value.trim();
  if (key) p.sms_api_key = key;
  if (hook) p.sms_hook_secret = hook;
  try {
    showSms(await rpc('admin_set_sms', { p }));
    $('#sms-key').value = ''; $('#sms-hook').value = '';
    $('#sms-msg').textContent = 'সেভ হয়েছে। এখন নিজের নম্বরে একটা পরীক্ষার SMS পাঠিয়ে দেখো।'; toast('SMS সেটিং সেভ হয়েছে');
  } catch (e) {
    const m = String(e.message || e), hit = SMS_ERR.find(([re]) => re.test(m));
    $('#sms-msg').textContent = 'সেভ হলো না: ' + (hit ? hit[1] : m);
  }
};
$('#sms-clear').onclick = async () => {
  if (!await askA('API key আর Hook secret মুছে ফেলবে? তখন ফোনে কোড যাবে না।')) return;
  try { showSms(await rpc('admin_set_sms', { p: {}, p_clear: true })); $('#sms-msg').textContent = 'চাবি মুছে ফেলা হয়েছে।'; }
  catch (e) { $('#sms-msg').textContent = 'হলো না: ' + (e.message || e); }
};
const SMS_CODE = {
  NO_KEY: 'API key এখনো বসানো হয়নি।', NO_URL: 'গেটওয়ের ঠিকানা বসানো নেই।', NUMBER: 'নম্বরটা ঠিক দাও, যেমন 01712345678।',
  MISSING_API_KEY: 'গেটওয়ে API key পায়নি: "API key কোথায় যায়" ঘরটা দেখো।', INVALID_API_KEY: 'গেটওয়ে API key মানেনি: Developer পাতা থেকে আবার কপি করে বসাও।',
  INSUFFICIENT_BALANCE: 'গেটওয়ের অ্যাকাউন্টে ব্যালেন্স নেই, রিচার্জ করতে হবে।', SENDER_NOT_APPROVED: 'এই Sender ID অনুমোদিত নয়: গেটওয়ের অ্যাকাউন্টে যেটা অনুমোদিত, সেটা বসাও।',
  INVALID_NUMBER: 'গেটওয়ে নম্বরটা মানেনি: "নম্বরের ধরন" দেখো।', FLOOD_LIMIT: 'একই নম্বরে ১০ মিনিটে ৩টার বেশি SMS যায় না। একটু পরে আবার চেষ্টা করো।',
  RATE_LIMITED: 'গেটওয়ে বলছে খুব দ্রুত পাঠানো হচ্ছে, একটু পরে চেষ্টা করো।', SPAM_DETECTED: 'গেটওয়ে মেসেজটাকে স্প্যাম ভেবেছে: মেসেজের লেখা বদলাও।',
  CONTENT_BLOCKED: 'গেটওয়ে মেসেজের লেখা আটকে দিয়েছে: লেখা বদলাও।', UNREACHABLE: 'গেটওয়ের ঠিকানায় পৌঁছানো গেল না: ঠিকানা দেখো।',
};
$('#sms-test').onclick = async () => {
  const no = $('#sms-test-no').value.trim();
  if (!no) { $('#sms-msg').textContent = 'আগে নিজের একটা নম্বর লেখো।'; return; }
  $('#sms-msg').textContent = 'পাঠাচ্ছি…';
  try {
    const { data, error } = await sb.functions.invoke('send-sms', { body: { test: no } });
    let r = data || {};
    if (error && error.context && typeof error.context.json === 'function') { try { r = await error.context.json(); } catch {} }
    if (r.ok) { $('#sms-msg').textContent = `গেটওয়ে নিয়েছে (${r.detail || 'ঠিক আছে'})। ফোনে "123456" কোডসহ একটা SMS আসার কথা।`; return; }
    const why = r.code || r.reason || (error && error.message) || '';
    $('#sms-msg').textContent = SMS_CODE[why] || (/Failed to send|not found|404/i.test(why) ? 'সার্ভারে "send-sms" ফাংশনটা এখনো চালু হয়নি।'
      : 'পাঠানো যায়নি: ' + why + (r.detail ? ' · ' + r.detail : ''));
  } catch (e) { $('#sms-msg').textContent = 'পাঠানো যায়নি: ' + (e.message || e); }
};

async function loadConfig() {
  const list = await q(sb.from('app_config').select('*').order('key', { ascending: true }));
  stamp();
  const TEXT_KEYS = ['google_client_id'];   // v53: text settings shown in their group
  const rows = list.filter(c => (typeof c.value !== 'object' || c.value === null) && (typeof c.value !== 'string' || TEXT_KEYS.includes(c.key)));   // v45: other text settings (ad unit ids) have their own card
  const used = new Set();
  const groups = CFG_GROUPS.map(g => {
    const items = g.keys ? g.keys.map(k => rows.find(r => r.key === k)).filter(Boolean) : rows.filter(r => !used.has(r.key) && g.test(r.key));
    items.forEach(r => used.add(r.key));
    return { ...g, items };
  }).filter(g => g.items.length);
  const row = c => {
    const v = c.value;
    const input = typeof v === 'boolean'
      ? `<label class="toggle"><input type="checkbox" data-k="${esc(c.key)}" data-t="b" ${v ? 'checked' : ''}><i></i></label>`
      : typeof v === 'string'
      ? `<input class="cfg-text" data-k="${esc(c.key)}" data-t="s" type="text" spellcheck="false" autocomplete="off" placeholder="123456789012-abc….apps.googleusercontent.com" value="${esc(v)}">`
      : `<input data-k="${esc(c.key)}" data-t="n" type="number" step="any" min="0" value="${esc(v)}">`;
    return `<div class="cfg-row"><span class="lb">${esc(c.note || c.key)}<small>${esc(c.key)}</small></span>${input}</div>`;
  };
  // v46: the ad switches and how often live in the ad card, next to the ids
  for (const g of groups.filter(g => g.to)) { const el = $(g.to); if (el) el.innerHTML = g.items.map(row).join(''); }
  $('#config-rows').innerHTML = groups.filter(g => !g.to || !$(g.to)).map((g, gi) => `<div class="cfg-group" data-sec="${g.sec || 'app'}" style="--i:${gi}"><div class="cfg-h">${icon(g.ic)}${esc(g.t)}</div>${g.items.map(row).join('')}</div>`).join('');
  cfgSaved = new Map(cfgInputs().map(el => [el.dataset.k, cfgVal(el)]));
  const sp = $('#sms-phone-on');
  if (sp) { const pe = $('#config-rows [data-k="phone_login_enabled"]'); sp.checked = pe ? !!pe.checked : !!cfgSaved.get('phone_login_enabled'); }
  cfgDirty(); cfgShow();
}
// v55: settings in sections, a search across all of them, and a count of unsaved changes
let cfgSec = 'game', cfgSaved = new Map();
const cfgInputs = () => $$('#config-rows [data-k], #adm-switches [data-k]');
const cfgVal = el => el.dataset.t === 'b' ? el.checked : el.value.trim();
function cfgDirty() {
  const n = cfgInputs().filter(el => cfgSaved.has(el.dataset.k) && String(cfgSaved.get(el.dataset.k)) !== String(cfgVal(el)));
  cfgInputs().forEach(el => el.closest('.cfg-row') && el.closest('.cfg-row').classList.toggle('dirty', n.includes(el)));
  $('#cfg-dirty').textContent = n.length ? `${num(n.length)}টা বদল সেভ হয়নি` : 'কোনো বদল নেই';
  $('#cfg-save').classList.toggle('has', n.length > 0);
  $('#btn-cfg-undo').classList.toggle('hidden', !n.length);
  $$('#cfg-nav button').forEach(b => b.classList.toggle('dirty', n.some(el => { const s = el.closest('[data-sec]'); return s && s.dataset.sec === b.dataset.sec; })));
}
function cfgShow() {
  const qq = $('#cfg-q').value.trim().toLowerCase();
  $$('#cfg-nav button').forEach(b => b.classList.toggle('on', !qq && b.dataset.sec === cfgSec));
  $$('#tab-config [data-sec]:not(button)').forEach(box => {
    if (!qq) { box.classList.toggle('hidden', box.dataset.sec !== cfgSec); box.querySelectorAll('.cfg-row').forEach(r => r.classList.remove('hidden')); return; }
    const rows = [...box.querySelectorAll('.cfg-row')];
    if (box.classList.contains('cfg-group') || box.id === 'adm-card') {
      let any = false;
      rows.forEach(r => { const hit = r.textContent.toLowerCase().includes(qq); r.classList.toggle('hidden', !hit); any = any || hit; });
      box.classList.toggle('hidden', !any && !box.textContent.toLowerCase().includes(qq));
    } else box.classList.toggle('hidden', !box.textContent.toLowerCase().includes(qq));
  });
}
$$('#cfg-nav button').forEach(b => b.onclick = () => { cfgSec = b.dataset.sec; $('#cfg-q').value = ''; cfgShow(); try { localStorage.setItem('ludo-admin:cfg-sec', cfgSec); } catch {} });
try { cfgSec = localStorage.getItem('ludo-admin:cfg-sec') || 'game'; } catch {}
$('#cfg-q').addEventListener('input', cfgShow);
$('#tab-config').addEventListener('input', e => { if (e.target.dataset && e.target.dataset.k) cfgDirty(); });
$('#tab-config').addEventListener('change', e => {
  if (e.target.dataset && e.target.dataset.k) {
    if (e.target.dataset.k === 'phone_login_enabled' && $('#sms-phone-on')) $('#sms-phone-on').checked = !!e.target.checked;
    cfgDirty();
  }
});
// v150: instant one-tap ON/OFF for phone signup right inside the SMS card
if ($('#sms-phone-on')) $('#sms-phone-on').addEventListener('change', async e => {
  const sw = e.target, on = !!sw.checked;
  sw.disabled = true;
  try {
    await q(sb.from('app_config').update({ value: on }).eq('key', 'phone_login_enabled'));
    const pe = $('#config-rows [data-k="phone_login_enabled"]');
    if (pe) pe.checked = on;
    cfgSaved.set('phone_login_enabled', on);
    cfgDirty();
    toast(on ? 'ফোন সাইনআপ চালু হয়েছে' : 'ফোন সাইনআপ বন্ধ হয়েছে');
  } catch (err) {
    sw.checked = !on;
    toast('বদলানো যায়নি', true);
  } finally { sw.disabled = false; }
});
$('#btn-cfg-undo').onclick = () => { cfgInputs().forEach(el => { if (!cfgSaved.has(el.dataset.k)) return; const v = cfgSaved.get(el.dataset.k); if (el.dataset.t === 'b') el.checked = !!v; else el.value = v; }); cfgDirty(); };
const cfgVals = sel => $$(sel).map(el => ({ key: el.dataset.k, value: el.dataset.t === 'b' ? el.checked : Number(el.value) }));
$('#btn-save-config').onclick = async () => {
  const rows = $$('#config-rows [data-k], #adm-switches [data-k]').map(el => ({ key: el.dataset.k, value: el.dataset.t === 'b' ? el.checked : el.dataset.t === 's' ? el.value.trim() : Number(el.value) }));
  const gid = rows.find(r => r.key === 'google_client_id');
  if (gid && gid.value && !/^\d{6,}-[a-z0-9]+\.apps\.googleusercontent\.com$/.test(gid.value)) { toast('Google Client ID ঠিক নেই: এটা …apps.googleusercontent.com দিয়ে শেষ হয়', true); return; }
  if (rows.some(r => typeof r.value === 'number' && (!isFinite(r.value) || r.value < 0))) { toast('সংখ্যাগুলো ঠিক আছে কিনা দেখো', true); return; }
  const fee = rows.find(r => r.key === 'stake_fee_pct');
  if (fee && fee.value > 50) { toast('অ্যাডমিন ফি ৫০%-এর বেশি হয় না', true); return; }
  const mn = rows.find(r => r.key === 'stake_min'), mx = rows.find(r => r.key === 'stake_max');
  if (mn && mx && mn.value > mx.value) { toast('টেবিলের সর্বনিম্ন ফি সর্বোচ্চের চেয়ে বড় হতে পারে না', true); return; }
  for (const r of rows) await q(sb.from('app_config').update({ value: r.value }).eq('key', r.key));
  cfgSaved = new Map(cfgInputs().map(el => [el.dataset.k, cfgVal(el)])); cfgDirty();
  toast('সেটিংস সেভ হয়েছে');
};

// ---------------------------------------------------------------- AI players
const LEVELS = { 1: 'সহজ', 2: 'মাঝারি', 3: 'কঠিন' };
LOAD.ai = () => loadAi();
let aiDraft = [];
async function loadAi() {
  const row = (await q(sb.from('app_config').select('value').eq('key', 'ai_players')))[0];
  aiDraft = normalizeAi(row && row.value).map(a => JSON.parse(JSON.stringify(a)));
  renderAi();
}
function renderAi() {
  $('#ai-list').innerHTML = aiDraft.map((a, i) => `<div class="item ai-item" data-i="${i}">
    <span class="em">${esc(a.avatar)}</span>
    <span class="tx"><b><bdi data-no-tr>${esc(a.name)}</bdi> <i class="ai-tag">AI</i></b><small>${LEVELS[a.level]} · ${Object.values(a.lines).reduce((n, l) => n + l.length, 0)}টা কথা</small></span>
    <span class="acts"><button class="small" data-a="hear">🔊 শোনো</button><button class="small" data-a="edit">বদলাও</button><button class="small danger" data-a="del">মুছে ফেলো</button></span></div>`).join('')
    || '<p class="hint">কোনো AI নেই। সেভ করলে খেলায় আগের ৪ জন বসবে।</p>';
  $$('#ai-list .item').forEach(it => {
    const i = +it.dataset.i;
    it.querySelector('[data-a=edit]').onclick = () => editAi(i);
    it.querySelector('[data-a=del]').onclick = () => { aiDraft.splice(i, 1); renderAi(); toast('মুছে ফেলা হয়েছে, সেভ করতে ভুলো না'); };
    it.querySelector('[data-a=hear]').onclick = () => {
      const a = aiDraft[i], line = (a.lines.start[0] || a.lines.six[0] || a.name);
      if (!speak(line, { pitch: a.pitch, rate: a.rate })) toast(canSpeak() ? 'শোনানো গেল না' : 'এই ব্রাউজারে বাংলা কণ্ঠ নেই। খেলায় তখন কথাগুলো লেখায় দেখায়।', !canSpeak());
    };
  });
}
function editAi(i) {
  const isNew = i == null;
  const a = isNew ? { name: '', avatar: '🦊', level: 2, pitch: 1, rate: 1, lines: Object.fromEntries(Object.keys(EVENTS).map(k => [k, []])) } : aiDraft[i];
  modal(`<h2>${isNew ? 'নতুন AI খেলোয়াড়' : 'AI খেলোয়াড় বদলাও'}</h2>
    <div class="row2"><label>নাম (১৬ অক্ষর)<input id="ai-name" maxlength="16" value="${esc(a.name)}"></label><label>ছবি (একটা ইমোজি)<input id="ai-av" maxlength="4" value="${esc(a.avatar)}"></label></div>
    <div class="row2"><label>কঠিনতা<select id="ai-level">${[1, 2, 3].map(l => `<option value="${l}" ${a.level === l ? 'selected' : ''}>${LEVELS[l]}</option>`).join('')}</select></label>
    <label>কণ্ঠ: উঁচু-নিচু (০.৫ থেকে ২)<input id="ai-pitch" type="number" min="0.5" max="2" step="0.1" value="${a.pitch}"></label></div>
    <label>কথার গতি (০.৬ থেকে ১.৬)<input id="ai-rate" type="number" min="0.6" max="1.6" step="0.1" value="${a.rate}"></label>
    <p class="hint">প্রতিটা ঘরে এক লাইনে একটা কথা। খেলায় ঘটনা ঘটলে এর মধ্যে থেকে একটা বলে।</p>
    ${Object.entries(EVENTS).map(([k, label]) => `<label>${esc(label)}<textarea data-ev="${k}" rows="2" maxlength="1200">${esc(a.lines[k].join('\n'))}</textarea></label>`).join('')}
    <div class="acts"><button id="ai-x">বাতিল</button><button class="primary" id="ai-ok">ঠিক আছে</button></div>`, c => {
    c.querySelector('#ai-x').onclick = closeModal;
    c.querySelector('#ai-ok').onclick = () => {
      const lines = {};
      c.querySelectorAll('[data-ev]').forEach(t => { lines[t.dataset.ev] = t.value.split('\n'); });
      const raw = { name: c.querySelector('#ai-name').value, avatar: c.querySelector('#ai-av').value, level: +c.querySelector('#ai-level').value, pitch: +c.querySelector('#ai-pitch').value, rate: +c.querySelector('#ai-rate').value, lines };
      if (!raw.name.trim()) { toast('নাম লাগবে', true); return; }
      const clean = normalizeAi([raw])[0];
      if (isNew) aiDraft.push(clean); else aiDraft[i] = clean;
      closeModal(); renderAi(); toast('ঠিক আছে, এবার সেভ করো');
    };
  });
}
$('#btn-new-ai').onclick = () => { if (aiDraft.length >= 12) { toast('সর্বোচ্চ ১২ জন', true); return; } editAi(null); };
$('#btn-ai-default').onclick = () => { aiDraft = DEFAULT_AI.map(a => JSON.parse(JSON.stringify(a))); renderAi(); toast('আগের ৪ জন ফিরেছে, সেভ করতে ভুলো না'); };
$('#btn-save-ai').onclick = async () => {
  const value = aiDraft.length ? normalizeAi(aiDraft) : [];
  try { await q(sb.from('app_config').upsert({ key: 'ai_players', value, note: 'AI খেলোয়াড়দের তালিকা (অ্যাডমিনের AI ট্যাব থেকে বদলাও)' }, { onConflict: 'key' })); } catch { return; }
  toast('AI খেলোয়াড় সেভ হয়েছে');
};

// ---------------------------------------------------------------- v100: Daily Challenges & Tournaments Admin Control
const CH_KIND = { play_games: 'খেলা খেলো', win_online: 'অনলাইন জয়', captures: 'গুটি কাটো', roll_sixes: 'ছক্কা তোলো' };
const TR_MODE = { any: 'যেকোনো', '1v1': '1 vs 1', '2v2': '2 vs 2 (টিম)', '3p': '৩ জন', '4p': '৪ জন' };
const TR_VAR = { classic: 'ক্লাসিক', quick: 'দ্রুত লুডু' };
const TR_WIN = { classic: 'সাধারণ জয়', kill1: '১ কাটায় জয়', home1: '১ ঘরে জয়' };
const TR_ST = { draft: 'ড্রাফট', open: 'খোলা', live: 'লাইভ', ended: 'শেষ', cancelled: 'বাতিল' };

async function loadChallenges() {
  const box = $('#ch-admin-list');
  try {
    const r = await rpc('admin_list_challenges');
    kpis($('#ch-kpis'), [
      [r.today_claimed, 'আজকের ক্লেইম', 'challenges', '#10b981', '#059669'],
      [r.today_coins, 'আজ দেওয়া কয়েন', 'coin', '#f59e0b', '#d97706'],
      [r.enabled ? 'চালু' : 'বন্ধ', 'সিস্টেম স্ট্যাটাস', 'pulse', r.enabled ? '#10b981' : '#ef4444', r.enabled ? '#059669' : '#b91c1c', v => String(v)],
    ]);
    box.innerHTML = (r.items || []).map(x => `<div class="card glass" style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;padding:12px 14px">
      <div><b>${esc(x.title)}</b> <small class="muted">(${esc(x.id)})</small><br>
        <small>${CH_KIND[x.kind] || x.kind} · টার্গেট ${num(x.target)} · 🪙 ${num(x.reward_coins)} কয়েন · +${num(x.reward_xp)} XP · আজ পূরণ ${num(x.done_today)} / ক্লেইম ${num(x.claimed_today)}</small></div>
      <div style="display:flex;gap:8px;align-items:center">
        <span class="pill ${x.active ? 'ok' : ''}">${x.active ? 'চালু' : 'বন্ধ'}</span>
        <button data-push-ch="${esc(x.id)}">📲 পুশ</button>
        <button data-ed-ch="${esc(x.id)}">এডিট</button>
        <button data-del-ch="${esc(x.id)}">মুছো</button>
      </div>
    </div>`).join('') || '<p class="hint">কোনো চ্যালেঞ্জ নেই।</p>';
    box.querySelectorAll('[data-push-ch]').forEach(b => b.onclick = () => {
      const ch = (r.items || []).find(i => i.id === b.dataset.pushCh);
      if (!ch) return;
      openPushPrefill({
        kind: 'challenge', route: 'challenges', segment: 'all',
        title: `🎯 আজকের চ্যালেঞ্জ: ${ch.title}`,
        body: `মিশন পূরণ করলেই পাবে ${num(ch.reward_coins)} কয়েন ও +${num(ch.reward_xp)} XP!`,
      });
    });
    box.querySelectorAll('[data-ed-ch]').forEach(b => b.onclick = () => editChallenge((r.items || []).find(i => i.id === b.dataset.edCh)));
    box.querySelectorAll('[data-del-ch]').forEach(b => b.onclick = async () => {
      if (!confirm('এই চ্যালেঞ্জটি মুছে ফেলবে?')) return;
      await rpc('admin_delete_challenge', { p_id: b.dataset.delCh });
      toast('মুছে ফেলা হয়েছে'); loadChallenges();
    });
  } catch (e) { box.textContent = 'লোড হয়নি: ' + (e.message || e); }
}
function editChallenge(x) {
  const isNew = !x;
  const c = x || { id: '', title: '', kind: 'win_online', target: 3, reward_coins: 100, reward_xp: 50, active: true, sort: 10 };
  modal(`<h3>${isNew ? 'নতুন ডেইলি চ্যালেঞ্জ' : 'চ্যালেঞ্জ এডিট'}</h3>
    <label>আইডি (ইংরেজি, ছোট হাতের, যেমন win_5)<input id="mc-id" value="${esc(c.id)}" ${isNew ? '' : 'readonly'}></label>
    <label>নাম<input id="mc-title" value="${esc(c.title)}"></label>
    <label>ধরন<select id="mc-kind">${Object.entries(CH_KIND).map(([k, v]) => `<option value="${k}" ${k === c.kind ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
    <label>টার্গেট<input id="mc-target" type="number" min="1" max="1000" value="${c.target}"></label>
    <label>পুরস্কার (কয়েন, ০ = ফ্রি/শুধু XP)<input id="mc-coins" type="number" min="0" max="100000" value="${c.reward_coins}"></label>
    <label>XP পুরস্কার<input id="mc-xp" type="number" min="0" max="10000" value="${c.reward_xp}"></label>
    <label>ক্রম (Sort)<input id="mc-sort" type="number" value="${c.sort || 0}"></label>
    <label class="toggle"><input id="mc-on" type="checkbox" ${c.active ? 'checked' : ''}><i></i>চালু</label>
    <div class="acts"><button id="mc-x">বাতিল</button><button class="primary" id="mc-ok">সেভ</button></div>`, m => {
    m.querySelector('#mc-x').onclick = closeModal;
    m.querySelector('#mc-ok').onclick = async () => {
      try {
        const res = await rpc('admin_save_challenge', {
          p_id: m.querySelector('#mc-id').value.trim(),
          p_title: m.querySelector('#mc-title').value.trim(),
          p_kind: m.querySelector('#mc-kind').value,
          p_target: +m.querySelector('#mc-target').value,
          p_reward_coins: +m.querySelector('#mc-coins').value,
          p_reward_xp: +m.querySelector('#mc-xp').value,
          p_active: m.querySelector('#mc-on').checked,
          p_sort: +m.querySelector('#mc-sort').value || 0,
        });
        if (!res.ok) { toast('ভুল তথ্য: ' + res.reason, true); return; }
        closeModal(); toast('চ্যালেঞ্জ সেভ হয়েছে'); loadChallenges();
      } catch (e) { toast(e.message || String(e), true); }
    };
  });
}
if ($('#btn-new-challenge')) $('#btn-new-challenge').onclick = () => editChallenge(null);
LOAD.challenges = loadChallenges;

const TR_FMT = { leaderboard: '📊 লিডারবোর্ড', knockout: '⚔️ নকআউট (Bracket)', worldcup: '🌍 বিশ্বকাপ (Group → Knockout)' };
const TM_ST = { pending: 'অপেক্ষায়', checkin: 'চেক-ইন', playing: 'চলছে', done: 'শেষ', walkover: 'Walkover', bye: 'BYE', double_no_show: 'No-Show' };
const TR_COIN = '<span style="display:inline-block;width:11px;height:11px;border-radius:50%;background:radial-gradient(circle at 35% 30%,#fff6c4,#f59e0b 65%,#b45309);vertical-align:-1px;margin-right:3px;box-shadow:0 0 0 1px #fde04766"></span>';
let _trAutoTimer = null, _trLastData = null, _trFilter = 'all', _trQuery = '';
const _trTabState = new Map();
const _trExpanded = new Map();

function tmRoundName(round, total) {
  if (round === -1) return '🥉 ৩য় স্থান';
  const left = total - round;
  if (left === 0) return '🏆 ফাইনাল';
  if (left === 1) return 'সেমিফাইনাল';
  if (left === 2) return 'কোয়ার্টার ফাইনাল';
  return `রাউন্ড ${round}`;
}
function plLink(uid, name, extra = '', cls = '') {
  if (!uid) return `<span class="${cls}">${esc(name || 'TBD')}${extra}</span>`;
  return `<button type="button" class="${cls || 'pbtn-inline'}" data-open-pl="${esc(uid)}" title="খেলোয়াড়ের বিস্তারিত দেখো">${esc(name || 'Player')}${extra}</button>`;
}
function trSlotHtml(m, uid, name, ready, isBye) {
  const won = !!uid && m.winner_uid === uid;
  const open = m.status === 'checkin' || m.status === 'playing';
  const label = uid ? plLink(uid, name || 'Player', '', 'pbtn') : `<span class="pbtn" style="text-decoration:none;cursor:default">${isBye ? 'BYE' : 'TBD'}</span>`;
  const meta = won
    ? '<span class="meta win">🏆 বিজয়ী</span>'
    : uid && open
      ? `<span class="meta ${ready ? 'rdy' : ''}">${ready ? '✓ প্রস্তুত' : '⏳ অপেক্ষায়'}</span>`
      : uid ? '<span class="meta">খেলোয়াড়</span>' : `<span class="meta">${isBye ? 'স্বয়ংক্রিয় পাস' : 'অপেক্ষায়'}</span>`;
  return `<div class="td-slot ${won ? 'win' : ''} ${!uid ? 'tbd' : ''}">${label}${meta}</div>`;
}
function trMatchBodyHtml(m) {
  const mode = m.match_mode || '1v1';
  const seats = Array.isArray(m.seats) ? m.seats : [];
  if (mode === '1v1' || !seats.length) {
    return `<div class="td-duel">
      ${trSlotHtml(m, m.p1_uid, m.p1_name || 'P1', m.p1_ready, false)}
      <div class="td-vs-mid">VS</div>
      ${trSlotHtml(m, m.p2_uid, m.p2_name || 'P2', m.p2_ready, !m.p2_uid && m.status === 'bye')}
    </div>`;
  }
  return `<div class="td-pod-grid">${seats.map(s => {
    const won = (mode === '2v2' && m.winner_team !== null && m.winner_team !== undefined && m.winner_team === s.team)
             || (mode !== '2v2' && s.uid && m.winner_uid === s.uid);
    const tCls = mode === '2v2' ? (s.team === 0 ? 't0' : 't1') : '';
    const tLbl = mode === '2v2' ? (s.team === 0 ? 'A' : 'B') : '';
    return `<div class="td-seat ${tCls} ${won ? 'win' : ''}">
      <span>${tLbl ? `<small style="opacity:.75">[${tLbl}]</small> ` : ''}${plLink(s.uid, s.name || 'TBD')}</span>
      <span>${won ? '🏆' : s.ready ? '✓' : '⏳'}</span>
    </div>`;
  }).join('')}</div>`;
}
function trStandingsHtml(t) {
  const gs = Array.isArray(t.standings) ? t.standings : [];
  if (!gs.length) return '<p class="hint" style="margin:4px 0">গ্রুপ পর্ব শুরু হলেই পয়েন্ট টেবিল দেখাবে।</p>';
  return `<div class="td-wc-groups">${gs.map(g => `<div class="td-wc-card">
    <h4><span>গ্রুপ ${esc(g.group_name)}</span><small style="color:var(--muted)">টপ-${num(t.advance_per_group || 2)} নকআউট</small></h4>
    <table class="td-wc-tbl"><thead><tr><th>#</th><th class="nm">খেলোয়াড়</th><th>ম্যাচ</th><th>জয়</th><th>পয়েন্ট</th></tr></thead><tbody>
      ${(g.rows || []).map(r => `<tr class="${r.qualified ? 'q' : ''}">
        <td>${num(r.pos)}</td>
        <td class="nm">${plLink(r.user_id, r.name || 'Player')}${r.qualified ? ' ✓' : ''}</td>
        <td>${num(r.played || 0)}</td>
        <td>${num(r.wins || 0)}</td>
        <td class="pts">${num(r.points || 0)}</td>
      </tr>`).join('')}
    </tbody></table>
  </div>`).join('')}</div>`;
}
function trMatchesHtml(t, ms, maxR) {
  const groups = new Map();
  ms.forEach(m => {
    const k = m.stage === 'group' ? `grp_${m.group_name || 'A'}` : `ko_${m.round}`;
    if (!groups.has(k)) groups.set(k, { stage: m.stage || 'knockout', group_name: m.group_name, round: m.round, list: [] });
    groups.get(k).list.push(m);
  });
  const keys = [...groups.keys()].sort((a, b) => {
    const ga = groups.get(a), gb = groups.get(b);
    if (ga.stage !== gb.stage) return ga.stage === 'group' ? -1 : 1;
    if (ga.stage === 'group') return String(ga.group_name || '').localeCompare(String(gb.group_name || ''));
    return (ga.round === -1 ? 99 : ga.round) - (gb.round === -1 ? 99 : gb.round);
  });
  return `<div class="td-rounds">${keys.map(k => {
    const grp = groups.get(k);
    const hdrTitle = grp.stage === 'group' ? `📊 গ্রুপ ${esc(grp.group_name || 'A')} (Group Stage)` : tmRoundName(grp.round, maxR);
    return `<div class="td-rgrp">
      <div class="td-rhdr"><span>${hdrTitle}</span><span class="cnt">${num(grp.list.length)} ম্যাচ</span></div>
      <div class="td-matches-grid">${grp.list.map(m => {
        const mode = m.match_mode || '1v1';
        const seats = Array.isArray(m.seats) ? m.seats : [];
        const seatedCount = seats.filter(s => s.uid).length;
        const openM = m.status === 'checkin' || m.status === 'playing' || (m.status === 'pending' && (m.p1_uid && m.p2_uid || seatedCount >= 2));
        const canRS = m.status === 'pending' || m.status === 'checkin';
        const stCls = m.status === 'playing' ? 'playing' : m.status === 'checkin' ? 'lobby' : (m.status === 'done' || m.status === 'walkover' || m.status === 'bye') ? 'good' : 'bad';
        const mTime = m.starts_at ? new Date(m.starts_at).toLocaleString(loc(), { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hour12: true }) : '';
        const winBtns = !openM ? '' : (mode === '1v1' || !seats.length
          ? `${m.p1_uid ? `<button type="button" class="winbtn" data-fw-m="${esc(m.id)}" data-fw-u="${esc(m.p1_uid)}">🏆 জিতিয়ে দাও: ${esc((m.p1_name || 'P1').slice(0, 10))}</button>` : ''}
             ${m.p2_uid ? `<button type="button" class="winbtn" data-fw-m="${esc(m.id)}" data-fw-u="${esc(m.p2_uid)}">🏆 জিতিয়ে দাও: ${esc((m.p2_name || 'P2').slice(0, 10))}</button>` : ''}`
          : seats.filter(s => s.uid).map(s => `<button type="button" class="winbtn" data-fw-m="${esc(m.id)}" data-fw-u="${esc(s.uid)}">🏆 ${esc((s.name || 'P').slice(0, 10))}</button>`).join(''));
        return `<div class="td-vs ${openM ? 'is-active' : ''}">
          <div class="td-vs-top">
            <span class="left"><b>#${num(m.slot)}</b><span class="pill ${stCls}">${TM_ST[m.status] || m.status}</span>${mode !== '1v1' ? `<span class="pill">${mode}</span>` : ''}${m.room_code ? `<button type="button" class="td-code" data-copy-code="${esc(m.room_code)}" title="রুম কোড কপি করো">🗝️ ${esc(m.room_code)}</button>` : ''}</span>
            ${mTime ? `<small data-no-tr>🕒 ${esc(mTime)}</small>` : ''}
          </div>
          ${trMatchBodyHtml(m)}
          ${openM || canRS ? `<div class="td-vs-acts">
            ${canRS ? `<button type="button" data-rs-m="${esc(m.id)}" data-rs-t="${esc(m.starts_at || t.starts_at)}">🕒 সময় বদলাও</button>` : ''}
            ${winBtns}
          </div>` : ''}
        </div>`;
      }).join('')}</div>
    </div>`;
  }).join('')}</div>`;
}
function trBracketHtml(ms, maxR) {
  const koMs = ms.filter(m => m.stage !== 'group');
  if (!koMs.length) return '<p class="hint" style="margin:4px 0">গ্রুপ পর্ব শেষ হলেই নকআউট ব্র্যাকেট অটো তৈরি হবে।</p>';
  const groups = new Map();
  koMs.forEach(m => {
    if (!groups.has(m.round)) groups.set(m.round, []);
    groups.get(m.round).push(m);
  });
  const rounds = [...groups.keys()].sort((a, b) => (a === -1 ? 99 : a) - (b === -1 ? 99 : b));
  return `<div class="td-bracket">${rounds.map(rKey => {
    const list = groups.get(rKey);
    return `<div class="td-bcol"><h4>${tmRoundName(rKey, maxR)}</h4>${list.map(m => {
      const mode = m.match_mode || '1v1';
      const seats = Array.isArray(m.seats) ? m.seats : [];
      const rows = (mode !== '1v1' && seats.length)
        ? seats.map(s => `<div class="bn-p ${(mode === '2v2' ? m.winner_team === s.team && m.winner_team !== null : m.winner_uid === s.uid && s.uid) ? 'win' : ''}"><span>${mode === '2v2' ? (s.team === 0 ? '[A] ' : '[B] ') : ''}${esc(s.name || 'TBD')}</span><b>${(mode === '2v2' ? m.winner_team === s.team && m.winner_team !== null : m.winner_uid === s.uid && s.uid) ? '🏆' : ''}</b></div>`).join('')
        : `<div class="bn-p ${m.winner_uid && m.winner_uid === m.p1_uid ? 'win' : ''}"><span>${esc(m.p1_name || 'TBD')}</span><b>${m.winner_uid === m.p1_uid ? '🏆' : ''}</b></div>
           <div class="bn-p ${m.winner_uid && m.winner_uid === m.p2_uid ? 'win' : ''}"><span>${esc(m.p2_name || (m.status === 'bye' ? 'BYE' : 'TBD'))}</span><b>${m.winner_uid === m.p2_uid ? '🏆' : ''}</b></div>`;
      return `<div class="td-bnode"><div class="bn-h"><span>#${num(m.slot)} · ${esc(m.room_code || '—')}</span><span>${TM_ST[m.status] || m.status}</span></div>${rows}</div>`;
    }).join('')}</div>`;
  }).join('')}</div>`;
}
function trPlayersHtml(t, isKO) {
  const leaders = t.leaders || [];
  if (!leaders.length) return '<p class="hint" style="margin:4px 0">এখনো কোনো খেলোয়াড় জয়েন করেনি।</p>';
  const is2v2Open = t.mode === '2v2' && t.status === 'open' && !t.bracket_locked;
  const solos = is2v2Open ? leaders.filter(l => !l.partner_uid) : [];
  const pairBar = is2v2Open && solos.length >= 2 ? `<div class="td-pair-bar">
    <b>🤝 ম্যানুয়াল টিম জুটি করো:</b>
    <select data-pair-a="${esc(t.id)}">${solos.map(s => `<option value="${esc(s.user_id)}">${esc(s.name)}</option>`).join('')}</select>
    <span>+</span>
    <select data-pair-b="${esc(t.id)}">${solos.slice().reverse().map(s => `<option value="${esc(s.user_id)}">${esc(s.name)}</option>`).join('')}</select>
    <button type="button" class="primary" data-pair-go="${esc(t.id)}">জুটি লক করো</button>
  </div>` : '';
  return `${pairBar}<div class="top-list">${leaders.slice(0, 64).map((l, i) => `
    <div class="top-row" style="--i:${i};cursor:default">
      <span class="rk">${i + 1}</span>
      <span class="nm" style="display:flex;align-items:center;gap:6px;flex-wrap:wrap">
        ${plLink(l.user_id, l.name, '', 'pbtn')}
        ${l.partner_uid ? `<span class="td-tm-pill">🤝 টিম #${num(l.team_no || 0)}: ${esc(l.partner_name || 'Partner')}</span>` : ''}
        ${is2v2Open && l.partner_uid ? `<button type="button" class="td-unpair-btn" data-unpair-t="${esc(t.id)}" data-unpair-u="${esc(l.user_id)}">ভাঙো</button>` : ''}
        <small style="color:var(--dim)">${num(l.wins)} জয় · ${num(l.played)} ম্যাচ</small>
      </span>
      <b class="coinv" style="color:${l.prize_won ? '#ffe08a' : '#94a3b8'}">${isKO ? (l.rank ? `#${l.rank}` : `${num(l.wins)} জয়`) : `${num(l.score)} প.`}${l.prize_won ? ` · ${num(l.prize_won)}` : ''}</b>
    </div>`).join('')}</div>`;
}

function renderTournaments() {
  const box = $('#tr-admin-list');
  const r = _trLastData;
  if (!box || !r) return;
  const all = r.items || [];

  // Top KPI strip
  const kpiEl = $('#tr-kpis');
  if (kpiEl) {
    const liveCnt = all.filter(t => t.status === 'live').length;
    const openCnt = all.filter(t => t.status === 'open' || t.status === 'draft').length;
    const joinedTot = all.reduce((s, t) => s + (+t.joined_count || 0), 0);
    const feesTot = all.reduce((s, t) => s + (+t.fees_collected || 0), 0);
    const prizesPaid = all.reduce((s, t) => s + (t.leaders || []).reduce((ps, l) => ps + (+l.prize_won || 0), 0), 0);
    const endedCnt = all.filter(t => t.status === 'ended').length;
    const cancelCnt = all.filter(t => t.status === 'cancelled').length;
    const netPool = feesTot - prizesPaid;
    const activeMatches = all.reduce((s, t) => s + (t.matches || []).filter(m => m.status === 'playing' || m.status === 'checkin').length, 0);
    kpis(kpiEl, [
      [liveCnt, 'চলমান লাইভ', 'play', '#ff4f6d', '#ffc83d', num, `${num(activeMatches)}টি ম্যাচ সক্রিয়`],
      [openCnt, 'খোলা / ড্রাফট', 'tournaments', '#22c87a', '#22d3ee', num, 'আসন্ন টুর্নামেন্ট'],
      [joinedTot, 'মোট অংশগ্রহণ', 'players', '#8b5cf6', '#4f8cff', num, `মোট ${num(all.length)}টি টুর্নামেন্ট`],
      [feesTot, 'মোট ফি সংগ্রহ', 'coin', '#ffb020', '#ff6a3d', num, 'অ্যাডমিন পুল'],
      [prizesPaid, 'পুরস্কার বিতরণ', 'events', '#ec4899', '#8b5cf6', num, `নিট: ${netPool >= 0 ? '+' : ''}${num(netPool)}`],
      [endedCnt, 'শেষ টুর্নামেন্ট', 'history', '#38bdf8', '#22c87a', num, `${num(cancelCnt)}টি বাতিল`],
    ]);
  }

  // Filter + search
  const qText = _trQuery.trim().toLowerCase();
  const filtered = all.filter(t => {
    if (_trFilter === 'ended') {
      if (t.status !== 'ended' && t.status !== 'cancelled') return false;
    } else if (_trFilter !== 'all' && t.status !== _trFilter) return false;
    if (!qText) return true;
    if ((t.title || '').toLowerCase().includes(qText)) return true;
    if ((t.matches || []).some(m => (m.room_code || '').toLowerCase().includes(qText) || (m.p1_name || '').toLowerCase().includes(qText) || (m.p2_name || '').toLowerCase().includes(qText) || (m.seats || []).some(s => (s.name || '').toLowerCase().includes(qText)))) return true;
    if ((t.leaders || []).some(l => (l.name || '').toLowerCase().includes(qText))) return true;
    return false;
  });

  box.innerHTML = filtered.map(t => {
    const closed = t.status === 'ended' || t.status === 'cancelled';
    const isWC = t.format === 'worldcup';
    const isKO = t.format === 'knockout' || isWC;
    const ms = isKO ? (t.matches || []) : [];
    const maxR = ms.filter(m => m.stage !== 'group').reduce((a, m) => m.round > a ? m.round : a, 1);
    const expanded = _trExpanded.has(t.id) ? _trExpanded.get(t.id) : !closed;
    const subTab = _trTabState.get(t.id) || (ms.length ? 'console' : (isWC ? 'standings' : 'players'));
    const fillPct = Math.min(100, Math.round((t.joined_count || 0) * 100 / Math.max(1, t.max_players || 1)));
    const stBadge = t.status === 'live'
      ? '<span class="td-badge live"><i></i>লাইভ</span>'
      : t.status === 'open'
        ? '<span class="td-badge open">খোলা</span>'
        : t.status === 'draft'
          ? '<span class="td-badge draft">ড্রাফট</span>'
          : `<span class="td-badge">${TR_ST[t.status] || t.status}</span>`;
    const ruleBadges = [
      t.variant === 'quick' ? '<span class="td-badge rule">⚡ দ্রুত লুডু</span>' : '',
      t.win_rule === 'kill1' ? '<span class="td-badge rule">💥 ১ কাটায় জয়</span>' : (t.win_rule === 'home1' ? '<span class="td-badge rule">🏠 ১ ঘরে জয়</span>' : ''),
      t.mode === '2v2' ? `<span class="td-badge ${t.allow_team_invite && _trLastData.tourney_team_invite_on !== false ? 'open' : 'draft'}">🤝 ${t.allow_team_invite && _trLastData.tourney_team_invite_on !== false ? 'টিম ইনভাইট চালু' : 'টিম ইনভাইট বন্ধ'}</span>` : '',
    ].filter(Boolean).join('');
    const podium = closed && (t.leaders || []).length ? `<div class="td-podium-row">
      <div class="td-podium">${(t.leaders || []).slice(0, 3).map((l, idx) => `<span class="td-pod r${idx + 1}">${['🥇', '🥈', '🥉'][idx]} ${esc(l.name)}${l.prize_won ? ` · ${num(l.prize_won)}` : ''}</span>`).join('')}</div>
      <button type="button" class="td-collapse-btn" data-toggle-tr="${esc(t.id)}">${expanded ? 'সংক্ষিপ্ত করো ▴' : 'বিস্তারিত ও গ্রুপ দেখো ▾'}</button>
    </div>` : (closed ? `<div class="td-podium-row"><span style="color:var(--muted);font-size:12.5px">কোনো বিজয়ী রেকর্ড নেই</span><button type="button" class="td-collapse-btn" data-toggle-tr="${esc(t.id)}">${expanded ? 'সংক্ষিপ্ত করো ▴' : 'বিস্তারিত দেখো ▾'}</button></div>` : '');

    return `<div class="card glass td-card ${t.status === 'live' ? 'is-live' : t.status === 'open' ? 'is-open' : closed ? 'is-ended' : ''}">
      <div class="td-head">
        <div class="td-title-wrap">
          <div class="td-title-row">
            <b class="td-ttl">${isWC ? '🌍' : '🏆'} ${esc(t.title)}</b>
            ${stBadge}
            <span class="td-badge ${isWC ? 'wc' : 'fmt'}">${isWC ? '🌍 বিশ্বকাপ' : isKO ? '⚔️ নকআউট' : '📊 লিডারবোর্ড'} (${TR_MODE[t.mode] || t.mode})</span>
            ${ruleBadges}
            ${isKO ? `<span class="td-badge time">${t.round_minutes > 0 ? `⏱️ ${num(t.round_minutes)} মিঃ/রাউন্ড` : '♾️ সময়সীমা নেই'}</span>` : ''}
          </div>
        </div>
        <div class="td-acts">
          ${!closed && !t.bracket_locked ? `<button type="button" data-ed-tr="${esc(t.id)}">✏️ এডিট</button>` : ''}
          ${!closed ? `<button type="button" data-push-tr="${esc(t.id)}">📲 পুশ</button>` : ''}
          ${t.status === 'draft' ? `<button type="button" data-st-tr="${esc(t.id)}" data-st="open">🟢 Open করো</button>` : ''}
          ${isKO && (t.status === 'draft' || t.status === 'open') && !t.bracket_locked ? `<button type="button" class="primary" data-ko-start="${esc(t.id)}">${isWC ? '🌍 বিশ্বকাপ শুরু' : '⚡ গ্রুপ শুরু'}</button>` : ''}
          ${!isKO && (t.status === 'draft' || t.status === 'open') ? `<button type="button" class="primary" data-st-tr="${esc(t.id)}" data-st="live">🔴 Live করো</button>` : ''}
          ${!closed ? `<button type="button" class="primary" data-fin-tr="${esc(t.id)}">🏁 শেষ ও পুরস্কার দাও</button><button type="button" class="danger" data-can-tr="${esc(t.id)}">বাতিল ও রিফান্ড</button>` : ''}
        </div>
      </div>

      <div class="td-stats">
        <div class="td-stat">
          <small class="lbl"><span>👥 খেলোয়াড়</span><b>${num(fillPct)}%</b></small>
          <strong class="val">${num(t.joined_count)} / ${num(t.max_players)}</strong>
          <div class="td-prog"><i style="width:${fillPct}%"></i></div>
        </div>
        <div class="td-stat">
          <small class="lbl"><span>🏆 প্রাইজ পুল</span></small>
          <strong class="val">${TR_COIN}${num(t.prize_pool)}</strong>
          <small class="sub">ভাগ: ${esc((t.prize_split || []).join('/'))}%</small>
        </div>
        <div class="td-stat">
          <small class="lbl"><span>🎟️ এন্ট্রি ও ফি সংগ্রহ</span></small>
          <strong class="val">${t.entry_fee > 0 ? `${TR_COIN}${num(t.entry_fee)}` : 'ফ্রি'}</strong>
          <small class="sub">সংগ্রহ: ${TR_COIN}${num(t.fees_collected)}</small>
        </div>
        <div class="td-stat">
          <small class="lbl"><span>🕒 সময়সীমা ও সিঙ্ক</span></small>
          <strong class="val" style="font-size:13px">${isWC ? `গ্রুপ: ${num(t.group_count || 0)} · টপ-${num(t.advance_per_group || 2)}` : isKO ? (t.round_minutes > 0 ? `রাউন্ড: ${num(t.round_minutes)}মিঃ` : 'রাউন্ড: সময়সীমা নেই') : 'লিডারবোর্ড'}</strong>
          <small class="sub">শুরু: ${new Date(t.starts_at).toLocaleString(loc(), { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })} · চেক-ইন ${num(t.checkin_minutes || 5)}মিঃ</small>
        </div>
      </div>

      ${podium}

      ${expanded ? `<div class="td-body">
        ${ms.length || isWC ? `<div class="td-subtabs">
          <button type="button" class="${subTab === 'console' ? 'on' : ''}" data-tr-sub="${esc(t.id)}" data-v="console">⚔️ ম্যাচ কনসোল (${num(ms.length)})</button>
          ${isWC ? `<button type="button" class="${subTab === 'standings' ? 'on' : ''}" data-tr-sub="${esc(t.id)}" data-v="standings">📊 গ্রুপ টেবিল</button>` : ''}
          <button type="button" class="${subTab === 'bracket' ? 'on' : ''}" data-tr-sub="${esc(t.id)}" data-v="bracket">🏆 নকআউট ভিউ</button>
          <button type="button" class="${subTab === 'players' ? 'on' : ''}" data-tr-sub="${esc(t.id)}" data-v="players">👥 খেলোয়াড় (${num((t.leaders || []).length)})</button>
        </div>` : ''}
        ${ms.length && subTab === 'console' ? trMatchesHtml(t, ms, maxR) : ''}
        ${isWC && subTab === 'standings' ? trStandingsHtml(t) : ''}
        ${ms.length && subTab === 'bracket' ? trBracketHtml(ms, maxR) : ''}
        ${((!ms.length && !isWC) || subTab === 'players') ? trPlayersHtml(t, isKO) : ''}
      </div>` : ''}
    </div>`;
  }).join('') || '<p class="hint">এই ফিল্টারে কোনো টুর্নামেন্ট নেই। "+ নতুন টুর্নামেন্ট" চেপে তৈরি করো।</p>';

  box.querySelectorAll('[data-open-pl]').forEach(b => b.onclick = () => openPlayer(b.dataset.openPl));
  box.querySelectorAll('[data-copy-code]').forEach(b => b.onclick = async () => {
    try { await navigator.clipboard.writeText(b.dataset.copyCode); toast(`রুম কোড কপি হয়েছে: ${b.dataset.copyCode}`); }
    catch { toast(`রুম কোড: ${b.dataset.copyCode}`); }
  });
  box.querySelectorAll('[data-toggle-tr]').forEach(b => b.onclick = () => {
    const id = b.dataset.toggleTr;
    const cur = _trExpanded.has(id) ? _trExpanded.get(id) : false;
    _trExpanded.set(id, !cur);
    renderTournaments();
  });
  box.querySelectorAll('[data-tr-sub]').forEach(b => b.onclick = () => {
    _trTabState.set(b.dataset.trSub, b.dataset.v);
    renderTournaments();
  });
  box.querySelectorAll('[data-push-tr]').forEach(b => b.onclick = () => {
    const trn = all.find(i => i.id === b.dataset.pushTr);
    if (!trn) return;
    const isLive = trn.status === 'live';
    openPushPrefill({
      kind: 'tournament', route: 'tournaments',
      segment: isLive ? 'tourney_one' : 'all',
      tournament_id: isLive ? trn.id : '',
      title: isLive ? `🔥 ${trn.title} লাইভ!` : `🏆 ${trn.title} — জয়েন করো!`,
      body: isLive
        ? `ম্যাচ শুরু হয়ে গেছে! এখনই ঢুকে খেলো ও জিতো ${num(trn.prize_pool)} কয়েন প্রাইজ পুল!`
        : `এন্ট্রি ফি: ${trn.entry_fee > 0 ? num(trn.entry_fee) + ' কয়েন' : 'ফ্রি'} · প্রাইজ পুল: ${num(trn.prize_pool)} কয়েন! এখনই সিট বুক করো।`,
    });
  });
  box.querySelectorAll('[data-ed-tr]').forEach(b => b.onclick = () => editTournament(all.find(i => i.id === b.dataset.edTr)));
  box.querySelectorAll('[data-st-tr]').forEach(b => b.onclick = async () => {
    await rpc('admin_set_tournament_status', { p_id: b.dataset.stTr, p_status: b.dataset.st });
    toast('স্ট্যাটাস আপডেট হয়েছে'); loadTournaments();
  });
  box.querySelectorAll('[data-ko-start]').forEach(b => b.onclick = async () => {
    if (!await askA('জয়েন করা প্লেয়ারদের শাফল করে অফিশিয়াল নকআউট গ্রুপ তৈরি করবে?')) return;
    const res = await rpc('admin_start_knockout', { p_id: b.dataset.koStart });
    toast(res.ok ? `গ্রুপ তৈরি হয়েছে! (${num(res.players)} জন, ${num(res.rounds)} রাউন্ড)` : ('হয়নি: ' + (res.reason || '')), !res.ok);
    loadTournaments();
  });
  box.querySelectorAll('[data-rs-m]').forEach(b => b.onclick = () => {
    const d = new Date(b.dataset.rsT || Date.now());
    const toLocal = x => new Date(x.getTime() - x.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
    modal(`<h3>ম্যাচের সময় পরিবর্তন</h3>
      <label>নতুন শুরুর সময়<input id="rs-dt" type="datetime-local" value="${toLocal(d)}"></label>
      <div class="acts"><button id="rs-x">বাতিল</button><button class="primary" id="rs-ok">আপডেট</button></div>`, m => {
      m.querySelector('#rs-x').onclick = closeModal;
      m.querySelector('#rs-ok').onclick = async () => {
        const res = await rpc('admin_reschedule_match', { p_match_id: b.dataset.rsM, p_starts_at: new Date(m.querySelector('#rs-dt').value).toISOString() });
        if (!res.ok) { toast('হয়নি: ' + (res.reason || ''), true); return; }
        closeModal(); toast('ম্যাচের সময় আপডেট হয়েছে!'); loadTournaments();
      };
    });
  });
  box.querySelectorAll('[data-fw-m]').forEach(b => b.onclick = async () => {
    if (!await askA('এই প্লেয়ারকে Force Win দিয়ে পরের রাউন্ডে পাঠাবে?')) return;
    const res = await rpc('admin_force_match_winner', { p_match_id: b.dataset.fwM, p_winner_uid: b.dataset.fwU, p_note: 'admin_force' });
    toast(res.ok ? 'বিজয়ী সেট করা হয়েছে!' : ('হয়নি: ' + (res.reason || '')), !res.ok);
    loadTournaments();
  });
  box.querySelectorAll('[data-fin-tr]').forEach(b => b.onclick = async () => {
    if (!await askA('টুর্নামেন্ট শেষ করে টপ-৩-কে প্রাইজ কয়েন দিয়ে দেবে?')) return;
    const res = await rpc('admin_finish_tournament', { p_id: b.dataset.finTr });
    toast(res.ok ? `শেষ! মোট ${num(res.paid_total)} কয়েন পুরস্কার দেওয়া হয়েছে` : 'হলো না', !res.ok);
    loadTournaments();
  });
  box.querySelectorAll('[data-pair-go]').forEach(b => b.onclick = async () => {
    const tid = b.dataset.pairGo;
    const u1 = box.querySelector(`[data-pair-a="${tid}"]`)?.value;
    const u2 = box.querySelector(`[data-pair-b="${tid}"]`)?.value;
    if (!u1 || !u2 || u1 === u2) { toast('দুজনে আলাদা খেলোয়াড় বাছাই করো', true); return; }
    const res = await rpc('admin_pair_tourney_team', { p_tid: tid, p_u1: u1, p_u2: u2 });
    toast(res.ok ? `🤝 টিম #${num(res.team_no)} লক করা হয়েছে!` : ('হয়নি: ' + (res.reason || '')), !res.ok);
    loadTournaments();
  });
  box.querySelectorAll('[data-unpair-t]').forEach(b => b.onclick = async () => {
    if (!await askA('এই 2v2 টিম জুটিটি ভেঙে দেবে?')) return;
    const res = await rpc('admin_unpair_tourney_team', { p_tid: b.dataset.unpairT, p_uid: b.dataset.unpairU });
    toast(res.ok ? 'টিম ভেঙে দেওয়া হয়েছে' : ('হয়নি: ' + (res.reason || '')), !res.ok);
    loadTournaments();
  });
  box.querySelectorAll('[data-can-tr]').forEach(b => b.onclick = async () => {
    if (!await askA('টুর্নামেন্ট বাতিল করে সবার এন্ট্রি ফি ফেরত দেবে?')) return;
    const res = await rpc('admin_cancel_tournament', { p_id: b.dataset.canTr });
    toast(res.ok ? `বাতিল! মোট ${num(res.refunded)} কয়েন ফেরত দেওয়া হয়েছে` : 'হলো না', !res.ok);
    loadTournaments();
  });
}

async function loadTournaments() {
  const box = $('#tr-admin-list');
  if (!box) return;
  try {
    const r = await rpc('admin_list_tournaments');
    _trLastData = r;
    const tiTog = $('#tr-team-inv-tog');
    if (tiTog) {
      tiTog.checked = r.tourney_team_invite_on !== false;
      tiTog.onchange = async () => {
        try {
          await rpc('admin_set_team_invite', { p_on: tiTog.checked });
          toast(tiTog.checked ? '🤝 2v2 টিম ইনভাইট সিস্টেম চালু হয়েছে' : '🤝 2v2 টিম ইনভাইট সিস্টেম বন্ধ হয়েছে');
          renderTournaments();
        } catch { tiTog.checked = !tiTog.checked; }
      };
    }
    const tog = $('#tr-timer-tog');
    if (tog) {
      tog.checked = !!r.ko_round_timer_on;
      tog.onchange = async () => {
        try {
          await rpc('admin_set_ko_timer', { p_on: tog.checked });
          toast(tog.checked ? '⏱️ ম্যাচে রাউন্ড টাইমার চালু হয়েছে' : '⏱️ ম্যাচে রাউন্ড টাইমার বন্ধ হয়েছে');
        } catch { tog.checked = !tog.checked; }
      };
    }
    const fBar = $('#tr-filter');
    if (fBar && !fBar.dataset.wired) {
      fBar.dataset.wired = '1';
      fBar.querySelectorAll('button').forEach(btn => btn.onclick = () => {
        _trFilter = btn.dataset.f || 'all';
        fBar.querySelectorAll('button').forEach(x => x.classList.toggle('on', x === btn));
        renderTournaments();
      });
    }
    const qIn = $('#tr-q');
    if (qIn && !qIn.dataset.wired) {
      qIn.dataset.wired = '1';
      qIn.oninput = () => { _trQuery = qIn.value; renderTournaments(); };
    }
    renderTournaments();
    clearInterval(_trAutoTimer);
    _trAutoTimer = setInterval(() => {
      if (box.offsetParent !== null && !document.hidden) loadTournaments();
    }, 30000);
  } catch (e) { box.textContent = 'লোড হয়নি: ' + (e.message || e); }
}

const AI_PRESETS = [
  { label: '🌍 ১৬ জনের বিশ্বকাপ', prompt: 'বিশ্বকাপ 1v1 16 জন এন্ট্রি 50 প্রাইজ 1000' },
  { label: '🤝 ২v২ টিম কাপ', prompt: '2v2 টিম নকআউট 8 জন এন্ট্রি 100 প্রাইজ 1200' },
  { label: '🔥 ৩P দ্রুত লুডু', prompt: '3 জন দ্রুত লুডু এক কাটায় জয় নকআউট 9 জন ফ্রি প্রাইজ 500' },
  { label: '👑 ৪P রয়্যাল কাপ', prompt: '4 জন বিশ্বকাপ 16 জন এন্ট্রি 50 প্রাইজ 2000' },
];
function bnToEnNum(s) {
  return String(s || '').replace(/[০-৯]/g, d => '০১২৩৪৫৬৭৮৯'.indexOf(d));
}
function localAiTourneyPlan(rawPrompt) {
  const txt = bnToEnNum(rawPrompt).toLowerCase();
  const pickNum = (re, def) => { const m = txt.match(re); return m ? parseInt(m[1], 10) : def; };

  let format = 'knockout';
  if (/world\s*cup|wc|বিশ্বকাপ|গ্রুপ\s*পর্ব|গ্রুপে/.test(txt)) format = 'worldcup';
  else if (/leader|লিডারবোর্ড|পয়েন্ট/.test(txt)) format = 'leaderboard';

  let mode = '1v1';
  if (/2\s*v\s*2|টিম|team|দুটো দল|জোড়া/.test(txt)) mode = '2v2';
  else if (/3\s*p|3\s*জন|৩\s*জন|তিন\s*জন/.test(txt)) mode = '3p';
  else if (/4\s*p|4\s*জন|৪\s*জন|চার\s*জন/.test(txt)) mode = '4p';

  let variant = /quick|fast|দ্রুত|ফাস্ট/.test(txt) ? 'quick' : 'classic';
  let win_rule = /kill\s*1|1\s*kill|এক\s*কাটা|1\s*কাটা|কাটায়/.test(txt) ? 'kill1'
               : /home\s*1|1\s*home|এক\s*ঘর|1\s*ঘর|ঘরে\s*জয়/.test(txt) ? 'home1' : 'classic';

  const allP = [...txt.matchAll(/(\d+)\s*(?:জন|player|players|প্লেয়ার|p\b)/g)].map(m => parseInt(m[1], 10)).filter(n => n >= 2 && n <= 64);
  const players = allP.length ? Math.max(...allP) : (format === 'worldcup' ? 16 : 8);
  const isFree = /ফ্রি|free/.test(txt);
  const entry_fee = isFree ? 0 : pickNum(/(?:এন্ট্রি|fee|ফি)\s*[:\-]?\s*(\d+)/, 50);
  const prize_pool = pickNum(/(?:প্রাইজ|prize|পুরস্কার|পুল)\s*[:\-]?\s*(\d+)/, entry_fee > 0 ? Math.max(500, entry_fee * players) : 500);
  const round_minutes = pickNum(/(\d+)\s*(?:মিঃ|মিনিট|min)\s*(?:রাউন্ড|round)?/, 0);
  const group_count = format === 'worldcup' ? (players <= 8 ? 2 : players <= 24 ? 4 : 8) : 0;
  const starts_in_minutes = /আগামীকাল|কাল|tomorrow/.test(txt) ? 1440
    : /শুক্রবার|friday/.test(txt) ? 2880
    : pickNum(/(\d+)\s*(?:ঘণ্টা|ঘন্টা|hour|hr)/, 1) * 60;

  const titleParts = [];
  if (format === 'worldcup') titleParts.push('লুডু বিশ্বকাপ');
  else if (format === 'leaderboard') titleParts.push('পয়েন্ট লিগ');
  else titleParts.push('নকআউট কাপ');
  if (mode !== '1v1') titleParts.push(mode.toUpperCase());
  if (variant === 'quick') titleParts.push('ফাস্ট');
  const title = `${titleParts.join(' · ')} (${players} জন)`;

  return {
    title, format, mode, variant, win_rule,
    bracket_size: players, max_players: players,
    min_players: Math.max(2, mode === '3p' ? 3 : (mode === '4p' || mode === '2v2') ? 4 : Math.min(4, players)),
    group_count, advance_per_group: 2,
    entry_fee, prize_pool, prize_split: [50, 30, 20],
    round_minutes: round_minutes >= 5 ? round_minutes : 0,
    checkin_minutes: 5, third_place: mode === '1v1',
    starts_in_minutes, duration_hours: format === 'worldcup' ? 24 : 12,
    summary_bn: `✨ ${format === 'worldcup' ? `বিশ্বকাপ (${group_count} গ্রুপ)` : format === 'leaderboard' ? 'লিডারবোর্ড' : 'নকআউট'} · ${mode} · ${players} জন · এন্ট্রি ${entry_fee > 0 ? entry_fee : 'ফ্রি'} · প্রাইজ ${prize_pool} কয়েন`,
  };
}
async function askAiTourneyPlan(prompt) {
  try {
    if (sb && sb.functions) {
      const { data, error } = await sb.functions.invoke('ai-tourney-plan', { body: { prompt } });
      if (!error && data && data.ok && data.plan) {
        return { plan: data.plan, engine: 'gemini', usage: data.usage };
      }
    }
  } catch {}
  return { plan: localAiTourneyPlan(prompt), engine: 'local' };
}

function editTournament(t) {
  const isNew = !t;
  const now = new Date();
  const toLocal = d => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
  const x = t || {
    id: null, title: '', format: 'worldcup', mode: '1v1', variant: 'classic', win_rule: 'classic',
    group_count: 2, advance_per_group: 2,
    entry_fee: 50, prize_pool: 1000, prize_split: [50, 30, 20], max_players: 16, bracket_size: 16,
    min_players: 4, round_minutes: 0, checkin_minutes: 5, third_place: true,
    starts_at: new Date(now.getTime() + 3600e3).toISOString(), ends_at: new Date(now.getTime() + 864e5).toISOString(), status: 'open',
  };
  $('#modal-card').classList.add('wide');
  modal(`<h3>🏆 ${isNew ? 'নতুন টুর্নামেন্ট' : 'টুর্নামেন্ট এডিট'}</h3>
    <div class="td-form-grid">
      <div class="ai-planner-box">
        <div class="ai-pl-head"><b>🤖 AI-কে বলো (Auto Setup)</b><span class="ai-pl-tag" id="ai-pl-tag">⚡ লো-টোকেন · Gemini / Local</span></div>
        <div class="ai-pl-row">
          <input id="ai-pl-in" placeholder="যেমন: শুক্রবার রাত ৯টায় 16 জনের 2v2 বিশ্বকাপ, এন্ট্রি 50, প্রাইজ 2000">
          <button type="button" class="primary" id="ai-pl-go">✨ সাজিয়ে দাও</button>
        </div>
        <div class="ai-pl-presets">${AI_PRESETS.map((p, i) => `<button type="button" data-ai-pre="${i}">${esc(p.label)}</button>`).join('')}</div>
        <div class="ai-pl-out hidden" id="ai-pl-out"></div>
      </div>

      <label class="full">নাম<input id="mt-title" value="${esc(x.title)}" placeholder="যেমন: লুডু আড্ডা বিশ্বকাপ ২০২৬"></label>
      <label>ফরম্যাট<select id="mt-fmt">${Object.entries(TR_FMT).map(([k, v]) => `<option value="${k}" ${k === (x.format || 'leaderboard') ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label>স্ট্যাটাস<select id="mt-st"><option value="draft" ${x.status === 'draft' ? 'selected' : ''}>ড্রাফট</option><option value="open" ${x.status === 'open' ? 'selected' : ''}>খোলা (Open)</option><option value="live" ${x.status === 'live' ? 'selected' : ''}>লাইভ (Live)</option></select></label>

      <label id="mt-mode-lbl">খেলার মোড<select id="mt-mode">${Object.entries(TR_MODE).map(([k, v]) => `<option value="${k}" ${k === x.mode ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label>খেলার ধরন (Variant)<select id="mt-var">${Object.entries(TR_VAR).map(([k, v]) => `<option value="${k}" ${k === (x.variant || 'classic') ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label id="mt-win-lbl">জয়ের নিয়ম<select id="mt-win">${Object.entries(TR_WIN).map(([k, v]) => `<option value="${k}" ${k === (x.win_rule || 'classic') ? 'selected' : ''}>${v}</option>`).join('')}</select></label>
      <label id="mt-max-lbl">সর্বোচ্চ খেলোয়াড়<input id="mt-max" type="number" min="2" max="1000" value="${x.max_players || 16}"></label>

      <div id="mt-ko-box" class="full td-form-grid" style="padding:12px;border-radius:14px;background:#ffffff08;border:1px solid #fbbf2444">
        <label>মোট প্লেয়ার সিট<select id="mt-bs">${[4, 6, 8, 9, 12, 16, 24, 32, 64].map(v => `<option value="${v}" ${v === (x.bracket_size || 8) ? 'selected' : ''}>${v} প্লেয়ার</option>`).join('')}</select>
          <span class="td-presets">${[4, 8, 12, 16, 32].map(v => `<button type="button" data-pre-bs="${v}">${v}</button>`).join('')}</span>
        </label>
        <label>সর্বনিম্ন প্লেয়ার (কম হলে অটো রিফান্ড)<input id="mt-min" type="number" min="2" max="64" value="${x.min_players || 4}"></label>
        <label id="mt-gc-lbl">গ্রুপ সংখ্যা (World Cup)<select id="mt-gc">${[[0,'অটো (স্মার্ট)'],[2,'২ গ্রুপ (A, B)'],[4,'৪ গ্রুপ (A–D)'],[8,'৮ গ্রুপ (A–H)']].map(([v,lbl]) => `<option value="${v}" ${v === (x.group_count || 0) ? 'selected' : ''}>${lbl}</option>`).join('')}</select></label>
        <label id="mt-apg-lbl">প্রতি গ্রুপ থেকে নকআউটে যাবে<select id="mt-apg">${[1,2,3].map(v => `<option value="${v}" ${v === (x.advance_per_group || 2) ? 'selected' : ''}>টপ-${v}</option>`).join('')}</select></label>
        <label>প্রতি রাউন্ডের সময় (মিনিট, ০ = হার-জিৎ পর্যন্ত)<input id="mt-rmin" type="number" min="0" max="1440" value="${x.round_minutes ?? 0}" placeholder="০ = শেষ না হওয়া পর্যন্ত">
          <span class="td-presets"><button type="button" data-pre-rmin="0">♾️ সময়সীমা নেই</button><button type="button" data-pre-rmin="15">১৫ মিঃ</button><button type="button" data-pre-rmin="30">৩০ মিঃ</button></span>
        </label>
        <label>চেক-ইন টাইম / Walkover (মিনিট)<input id="mt-cmin" type="number" min="1" max="60" value="${x.checkin_minutes || 5}"></label>
        <label class="chk"><input id="mt-t3" type="checkbox" ${x.third_place !== false ? 'checked' : ''}> ৩য় স্থান প্লে-অফ ম্যাচ চালু</label>
        <label class="chk"><input id="mt-rtimer" type="checkbox" ${x.round_timer ? 'checked' : ''}> ⏱️ ম্যাচের ভেতরে "রাউন্ড বাকি" টাইমার দেখাও</label>
        <label class="chk full" id="mt-tinv-lbl"><input id="mt-tinv" type="checkbox" ${x.allow_team_invite !== false ? 'checked' : ''}> 🤝 2v2: ফ্রেন্ড লিস্ট থেকে পার্টনার ইনভাইট করে টিম বানানো চালু</label>
      </div>

      <label>এন্ট্রি ফি (কয়েন, ০ = ফ্রি)<input id="mt-fee" type="number" min="0" max="100000" value="${x.entry_fee}">
        <span class="td-presets"><button type="button" data-pre-fee="0">ফ্রি</button><button type="button" data-pre-fee="50">৫০</button><button type="button" data-pre-fee="100">১০০</button><button type="button" data-pre-fee="500">৫০০</button></span>
      </label>
      <label>প্রাইজ পুল (কয়েন)<input id="mt-prize" type="number" min="0" max="10000000" value="${x.prize_pool}"></label>
      <label class="full">প্রাইজ ভাগ % (১ম,২য়,৩য়)<input id="mt-split" value="${esc((x.prize_split || [50, 30, 20]).join(','))}"></label>
      <label>শুরুর সময় (রেজিস্ট্রেশন শেষ)<input id="mt-s" type="datetime-local" value="${toLocal(new Date(x.starts_at))}"></label>
      <label>শেষের সময়<input id="mt-e" type="datetime-local" value="${toLocal(new Date(x.ends_at))}"></label>
    </div>
    <div class="acts"><button id="mt-x">বাতিল</button><button class="primary" id="mt-ok">সেভ</button></div>`, m => {
    const syncFmt = () => {
      const fv = m.querySelector('#mt-fmt').value;
      const isKO = fv === 'knockout' || fv === 'worldcup';
      const isWC = fv === 'worldcup';
      m.querySelector('#mt-ko-box').style.display = isKO ? 'grid' : 'none';
      m.querySelector('#mt-gc-lbl').style.display = isWC ? '' : 'none';
      m.querySelector('#mt-apg-lbl').style.display = isWC ? '' : 'none';
      m.querySelector('#mt-max-lbl').style.display = isKO ? 'none' : '';
      m.querySelector('#mt-win-lbl').classList.toggle('full', isKO);
      const tiLbl = m.querySelector('#mt-tinv-lbl');
      if (tiLbl) tiLbl.style.display = m.querySelector('#mt-mode').value === '2v2' ? '' : 'none';
    };
    m.querySelector('#mt-mode').onchange = syncFmt;
    const applyPlan = (plan, engine, usage) => {
      if (!plan) return;
      if (plan.title) m.querySelector('#mt-title').value = plan.title;
      if (plan.format && TR_FMT[plan.format]) m.querySelector('#mt-fmt').value = plan.format;
      if (plan.mode && TR_MODE[plan.mode]) m.querySelector('#mt-mode').value = plan.mode;
      if (plan.variant && TR_VAR[plan.variant]) m.querySelector('#mt-var').value = plan.variant;
      if (plan.win_rule && TR_WIN[plan.win_rule]) m.querySelector('#mt-win').value = plan.win_rule;
      const bsVal = plan.bracket_size || plan.max_players || 8;
      const bsSel = m.querySelector('#mt-bs');
      if (![...bsSel.options].some(o => +o.value === +bsVal)) bsSel.add(new Option(`${bsVal} প্লেয়ার`, String(bsVal)));
      bsSel.value = String(bsVal);
      m.querySelector('#mt-max').value = plan.max_players || bsVal;
      if (plan.min_players) m.querySelector('#mt-min').value = plan.min_players;
      if (plan.group_count !== undefined) m.querySelector('#mt-gc').value = String([0,2,4,8].includes(+plan.group_count) ? +plan.group_count : 0);
      if (plan.advance_per_group) m.querySelector('#mt-apg').value = String(Math.min(3, Math.max(1, +plan.advance_per_group)));
      if (plan.entry_fee !== undefined) m.querySelector('#mt-fee').value = plan.entry_fee;
      if (plan.prize_pool !== undefined) m.querySelector('#mt-prize').value = plan.prize_pool;
      if (Array.isArray(plan.prize_split) && plan.prize_split.length) m.querySelector('#mt-split').value = plan.prize_split.join(',');
      if (plan.round_minutes !== undefined) m.querySelector('#mt-rmin').value = plan.round_minutes;
      if (plan.checkin_minutes) m.querySelector('#mt-cmin').value = plan.checkin_minutes;
      if (plan.third_place !== undefined) m.querySelector('#mt-t3').checked = !!plan.third_place;
      if (plan.starts_in_minutes) {
        const st = new Date(Date.now() + (+plan.starts_in_minutes) * 60e3);
        const en = new Date(st.getTime() + ((+plan.duration_hours || 24) * 3600e3));
        m.querySelector('#mt-s').value = toLocal(st);
        m.querySelector('#mt-e').value = toLocal(en);
      }
      syncFmt();
      const out = m.querySelector('#ai-pl-out');
      const tag = m.querySelector('#ai-pl-tag');
      if (tag) tag.textContent = engine === 'gemini'
        ? `🤖 Gemini Flash-Lite (${usage?.totalTokenCount || '?'} tokens)`
        : '⚡ ০-টোকেন Local AI';
      if (out) {
        out.classList.remove('hidden');
        out.textContent = plan.summary_bn || 'সব ঘর AI সাজিয়ে দিয়েছে — চেক করে সেভ করো!';
      }
    };
    m.querySelector('#mt-fmt').onchange = syncFmt;
    syncFmt();
    m.querySelectorAll('[data-ai-pre]').forEach(b => b.onclick = () => {
      const p = AI_PRESETS[+b.dataset.aiPre];
      if (!p) return;
      m.querySelector('#ai-pl-in').value = p.prompt;
      applyPlan(localAiTourneyPlan(p.prompt), 'local');
    });
    m.querySelector('#ai-pl-go').onclick = async () => {
      const q = m.querySelector('#ai-pl-in').value.trim();
      if (!q) { toast('আগে বলো কেমন টুর্নামেন্ট চাও', true); return; }
      const goBtn = m.querySelector('#ai-pl-go');
      goBtn.disabled = true; goBtn.textContent = 'ভাবছি…';
      const res = await askAiTourneyPlan(q);
      applyPlan(res.plan, res.engine, res.usage);
      goBtn.disabled = false; goBtn.textContent = '✨ সাজিয়ে দাও';
    };
    m.querySelectorAll('[data-pre-bs]').forEach(b => b.onclick = () => { m.querySelector('#mt-bs').value = b.dataset.preBs; });
    m.querySelectorAll('[data-pre-fee]').forEach(b => b.onclick = () => { m.querySelector('#mt-fee').value = b.dataset.preFee; });
    m.querySelectorAll('[data-pre-rmin]').forEach(b => b.onclick = () => { m.querySelector('#mt-rmin').value = b.dataset.preRmin; });
    m.querySelector('#mt-x').onclick = closeModal;
    m.querySelector('#mt-ok').onclick = async () => {
      const split = m.querySelector('#mt-split').value.split(',').map(v => Math.max(0, +v.trim() || 0)).filter((_, i) => i < 10);
      const fmt = m.querySelector('#mt-fmt').value;
      const isKO = fmt === 'knockout' || fmt === 'worldcup';
      const bs = +m.querySelector('#mt-bs').value || 8;
      try {
        const res = await rpc('admin_save_tournament', {
          p_id: x.id || null,
          p_title: m.querySelector('#mt-title').value.trim(),
          p_mode: m.querySelector('#mt-mode').value,
          p_entry_fee: +m.querySelector('#mt-fee').value,
          p_prize_pool: +m.querySelector('#mt-prize').value,
          p_prize_split: split.length ? split : [50, 30, 20],
          p_max_players: isKO ? bs : +m.querySelector('#mt-max').value,
          p_starts_at: new Date(m.querySelector('#mt-s').value).toISOString(),
          p_ends_at: new Date(m.querySelector('#mt-e').value).toISOString(),
          p_status: m.querySelector('#mt-st').value,
          p_format: fmt,
          p_bracket_size: bs,
          p_min_players: +m.querySelector('#mt-min').value || 4,
          p_round_minutes: Math.max(0, parseInt(m.querySelector('#mt-rmin').value, 10) || 0),
          p_checkin_minutes: +m.querySelector('#mt-cmin').value || 5,
          p_third_place: !!m.querySelector('#mt-t3').checked,
          p_round_timer: !!m.querySelector('#mt-rtimer').checked,
          p_variant: m.querySelector('#mt-var').value,
          p_win_rule: m.querySelector('#mt-win').value,
          p_group_count: fmt === 'worldcup' ? (+m.querySelector('#mt-gc').value || 0) : 0,
          p_advance_per_group: fmt === 'worldcup' ? (+m.querySelector('#mt-apg').value || 2) : 2,
          p_allow_team_invite: !!m.querySelector('#mt-tinv')?.checked,
        });
        if (!res.ok) { toast('ভুল তথ্য: ' + res.reason, true); return; }
        closeModal(); toast('টুর্নামেন্ট সেভ হয়েছে'); loadTournaments();
      } catch (e) { toast(e.message || String(e), true); }
    };
  });
}
if ($('#btn-new-tourney')) $('#btn-new-tourney').onclick = () => editTournament(null);
LOAD.tournaments = loadTournaments;

boot();
