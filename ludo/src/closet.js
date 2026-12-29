// v42: the dress-up room (সাজঘর). Dice skins, token badges, profile frames and a throw pack.
// They only change how things look; the game is the same for everyone. Prices and who owns
// what live on the server (cosmetics, inventory); this file only knows how each one looks.

const ok = id => typeof id === 'string' && /^[a-z0-9_]{2,24}$/.test(id);

// the badge drawn on a token's head (board units: the head is about 0.48 across)
const EMBLEM = {
  tok_star: '<path d="M0 -0.43 L0.044 -0.32 L0.16 -0.32 L0.068 -0.25 L0.1 -0.14 L0 -0.2 L-0.1 -0.14 L-0.068 -0.25 L-0.16 -0.32 L-0.044 -0.32 Z" fill="#fff" stroke="#0005" stroke-width="0.02"/>',
  tok_heart: '<path d="M0 -0.15 C-0.2 -0.26 -0.18 -0.42 -0.08 -0.42 C-0.03 -0.42 0 -0.38 0 -0.35 C0 -0.38 0.03 -0.42 0.08 -0.42 C0.18 -0.42 0.2 -0.26 0 -0.15 Z" fill="#ff4d7d" stroke="#fff" stroke-width="0.03"/>',
  tok_flower: [0, 72, 144, 216, 288].map(a => `<circle cx="${(0.085 * Math.sin(a * Math.PI / 180)).toFixed(3)}" cy="${(-0.29 - 0.085 * Math.cos(a * Math.PI / 180)).toFixed(3)}" r="0.06" fill="#fff"/>`).join('') + '<circle cx="0" cy="-0.29" r="0.05" fill="#ffd23d"/>',
  tok_moon: '<path d="M0.06 -0.43 A0.14 0.14 0 1 0 0.12 -0.18 A0.11 0.11 0 1 1 0.06 -0.43 Z" fill="#fff6c2" stroke="#0004" stroke-width="0.02"/><circle cx="0.1" cy="-0.36" r="0.02" fill="#fff"/>',
  tok_bolt: '<path d="M0.04 -0.45 L-0.1 -0.27 L-0.01 -0.27 L-0.05 -0.13 L0.11 -0.32 L0.02 -0.32 Z" fill="#ffe14d" stroke="#7a5a00" stroke-width="0.02" stroke-linejoin="round"/>',
  tok_crown: '<path d="M-0.17 -0.5 L-0.17 -0.62 L-0.09 -0.55 L0 -0.67 L0.09 -0.55 L0.17 -0.62 L0.17 -0.5 Z" fill="#ffd23d" stroke="#a87400" stroke-width="0.025" stroke-linejoin="round"/><circle cx="0" cy="-0.67" r="0.03" fill="#ff4d7d"/><circle cx="0" cy="-0.29" r="0.07" fill="#fff9"/>',
};

// 3D solid bevel dice cube shared by Home stage, Game tray, and Closet previews
export const PIPS = { 1: [5], 2: [1, 9], 3: [1, 5, 9], 4: [1, 3, 7, 9], 5: [1, 3, 5, 7, 9], 6: [1, 3, 4, 6, 7, 9] };
export const CUBE = '<div class="cube">'
  + [1, 2, 3, 4, 5, 6].map(n => `<div class="c c${n}"></div>`).join('')
  + '<div class="cm cmx"></div><div class="cm cmy"></div><div class="cm cmz"></div>'
  + [1, 2, 3, 4, 5, 6].map(n => `<div class="f f${n}">` + [1, 2, 3, 4, 5, 6, 7, 8, 9].map(i => `<i${PIPS[n].includes(i) ? ' class="p"' : ''}></i>`).join('') + '</div>').join('')
  + '</div>';

// what each one looks like in the shop
const DIE = c => `<span class="cz-die3d sk-${c}">${CUBE}</span>`;
const PAWN = e => `<svg class="cz-pawn" viewBox="-0.5 -0.75 1 1.15"><path d="M-0.34 0.26 Q-0.36 -0.02 -0.17 -0.12 A0.24 0.24 0 1 1 0.17 -0.12 Q0.36 -0.02 0.34 0.26 Q0 0.4 -0.34 0.26 Z" fill="url(#cz-tok)" stroke="#5b2ad6" stroke-width="0.04"/>${EMBLEM[e] || ''}</svg>`;

export const KIND_TABS = [['dice', '🎲', 'ছক্কা'], ['token', '♟️', 'ঘুটি'], ['board', '🎨', 'বোর্ড'], ['frame', '🖼️', 'ফ্রেম'], ['throws', '🎉', 'প্যাক']];

const BOARD_PREV = {
  board_royal:   ['#5a351c', '#e5b23a', '#f8f2e4', '#d92f38', '#1f9a60', '#ebb014', '#256bd6'],
  board_marble:  ['#cbd5e1', '#e5b23a', '#ffffff', '#e04f5f', '#27ae7b', '#f2bd39', '#3b82e6'],
  board_neon:    ['#0b1026', '#22d3ee', '#151b38', '#ff3b6b', '#00e699', '#ffd43b', '#38bdf8'],
  board_emerald: ['#0a3d2b', '#e5b23a', '#faf3e0', '#d6334a', '#168757', '#f0b429', '#2563eb'],
};
function boardSvg(id) {
  const [frame, trim, mid, r, g, y, b] = BOARD_PREV[id] || BOARD_PREV.board_royal;
  return `<svg class="cz-board" viewBox="0 0 40 40" width="44" height="44" style="border-radius:8px;box-shadow:0 3px 10px #0006">
    <rect width="40" height="40" rx="6" fill="${frame}"/>
    <rect x="2" y="2" width="36" height="36" rx="4.5" fill="${mid}" stroke="${trim}" stroke-width="1.2"/>
    <rect x="3.5" y="3.5" width="13" height="13" rx="2.5" fill="${g}"/>
    <rect x="23.5" y="3.5" width="13" height="13" rx="2.5" fill="${y}"/>
    <rect x="3.5" y="23.5" width="13" height="13" rx="2.5" fill="${r}"/>
    <rect x="23.5" y="23.5" width="13" height="13" rx="2.5" fill="${b}"/>
    <rect x="5.8" y="5.8" width="8.4" height="8.4" rx="1.6" fill="${mid}"/>
    <rect x="25.8" y="5.8" width="8.4" height="8.4" rx="1.6" fill="${mid}"/>
    <rect x="5.8" y="25.8" width="8.4" height="8.4" rx="1.6" fill="${mid}"/>
    <rect x="25.8" y="25.8" width="8.4" height="8.4" rx="1.6" fill="${mid}"/>
    <polygon points="16.5,16.5 23.5,16.5 20,20" fill="${y}"/>
    <polygon points="23.5,16.5 23.5,23.5 20,20" fill="${b}"/>
    <polygon points="16.5,23.5 23.5,23.5 20,20" fill="${r}"/>
    <polygon points="16.5,16.5 16.5,23.5 20,20" fill="${g}"/>
    <circle cx="20" cy="20" r="2.2" fill="${trim}"/>
  </svg>`;
}

export function preview(item, avatar = '🙂') {
  if (!ok(item)) return '';
  if (item.startsWith('dice_')) return DIE(item);
  if (item.startsWith('tok_')) return PAWN(item);
  if (item.startsWith('board_')) return boardSvg(item);
  if (item.startsWith('fr_')) return `<span class="cz-fr" data-fr="${item}">${avatar}</span>`;
  if (item === 'pack_fest') return '<span class="cz-pack">🎆🏆<br>🌈🎁</span>';
  return '❓';
}
export const emblem = id => EMBLEM[id] || '';
export const diceSkin = id => ok(id) && id.startsWith('dice_') ? id : '';
export const frameOf = id => ok(id) && id.startsWith('fr_') ? id : '';
export const boardSkin = id => ok(id) && Object.prototype.hasOwnProperty.call(BOARD_PREV, id) ? id : '';

// set (or clear) a frame on any avatar element
export function setFrame(el, id) {
  if (!el) return;
  const f = frameOf(id);
  if (f) el.dataset.fr = f; else delete el.dataset.fr;
}
// set (or clear) a dice skin on a dice button
export function setDice(el, id) {
  if (!el) return;
  el.classList.remove(...[...el.classList].filter(c => c.startsWith('sk-')));
  const d = diceSkin(id);
  if (d) el.classList.add('sk-' + d);
}

// the throws that come with a pack: [id, label]
export const PACK_THROWS = { pack_fest: [['firework', 'আতশবাজি'], ['trophy', 'ট্রফি'], ['rainbow', 'রংধনু'], ['giftbox', 'উপহার']] };

// clean up what another player says they wear (only known shapes, nothing else)
export function cleanSkins(sk) {
  if (!sk || typeof sk !== 'object') return null;
  const o = {};
  if (diceSkin(sk.d)) o.d = sk.d;
  if (ok(sk.t) && EMBLEM[sk.t]) o.t = sk.t;
  if (frameOf(sk.f)) o.f = sk.f;
  if (boardSkin(sk.b)) o.b = sk.b;
  return Object.keys(o).length ? o : null;
}
