// v60: the recorded fun lines. Each game moment has a few takes per language (src/voicepack.js);
// one is picked at random, never the same take twice in a row. Only one line plays at a time,
// lines keep a gap between them, and an important moment (a win, a capture) can cut in over a small one.
import { PACK, WORDS } from './voicepack.js?v=130';
import { audioCtx, bus, settings } from './audio.js?v=130';

// a moment with no take in this language uses the closest one
const FALLBACK = { one_left: 'home', comeback: 'win', six_streak: 'six', good_move: 'capture', hurry_2: 'hurry_1' };
// higher wins; a line only cuts in over one that is well below it
const PRIO = {
  win: 100, lose: 100, comeback: 100, captured: 90, capture: 88, good_move: 86, one_left: 75, home: 72,
  need_1: 66, need_2: 66, need_3: 66, need_4: 66, need_5: 66, need_6: 66, near_win: 64,
  six_streak: 60, danger: 58, safe: 55, six: 52, threat: 50, token_out: 46, no_six: 44,
  mistake: 40, brag: 36, hurry_1: 34, hurry_2: 34, start: 30,
};
// the least time between two lines of the same moment, so nothing gets repeated over and over
const COOL = {
  start: 45000,
  six: 20000,
  six_streak: 24000,
  no_six: 30000,
  token_out: 36000,
  capture: 10000,
  good_move: 18000,
  captured: 10000,
  safe: 28000,
  danger: 32000,
  threat: 30000,
  mistake: 35000,
  brag: 28000,
  need: 18000,
  near_win: 40000,
  hurry_1: 36000,
  hurry_2: 40000,
  home: 16000,
};
const GAP = 5200;       // calm quiet breathing room after any normal line so voices never feel spammy
const HIGH_GAP = 1600;  // minimum gap even for big moments (except win/lose/comeback)
// v75: each AI at the table speaks the same recordings in its own voice, changed only a little so it stays
// natural: the first AI is the recording as it is, the second a little deeper and heavier, the third a
// little thinner and quicker. rate moves pitch and pace together; the shelf gives the weight or the brightness.
export const VOICES = [
  { rate: 1, shelf: null },
  { rate: 0.91, shelf: { type: 'lowshelf', freq: 260, gain: 4 } },
  { rate: 1.09, shelf: { type: 'highshelf', freq: 3200, gain: 3 } },
];
// the chain for one line: source -> (shelf) -> gain -> out
function voiceChain(ctx, src, v, vol) {
  const V = VOICES[v] || VOICES[0];
  src.playbackRate.value = V.rate;
  const g = ctx.createGain();
  g.gain.value = vol;
  if (V.shelf && ctx.createBiquadFilter) {
    const f = ctx.createBiquadFilter();
    f.type = V.shelf.type; f.frequency.value = V.shelf.freq; f.gain.value = V.shelf.gain;
    src.connect(f); f.connect(g);
  } else src.connect(g);
  g.connect(bus.master || ctx.destination);
  return V.rate;
}

let lang = 'bn';
const bufs = new Map(), loading = new Map(), lastTake = {}, lastAt = {}, decks = {};
let cur = null, curPrio = 0, busyUntil = 0, endAt = 0;

// Round-robin shuffle bag: plays every clip in a category once before repeating any clip!
function nextFromDeck(lk, total) {
  if (total <= 1) return 0;
  let d = decks[lk];
  if (!d || !d.length || d.some(i => i >= total)) {
    d = Array.from({ length: total }, (_, i) => i);
    for (let i = d.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [d[i], d[j]] = [d[j], d[i]];
    }
    // Avoid repeating the clip that just played at the end of the previous cycle
    if (lastTake[lk] != null && d[d.length - 1] === lastTake[lk]) {
      [d[0], d[d.length - 1]] = [d[d.length - 1], d[0]];
    }
    decks[lk] = d;
  }
  return d.pop();
}

export function setFunLang(l) { if (PACK[l] && l !== lang) { lang = l; _preDone = false; bufs.clear(); loading.clear(); } }

// which language and moment actually has takes: Hindi falls back to Urdu, which sounds the same when spoken
function find(ev) {
  const chain = [ev];
  for (let e = ev; FALLBACK[e];) { e = FALLBACK[e]; chain.push(e); }
  const langs = lang === 'hi' ? ['hi', 'ur'] : [lang];
  for (const L of langs) for (const e of chain) if (PACK[L] && PACK[L][e] && PACK[L][e].length) return [L, e];
  return null;
}
export function has(ev) { return !!find(ev); }
/** The recorded lines are on and this language has them (the AI players then speak with them). */
export function active() { return on() && !!PACK[lang === 'hi' ? 'hi' : lang]; }

const url = (L, e, i) => `voice/${L}/${e}_${i + 1}.mp3`;
// v157: LRU cap prevents unbounded decoded PCM AudioBuffer RAM growth on budget phones (24 hot clips kept instant)
const MAX_BUFS = 24;
function bufPut(u, b) {
  if (bufs.has(u)) bufs.delete(u);
  bufs.set(u, b);
  while (bufs.size > MAX_BUFS) {
    const oldest = bufs.keys().next().value;
    bufs.delete(oldest);
  }
}
function load(u) {
  if (bufs.has(u)) {
    const hit = bufs.get(u);
    bufs.delete(u); bufs.set(u, hit);
    return Promise.resolve(hit);
  }
  if (loading.has(u)) return loading.get(u);
  const ctx = audioCtx();
  if (!ctx) return Promise.resolve(null);
  const p = fetch(u).then(r => r.ok ? r.arrayBuffer() : null)
    .then(a => a && new Promise((res, rej) => ctx.decodeAudioData(a, res, rej)))
    .then(b => { if (b) bufPut(u, b); loading.delete(u); return b || null; })
    .catch(() => { loading.delete(u); return null; });
  loading.set(u, p);
  return p;
}
// v139: Bangla-only viral meme reaction clips (strictly plays ONLY when lang === 'bn')
export const BN_MEMES = {
  meme_capture:    'ও আমার মা গো!',
  meme_six_streak: 'মুরুব্বি মুরুব্বি, উঁহু উঁহু!',
  meme_natok:      'নাটক কম করো, প্রিয়!',
  meme_danger:     'প্লিজ আমাকে ক্ষমা করে দাও!',
  meme_win:        'এটাই বাস্তব!',
  meme_captured:   'রাগ করলা?',
  meme_fun:        'ঐ কিরে, মধু! মধু!',
  meme_tease:      'আহা নারী, কত সুন্দর অভিনয় করে!',
  meme_no_six:     'চাচা, হেনা কোথায়?',
  meme_start:      'এই, তোমরা কেমন আছো?',
  meme_hurry:      'চিল্লাইয়া মার্কেট পাওয়া যাইবো!',
  meme_mistake:    'আমি কি একবার বলছি আমি নির্দোষ?',
  meme_lose:       'তখন আমার আবেগে কাজ করছিল!',
};
const memeUrl = k => `voice/bn/${k}.mp3?v=139`;

/** Play a Bangla-only viral meme dialogue for the current Ludo situation. */
export async function sayMeme(key, { prio = 85, cool = 14000, chance = 1, late = 1100, voice = 0, onPlay } = {}) {
  if (lang !== 'bn' || !on() || !BN_MEMES[key]) return false;
  if (Math.random() > chance) return false;
  const now = performance.now();
  if (lastAt[key] && now - lastAt[key] < cool) return false;
  if (now < busyUntil && prio < curPrio + 15) return false;
  if (now >= busyUntil && now - endAt < 1200 && prio < 88) return false;
  if (typeof speechSynthesis !== 'undefined' && speechSynthesis.speaking) {
    if (prio < 80) return false;
    try { speechSynthesis.cancel(); } catch {}
  }
  lastAt[key] = now;
  const t0 = performance.now();
  const buf = await load(memeUrl(key));
  if (!buf || performance.now() - t0 > late || !on() || lang !== 'bn') return false;
  const ctx = audioCtx();
  if (!ctx) return false;
  if (performance.now() < busyUntil && prio < curPrio + 15) return false;
  stop();
  const src = ctx.createBufferSource();
  src.buffer = buf;
  const rate = voiceChain(ctx, src, voice, Math.max(0, Math.min(1.4, (settings.sfxVol ?? 1) * 1.18)));
  src.start();
  const ms = buf.duration * 1000 / rate;
  if (window.__fvlog) window.__fvlog.push(`bn/${key}`);
  cur = src; curPrio = prio;
  busyUntil = performance.now() + ms;
  endAt = busyUntil;
  src.onended = () => { if (cur === src) { cur = null; curPrio = 0; } };
  const words = BN_MEMES[key];
  try { onPlay && onPlay({ ev: key, words, ms }); } catch {}
  return { ev: key, words };
}

/** Smart lazy idle preload: fetches only core starter/action clips gently so initial load stays superfast! */
let _preDone = false;
export function preload() {
  if (!on() || _preDone) return;
  _preDone = true;
  const run = () => {
    if (!on()) return;
    const list = [];
    const langs = lang === 'hi' ? ['hi', 'ur'] : [lang];
    const core = ['start', 'six', 'capture', 'captured', 'win', 'lose'];
    for (const L of langs) {
      for (const e of core) {
        const arr = PACK[L] && PACK[L][e];
        if (arr && arr.length) list.push(url(L, e, 0));
      }
    }
    if (lang === 'bn') list.push(memeUrl('meme_start'), memeUrl('meme_capture'), memeUrl('meme_captured'));
    let k = 0;
    const next = () => { if (k < list.length) load(list[k++]).then(next); };
    for (let n = 0; n < 2; n++) next();
  };
  if (typeof requestIdleCallback === 'function') requestIdleCallback(run, { timeout: 2500 });
  else setTimeout(run, 1400);
}

const on = () => settings.funVoice !== false && settings.sfxOn;
/** A line is playing (the AI players keep quiet meanwhile). */
export function busy() { return performance.now() < busyUntil; }
export function stop() { try { cur && cur.stop(); } catch {} cur = null; busyUntil = 0; curPrio = 0; endAt = 0; }

/** v65: say one given take (a watcher's cheer). It waits for nothing: if a line is playing it is skipped. */
export async function sayTake(L, e, i) {
  if (!on() || !PACK[L] || !PACK[L][e] || !PACK[L][e][i]) return false;
  if (performance.now() < busyUntil) return false;
  if (typeof speechSynthesis !== 'undefined' && speechSynthesis.speaking) return false;
  const buf = await load(url(L, e, i));
  const ctx = audioCtx();
  if (!buf || !ctx || !on() || performance.now() < busyUntil) return false;
  stop();
  const src = ctx.createBufferSource();
  src.buffer = buf;
  const g = ctx.createGain();
  g.gain.value = Math.max(0, Math.min(1.4, (settings.sfxVol ?? 1) * 1.05));
  src.connect(g); g.connect(bus.master || ctx.destination);
  src.start();
  if (window.__fvlog) window.__fvlog.push(`cheer ${L}/${e}_${i + 1}`);
  cur = src; curPrio = 60;
  busyUntil = endAt = performance.now() + buf.duration * 1000;
  src.onended = () => { if (cur === src) { cur = null; curPrio = 0; } };
  return true;
}

// v140: Bangla meme clips are pooled TOGETHER with all original voice/bn clips in every matching category
// and rotated via a shuffle bag (never hijacking or silencing the original voices!).
const BN_MEME_EVENTS = {
  start:      ['meme_start'],
  six:        ['meme_fun'],
  six_streak: ['meme_six_streak'],
  no_six:     ['meme_no_six'],
  token_out:  ['meme_fun'],
  capture:    ['meme_capture'],
  good_move:  ['meme_fun'],
  captured:   ['meme_captured'],
  brag:       ['meme_natok', 'meme_tease'],
  danger:     ['meme_danger'],
  mistake:    ['meme_mistake'],
  home:       ['meme_fun'],
  near_win:   ['meme_hurry'],
  hurry_1:    ['meme_hurry'],
  win:        ['meme_win'],
  lose:       ['meme_lose'],
};
function poolFor(L, e) {
  const base = (PACK[L] && PACK[L][e]) || [];
  const bw = (WORDS[L] && WORDS[L][e]) || [];
  const list = base.map((_, i) => ({ u: url(L, e, i), w: bw[i] || '', tag: `${L}/${e}_${i + 1}` }));
  if (L === 'bn' && BN_MEME_EVENTS[e]) {
    for (const mk of BN_MEME_EVENTS[e]) {
      if (BN_MEMES[mk]) list.push({ u: memeUrl(mk), w: BN_MEMES[mk], tag: `bn/${mk}` });
    }
  }
  return list;
}

/**
 * Say the line for this moment, maybe. chance: how often it is said at all; a line too late to fit
 * the moment (still loading after `late` ms) is dropped instead of playing out of place.
 * v140: uses round-robin shuffle bag per category so ALL original + meme clips take turns evenly
 * with calm breathing gaps so it never feels repetitive or annoying.
 */
export async function say(ev, { chance = 1, late = 900, cool, onPlay, voice = 0, take = null } = {}) {
  if (window.__fvsure) chance = 1;   // tests only
  if (!on() || Math.random() > chance) return false;
  const f = find(ev);
  if (!f) return false;
  const [L, e] = f;
  const now = performance.now();
  const ck = ev.startsWith('need_') ? 'need' : ev;
  const cd = cool ?? COOL[ck] ?? 0;
  if (lastAt[ck] && now - lastAt[ck] < cd) return false;
  const p = PRIO[ev] || 30;
  if (now < busyUntil && p < curPrio + 25) return false;
  if (now >= busyUntil) {
    const gapNeeded = p >= 98 ? 0 : p >= 80 ? HIGH_GAP : GAP;
    if (gapNeeded && now - endAt < gapNeeded) return false;
  }
  if (typeof speechSynthesis !== 'undefined' && speechSynthesis.speaking) { if (p < 80) return false; try { speechSynthesis.cancel(); } catch {} }
  const pool = poolFor(L, e);
  if (!pool.length) return false;
  const lk = L + '/' + e;
  const i = (take != null && take >= 0 && take < pool.length) ? take : nextFromDeck(lk, pool.length);
  const pick = pool[i];
  lastAt[ck] = now;   // counted even if it ends up too late, so a missed moment isn't said later
  const t0 = performance.now();
  const buf = await load(pick.u);
  if (!buf || performance.now() - t0 > late || !on()) return false;
  const ctx = audioCtx();
  if (!ctx) return false;
  if (performance.now() < busyUntil && p < curPrio + 25) return false;
  stop();
  lastTake[lk] = i;
  const src = ctx.createBufferSource();
  src.buffer = buf;
  const rate = voiceChain(ctx, src, voice, Math.max(0, Math.min(1.4, (settings.sfxVol ?? 1) * 1.15)));
  src.start();
  const ms = buf.duration * 1000 / rate;
  if (window.__fvlog) window.__fvlog.push(pick.tag + (voice ? ` voice${voice + 1}` : ''));
  cur = src; curPrio = p;
  busyUntil = performance.now() + ms;
  endAt = busyUntil;
  src.onended = () => { if (cur === src) { cur = null; curPrio = 0; } };
  // v63: the words go in the speaking player's bubble, only when the voice is in the game's own language
  const words = L === lang ? pick.w : '';
  try { onPlay && onPlay({ ev: e, words, ms }); } catch {}
  return { ev: e, words };
}
