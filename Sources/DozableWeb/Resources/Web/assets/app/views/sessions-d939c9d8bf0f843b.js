// views/sessions — Sessions (902): EVERY session in one list, the dashboard's `doz a` — the Mac's (`doz hold`, `doz run
// @mac` fenced or not, a workspace's agents there) and every sandbox's. Attention first, as the picker and the Ctrl-] menu:
// waiting on you (longest first), your turn, working, then the rest by most recent activity; a "Needs you" group heads the
// page while any session needs you. A dense list by default (a small live picture, the name, what it needs, its program,
// where it runs — the Mac's name and its folder, or its sandbox —, ONE isolation chip, who made it), or tiles
// (`ui.sessions_view`), or decks — every session as a column with its live screen, the sidebar hidden, a strip and Focus
// (views/sessions-decks.js). Filters: All · Needs you · Mac · Sandboxes, and a name filter (`/`, as the picker's). Opening a row
// opens its pane in the page — Watching first, Controlling on a click, everything that changes it under ⋯: the Mac's pane is
// views/mac.js's (moved here), a sandbox's a watch terminal of its own (components/terminal.js); its address is
// #/sessions/mac/NAME or #/sessions/SANDBOX/NAME. Ended sessions on the Mac are not in the list: they fold into "Recently
// ended" (closed; the newest few, each with Restart and Forget) and Clear ended forgets them — this Mac's own browser only,
// never a workspace's, never by itself. Pictures are painted (components/session-thumb.js): only those on screen are asked
// for, nothing is woken or started for one. Built from the routes the page already reads: the overview (every sandbox's
// sessions from the daemon's registry — no guest call — and the attention), the Mac's list, the workspaces' places.
import { $, h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { isMac, MAC } from '../core/places-7ba88f68608c4f76.js';
import { guideHash, placeHash, sessionsHash } from '../core/routes-0afd54d698e480ff.js';
import { SAVED_PHASES, VERBS } from '../core/sandboxes-00ef9eae41f10eb7.js';
import { macName } from '../core/session-9ffd1ff6fb7c6f8a.js';
import { saveSetting, setting, terminalsAllowed } from '../core/settings-1dd31ee086a35147.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { loadWorkspaces } from '../core/workspaces-23e8753960a816c0.js';
import { btn } from '../components/button-030d384b64f8d75d.js';
import { agentChip, paintStatusChip, statusChip } from '../components/agent-status-4e4c220bfb3f192d.js';
import { notifyItems, showingSession } from '../components/attention-2d57bbfbe2b13d30.js';
import { looseNeedsYouNotice, macNoticesList, oldLoginNotice } from '../components/keep-running-d32f5c6fd818e1fa.js';
import { lifecycle } from '../components/lifecycle-9eb819f3772c86b7.js';
import { moreMenu } from '../components/menus-2bfb74f31fa5969c.js';
import { renderNavSandboxes, sessionGlyph } from '../components/nav-6221598a5f9ef802.js';
import { pageFailure } from '../components/notices-3070b97612c22653.js';
import { sessionMenuItems } from '../components/session-actions-1cc91e99be83b3c9.js';
import { pictureSource } from '../components/session-thumb-589e4a350c726dac.js';
import { bootTerm, closeTerminal, newTerm, paintCover } from '../components/terminal-4afe85c9e17e7e40.js';
import { decksActivate, decksEnter, decksLeave, decksOn, decksRender } from './sessions-decks-61ff57c7bd4d8b8c.js';
import { bypassedChip, closeMacPane, macForget, macForgetEnded, macList, macPaneSession, macRefresh, macRemovable, macRestart,
  macSessionItems, mountMacPane, noIsolationChip, onMacList, openMacPane, openNewMacSession, outdatedChip } from './mac-f0fef0300a662a3d.js';

const VIEW_SETTING = 'ui.sessions_view';
const ENDED_SHOWN = 5;                 // the newest few ended ones in the fold; Clear ended takes them all
const TILE_SCALE = { small: 0.3, medium: 0.42, large: 0.62 };
const FILTERS = [
  { id: 'all', label: 'All', test: () => true },
  { id: 'needs', label: 'Needs you', test: (e) => e.rank <= 1 },
  { id: 'mac', label: 'Mac', test: (e) => e.kind === 'mac' },
  { id: 'sandboxes', label: 'Sandboxes', test: (e) => e.kind === 'sandbox' },
];
const page = { built: false, active: false, filter: 'all', query: '', view: '', rows: new Map(), lastList: 0, timer: null, scheduled: false,
  root: null, status: null, notes: null, slot: null, needs: null, rest: null, ended: null, endedBody: null, segs: null, viewSeg: null,
  sizeSel: null, search: null, newBtn: null, macHint: null, sbx: null, unlisten: null, listBox: null, toolbar: null };

// ── the rows: one per session, whatever its place ────────────────────────────────────────────────────────────────────
/// Where a status stands in the order: waiting 0, your turn 1, working 2, anything else 3.
function rankOf(st) {
  const a = st && st.attention;
  return a === 'waiting' ? 0 : a === 'your-turn' ? 1 : a === 'working' ? 2 : 3;
}
const ms = (d) => { const t = d ? new Date(d).getTime() : 0; return isNaN(t) ? 0 : t; };
/// A program's name from a command line ("/opt/homebrew/bin/claude --resume" → "claude").
function programOf(command) {
  const first = String(command || '').trim().split(/\s+/)[0] || '';
  return first.split('/').pop() || first;
}
/// The workspace a place belongs to (its `places`: a sandbox's name, `@mac/SESSION`), from the last listing.
function workspaceOf(place) {
  const l = state.workspaces;
  const w = l && l.workspaces.find((x) => (x.places || []).includes(place));
  return w ? w.name : null;
}
/// Every session the page can see, as one shape: {key, kind, place, session, status, rank, since, recent, program, where,
/// whereTitle, iso, madeBy, running, ended, mac (the Mac's row), sbx (the sandbox's overview row), brief}.
function entries() {
  const out = [];
  const m = macList();
  for (const s of m.sessions) {
    const st = s.status || null;
    out.push({ key: MAC + '/' + s.name, kind: 'mac', place: MAC, session: s.name, status: st, rank: rankOf(st), since: ms(st && st.since),
      recent: Math.max(ms(s.openedAt), ms(st && st.updatedAt)), program: programOf(s.command),
      where: macName() + (s.folder ? ' · ' + tildePath(s.folder) : ''), whereTitle: s.folder || '',
      iso: s.fenced ? 'fenced' : 'none', madeBy: s.workspace ? 'workspace ' + s.workspace : s.held ? 'doz hold' : 'doz run',
      running: s.state === 'running', ended: s.state !== 'running', mac: s });
  }
  const o = state.overview;
  for (const s of o ? o.sandboxes : []) {
    const w = workspaceOf(s.name);
    for (const x of s.sessionList || []) {
      const st = (s.sessionStatuses || []).find((y) => y.session === x.name) || null;
      out.push({ key: s.name + '/' + x.name, kind: 'sandbox', place: s.name, session: x.name, status: st, rank: rankOf(st), since: ms(st && st.since),
        recent: Math.max(ms(x.openedAt), ms(st && st.updatedAt)), program: x.program || '', where: s.name, whereTitle: 'Sandbox ' + s.name + ' — ' + s.phaseLabel,
        iso: 'sandbox', madeBy: w ? 'workspace ' + w : 'sandbox', running: s.phase === 'running' && !x.saved, ended: false, sbx: s, brief: x });
    }
  }
  return out;
}
/// Attention first (waiting longest first, then your turn longest first), then working, then the rest by most recent.
function order(a, b) {
  if (a.rank !== b.rank) return a.rank - b.rank;
  if (a.rank <= 1 && a.since !== b.since) return a.since - b.since;
  if (a.recent !== b.recent) return b.recent - a.recent;
  return a.session.localeCompare(b.session) || a.place.localeCompare(b.place);
}
function matches(e) {
  const q = page.query.trim().toLowerCase();
  if (!q) return true;
  return [e.session, e.program, e.where, e.madeBy].some((t) => String(t || '').toLowerCase().includes(q));
}

// ── the page ─────────────────────────────────────────────────────────────────────────────────────────────────────────
function build() {
  page.root = $('grid');
  page.status = h('span', { class: 'grid-status', role: 'status' });
  page.notes = h('div', { class: 'ss-notes' });
  page.slot = h('div', { class: 'ss-pane-slot' });
  page.needs = h('section', { class: 'ss-group', 'data-ss-group': 'needs', 'aria-label': 'Needs you', hidden: true });
  page.rest = h('section', { class: 'ss-group', 'data-ss-group': 'rest', 'aria-label': 'Sessions' });
  page.endedBody = h('div', { class: 'ss-ended-body' });
  page.ended = h('details', { class: 'ss-ended', 'data-ss-ended': '', hidden: true }, h('summary', null, 'Recently ended'), page.endedBody);
  page.segs = h('div', { class: 'segmented', role: 'group', 'aria-label': 'Show' });
  page.viewSeg = h('div', { class: 'segmented', role: 'group', 'aria-label': 'View' });
  page.sizeSel = h('select', { 'aria-label': 'Tile size' }, ['small', 'medium', 'large'].map((s) => h('option', { value: s }, s + ' tiles')));
  page.sizeSel.addEventListener('change', () => {
    applySize(page.sizeSel.value);
    saveSetting('ui.grid_tile_size', page.sizeSel.value).catch((e) => pageFailure('ui.grid_tile_size was not saved: ' + (e.message || e)));
  });
  page.search = h('input', { type: 'search', class: 'ss-search', placeholder: 'Filter by name', 'aria-label': 'Filter sessions by name', 'data-ss-search': '',
    on: { input: (ev) => { page.query = ev.target.value; render(); }, keydown: (ev) => { if (ev.key === 'Escape') { ev.target.value = ''; page.query = ''; render(); ev.target.blur(); } } } });
  page.newBtn = btn('New session on ' + macName() + '…', () => openNewMacSession(), { small: true, primary: true, icon: 'plus' });
  page.newBtn.hidden = true;
  page.macHint = h('p', { class: 'sub ss-mac-hint', hidden: true });
  // Its ⋯: the desktop notifications (asked only from a click) — read again each time it opens.
  const more = moreMenu('More for Sessions', notifyItems(), { small: true, data: { sessionsMore: '' }, onOpen: () => more.setItems(notifyItems()) });
  page.toolbar = h('div', { class: 'toolbar ss-toolbar' }, page.segs, page.search, page.viewSeg, page.sizeSel, page.status);
  // Decks (views/sessions-decks.js) is a frame of its own over the window: the list's parts are hidden while it shows.
  page.listBox = h('div', { class: 'ss-listbox' },
    h('div', { class: 'head' }, h('h1', null, 'Sessions'),
      h('div', { class: 'actions' }, page.newBtn, btn('Refresh', () => gridRefresh(true), { small: true, icon: 'refresh-cw' }), more.el)),
    // 902: one line in place of the "Not sandboxes" banner; each No isolation chip keeps saying it.
    h('p', { class: 'sub ss-line', 'data-ss-line': '' }, 'Every session, on ' + macName() + ' and in every sandbox. A session on the Mac runs as you — held to its folder when fenced, with nothing around it when not; a sandbox’s runs in its own Linux VM. ',
      h('a', { href: guideHash() }, 'Where an agent runs')),
    page.toolbar, page.macHint, page.notes, page.slot, page.needs, page.rest, page.ended);
  page.root.replaceChildren(page.listBox);
  mountMacPane(page.slot);
  page.unlisten = onMacList(() => { if (page.active) render(); });
  document.addEventListener('keydown', (ev) => {
    if (!page.active || ev.key !== '/' || ev.metaKey || ev.ctrlKey || ev.altKey || state.modal) return;
    const t = ev.target;
    if (t && (t.closest('input, textarea, select, [contenteditable], iframe, .term-wrap'))) return;
    ev.preventDefault();
    page.search.focus();
  });
  page.built = true;
}
function applySize(size) {
  const s = TILE_SCALE[size] ? size : 'medium';
  for (const k of Object.keys(TILE_SCALE)) page.root.classList.toggle('tiles-' + k, k === s);
  page.sizeSel.value = s;
}
function viewNow() { const v = setting(VIEW_SETTING, 'list'); return v === 'tiles' || v === 'decks' ? v : 'list'; }
/// The list's own controls back in its toolbar (Decks borrows them) — moved only when elsewhere (a move blurs a field).
function placeListControls() {
  const want = [page.segs, page.search, page.viewSeg, page.sizeSel, page.status];
  if (want.some((el, i) => page.toolbar.children[i] !== el)) page.toolbar.replaceChildren(...want);
  if (page.macHint.parentElement !== page.listBox) page.toolbar.after(page.macHint);
  if (page.notes.parentElement !== page.listBox) page.macHint.after(page.notes);
}

export async function gridEnter(place, session) {
  if (!page.built) build();
  page.active = true;
  mountMacPane(page.slot);
  applySize(setting('ui.grid_tile_size', 'medium'));
  if (viewNow() === 'decks') decksEnter(page.root, DECK_CTX);
  loadWorkspaces(5000).then(() => { if (page.active) render(); }).catch(() => {});
  await gridRefresh(true);
  clearInterval(page.timer);
  page.timer = setInterval(() => { if (page.active) macRefresh(false); }, 5000);
  if (viewNow() === 'decks') { if (place && session) decksActivate(place, session); return; }
  if (place && session) openSession(place, session, 'watch');
  else { closeSbxPane(true); closeMacPane(true); paintSelection(); }
}
export function gridLeave() {
  if (!page.active) return;
  page.active = false;
  clearInterval(page.timer);
  for (const r of page.rows.values()) r.source.want(null);
  decksLeave();
  closeSbxPane(true);
  closeMacPane(true);
}
/// Read the overview (at most every 2 s unless forced) and the Mac's list, then draw.
export async function gridRefresh(force) {
  if (!page.active) return;
  const due = force || Date.now() - page.lastList >= 2000;
  if (due) {
    page.lastList = Date.now();
    try { state.overview = await api('overview'); renderNavSandboxes(); } catch (e) { pageFailure(e.message || String(e), { key: 'grid' }); }
    await macRefresh(true);                          // its listener draws
  }
  if (page.active) render();
}
/// Pictures are asked for by the feed (only those on screen); a re-layout places them again.
export function gridSchedule() {
  if (page.scheduled) return;
  page.scheduled = true;
  setTimeout(() => { page.scheduled = false; if (page.active) placePictures(); }, 30);
}

function render() {
  const m = macList();
  page.newBtn.hidden = !m.plan;
  page.newBtn.replaceChildren(icon('plus'), h('span', { class: 'btn-label' }, 'New session on ' + macName() + '…'));
  page.macHint.hidden = !m.refused;
  page.macHint.textContent = m.refused;
  page.notes.replaceChildren(...[looseNeedsYouNotice(m.sessions), macNoticesList(m.notices, { onDone: () => macRefresh(true) }),
    oldLoginNotice(m.sessions.filter((s) => s.oldLogin && s.state === 'running').map((s) => ({ name: s.name, session: s.name })), { onDone: () => macRefresh(true) })].filter(Boolean));
  const view = viewNow();
  if (view !== page.view) {                       // the other view: every row anew
    for (const r of page.rows.values()) { r.source.drop(); r.el.remove(); }
    page.rows.clear();
    page.view = view;
  }
  page.root.classList.toggle('ss-tiles', view === 'tiles');
  page.sizeSel.hidden = view !== 'tiles';
  page.listBox.hidden = view === 'decks';
  if (view === 'decks' && !decksOn()) { closeSbxPane(true); closeMacPane(true); decksEnter(page.root, DECK_CTX); }
  if (view !== 'decks') { if (decksOn()) decksLeave(); placeListControls(); }
  const all = entries();
  const live = all.filter((e) => !e.ended).sort(order);
  // The filter's segments, each with its count of what is not ended.
  page.segs.replaceChildren(...FILTERS.map((f) => {
    const n = live.filter(f.test).length;
    return h('button', { type: 'button', class: 'seg' + (f.id === page.filter ? ' active' : ''), 'aria-pressed': f.id === page.filter ? 'true' : 'false',
      'data-ss-filter': f.id, on: { click: () => { page.filter = f.id; render(); } } }, f.label + (n ? ' · ' + n : ''));
  }));
  page.viewSeg.replaceChildren(...[['list', 'List', 'list'], ['tiles', 'Tiles', 'layout-grid'], ['decks', 'Decks', 'columns-2']].map(([id, label, ic]) =>
    h('button', { type: 'button', class: 'seg' + (id === view ? ' active' : ''), 'aria-pressed': id === view ? 'true' : 'false', 'data-ss-view': id,
      on: { click: () => { if (id !== viewNow()) saveSetting(VIEW_SETTING, id).then(render).catch((e) => pageFailure(VIEW_SETTING + ' was not saved: ' + (e.message || e))); } } },
    icon(ic), label)));
  const f = FILTERS.find((x) => x.id === page.filter) || FILTERS[0];
  const shown = live.filter((e) => f.test(e) && matches(e));
  if (view === 'decks') {
    decksRender(live, shown);
    renderEnded(all.filter((e) => e.ended), m);
    return;
  }
  const needs = shown.filter((e) => e.rank <= 1), rest = shown.filter((e) => e.rank > 1);
  // Rows: made once per session and painted again (a kept row keeps its picture); a gone one is dropped.
  const keep = new Set(shown.map((e) => e.key));
  for (const [k, r] of page.rows) if (!keep.has(k)) { r.source.drop(); r.el.remove(); page.rows.delete(k); }
  const cls = view === 'tiles' ? 'tiles ss-tiles-grid' : 'ss-list';
  place(page.needs, needs, 'Needs you', cls);
  place(page.rest, rest, needs.length ? 'Everything else' : null, cls);
  page.needs.hidden = !needs.length;
  if (!shown.length) {
    page.rest.replaceChildren(h('div', { class: 'empty' }, live.length ? 'Nothing matches.' : 'No sessions running. In a terminal on ' + macName() + ': doz hold, or doz run @mac -- COMMAND — or open one in a sandbox.'));
  }
  renderEnded(all.filter((e) => e.ended), m);
  const running = live.filter((e) => e.running).length;
  page.status.textContent = live.length + ' session' + (live.length === 1 ? '' : 's') + ' · ' + running + ' running'
    + (m.access === 'watch' && !m.refused ? ' · the Mac’s: watch only from this browser' : '');
  paintSelection();
  gridSchedule();
}
/// A group: its heading (none when it is the only one) and its rows, in order, moved into place (never rebuilt).
function place(box, list, heading, cls) {
  let body = box.querySelector(':scope > .ss-body');
  if (!body || body.dataset.cls !== cls) { body = h('div', { class: 'ss-body ' + cls, role: 'list', 'data-cls': cls }); }
  const head = heading ? h('h2', { class: 'ss-group-head' }, heading, h('span', { class: 'count' + (box === page.needs ? ' warn' : '') }, String(list.length))) : null;
  if (box === page.rest && !list.length) { box.replaceChildren(body); body.replaceChildren(); return; }
  box.replaceChildren(...[head, body].filter(Boolean));
  let prev = null;
  for (const e of list) {
    let r = page.rows.get(e.key);
    if (!r) { r = page.view === 'tiles' ? makeTile(e) : makeRow(e); page.rows.set(e.key, r); }
    paint(r, e);
    const next = prev ? prev.nextSibling : body.firstChild;
    if (next !== r.el) body.insertBefore(r.el, next);
    prev = r.el;
  }
  while (prev && prev.nextSibling) prev.nextSibling.remove();
  if (!prev) body.replaceChildren();
}

// ── one row (the list) and one tile ──────────────────────────────────────────────────────────────────────────────────
function isoChip(e) {
  if (e.iso === 'none') return noIsolationChip();
  if (e.iso === 'fenced') return h('span', { class: 'cap-chip tone-ok ss-iso', title: 'Held to its folder and Dozable’s proxy, your Keychain closed — its pane says exactly what it can do' }, icon('shield'), 'Fenced');
  return h('span', { class: 'cap-chip tone-info ss-iso', title: 'In its own Linux VM — nothing of the Mac’s but what it was given' }, icon('box'), 'Sandbox');
}
/// A sandbox's sessions are often all `shell` or `claude`: its name goes first, as `doz a` and the old grid said (sb-1 · shell).
function labelOf(e) { return e.kind === 'sandbox' ? e.place + ' · ' + e.session : e.session; }
function glyphOf(e) { return e.kind === 'sandbox' ? sessionGlyph(e.brief) : icon('monitor'); }
function chipFor(e) { return e.kind === 'sandbox' ? agentChip(e.place, e.session) : statusChip(e.status); }
function makeRow(e) {
  const canvas = h('canvas', { class: 'tile-paint', 'aria-hidden': 'true' });
  const thumb = h('button', { type: 'button', class: 'ss-thumb', tabindex: '-1', 'aria-hidden': 'true', title: 'Open its pane' }, canvas);
  const name = h('button', { type: 'button', class: 'ss-name', title: 'Open its pane: watch it here' }, labelOf(e));
  const chip = chipFor(e);
  const glyph = h('span', { class: 'ss-glyph' }, glyphOf(e));
  const program = h('span', { class: 'ss-program' });
  const where = h('span', { class: 'ss-where' });
  const iso = h('span', { class: 'ss-isobox' });
  const made = h('span', { class: 'ss-made' });
  const state_ = h('span', { class: 'ss-state' });
  const acts = h('span', { class: 'ss-acts' });
  const el = h('div', { class: 'ss-row', role: 'listitem', 'data-ss-key': e.key, 'data-place': e.place, 'data-session': e.session },
    thumb, h('span', { class: 'ss-main' }, h('span', { class: 'ss-title' }, glyph, name, chip, state_), h('span', { class: 'ss-sub' }, program, where)),
    iso, made, acts);
  const r = { key: e.key, el, canvas, chip, glyph, program, where, iso, made, state: state_, acts, kind: e.kind };
  r.source = pictureSource(canvas, () => {});
  const open = () => openSession(r.e.place, r.e.session, 'watch');
  thumb.addEventListener('click', open);
  name.addEventListener('click', open);
  return r;
}
function makeTile(e) {
  const canvas = h('canvas', { class: 'tile-paint', 'aria-hidden': 'true' });
  const note = h('div', { class: 'tile-note', hidden: true });
  const hit = h('button', { type: 'button', class: 'tile-hit', title: 'Open its pane: watch it here', 'aria-label': 'Open ' + e.session },
    h('span', { class: 'tile-hit-icon' }, icon('eye')));
  const chip = chipFor(e);
  const glyph = h('span', { class: 'ss-glyph' }, glyphOf(e));
  const title = h('span', { class: 'tile-title' }, labelOf(e));
  const state_ = h('span', { class: 'tile-phase' });
  const iso = h('span', { class: 'ss-isobox' });
  const where = h('div', { class: 'mac-folder ss-where' });
  const program = h('span', { class: 'ss-program' });
  const made = h('span', { class: 'ss-made' });
  const acts = h('span', { class: 'ss-acts' });
  const el = h('div', { class: 'tile ss-tile', 'data-ss-key': e.key, 'data-place': e.place, 'data-session': e.session },
    h('div', { class: 'tile-head' }, glyph, title, chip, state_, iso, acts), h('div', { class: 'tile-body' }, canvas, note, hit),
    h('div', { class: 'ss-tile-foot' }, where, program, made));
  const r = { key: e.key, el, canvas, note, chip, glyph, program, where, iso, made, state: state_, acts, kind: e.kind, tile: true };
  r.source = pictureSource(canvas, (st) => {
    const why = st && st.kind === 'none' ? (st.reason || 'no picture') : '';
    note.hidden = !why;
    if (why) note.replaceChildren(h('div', { class: 'tile-note-head' }, 'No picture'), h('div', null, why));
  });
  hit.addEventListener('click', () => openSession(r.e.place, r.e.session, 'watch'));
  return r;
}
function paint(r, e) {
  r.e = e;
  r.el.dataset.rank = String(e.rank);
  r.el.dataset.iso = e.iso;
  if (e.kind === 'mac') paintStatusChip(r.chip, e.status);
  if (e.kind === 'sandbox') { const g = sessionGlyph(e.brief); const old = r.glyph.firstChild; if (!old || g.dataset.mark !== old.dataset.mark) r.glyph.replaceChildren(g); }
  r.program.textContent = e.program;
  r.where.textContent = e.where;
  r.where.title = e.whereTitle;
  r.iso.replaceChildren(isoChip(e), ...(e.mac && e.mac.bypassed ? [bypassedChip()] : []), ...macOutdated(e));
  r.made.textContent = e.madeBy;
  r.made.title = e.kind === 'mac' ? (e.mac.workspace ? 'An agent of workspace ' + e.mac.workspace : e.mac.held ? 'Held by doz hold' : 'Started by doz run @mac') : 'A session of sandbox ' + e.place;
  // A sandbox that is not running: its phase, and its picture is the screen it saved (nothing is woken for it).
  r.state.textContent = e.kind === 'sandbox' && e.sbx.phase !== 'running' ? e.sbx.phaseLabel : '';
  // An open ⋯ is never pulled from under the pointer: its items are drawn again at the next list after it closes.
  if (!r.acts.querySelector('.menu:not([hidden])')) r.acts.replaceChildren(rowMenu(e));
}
/// A row's ⋯: Watch, Control, and what changes it (the Mac's: views/mac.js's own items; a sandbox's: its session's).
function rowMenu(e) {
  const open = (mode) => openSession(e.place, e.session, mode);
  const items = e.kind === 'mac' ? macSessionItems(e.mac, { open }) : sandboxItems(e, open);
  return moreMenu('More for ' + e.session, items, { small: true, data: { ssMore: e.key } }).el;
}
function sandboxItems(e, open) {
  const s = e.sbx, running = s.phase === 'running';
  const verb = { paused: 'resume', asleep: 'wake', hibernated: 'wake' }[s.phase];
  return [
    { label: 'Watch', icon: 'eye', desc: 'Its screen here — what you type does not reach it', onSelect: () => open('watch') },
    { label: 'Control', icon: 'terminal', desc: 'Attached: what you type reaches it', disabled: !running || !e.running, why: 'Its sandbox is ' + s.phaseLabel, onSelect: () => open('interactive') },
    ...(running && !s.busy ? sessionMenuItems(s.name, e.session, null) : []),
    ...(verb && !s.busy ? [{ label: VERBS[verb][0], icon: 'sun', desc: 'Its sandbox, then its sessions run again', onSelect: () => lifecycle(verb, s.name) }] : []),
    { label: 'Open its sandbox’s page', icon: 'external-link', onSelect: () => { location.hash = placeHash('sandbox', s.name, e.session, null); } },
  ];
}
/// A picture's source: live while its session runs, its saved screen while its sandbox sleeps, none for the rest.
function pictureSpec(e) {
  if (!e || !setting('ui.terminals', true)) return null;
  if (e.kind === 'mac') return e.running ? { kind: 'live', sandbox: MAC, session: e.session } : null;
  if (e.running) return { kind: 'live', sandbox: e.place, session: e.session };
  if (SAVED_PHASES.includes(e.sbx.phase) && e.brief.saved) return { kind: 'saved', sandbox: e.place, session: e.session, savedAt: null };
  return null;
}
function placePictures() {
  for (const r of page.rows.values()) r.source.want(pictureSpec(r.e));
}
/// Why a session may not be controlled from this browser now ('' = it may): the pane's rules.
function controlWhy(e) {
  if (!terminalsAllowed()) return 'Terminals are off in this dashboard (ui.terminals)';
  if (e.kind === 'mac') return macList().access !== 'interactive' ? 'This browser may only watch (the Mac’s setting serve.mac_sessions)' : !e.running ? 'It is not running' : '';
  return !e.running ? 'Its sandbox is ' + e.sbx.phaseLabel : '';
}
/// 942: This Mac's session on an older doz — its chip (a click: the usual Restart, when this browser may act).
function macOutdated(e) {
  const c = e.kind === 'mac' ? outdatedChip(e.mac, macList().access === 'interactive') : null;
  return c ? [c] : [];
}
/// What Decks draws a deck with — the rows' own helpers.
const DECK_CTX = {
  labelOf, glyphOf, chipFor, pictureSpec, controlWhy,
  paintChip: (chip, e) => { if (e.kind === 'mac') paintStatusChip(chip, e.status); },
  isoChips: (e) => [isoChip(e), ...(e.mac && e.mac.bypassed ? [bypassedChip()] : []), ...macOutdated(e)],
  items: (e, open) => (e.kind === 'mac' ? macSessionItems(e.mac, { open }) : sandboxItems(e, open)),
  controls: () => ({ viewSeg: page.viewSeg, segs: page.segs, search: page.search, notes: page.notes, macHint: page.macHint }),
  filtered: () => page.filter !== 'all' || !!page.query.trim(),
  clearFilters: () => { page.filter = 'all'; page.query = ''; page.search.value = ''; render(); },
};
function paintSelection() {
  const open = page.sbx ? page.sbx.place + '/' + page.sbx.session : macPaneSession() ? MAC + '/' + macPaneSession() : '';
  for (const r of page.rows.values()) r.el.classList.toggle('is-open', r.key === open);
}

// ── Recently ended (the Mac's): closed by default, the newest few, Restart and Forget; Clear ended ─────────────────
function renderEnded(list, m) {
  page.ended.hidden = !list.length;
  if (!list.length) { page.endedBody.replaceChildren(); return; }
  list.sort((a, b) => b.recent - a.recent);
  page.ended.querySelector('summary').textContent = 'Recently ended (' + list.length + ')';
  const removable = list.filter((e) => macRemovable(e.mac));
  const rows = list.slice(0, ENDED_SHOWN).map((e) => {
    const s = e.mac;
    const words = s.state === 'gone' ? 'gone' : 'ended' + (s.exitCode != null ? ' (exit ' + s.exitCode + ')' : '');
    const can = m.access === 'interactive';
    return h('div', { class: 'ss-ended-row', role: 'listitem', 'data-ss-ended-row': s.name },
      h('span', { class: 'ss-ended-name' }, icon('monitor'), s.name), h('span', { class: 'ss-state', title: s.state === 'gone' ? 'Its holder is gone (the Mac restarted, or it was killed)' : '' }, words),
      h('span', { class: 'ss-where', title: s.folder || '' }, e.where), h('span', { class: 'ss-made' }, e.madeBy),
      h('span', { class: 'ss-ended-acts' },
        can ? btn('Restart…', () => macRestart(s), { small: true, quiet: true, icon: 'rotate-ccw' }) : null,
        macRemovable(s) && m.plan ? btn('Forget…', () => macForget(s), { small: true, quiet: true, danger: true, icon: 'trash-2' }) : null));
  });
  const more = list.length > ENDED_SHOWN ? h('p', { class: 'sub' }, 'And ' + (list.length - ENDED_SHOWN) + ' more — Clear ended forgets every one shown or not (never a workspace’s).') : null;
  const clear = removable.length
    ? (m.plan ? clearButton()
      : h('span', { class: 'sub' }, 'Clear them in the Mac’s own browser, or: doz sessions @mac --forget-ended'))
    : null;
  page.endedBody.replaceChildren(h('div', { class: 'ss-ended-list', role: 'list' }, ...rows), ...[more, clear ? h('div', { class: 'ss-ended-foot' }, clear) : null].filter(Boolean));
}

function clearButton() {
  const b = btn('Clear ended…', () => macForgetEnded(), { small: true, quiet: true, icon: 'trash-2' });
  b.dataset.ssClearEnded = '';
  return b;
}

// ── the pane ─────────────────────────────────────────────────────────────────────────────────────────────────────────
/// Open a session's pane — the Mac's (views/mac.js) or a sandbox's — Watching first (`mode` 'interactive' to control).
function openSession(place, session, mode) {
  if (viewNow() === 'decks') { decksActivate(place, session, mode); return; }
  if (!terminalsAllowed()) { pageFailure('Terminals are off in this dashboard (ui.terminals).', { tone: 'warn', key: 'terminals-off' }); return; }
  const m = macList();
  const onMac = isMac(place) && m.sessions.some((s) => s.name === session);
  // `#/sessions/mac/NAME` is the Mac's word: a sandbox named `mac` with that session is opened when the Mac has none.
  const sbxPlace = isMac(place) && !onMac && state.overview && state.overview.sandboxes.some((s) => s.name === 'mac' && (s.sessionList || []).some((x) => x.name === session)) ? 'mac' : place;
  if (onMac) {
    closeSbxPane(true);
    openMacPane(session, mode);
  } else if (!isMac(sbxPlace)) {
    closeMacPane(true);
    openSbxPane(sbxPlace, session, mode);
  }
  paintSelection();
  page.slot.scrollIntoView({ block: 'nearest' });
}
/// A sandbox session's pane: its screen (a watch terminal, or the saved one while its sandbox sleeps), Watching |
/// Controlling, and its ⋯. Never a tab of its sandbox's page (`grid`); nothing is woken for it.
function openSbxPane(place, session, mode) {
  const o = state.overview;
  const s = o && o.sandboxes.find((x) => x.name === place);
  if (!s) { pageFailure('No sandbox ' + place + '.', { key: 'ss-none' }); return; }
  const brief = (s.sessionList || []).find((x) => x.name === session) || null;
  const running = s.phase === 'running' && !(brief && brief.saved);
  if (mode === 'interactive' && !running) mode = 'watch';
  if (page.sbx && page.sbx.place === place && page.sbx.session === session && page.sbx.mode === mode) return;
  closeSbxPane(true);
  const t = newTerm(place, session, mode);
  t.grid = true;                                     // never a tab of the sandbox's page
  if (!running) t.saved = { savedAt: null, reason: s.phaseLabel };
  const host = h('div', { class: 'mac-pane-host' });
  const head = h('div', { class: 'mac-pane-head' });
  const modeBox = h('div', { class: 'mac-mode-box' });
  const el = h('div', { class: 'mac-pane ss-sbx-pane is-sandbox', 'data-ss-pane': place + '/' + session },
    head, h('div', { class: 'mac-tabs-row' }, h('span', { class: 'ss-pane-note' }, running ? '' : 'Its sandbox is ' + s.phaseLabel + ': its saved screen'), modeBox), host);
  page.sbx = { place, session, mode, term: t, el, head, modeBox };
  paintSbxPane();
  page.slot.append(el);
  host.append(t.els.wrap);
  paintCover(t);
  history.replaceState(history.state, '', location.pathname + sessionsHash(place, session));
  state.param = place; state.session = session;
  showingSession(place, session);                    // shown in a focused window counts as looked
  bootTerm(t, setting('ui.terminal_font_size', 13));
}
function paintSbxPane() {
  const p = page.sbx;
  if (!p) return;
  const o = state.overview;
  const s = o && o.sandboxes.find((x) => x.name === p.place);
  if (!s) { closeSbxPane(); return; }
  if (p.head.querySelector('.menu:not([hidden])')) return;        // an open ⋯ stays; the next list draws it
  const brief = (s.sessionList || []).find((x) => x.name === p.session) || null;
  const e = { kind: 'sandbox', place: p.place, session: p.session, sbx: s, brief, running: s.phase === 'running' && !(brief && brief.saved) };
  p.head.replaceChildren(
    h('span', { class: 'mac-pane-title' }, sessionGlyph(brief), p.session),
    h('a', { class: 'mac-pane-where', href: placeHash('sandbox', p.place, null, null), title: 'Its sandbox’s page' }, p.place),
    isoChip({ iso: 'sandbox' }), agentChip(p.place, p.session),
    h('span', { class: 'mac-pane-acts' },
      moreMenu('More for ' + p.session, sandboxItems(e, (mode) => openSbxPane(p.place, p.session, mode)).filter((x) => x.label !== 'Watch' && x.label !== 'Control'),
        { small: true, data: { ssPaneMore: p.place + '/' + p.session } }).el,
      btn('Close', () => closeSbxPane(), { small: true, quiet: true, iconOnly: true, icon: 'x' })));
  const why = !e.running ? 'Its sandbox is ' + s.phaseLabel : '';
  const seg = (id, label, ic, disabled, title) => h('button', { type: 'button', class: 'seg' + (p.mode === id ? ' active' : ''),
    'aria-pressed': p.mode === id ? 'true' : 'false', 'data-mac-mode': id, disabled: disabled || null, title: title || null,
    on: { click: () => { if (p.mode !== id) openSbxPane(p.place, p.session, id); } } }, icon(ic), label);
  p.modeBox.replaceChildren(
    ...(p.mode === 'watch' ? [h('span', { class: 'mac-pane-mode' }, 'what you type does not reach it')] : []),
    h('span', { class: 'segmented mac-mode-toggle', role: 'group', 'aria-label': 'Watching or controlling' },
      seg('watch', 'Watching', 'eye', false, 'Read-only: nothing you type reaches it'),
      seg('interactive', 'Controlling', 'terminal', !!why && p.mode !== 'interactive', why || 'Attached: what you type reaches the program')));
}
function closeSbxPane(quiet) {
  const p = page.sbx;
  if (!p) return;
  closeTerminal(p.term.id);
  p.el.remove();
  page.sbx = null;
  showingSession(null, null);
  if (quiet) return;
  if (state.view === 'sessions') {
    state.param = null; state.session = null;
    history.replaceState(history.state, '', location.pathname + '#/sessions');
  }
  paintSelection();
}
/// The overview moved on: the open sandbox pane's head (its phase, its chip) follows. (The Mac's pane follows its list.)
onMacList(() => { if (page.active && page.sbx) paintSbxPane(); });
