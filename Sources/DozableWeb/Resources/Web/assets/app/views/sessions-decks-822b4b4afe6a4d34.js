// views/sessions-decks — Sessions' third view, Decks (902, the owner's prototype after seven rounds): every session as a
// column, Deckosaurus style, side by side in the page's attention order, each with its header (glyph, name, chip, ONE
// isolation chip, its ⋯) and its LIVE screen; a strip of small pictures to go to one (click, or press and drag to scrub);
// and Focus (F), which gives the whole window to one deck with its action bar on the right (Files, Details).
//
// Rules this module keeps:
//   · The sidebar is hidden while Decks is shown (☰ shows it over the page, the sidebar's own way: `nav-open`); leaving
//     the view or the page puts it back. The view is fixed over the whole window (100dvh).
//   · A deck is made once per session and NEVER moved in the document: moving an element that holds a terminal's frame
//     reloads the frame (the engine and the socket are lost). So the order is taken when Decks opens and kept while it is
//     shown — a session that starts needing you later stays where it is, flagged (" · new", a dot on its tile) until it is
//     the current deck; new sessions join the end. Filters take decks out and put them back in their place.
//   · Live terminals are bounded: only decks on screen get one (an IntersectionObserver on the board), the current deck
//     first, at most LIVE_MAX at once (one in focus); every other deck shows its painted picture (components/
//     session-thumb.js). A sandbox that is not running shows its saved screen, read-only: nothing is woken or started.
//   · Watching first, always: a deck is controlled only by its own Control (or a double-click on its screen, or Return),
//     only when the existing rules allow it (the Mac's `access`, a running session), and only one deck at a time; another
//     deck becoming the current one puts it back to watching.
//   · Files reads only what the dashboard's files routes serve: a sandbox's folder (any phase when shared, while it runs
//     when isolated), and a session on this Mac's own folder (its record's, paths relative to it; listed again by hand).
//     The dashboard reads no file's contents: the viewer says so plainly, and opens a file on the Mac only for a sandbox's
//     shared folder (there is no opener for a session's folder). Nothing is persisted here but the two settings (ui.decks_width, ui.decks_strip); Focus, the
//     focus strip and each deck's action bar are this page's memory only.
// Everything the rows know (their entries, labels, chips, menus, pictures) is views/sessions.js's, handed in as `ctx`.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { bytes, when } from '../core/format-b2e68384da8d2f36.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { isRemote, macName } from '../core/session-9ffd1ff6fb7c6f8a.js';
import { saveSetting, setting, terminalsAllowed } from '../core/settings-1dd31ee086a35147.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { btn } from '../components/button-030d384b64f8d75d.js';
import { showingSession } from '../components/attention-2d57bbfbe2b13d30.js';
import { moreMenu } from '../components/menus-2bfb74f31fa5969c.js';
import { navRail } from '../components/nav-27f3ef70d26a075a.js';
import { pageFailure, toast } from '../components/notices-3070b97612c22653.js';
import { pictureSource } from '../components/session-thumb-0c3c4854d06f8723.js';
import { bootTerm, closeTerminal, focusTerm, newTerm, paintCover } from '../components/terminal-2faaa4c13e313900.js';

const LIVE_MAX = 6;                                  // live terminals at once on the board (the UI's sockets are shared)
const WIDTHS = { desktop: [360, 460, 620], tablet: [420, 520, 700] };
const WIDTH_STEPS = ['narrow', 'medium', 'wide'];
const WIDTH_WORDS = { narrow: 'Narrow', medium: 'Medium', wide: 'Wide' };
const ATT_WORDS = { waiting: 'Waiting on you', 'your-turn': 'Your turn', working: 'Working', idle: 'Idle' };
const MORPH = { slide: 300, grow: 380, side: 220, ease: 'cubic-bezier(0.2, 0, 0, 1)', in: 'cubic-bezier(0.4, 0, 1, 1)', out: 'cubic-bezier(0, 0, 0.2, 1)' };
const ROOT = '/workspace';
const SVG_NS = 'http://www.w3.org/2000/svg';

const dk = { built: false, on: false, ctx: null, app: null, frame: null, bar: null, board: null, groups: null, empty: null, notes: null,
  strip: null, tilescroll: null, tiles: null, tip: null, morph: null, count: null, widthBtn: null, focusBtn: null, fab: null, moveBtn: null,
  slots: null, decks: new Map(), tileEls: new Map(), order: null, needAtOpen: new Set(), prevRank: new Map(), flagged: new Set(),
  list: [], activeKey: null, focus: false, stripOff: false, morphing: false, scrubbing: false, mode: 'desktop', controlling: null, remembered: new Map(),
  io: null, inView: new Set(), liveTimer: null, panels: new Map(), pendingWidth: null, pendingStrip: null, resizeTimer: null, swipe: null,
  wantKey: null, lastIndex: 0, drawn: false, gapEl: null };

// ── entering and leaving ─────────────────────────────────────────────────────────────────────────────────────────────
/// Decks is shown (views/sessions.js): build once, hide the sidebar, take the order afresh at the next draw.
export function decksEnter(root, ctx) {
  dk.ctx = ctx;
  if (!dk.built) build();
  if (dk.app.parentElement !== root) root.append(dk.app);
  if (!dk.on) { dk.order = null; dk.flagged.clear(); dk.prevRank.clear(); }
  dk.on = true;
  dk.app.hidden = false;
  document.body.classList.add('dk-on');
  applyMode();
}
/// Decks is left (another view, or another page): every terminal closed, every picture let go, the sidebar back.
export function decksLeave() {
  if (!dk.on) return;
  dk.on = false;
  if (dk.morphing) endMorph(dk.decks.get(dk.activeKey)?.el, []);
  setFocusClass(false);
  clearTimeout(dk.liveTimer);
  for (const k of [...dk.decks.keys()]) dropDeck(k);
  for (const [k, t] of dk.tileEls) { t.source.drop(); t.el.remove(); dk.tileEls.delete(k); }
  dk.controlling = null;
  dk.inView.clear();
  dk.drawn = false;
  if (dk.app) dk.app.hidden = true;
  document.body.classList.remove('dk-on');
  navRail(false);
}
export function decksOn() { return dk.on; }
/// The page's address names a session (a deep link, an attention card's Open): it becomes the current deck.
export function decksActivate(place, session, mode) {
  const d = [...dk.decks.values()].find((x) => x.e.place === place && x.e.session === session);
  if (!d) { dk.wantKey = place + '/' + session; return; }
  setActive(d.key);
  if (mode === 'interactive') setControl(d.key, true);
}

// ── the frame ────────────────────────────────────────────────────────────────────────────────────────────────────────
function build() {
  const menuBtn = (show, focus) => {
    const b = btn('Show the sidebar', (ev) => { ev.stopPropagation(); navRail(true); }, { small: true, quiet: true, iconOnly: true, icon: 'list' });
    b.dataset.show = show;
    if (focus) b.dataset.focus = focus;
    return b;
  };
  const stepBtn = (dir, show, focus) => {
    const b = btn(dir < 0 ? 'Previous deck' : 'Next deck', () => step(dir), { small: true, quiet: true, iconOnly: true, icon: dir < 0 ? 'chevron-left' : 'chevron-right' });
    b.dataset.show = show;
    if (focus) b.dataset.focus = focus;
    b.dataset.dkStep = String(dir);
    return b;
  };
  dk.count = h('small', { class: 'dk-count' });
  dk.slots = {
    view: h('span', { class: 'dk-slot' }),
    segBar: h('span', { class: 'dk-slot', 'data-show': 'desktop phone' }),
    segStrip: h('span', { class: 'dk-slot', 'data-show': 'tablet', 'data-focus': 'off' }),
    search: h('span', { class: 'dk-slot', 'data-show': 'desktop tablet' }),
  };
  dk.widthBtn = h('button', { type: 'button', class: 'dk-widthbtn', 'data-show': 'desktop tablet', 'data-dk-width': '', on: { click: cycleWidth } },
    widthGlyph(), h('span', { class: 'dk-widthword' }));
  dk.focusBtn = h('button', { type: 'button', class: 'dk-focusbtn', 'data-show': 'desktop', 'aria-pressed': 'false', 'data-dk-focus': '',
    title: 'Focus on one deck (F)', on: { click: () => toggleFocus() } }, icon('maximize-2'), 'Focus', h('kbd', null, 'F'));
  dk.bar = h('header', { class: 'dk-bar' }, menuBtn('desktop phone'), h('h1', { class: 'dk-title-h' }, 'Sessions ', dk.count), dk.slots.view,
    h('span', { class: 'dk-sep', 'data-show': 'desktop' }), dk.slots.segBar, dk.slots.search, h('span', { class: 'dk-grow' }), dk.widthBtn, dk.focusBtn);
  dk.notes = h('div', { class: 'dk-notes' });
  const group = (id) => {
    const label = h('div', { class: 'dk-group-label' });
    const decks = h('div', { class: 'dk-group-decks' });
    return { el: h('div', { class: 'dk-group', 'data-dk-group': id }, label, decks), label, decks };
  };
  dk.groups = { needs: group('needs'), rest: group('rest') };
  dk.empty = h('div', { class: 'dk-empty', hidden: true });
  dk.board = h('main', { class: 'dk-board', 'aria-label': 'Sessions, one deck each' }, dk.groups.needs.el, dk.groups.rest.el, dk.empty);
  dk.board.addEventListener('scroll', markInView, { passive: true });
  dk.board.addEventListener('pointerdown', (ev) => {
    if (dk.focus && dk.mode === 'tablet' && ev.target.closest('.dk-head')) dk.swipe = { x: ev.clientX, y: ev.clientY };
  });
  dk.board.addEventListener('pointerup', (ev) => {
    if (!dk.swipe) return;
    const dx = ev.clientX - dk.swipe.x, dy = ev.clientY - dk.swipe.y;
    dk.swipe = null;
    if (Math.abs(dx) > 60 && Math.abs(dy) < 40) step(dx < 0 ? 1 : -1);
  });
  dk.tiles = h('div', { class: 'dk-tiles' });
  dk.tilescroll = h('div', { class: 'dk-tilescroll', 'data-dk-tiles': '' }, dk.tiles);
  wireScrub();
  dk.moveBtn = btn('Move this strip to the bottom', () => placeStrip(!stripTopPref()), { small: true, quiet: true, iconOnly: true, icon: 'arrow-down' });
  dk.moveBtn.classList.add('dk-move');
  dk.moveBtn.dataset.show = 'desktop';
  dk.moveBtn.dataset.dkMove = '';
  dk.fab = h('button', { type: 'button', class: 'dk-fab', 'data-show': 'tablet', 'aria-pressed': 'false', title: 'Focus on one deck', 'aria-label': 'Focus on one deck',
    on: { click: () => toggleFocus() } }, icon('maximize-2'));
  const stripTog = h('button', { type: 'button', class: 'dk-tog', 'data-show': 'tablet', 'data-focus': 'on', 'data-dk-strip-tog': '', 'aria-pressed': 'true',
    title: 'Show or hide the strip of decks (S)', on: { click: () => setStripOff(!dk.stripOff) } }, icon('layout-template'), 'Strip');
  dk.strip = h('footer', { class: 'dk-strip', 'aria-label': 'All decks', 'data-dk-strip': '' },
    h('div', { class: 'dk-side-l' }, h('span', { class: 'dk-strip-label', 'data-show': 'desktop' }, 'All decks'), menuBtn('tablet', 'off'), dk.slots.segStrip,
      stepBtn(-1, 'phone'), stepBtn(-1, 'tablet', 'on'), stepBtn(1, 'tablet', 'on'), stripTog),
    dk.tilescroll,
    h('div', { class: 'dk-side-r' }, h('span', { class: 'dk-keys', 'data-show': 'desktop' }, h('kbd', null, '←'), ' ', h('kbd', null, '→'), ' step · ',
      h('kbd', null, 'F'), ' focus · ', h('kbd', null, 'Return'), ' control · ', h('kbd', null, 'Esc'), ' back'), dk.moveBtn, stepBtn(1, 'phone'), dk.fab));
  dk.frame = h('div', { class: 'dk-frame' }, dk.bar, dk.notes, dk.strip, dk.board);
  dk.morph = h('div', { class: 'dk-morph', 'aria-hidden': 'true' });
  dk.tip = h('div', { class: 'dk-tip', 'aria-hidden': 'true' });
  dk.app = h('div', { class: 'dk-app', 'data-dk': '', 'data-mode': 'desktop', hidden: true }, dk.frame, dk.morph, dk.tip);
  dk.io = new IntersectionObserver((list) => {
    for (const en of list) {
      const k = en.target.dataset.dkKey;
      if (en.isIntersecting) dk.inView.add(k); else dk.inView.delete(k);
    }
    scheduleLive();
  }, { root: dk.board, threshold: 0.01 });
  document.addEventListener('keydown', onKey);
  addEventListener('resize', () => { clearTimeout(dk.resizeTimer); dk.resizeTimer = setTimeout(() => { if (dk.on) applyMode(); }, 80); });
  dk.built = true;
}
/// The width button's picture: three bars, the one in use filled.
function widthGlyph() {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 20 16');
  svg.setAttribute('class', 'dk-widthsvg');
  svg.setAttribute('aria-hidden', 'true');
  [1.5, 8, 14.5].forEach((x, i) => {
    const r = document.createElementNS(SVG_NS, 'rect');
    for (const [k, v] of Object.entries({ x, y: 2.5, width: 4, height: 11, rx: 1, class: 'w' + (i + 1) })) r.setAttribute(k, String(v));
    svg.append(r);
  });
  return svg;
}

// ── modes: phone (narrow), tablet (a touch screen), desktop ─────────────────────────────────────────────────────────
function autoMode() {
  if (innerWidth < 700) return 'phone';
  return matchMedia('(pointer: coarse)').matches ? 'tablet' : 'desktop';
}
function applyMode() {
  const mode = autoMode();
  dk.mode = mode;
  dk.app.dataset.mode = mode;
  if (mode === 'phone' && dk.focus) setFocusClass(false);
  placeControls();
  applyWidth();
  placeStrip();
  requestAnimationFrame(() => { show(dk.activeKey, false); centreTile(false); });
}
/// The page's shared controls (the view, the filters, the name filter, its notices) live in the deck bar while Decks is
/// shown — the filters in the bottom bar on a tablet. Moved only when they are elsewhere (a move blurs a focused field).
function placeControls() {
  const c = dk.ctx.controls();
  const put = (slot, el) => { if (el && el.parentElement !== slot) slot.append(el); };
  put(dk.slots.view, c.viewSeg);
  put(dk.mode === 'tablet' ? dk.slots.segStrip : dk.slots.segBar, c.segs);
  put(dk.slots.search, c.search);
  put(dk.notes, c.macHint);
  put(dk.notes, c.notes);
}
function widthName() {
  const v = dk.pendingWidth || setting('ui.decks_width', 'medium');
  return WIDTH_STEPS.includes(v) ? v : 'medium';
}
function applyWidth() {
  const w = WIDTHS[dk.mode], name = widthName(), i = WIDTH_STEPS.indexOf(name);
  if (!w) dk.app.style.removeProperty('--deck-w'); else dk.app.style.setProperty('--deck-w', w[i] + 'px');
  dk.widthBtn.dataset.step = String(i);
  dk.widthBtn.querySelector('.dk-widthword').textContent = WIDTH_WORDS[name];
  const next = WIDTH_STEPS[(i + 1) % 3];
  dk.widthBtn.title = 'Deck width: ' + WIDTH_WORDS[name] + ' — click for ' + WIDTH_WORDS[next];
  dk.widthBtn.setAttribute('aria-label', 'Deck width: ' + WIDTH_WORDS[name]);
}
/// ONE button: Narrow → Medium → Wide → Narrow (the setting ui.decks_width; each mode has its own three widths).
function cycleWidth() {
  if (!WIDTHS[dk.mode]) return;
  const next = WIDTH_STEPS[(WIDTH_STEPS.indexOf(widthName()) + 1) % 3];
  dk.pendingWidth = next;
  applyWidth();
  setTimeout(() => { show(dk.activeKey); centreTile(); }, 240);
  saveSetting('ui.decks_width', next).catch((e) => pageFailure('ui.decks_width was not saved: ' + (e.message || e)))
    .finally(() => { dk.pendingWidth = null; if (dk.on) applyWidth(); });
}
function stripTopPref() {
  const v = dk.pendingStrip || setting('ui.decks_strip', 'top');
  return v !== 'bottom';
}
/// The strip: at the top or the bottom with a mouse (ui.decks_strip; its arrow moves it); always at the bottom on a
/// tablet (the thumbs' bar) and a phone.
function placeStrip(top) {
  if (top !== undefined) {
    dk.pendingStrip = top ? 'top' : 'bottom';
    saveSetting('ui.decks_strip', dk.pendingStrip).catch((e) => pageFailure('ui.decks_strip was not saved: ' + (e.message || e)))
      .finally(() => { dk.pendingStrip = null; if (dk.on) placeStrip(); });
  }
  const on = dk.mode === 'desktop' && stripTopPref();
  dk.frame.classList.toggle('strip-top', on);
  const label = on ? 'Move this strip to the bottom' : 'Move this strip to the top';
  dk.moveBtn.title = label;
  dk.moveBtn.setAttribute('aria-label', label);
  requestAnimationFrame(() => { centreTile(false); show(dk.activeKey, false); });
}

// ── drawing ──────────────────────────────────────────────────────────────────────────────────────────────────────────
/// Draw the decks: `live` every session not ended (the page's attention order), `shown` those the filters keep.
export function decksRender(live, shown) {
  if (!dk.on) return;
  placeControls();
  const byKey = new Map(live.map((e) => [e.key, e]));
  if (!dk.order) {                                   // taken once as Decks opens: who needed you then heads the board
    dk.order = live.map((e) => e.key);
    dk.needAtOpen = new Set(live.filter((e) => e.rank <= 1).map((e) => e.key));
    for (const e of live) dk.prevRank.set(e.key, e.rank);
  }
  for (const e of live) if (!dk.order.includes(e.key)) dk.order.push(e.key);
  dk.order = dk.order.filter((k) => byKey.has(k));
  // A session that starts needing you now stays where it is, flagged until it is the current deck.
  for (const e of live) {
    const was = dk.prevRank.get(e.key);
    if (e.rank <= 1 && (was === undefined || was > 1) && !dk.needAtOpen.has(e.key) && e.key !== dk.activeKey) dk.flagged.add(e.key);
    if (e.rank > 1) dk.flagged.delete(e.key);
    dk.prevRank.set(e.key, e.rank);
  }
  const keep = new Set(shown.map((e) => e.key));
  dk.list = dk.order.filter((k) => keep.has(k)).map((k) => byKey.get(k));
  for (const k of [...dk.decks.keys()]) if (!keep.has(k)) dropDeck(k);
  const needs = dk.list.filter((e) => dk.needAtOpen.has(e.key)), rest = dk.list.filter((e) => !dk.needAtOpen.has(e.key));
  placeGroup(dk.groups.needs, needs);
  placeGroup(dk.groups.rest, rest);
  dk.groups.needs.label.replaceChildren(h('b', null, 'Needs you'), ' · ' + needs.length);
  dk.groups.rest.label.textContent = needs.length ? 'Everything else' : '';
  dk.groups.needs.el.hidden = !needs.length;
  dk.groups.rest.el.hidden = !rest.length;
  // The current deck: the one asked for by the address, else the one it was, else the first.
  if (dk.wantKey && dk.decks.has(dk.wantKey)) { dk.activeKey = dk.wantKey; dk.wantKey = null; }
  if (!dk.activeKey || !dk.decks.has(dk.activeKey)) dk.activeKey = dk.list.length ? dk.list[Math.min(dk.lastIndex || 0, dk.list.length - 1)].key : null;
  if (dk.controlling && !dk.decks.has(dk.controlling)) dk.controlling = null;
  dk.list.forEach((e, i) => paintDeck(dk.decks.get(e.key), e, i));
  placeTiles(needs.length);
  dk.empty.hidden = !!dk.list.length;
  if (!dk.list.length) {
    dk.empty.replaceChildren(live.length ? 'No session matches.' : 'No sessions running. In a terminal on ' + macName() + ': doz hold, or doz run @mac -- COMMAND — or open one in a sandbox.',
      ...(live.length && dk.ctx.filtered() ? [' ', btn('Show all', () => dk.ctx.clearFilters(), { small: true })] : []));
  }
  const running = live.filter((e) => e.running).length;
  dk.count.textContent = live.length + ' session' + (live.length === 1 ? '' : 's') + ' · ' + running + ' running';
  markActive();
  markInView();
  centreTile(false);
  if (dk.focus) paintFocusGroups();
  scheduleLive();
  if (!dk.drawn) { dk.drawn = true; requestAnimationFrame(() => show(dk.activeKey, false)); }
}
/// A group's decks in order: a new deck is put before the next one already there; none already there is ever moved.
function placeGroup(g, list) {
  for (let i = list.length - 1; i >= 0; i--) {
    const e = list[i];
    let d = dk.decks.get(e.key);
    if (!d) { d = makeDeck(e); dk.decks.set(e.key, d); }
    if (d.el.parentElement === g.decks) continue;
    let next = null;
    for (let j = i + 1; j < list.length; j++) { const n = dk.decks.get(list[j].key); if (n && n.el.parentElement === g.decks) { next = n.el; break; } }
    g.decks.insertBefore(d.el, next);
    dk.io.observe(d.el);
  }
}
function dropDeck(k) {
  const d = dk.decks.get(k);
  if (!d) return;
  unmount(d);
  d.source.drop();
  dk.io.unobserve(d.el);
  d.el.remove();
  dk.inView.delete(k);
  dk.decks.delete(k);
}

// ── one deck ─────────────────────────────────────────────────────────────────────────────────────────────────────────
function makeDeck(e) {
  const d = { key: e.key, e };
  d.glyph = h('span', { class: 'dk-glyph' });
  d.name = h('span', { class: 'dk-name' });
  d.chip = dk.ctx.chipFor(e);
  d.newTag = h('span', { class: 'dk-new', hidden: true }, 'new');
  d.num = h('span', { class: 'dk-num' });
  d.program = h('span', { class: 'dk-program' });
  d.where = h('span', { class: 'dk-where' });
  d.iso = h('span', { class: 'dk-iso' });
  d.more = h('span', { class: 'dk-more' });
  d.pos = h('span', { class: 'dk-pos' });
  d.stripTog = h('button', { type: 'button', class: 'dk-tog', 'aria-pressed': 'true', title: 'Show or hide the strip of decks (S)', 'data-dk-strip-tog': '',
    on: { click: (ev) => { ev.stopPropagation(); setStripOff(!dk.stripOff); } } }, icon('layout-template'), h('span', { class: 'dk-t' }, 'Decks strip'));
  const exit = h('button', { type: 'button', class: 'dk-exit', title: 'Leave focus (Esc or F)', 'aria-label': 'Leave focus', 'data-dk-exit': '',
    on: { click: (ev) => { ev.stopPropagation(); toggleFocus(false); } } }, icon('x'), h('span', { class: 'dk-t' }, 'Leave focus'), h('kbd', { class: 'dk-t' }, 'Esc'));
  const stepB = (dir) => btn(dir < 0 ? 'Previous deck (←)' : 'Next deck (→)', (ev) => { ev.stopPropagation(); step(dir); },
    { small: true, quiet: true, iconOnly: true, icon: dir < 0 ? 'chevron-left' : 'chevron-right' });
  const tools = h('div', { class: 'dk-focus-tools' }, stepB(-1), d.pos, stepB(1), d.stripTog, exit);
  d.head = h('div', { class: 'dk-head' },
    h('div', { class: 'dk-head-main' }, h('div', { class: 'dk-title' }, d.glyph, d.name, d.chip, d.newTag, d.num),
      h('div', { class: 'dk-meta' }, d.program, h('span', { class: 'dk-dot' }, '·'), d.where, d.iso)),
    tools, d.more);
  // The screen: the painted picture (off screen, or before its terminal is up) or the live terminal, and over a watched one
  // a layer that takes the clicks (choose it; double-click: control it) — the frame itself would swallow them.
  d.canvas = h('canvas', { class: 'tile-paint', 'aria-hidden': 'true' });
  d.note = h('div', { class: 'tile-note', hidden: true });
  d.hit = h('button', { type: 'button', class: 'dk-hit', tabindex: '-1', 'aria-hidden': 'true' }, h('span', { class: 'dk-hint' }, 'Watching · double-click to control'));
  d.hit.addEventListener('click', () => setActive(d.key, { scroll: false }));
  d.hit.addEventListener('dblclick', () => setControl(d.key, true));
  d.host = h('div', { class: 'dk-term' }, d.canvas, d.note, d.hit);
  d.source = pictureSource(d.canvas, (st) => {
    const why = st && st.kind === 'none' ? (st.reason || 'no picture') : '';
    d.note.hidden = !why || !!d.term;
    if (why) d.note.replaceChildren(h('div', { class: 'tile-note-head' }, 'No picture'), h('div', null, why));
  });
  d.viewer = h('section', { class: 'dk-viewer', 'aria-label': 'Files open to read' });
  d.panel = h('aside', { class: 'dk-panel' });
  const railBtn = (id, label, ic) => h('button', { type: 'button', 'aria-pressed': 'false', title: label, 'aria-label': label, 'data-dk-panel': id,
    on: { click: (ev) => { ev.stopPropagation(); const p = panelOf(d.key); p.panel = p.panel === id ? null : id; paintSide(d); } } }, icon(ic));
  d.rail = h('div', { class: 'dk-rail', role: 'toolbar', 'aria-label': 'Panels' }, railBtn('files', 'Files', 'folder'), railBtn('details', 'Details', 'info'));
  d.body = h('div', { class: 'dk-body' }, h('div', { class: 'dk-main' }, d.host, d.viewer), d.panel, d.rail);
  d.modeBox = h('span', { class: 'segmented dk-mode', role: 'group', 'aria-label': 'Watching or controlling' });
  d.made = h('span', { class: 'dk-made' });
  d.el = h('section', { class: 'dk-deck', 'data-dk-key': e.key, 'data-place': e.place, 'data-session': e.session },
    d.head, d.body, h('div', { class: 'dk-foot' }, d.modeBox, d.made));
  d.head.addEventListener('click', (ev) => { if (!ev.target.closest('button, a, .menu')) setActive(d.key, { scroll: !dk.focus }); });
  return d;
}
function attOf(e) {
  const a = e.status && e.status.attention;
  return a === 'waiting' || a === 'your-turn' || a === 'working' ? a : 'idle';
}
function paintDeck(d, e, i) {
  d.e = e;
  const att = attOf(e);
  d.el.dataset.att = att;
  d.el.classList.toggle('is-flagged', dk.flagged.has(e.key));
  d.newTag.hidden = !dk.flagged.has(e.key);
  d.el.setAttribute('aria-label', dk.ctx.labelOf(e));
  const g = dk.ctx.glyphOf(e), old = d.glyph.firstChild;
  const sig = (x) => (x ? (x.getAttribute('data-mark') || x.getAttribute('data-icon') || x.className.baseVal || x.className || '') : null);
  if (!old || sig(g) !== sig(old)) d.glyph.replaceChildren(g);
  d.name.textContent = dk.ctx.labelOf(e);
  d.name.title = dk.ctx.labelOf(e);
  dk.ctx.paintChip(d.chip, e);
  d.num.textContent = i < 9 ? String(i + 1) : '';
  d.program.textContent = e.program;
  d.where.textContent = e.where;
  d.where.title = e.whereTitle;
  d.iso.replaceChildren(...dk.ctx.isoChips(e));
  d.made.textContent = e.madeBy;
  d.pos.textContent = (i + 1) + ' of ' + dk.list.length;
  d.stripTog.setAttribute('aria-pressed', dk.stripOff ? 'false' : 'true');
  if (!d.more.querySelector('.menu:not([hidden])')) {
    d.more.replaceChildren(moreMenu('More for ' + e.session, dk.ctx.items(e, (mode) => { setActive(d.key, { scroll: false }); setControl(d.key, mode === 'interactive'); }),
      { small: true, data: { dkMore: e.key } }).el);
  }
  paintMode(d);
  // A sandbox that came to run (or stopped) under a live deck: its terminal again, live or its saved screen.
  if (d.term && d.termRunning !== e.running) unmount(d);
  if (!d.term) { d.canvas.hidden = false; d.source.want(dk.ctx.pictureSpec(e)); }
  if (!terminalsAllowed()) { d.note.hidden = false; d.note.replaceChildren(h('div', { class: 'tile-note-head' }, 'Terminals are off'), h('div', null, 'in this dashboard (ui.terminals)')); }
  // Details follow the session; the Files tree is drawn again only by its own clicks (a refresh keeps its scroll).
  if (dk.focus && d.key === dk.activeKey && panelOf(d.key).panel === 'details') paintSide(d);
}
/// Watch | Control: Control only as the rules allow (the reason in its title), and only one deck at a time.
function paintMode(d) {
  const why = dk.ctx.controlWhy(d.e), on = dk.controlling === d.key;
  d.el.classList.toggle('is-controlling', on);
  d.hit.hidden = on;
  const seg = (id, label, ic, active, disabled, title) => h('button', { type: 'button', class: 'seg' + (active ? ' active' : ''), 'aria-pressed': active ? 'true' : 'false',
    'data-dk-mode': id, disabled: disabled || null, title: title || null,
    on: { click: (ev) => { ev.stopPropagation(); setActive(d.key, { scroll: false }); setControl(d.key, id === 'interactive'); } } }, icon(ic), label);
  d.modeBox.replaceChildren(seg('watch', 'Watch', 'eye', !on, false, 'Read-only: nothing you type reaches it'),
    seg('interactive', 'Control', 'terminal', on, !!why && !on, why || 'Attached: what you type reaches the program'));
}

// ── live terminals: only decks on screen, the current one first, at most LIVE_MAX ────────────────────────────────────
function scheduleLive() {
  clearTimeout(dk.liveTimer);
  dk.liveTimer = setTimeout(syncLive, dk.scrubbing ? 400 : 200);
}
function syncLive() {
  if (!dk.on || dk.scrubbing || dk.morphing) { if (dk.on && !dk.scrubbing && dk.morphing) scheduleLive(); return; }
  const want = new Set();
  if (terminalsAllowed()) {
    const cap = dk.focus ? 1 : LIVE_MAX;
    const act = dk.activeKey;
    if (act && dk.decks.has(act) && (dk.focus || dk.inView.has(act))) want.add(act);
    if (!dk.focus) for (const e of dk.list) { if (want.size >= cap) break; if (dk.inView.has(e.key)) want.add(e.key); }
  }
  for (const d of dk.decks.values()) {
    const mode = dk.controlling === d.key ? 'interactive' : 'watch';
    if (!want.has(d.key)) { unmount(d); continue; }
    if (d.term && d.termMode !== mode) unmount(d);
    if (!d.term) mount(d, mode);
  }
}
function mount(d, mode) {
  const e = d.e;
  const t = newTerm(e.place, e.session, mode);
  t.grid = true;                                     // never a tab of a sandbox's page
  if (e.kind === 'sandbox' && !e.running) t.saved = { savedAt: null, reason: e.sbx.phaseLabel };
  d.term = t; d.termMode = mode; d.termRunning = e.running;
  d.source.want(null);
  d.canvas.hidden = true;
  d.note.hidden = true;
  d.host.insertBefore(t.els.wrap, d.hit);
  paintCover(t);
  d.el.classList.add('is-live');
  bootTerm(t, setting('ui.terminal_font_size', 13)).then((ok) => { if (ok && mode === 'interactive' && d.term === t) focusTerm(t); });
}
function unmount(d) {
  if (!d.term) return;
  closeTerminal(d.term.id);
  d.term = null;
  d.el.classList.remove('is-live');
  if (dk.on && d.el.isConnected) { d.canvas.hidden = false; d.source.want(dk.ctx.pictureSpec(d.e)); }
}
/// A deck you controlled is controlled again when you come back to it — for CONTROL_KEPT_MS after you last left it (only
/// one deck is ever attached: the current one). Watch forgets it; so does the timer, and a deck the rules no longer let
/// you control (its sandbox asleep, the Mac's sessions watch-only from this browser).
const CONTROL_KEPT_MS = 15 * 60 * 1000;
function controlRemembered(d) {
  const at = dk.remembered.get(d.key);
  if (!at) return false;
  if (Date.now() - at > CONTROL_KEPT_MS || dk.ctx.controlWhy(d.e)) { dk.remembered.delete(d.key); return false; }
  return true;
}
/// Control a deck (`on`), or watch it again. Refused as the rules say, with why.
function setControl(key, on) {
  const d = dk.decks.get(key);
  if (!d) return;
  if (on) {
    const why = dk.ctx.controlWhy(d.e);
    if (why) { toast(why, true); return; }
    if (dk.controlling === key) { if (d.term) focusTerm(d.term); return; }
  } else if (dk.controlling !== key) return;
  const was = dk.controlling && dk.decks.get(dk.controlling);
  dk.controlling = on ? key : null;
  if (on) dk.remembered.set(key, Date.now()); else dk.remembered.delete(key);
  if (was) paintMode(was);
  paintMode(d);
  syncLive();
  if (!d.term && on) mount(d, 'interactive');       // off screen and asked for: it is the current one now
}

// ── the current deck ─────────────────────────────────────────────────────────────────────────────────────────────────
function indexOf(key) { return dk.list.findIndex((e) => e.key === key); }
function step(dir) { const i = indexOf(dk.activeKey); setActive(dk.list[Math.max(0, Math.min(dk.list.length - 1, i + dir))]?.key, { smooth: !dk.scrubbing }); }
function setActive(key, { scroll = true, smooth = true } = {}) {
  if (!key || !dk.decks.has(key)) return;
  if (dk.controlling && dk.controlling !== key) {
    const was = dk.decks.get(dk.controlling);
    dk.remembered.set(dk.controlling, Date.now());   // left in control: it is controlled again when you come back
    dk.controlling = null;
    if (was) paintMode(was);
  }
  if (dk.controlling !== key && controlRemembered(dk.decks.get(key))) { dk.controlling = key; paintMode(dk.decks.get(key)); }
  const from = indexOf(dk.activeKey), to = indexOf(key);
  dk.activeKey = key;
  dk.lastIndex = to;
  if (dk.flagged.delete(key)) { const d = dk.decks.get(key); d.el.classList.remove('is-flagged'); d.newTag.hidden = true; paintTile(key); }
  markActive();
  centreTile();
  if (dk.focus) {
    const d = dk.decks.get(key);
    d.el.style.setProperty('--from', (Math.sign(to - from) * 48) + 'px');
    paintFocusGroups();
    paintSide(d);
    showingSession(d.e.place, d.e.session);
  }
  if (scroll) show(key, smooth);
  scheduleLive();
}
function markActive() {
  for (const d of dk.decks.values()) d.el.classList.toggle('is-active', d.key === dk.activeKey);
  for (const [k, t] of dk.tileEls) t.el.classList.toggle('is-active', k === dk.activeKey);
}
/// Scroll the board so the deck sits at its left edge (in focus the deck is the window: nothing to scroll).
function show(key, smooth = true) {
  const d = key && dk.decks.get(key);
  if (!d || dk.focus || !d.el.isConnected) return;
  const pad = parseFloat(getComputedStyle(dk.board).paddingLeft) || 0;
  dk.board.scrollTo({ left: Math.max(0, d.el.offsetLeft - pad), behavior: smooth && !dk.scrubbing ? 'smooth' : 'instant' });
}

// ── the strip: a small picture per deck, its attention, the current one centred ──────────────────────────────────────
function placeTiles(needN) {
  const keep = new Set(dk.list.map((e) => e.key));
  for (const [k, t] of dk.tileEls) if (!keep.has(k)) { t.source.drop(); t.el.remove(); dk.tileEls.delete(k); }
  const kids = [];
  dk.list.forEach((e, i) => {
    if (i === needN && needN) kids.push(dk.gapEl || (dk.gapEl = h('span', { class: 'dk-gap' })));
    let t = dk.tileEls.get(e.key);
    if (!t) {
      const canvas = h('canvas', { class: 'tile-paint', 'aria-hidden': 'true' });
      const badge = h('span', { class: 'dk-badge', hidden: true });
      const el = h('button', { type: 'button', class: 'dk-tile', 'data-dk-tile': e.key, tabindex: '-1' }, canvas, badge);
      t = { el, canvas, badge, source: pictureSource(canvas, () => {}) };
      dk.tileEls.set(e.key, t);
    }
    t.e = e;
    paintTile(e.key);
    kids.push(t.el);
  });
  // Moved only when out of place (a tile holds a canvas, never a frame).
  let prev = null;
  for (const el of kids) {
    const next = prev ? prev.nextSibling : dk.tiles.firstChild;
    if (next !== el) dk.tiles.insertBefore(el, next);
    prev = el;
  }
  while (prev && prev.nextSibling) prev.nextSibling.remove();
  if (!prev) dk.tiles.replaceChildren();
}
function paintTile(key) {
  const t = dk.tileEls.get(key);
  if (!t || !t.e) return;
  const e = t.e, att = attOf(e);
  t.el.dataset.att = att;
  t.el.title = dk.ctx.labelOf(e) + ' · ' + ATT_WORDS[att];
  t.el.setAttribute('aria-label', 'Go to ' + dk.ctx.labelOf(e) + ' (' + ATT_WORDS[att] + ')');
  t.badge.hidden = !(e.rank <= 1 || dk.flagged.has(key));
  t.badge.classList.toggle('is-new', dk.flagged.has(key));
  t.source.want(dk.ctx.pictureSpec(e));
}
function markInView() {
  const a = dk.board.scrollLeft, b = a + dk.board.clientWidth;
  for (const d of dk.decks.values()) {
    const t = dk.tileEls.get(d.key);
    if (t) t.el.classList.toggle('is-inview', d.el.offsetLeft + d.el.offsetWidth > a + 20 && d.el.offsetLeft < b - 20);
  }
}
/// The current deck's tile to the middle of the strip when the tiles are wider than its room — never past an end.
function centreTile(smooth = true) {
  const sc = dk.tilescroll, t = dk.tileEls.get(dk.activeKey);
  sc.classList.toggle('fits', sc.scrollWidth <= sc.clientWidth + 1);
  if (!t || dk.scrubbing) return;
  const left = t.el.offsetLeft - sc.offsetLeft - (sc.clientWidth - t.el.offsetWidth) / 2;
  sc.scrollTo({ left: Math.max(0, Math.min(left, sc.scrollWidth - sc.clientWidth)), behavior: smooth ? 'smooth' : 'instant' });
}
/// Scrubbing: press on the strip and drag — the tile nearest the pointer is the current deck at once (the board follows
/// with no animation), a tip names it, and near an edge of a strip wider than its room the tiles scroll under the pointer.
/// A press without a drag is a click.
function wireScrub() {
  const sc = dk.tilescroll, s = { id: null, raf: 0, x: 0 };
  const tileAt = (x) => {
    let best = null, dist = Infinity;
    for (const t of dk.tileEls.values()) {
      const r = t.el.getBoundingClientRect(), d = x < r.left ? r.left - x : x > r.right ? x - r.right : 0;
      if (d < dist) { dist = d; best = t; }
    }
    return best;
  };
  const scrubTo = (x) => {
    const t = tileAt(x);
    if (!t) return;
    if (t.e.key !== dk.activeKey) setActive(t.e.key, { smooth: false });
    const r = t.el.getBoundingClientRect(), a = dk.app.getBoundingClientRect(), tip = dk.tip;
    tip.replaceChildren(h('b', null, dk.ctx.labelOf(t.e)), h('span', null, ATT_WORDS[attOf(t.e)]));
    const top = dk.frame.classList.contains('strip-top') && !dk.focus;
    tip.style.left = Math.min(a.width - 8 - tip.offsetWidth / 2, Math.max(8 + tip.offsetWidth / 2, r.left - a.left + r.width / 2)) + 'px';
    tip.style.top = (top ? r.bottom - a.top + 8 : r.top - a.top - 8 - tip.offsetHeight) + 'px';
    tip.classList.add('is-on');
  };
  const edge = () => {
    if (s.id === null) return;
    const r = sc.getBoundingClientRect(), zone = 28;
    const v = s.x < r.left + zone ? -(r.left + zone - s.x) : s.x > r.right - zone ? s.x - (r.right - zone) : 0;
    if (v) { sc.scrollLeft += v * 0.5; scrubTo(s.x); }
    s.raf = requestAnimationFrame(edge);
  };
  sc.addEventListener('pointerdown', (ev) => {
    if (ev.button !== 0) return;
    s.id = ev.pointerId; s.x = ev.clientX; dk.scrubbing = true;
    try { sc.setPointerCapture(ev.pointerId); } catch (_) { /* a synthetic pointer */ }
    sc.classList.add('is-scrubbing'); dk.frame.classList.add('is-scrubbing');
    scrubTo(ev.clientX);
    s.raf = requestAnimationFrame(edge);
  });
  sc.addEventListener('pointermove', (ev) => { if (ev.pointerId !== s.id) return; s.x = ev.clientX; scrubTo(ev.clientX); });
  const end = (ev) => {
    if (ev.pointerId !== s.id) return;
    s.id = null; dk.scrubbing = false; cancelAnimationFrame(s.raf);
    sc.classList.remove('is-scrubbing'); dk.frame.classList.remove('is-scrubbing'); dk.tip.classList.remove('is-on');
    centreTile(); show(dk.activeKey, false);
    scheduleLive();
  };
  sc.addEventListener('pointerup', end);
  sc.addEventListener('pointercancel', end);
  // A vertical wheel (or two-finger swipe) over the strip scrubs too: a deck per notch, the tip naming it; the board and
  // the live terminals follow once it has been still for a moment. A sideways one still scrolls the strip.
  const w = { acc: 0, timer: null };
  sc.addEventListener('wheel', (ev) => {
    if (s.id !== null || Math.abs(ev.deltaY) <= Math.abs(ev.deltaX) || !dk.list.length) return;
    ev.preventDefault();
    w.acc += ev.deltaMode === 1 ? ev.deltaY * 40 : ev.deltaMode === 2 ? ev.deltaY * 400 : ev.deltaY;
    const n = Math.trunc(w.acc / 40);
    if (n) {
      w.acc -= n * 40;
      dk.scrubbing = true; sc.classList.add('is-scrubbing'); dk.frame.classList.add('is-scrubbing');
      const i = Math.max(0, Math.min(dk.list.length - 1, indexOf(dk.activeKey) + Math.sign(n) * Math.min(Math.abs(n), 3)));
      const t = dk.tileEls.get(dk.list[i].key);
      if (t) {
        const r = t.el.getBoundingClientRect(), b = sc.getBoundingClientRect();
        if (r.left < b.left) sc.scrollLeft -= b.left - r.left + 8; else if (r.right > b.right) sc.scrollLeft += r.right - b.right + 8;
        const r2 = t.el.getBoundingClientRect();
        scrubTo(r2.left + r2.width / 2);
      }
    }
    clearTimeout(w.timer);
    w.timer = setTimeout(() => {
      w.acc = 0;
      if (s.id !== null) return;
      dk.scrubbing = false;
      sc.classList.remove('is-scrubbing'); dk.frame.classList.remove('is-scrubbing'); dk.tip.classList.remove('is-on');
      centreTile(); show(dk.activeKey, false);
      scheduleLive();
    }, 450);
  }, { passive: false });
  // Keyboard (Space or Return on a tile).
  dk.tiles.addEventListener('click', (ev) => { const t = ev.target.closest('.dk-tile'); if (t && ev.detail === 0) setActive(t.dataset.dkTile); });
}
/// In focus the strip is in the window's flow (on by default); S or the header's button hides it — this page's memory.
function setStripOff(off) {
  dk.stripOff = off;
  dk.frame.classList.toggle('strip-off', off);
  for (const b of dk.app.querySelectorAll('[data-dk-strip-tog]')) b.setAttribute('aria-pressed', off ? 'false' : 'true');
  if (!off) requestAnimationFrame(() => centreTile(false));
}

// ── focus: the Deckosaurus morph ─────────────────────────────────────────────────────────────────────────────────────
function setFocusClass(on) {
  dk.focus = on;
  if (!dk.frame) return;
  dk.frame.classList.toggle('is-focus', on);
  dk.focusBtn.setAttribute('aria-pressed', String(on));
  dk.fab.setAttribute('aria-pressed', String(on));
  dk.fab.title = on ? 'Leave focus' : 'Focus on one deck';
  dk.fab.setAttribute('aria-label', dk.fab.title);
  dk.fab.replaceChildren(icon(on ? 'x' : 'maximize-2'));
  paintFocusGroups();
  const d = dk.decks.get(dk.activeKey);
  if (on && d) { paintSide(d); showingSession(d.e.place, d.e.session); } else showingSession(null, null);
}
function paintFocusGroups() {
  for (const g of Object.values(dk.groups)) g.el.classList.toggle('has-active', !!dk.activeKey && !!g.decks.querySelector('.dk-deck.is-active'));
}
const rectIn = (el) => {
  const r = el.getBoundingClientRect(), a = dk.app.getBoundingClientRect();
  return { left: r.left - a.left, top: r.top - a.top, right: r.right - a.left, bottom: r.bottom - a.top, width: r.width, height: r.height };
};
/// A picture of an element on the morph's own layer, where it is now (a terminal's frame is left out: it would load again).
function copyAt(el, r) {
  const c = el.cloneNode(true);
  c.removeAttribute('data-dk-key');
  c.classList.remove('is-active');
  c.classList.add('dk-copy');
  for (const x of c.querySelectorAll('iframe')) x.remove();
  for (const x of c.querySelectorAll('[id]')) x.removeAttribute('id');
  const from = el.querySelectorAll('canvas'), to = c.querySelectorAll('canvas');
  to.forEach((cv, i) => { try { cv.width = from[i].width; cv.height = from[i].height; cv.getContext('2d').drawImage(from[i], 0, 0); } catch (_) { /* an empty canvas */ } });
  for (const [k, v] of Object.entries({ left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' })) c.style.setProperty(k, v);
  dk.morph.append(c);
  return c;
}
/// The decks on screen beside the current one, each with its rectangle and the side it leaves by.
function neighbours(card) {
  const b = rectIn(dk.board), c = rectIn(card), out = [];
  for (const d of dk.decks.values()) {
    if (d.el === card) continue;
    const r = rectIn(d.el);
    if (r.right > b.left && r.left < b.right && r.width > 0) out.push({ el: d.el, r, side: r.left < c.left ? -1 : 1 });
  }
  return out;
}
const offstage = (n, w) => (n.side < 0 ? -(n.r.right + 24) : w - n.r.left + 24);
const boxKF = (r, b) => ({ left: (r.left - b.left) + 'px', top: (r.top - b.top) + 'px', width: r.width + 'px', height: r.height + 'px' });
const sideParts = (card) => [...card.querySelectorAll('.dk-rail, .dk-panel.has, .dk-viewer.has')];
function endMorph(card, anims) {
  anims.forEach((a) => a.cancel());
  if (card) {
    for (const k of ['position', 'left', 'top', 'width', 'height', 'z-index']) card.style.removeProperty(k);
    card.classList.remove('m-side-hidden');
  }
  dk.morph.replaceChildren();
  dk.morphing = false;
  dk.frame.classList.remove('is-morphing');
}
/// Deck ⇄ focus, as Deckosaurus does it. Entering: the decks either side slide off stage left and right, the top bar slides
/// up, and the current deck GROWS — really resized, its terminal refitting — from its column to the whole window; then its
/// action bar (the rail, its panel and any open files, as they were the last time; the first time, the panel collapsed)
/// slides in from the right. Leaving is the same run backwards and lands on the same deck. Reduced motion: it switches.
function toggleFocus(on = !dk.focus) {
  if (on && dk.mode === 'phone') return;            // a phone is always one column: no focus
  if (on === dk.focus || dk.morphing) return;
  const card = dk.decks.get(dk.activeKey)?.el;
  if (!card || matchMedia('(prefers-reduced-motion: reduce)').matches) {
    setFocusClass(on);
    if (on) dk.board.scrollLeft = 0; else { show(dk.activeKey, false); centreTile(false); }
    requestAnimationFrame(() => centreTile(false));
    scheduleLive();
    return;
  }
  const board = dk.board, bar = dk.bar, strip = dk.strip, w = dk.app.offsetWidth;
  dk.morphing = true;
  dk.frame.classList.add('is-morphing');
  const anims = [];
  const run = (el, kf, opts) => { const a = el.animate(kf, { fill: 'both', ...opts }); anims.push(a); return a; };
  if (on) {
    const first = rectIn(card), nbs = neighbours(card);
    const barR = getComputedStyle(bar).display !== 'none' ? rectIn(bar) : null, stripFirst = rectIn(strip);
    const copies = nbs.map((n) => ({ n, c: copyAt(n.el, n.r) }));
    const barCopy = barR && copyAt(bar, barR);
    setFocusClass(true);
    board.scrollLeft = 0;
    card.style.setProperty('--from', '0px');
    const b = rectIn(board), stripLast = rectIn(strip);
    card.classList.add('m-side-hidden');
    card.style.position = 'absolute';
    card.style.zIndex = '2';
    copies.forEach(({ n, c }) => run(c, [{ transform: 'none' }, { transform: `translateX(${offstage(n, w)}px)` }], { duration: MORPH.slide, easing: MORPH.in }));
    if (barCopy) run(barCopy, [{ transform: 'none', opacity: 1 }, { transform: `translateY(${-barR.height}px)`, opacity: 0 }], { duration: MORPH.slide, easing: MORPH.in });
    if (stripFirst.height && stripLast.height && stripFirst.top !== stripLast.top) run(strip, [{ transform: `translateY(${stripFirst.top - stripLast.top}px)` }, { transform: 'none' }], { duration: MORPH.grow, easing: MORPH.ease });
    const grow = run(card, [boxKF(first, b), { left: '0px', top: '0px', width: b.width + 'px', height: b.height + 'px' }], { duration: MORPH.grow, delay: 60, easing: MORPH.ease });
    grow.onfinish = () => {
      card.classList.remove('m-side-hidden');
      const parts = sideParts(card);
      const slides = parts.map((el) => run(el, [{ transform: 'translateX(56px)', opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: MORPH.side, easing: MORPH.out }));
      const done = () => { endMorph(card, anims); requestAnimationFrame(() => centreTile(false)); scheduleLive(); };
      if (slides.length) slides[slides.length - 1].onfinish = done; else done();
    };
  } else {
    // Measure where everything lands on the board, put focus back unseen, and run the way there.
    const full = rectIn(card), bFocus = rectIn(board), stripNow = rectIn(strip);
    setFocusClass(false); show(dk.activeKey, false); centreTile(false);
    const target = rectIn(card), nbs = neighbours(card);
    const barR = getComputedStyle(bar).display !== 'none' ? rectIn(bar) : null, stripTarget = rectIn(strip);
    const copies = nbs.map((n) => ({ n, c: copyAt(n.el, n.r) }));
    const barCopy = barR && copyAt(bar, barR);
    const keepLeft = board.scrollLeft;
    setFocusClass(true);
    board.scrollLeft = 0;
    copies.forEach(({ n, c }) => { c.style.transform = `translateX(${offstage(n, w)}px)`; });
    if (barCopy) { barCopy.style.transform = `translateY(${-barR.height}px)`; barCopy.style.opacity = '0'; }
    const parts = sideParts(card);
    parts.forEach((el) => run(el, [{ transform: 'none', opacity: 1 }, { transform: 'translateX(56px)', opacity: 0 }], { duration: MORPH.side, easing: MORPH.in }));
    const delay = parts.length ? MORPH.side - 40 : 0;
    card.style.position = 'absolute';
    card.style.zIndex = '2';
    run(card, [{ left: '0px', top: '0px', width: full.width + 'px', height: full.height + 'px' }, boxKF(target, bFocus)], { duration: MORPH.grow, delay, easing: MORPH.ease });
    copies.forEach(({ n, c }) => run(c, [{ transform: `translateX(${offstage(n, w)}px)` }, { transform: 'none' }], { duration: MORPH.grow, delay: delay + 40, easing: MORPH.out }));
    if (barCopy) run(barCopy, [{ transform: `translateY(${-barR.height}px)`, opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: MORPH.grow, delay, easing: MORPH.out });
    if (stripNow.height && stripTarget.height && stripNow.top !== stripTarget.top) run(strip, [{ transform: 'none' }, { transform: `translateY(${stripTarget.top - stripNow.top}px)` }], { duration: MORPH.grow, delay, easing: MORPH.ease });
    Promise.all(anims.map((a) => a.finished.catch(() => {}))).then(() => {
      endMorph(card, anims);                         // the deck back in the flow first, so the scroll lands on it
      setFocusClass(false);
      board.scrollLeft = keepLeft;
      show(dk.activeKey, false); centreTile(false);
      scheduleLive();
    });
  }
}

// ── the action bar (in focus): Files and Details, each deck's own state for the page's life ─────────────────────────
function panelOf(key) {
  let p = dk.panels.get(key);
  if (!p) { p = { panel: null, open: [], current: null, expanded: new Set(), lists: new Map(), loading: new Set() }; dk.panels.set(key, p); }
  return p;
}
function paintSide(d) {
  const p = panelOf(d.key);
  for (const b of d.rail.querySelectorAll('[data-dk-panel]')) b.setAttribute('aria-pressed', String(p.panel === b.dataset.dkPanel));
  d.panel.classList.toggle('has', !!p.panel);
  d.panel.dataset.dkPanelShown = p.panel || '';
  const keep = d.panel.querySelector('.dk-tree')?.scrollTop || 0;
  if (p.panel === 'files') { d.panel.replaceChildren(...filesPanel(d, p)); const t = d.panel.querySelector('.dk-tree'); if (t && keep) t.scrollTop = keep; }
  else if (p.panel === 'details') d.panel.replaceChildren(...detailsPanel(d));
  else d.panel.replaceChildren();
  paintViewer(d, p);
}
function panelHead(title, sub, ...acts) {
  return h('div', { class: 'dk-panel-head' }, h('span', null, title), sub ? h('span', { class: 'dk-sub', title: sub }, sub) : null, h('span', { class: 'dk-grow' }), ...acts);
}
function detailsPanel(d) {
  const e = d.e;
  const iso = e.iso === 'none' ? 'No isolation' : e.iso === 'fenced' ? 'Fenced' : 'Sandbox';
  const folder = e.kind === 'mac' ? (e.mac.folder ? tildePath(e.mac.folder) : '—') : e.sbx.folder ? tildePath(e.sbx.folder) + ' (its ' + ROOT + ')' : ROOT + ', on its own disk';
  const stateWord = e.kind === 'sandbox' && e.sbx.phase !== 'running' ? e.sbx.phaseLabel : ATT_WORDS[attOf(e)];
  const rows = [['Session', dk.ctx.labelOf(e)], ['Program', e.program || '—'], ['Where', e.where], ['Folder', folder],
    ['Isolation', iso + (e.mac && e.mac.bypassed ? ', permissions bypassed' : '')], ['Made by', e.madeBy], ['State', stateWord],
    ...(e.kind === 'mac' ? [['Keep running', e.mac.keep ? 'Yes' : 'No']] : [])];
  return [panelHead('Details'), h('dl', { class: 'dk-details', 'data-dk-details': '' }, ...rows.flatMap(([a, b]) => [h('dt', null, a), h('dd', null, b)]))];
}
/// What Files can list for this deck: a sandbox's folder (shared: any phase; isolated: while it runs), a session on this
/// Mac's own folder; else why not.
function filesWhy(e) {
  if (e.kind === 'mac') return e.mac.folder ? '' : 'This session’s folder is not known, so it cannot be listed.';
  if (!e.sbx.folder && (e.sbx.phase !== 'running' || e.sbx.busy)) return 'Its sandbox is isolated: its files are on its own disk, so they are listed while it runs. Looking here never wakes or starts it.';
  return '';
}
const guestPath = (rel) => (rel ? ROOT + '/' + rel : ROOT);
/// A file's path as shown: under the sandbox's /workspace, or (a session on this Mac) under its folder.
const shownPath = (e, rel) => (e.kind === 'mac' ? (e.mac.folder ? tildePath(e.mac.folder) + (rel ? '/' + rel : '') : rel) : guestPath(rel));
/// One folder: a sandbox's files route (its guest path), or a session on this Mac's (the path relative to its folder).
const filesUrl = (e, rel) => (e.kind === 'mac'
  ? 'mac/sessions/' + encodeURIComponent(e.session) + '/files' + (rel ? '?path=' + encodeURIComponent(rel) : '')
  : 'sandboxes/' + e.place + '/files?path=' + encodeURIComponent(guestPath(rel)));
async function listFolder(d, p, rel) {
  p.loading.add(rel);
  try { p.lists.set(rel, await api(filesUrl(d.e, rel))); }
  catch (e) { p.lists.set(rel, { error: e.message || String(e) }); }
  finally { p.loading.delete(rel); }
  if (dk.decks.get(d.key) === d && dk.focus && d.key === dk.activeKey) paintSide(d);
}
function filesPanel(d, p) {
  const e = d.e;
  const why = filesWhy(e);
  const sub = e.kind === 'mac' ? (e.mac.folder ? tildePath(e.mac.folder) : '') : e.sbx.folder ? tildePath(e.sbx.folder) : ROOT;
  const refresh = btn('List again', () => { const open = ['', ...p.expanded]; p.lists.clear(); open.forEach((r) => listFolder(d, p, r)); paintSide(d); },
    { small: true, quiet: true, iconOnly: true, icon: 'refresh-cw' });
  const collapse = btn('Collapse all', () => { p.expanded.clear(); paintSide(d); }, { small: true, quiet: true, iconOnly: true, icon: 'chevron-down' });
  refresh.disabled = collapse.disabled = !!why;
  const head = panelHead('Files', sub, refresh, collapse);
  if (why) return [head, h('p', { class: 'dk-files-why', 'data-dk-files-why': '' }, why)];
  if (!p.lists.has('') && !p.loading.has('')) listFolder(d, p, '');
  const tree = h('div', { class: 'dk-tree', role: 'tree', 'aria-label': 'Files of ' + dk.ctx.labelOf(e), 'data-dk-tree': '' });
  const rows = (rel, depth) => {
    const l = p.lists.get(rel);
    const line = (text, bad) => { const el = h('div', { class: 'dk-tree-msg' + (bad ? ' bad' : '') }, text); el.style.setProperty('--depth', String(depth)); return el; };
    if (!l) { tree.append(line('Listing…')); return; }
    if (l.error) { tree.append(line(l.error, true)); return; }
    const entries = (l.entries || []).slice().sort((a, b) => ((b.kind === 'folder') - (a.kind === 'folder')) || a.name.localeCompare(b.name));
    if (!entries.length) tree.append(line('Empty'));
    for (const x of entries) {
      const path = rel ? rel + '/' + x.name : x.name;
      const folder = x.kind === 'folder';
      const open = folder && p.expanded.has(path);
      const row = h('button', { type: 'button', class: 'dk-row' + (p.current === path ? ' is-open' : '') + (x.state ? ' is-dim' : ''), role: 'treeitem',
        'data-dk-path': path, 'aria-expanded': folder ? String(open) : null, title: x.state ? x.name + ' — ' + x.state + ' by the folder rules' : x.name },
        h('span', { class: 'dk-tw' }, folder ? (open ? '▾' : '▸') : ''), icon(folder ? (open ? 'folder-open' : 'folder') : 'file'), h('span', { class: 'dk-row-name' }, x.name));
      row.style.setProperty('--depth', String(depth));
      row.addEventListener('click', (ev) => {
        ev.stopPropagation();
        if (folder) {
          if (x.state === 'locked') return;
          if (open) p.expanded.delete(path); else { p.expanded.add(path); if (!p.lists.has(path)) listFolder(d, p, path); }
        } else {
          if (!p.open.includes(path)) p.open.push(path);
          p.current = path;
          p.meta = p.meta || new Map();
          p.meta.set(path, x);
        }
        paintSide(d);
      });
      tree.append(row);
      if (open) rows(path, depth + 1);
    }
    if (l.truncated) tree.append(line('More are not listed here.'));
  };
  rows('', 0);
  return [head, tree];
}
/// Files opened to read, beside the terminal (under it in a narrow window). The dashboard reads no file's contents: the
/// viewer says what the file is and, for a shared folder in this Mac's own browser, opens it on the Mac.
function paintViewer(d, p) {
  d.viewer.classList.toggle('has', !!p.open.length);
  if (!p.open.length) { d.viewer.replaceChildren(); return; }
  if (!p.open.includes(p.current)) p.current = p.open[0];
  const tabs = h('div', { class: 'dk-vtabs', role: 'tablist' }, ...p.open.map((path) => {
    const close = h('span', { class: 'dk-x', title: 'Close', 'aria-label': 'Close ' + path, role: 'button' }, icon('x'));
    const tab = h('button', { type: 'button', class: 'dk-vtab', role: 'tab', 'aria-selected': String(path === p.current), title: path, 'data-dk-vtab': path },
      path.split('/').pop(), close);
    tab.addEventListener('click', (ev) => {
      ev.stopPropagation();
      if (ev.target.closest('.dk-x')) { const k = p.open.indexOf(path); p.open.splice(k, 1); if (p.current === path) p.current = p.open[Math.min(k, p.open.length - 1)] || null; }
      else p.current = path;
      paintSide(d);
    });
    return tab;
  }));
  const x = (p.meta && p.meta.get(p.current)) || {};
  const e = d.e, shared = e.kind === 'sandbox' && !!e.sbx.folder;
  const facts = [x.kind === 'link' ? 'A link' + (x.target ? ' to ' + x.target : '') : 'A file', x.size != null ? bytes(x.size) : null, x.modified ? 'changed ' + when(x.modified) : null].filter(Boolean).join(' · ');
  const openOnMac = (reveal) => api('sandboxes/' + e.place + '/files/open', { method: 'POST', json: { path: guestPath(p.current), reveal } })
    .then((r) => toast(r.message)).catch((err) => pageFailure(err.message || String(err)));
  const acts = shared && !isRemote()
    ? h('div', { class: 'dk-viewer-acts' }, btn('Open on ' + macName(), () => openOnMac(false), { small: true, icon: 'external-link' }),
      btn('Show in the Finder', () => openOnMac(true), { small: true, quiet: true, icon: 'folder-open' }))
    : null;
  const onMac = shared || e.kind === 'mac';
  d.viewer.replaceChildren(tabs,
    h('div', { class: 'dk-vpath' }, h('span', { class: 'dk-sub' }, shownPath(e, p.current)), h('span', { class: 'dk-ro' }, 'Read only')),
    h('div', { class: 'dk-vbody', 'data-dk-viewer': '' }, h('p', null, facts),
      h('p', { class: 'dk-files-why' }, 'The dashboard does not show what is in a file' + (onMac ? ': it is on ' + macName() + ' — open it there.' : '.')), acts));
}

// ── keys (only in Decks, never while typing in a field, a terminal, a menu or a dialog) ─────────────────────────────
function onKey(ev) {
  if (!dk.on || state.view !== 'sessions' || state.modal || document.querySelector('dialog[open]')) return;
  const t = ev.target;
  if (t && t.closest && t.closest('input, textarea, select, [contenteditable], iframe, .term-wrap, .menu')) return;
  if (document.body.classList.contains('nav-open')) return;          // the sidebar's own Escape closes it
  const meta = ev.metaKey || ev.ctrlKey || ev.altKey;
  if (meta) return;
  const k = ev.key;
  if (k === 'f' || k === 'F') { ev.preventDefault(); toggleFocus(); }
  else if ((k === 's' || k === 'S') && dk.focus) { ev.preventDefault(); setStripOff(!dk.stripOff); }
  else if (k === 'ArrowRight') { ev.preventDefault(); step(1); }
  else if (k === 'ArrowLeft') { ev.preventDefault(); step(-1); }
  else if (/^[1-9]$/.test(k)) { const e = dk.list[+k - 1]; if (e) setActive(e.key); }
  else if (k === 'Enter' && !(t && t.closest && t.closest('button, a'))) { ev.preventDefault(); if (dk.activeKey) setControl(dk.activeKey, true); }
  else if (k === 'Escape' && dk.focus) { ev.preventDefault(); toggleFocus(false); }
}
