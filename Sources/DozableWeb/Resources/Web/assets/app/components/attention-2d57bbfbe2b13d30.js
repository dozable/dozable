// components/attention — What needs you (859): the sessions waiting on you and the turns that are yours, from the
// overview's `attention` (every place, the Mac's included; longest-waiting first). It paints "(N) waiting · " in front of
// the tab's title and the count on the sidebar's Sessions entry; 902: a notification card when a session starts waiting
// on you (it stays while it waits) and, quieter, when an agent's turn ends (it goes by itself) — the same for every
// session, the Mac's and every sandbox's, Claude Code's and agy's alike (the daemon settles each status into the same
// attention words), each naming its session and opening its pane on Sessions; a desktop notification too when a session
// newly starts waiting while the tab is hidden (`ui.desktop_notifications`, off by default; the browser is asked only from
// a click); and it tells the daemon when a person LOOKED at a session whose turn it is — its pane or tab shown in a
// focused window (a background pane does not count). Words and a mark, never colour alone; a program's message never
// reaches any of it (textContent only, and every card and notification carries words of ours).
import { api } from '../core/api-496fd9f39af2a514.js';
import { isMac } from '../core/places-7ba88f68608c4f76.js';
import { sessionsHash } from '../core/routes-0afd54d698e480ff.js';
import { macName } from '../core/session-9ffd1ff6fb7c6f8a.js';
import { saveSetting, setting } from '../core/settings-1dd31ee086a35147.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { ATTENTION_PREFIX } from '../core/util-470f8f8eecbc69db.js';
import { btn } from './button-030d384b64f8d75d.js';
import { addNote, dropNote } from './notes-b982b305c6f4f5bc.js';
import { pageFailure } from './notices-3070b97612c22653.js';

export const DESKTOP_NOTIFICATIONS = 'ui.desktop_notifications';

// ── who is looking ──────────────────────────────────────────────────────────────────────────────────────────────────
let shown = null;                    // {place, session} whose pane is open (views/mac.js, views/sessions.js say)
let macTurns = new Map();            // @mac/SESSION → since, from the Mac's own list (views/mac.js)
let macErrors = new Set();           // @mac/SESSION whose turn came from an error, from the same list

/// 635.B2: the session is in front of the person — its tab is the one shown (a sandbox's page, or its pane on Sessions or
/// on an agent's screen), in a window that has the focus. A pane in a background tab or window is not looking.
export function watching(place, session) {
  if (state.modal || document.visibilityState !== 'visible' || !document.hasFocus()) return false;
  if (state.view === 'sessions' || state.view === 'mac') return !!shown && shown.place === place && shown.session === session;
  return !isMac(place) && state.view === 'sandbox' && state.param === place && state.session === session;
}
/// views/mac.js: the Mac's session its pane shows now (null: none).
export function showingMacSession(session) {
  if (session) shown = { place: '@mac', session };
  else if (shown && isMac(shown.place)) shown = null;
  checkLooked();
}
/// 902 (views/sessions.js): the session a pane on Sessions shows now — any place (null: none).
export function showingSession(place, session) {
  shown = place && session ? { place, session } : null;
  checkLooked();
}
/// views/mac.js: the statuses of the Mac's sessions, as its list read them.
export function noteMacStatuses(sessions) {
  const turns = (sessions || []).filter((s) => s.status && s.status.attention === 'your-turn');
  macTurns = new Map(turns.map((s) => ['@mac/' + s.name, s.status.since || '']));
  macErrors = new Set(turns.filter((s) => s.status.error).map((s) => '@mac/' + s.name));
  checkLooked();
}

/// The address of a session: its pane on Sessions (902 — one page for every session).
export function sessionHash(place, session) { return sessionsHash(place, session); }

// ── "looked": a turn that is yours ends when you see it ─────────────────────────────────────────────────────────────
const lookedSent = new Map();         // PLACE/SESSION → the `since` told ('' unknown) — told once per turn, not every poll
function yourTurns() {
  const out = new Map();
  const o = state.overview;
  if (o) {
    for (const k of (o.attention && o.attention.yourTurnSessions) || []) out.set(k, '');
    for (const s of o.sandboxes) for (const st of s.sessionStatuses || []) if (st.attention === 'your-turn') out.set(s.name + '/' + st.session, st.since || '');
  }
  for (const [k, since] of macTurns) out.set(k, since);
  return out;
}
/// After every overview, the Mac's list, a change of the session shown, and the window's focus or visibility: each
/// session whose turn it is and that is being watched is told to the daemon once (POST /api/v1/looked).
export function checkLooked() {
  const turns = yourTurns();
  for (const k of [...lookedSent.keys()]) if (!turns.has(k)) lookedSent.delete(k);
  for (const [k, since] of turns) {
    const at = k.indexOf('/');
    if (at < 1) continue;
    const place = k.slice(0, at), session = k.slice(at + 1);
    if (!watching(place, session)) continue;
    dropNote(noteId(k));                                              // 902: its card goes once you look
    const prev = lookedSent.get(k);
    if (prev !== undefined && (since === '' || prev === '' || prev === since)) continue;
    lookedSent.set(k, since || prev || '');
    api('looked', { method: 'POST', json: { place, session } }).catch(() => lookedSent.delete(k));
  }
  // 902: a card about the session in front of the person goes — its pane says it already.
  if (shown && watching(shown.place, shown.session)) dropNote(noteId(shown.place + '/' + shown.session));
}
window.addEventListener('focus', () => checkLooked());
document.addEventListener('visibilitychange', () => checkLooked());
window.addEventListener('hashchange', () => setTimeout(checkLooked, 0));
setInterval(checkLooked, 2000);       // a tab switched without a new address: nothing is sent unless one is watched

// ── the tab's title ─────────────────────────────────────────────────────────────────────────────────────────────────
let waitingCount = 0, titleWatch = null;
function paintTitle() {
  const bare = document.title.replace(ATTENTION_PREFIX, '');
  const want = waitingCount ? '(' + waitingCount + ') waiting · ' + bare : bare;
  if (document.title !== want) document.title = want;
}
/// Other modules set the title (the session, a space's page, Quick try): the prefix is put back after each, never twice.
function watchTitle() {
  if (titleWatch) return;
  const el = document.querySelector('title');
  if (!el) return;
  titleWatch = new MutationObserver(() => paintTitle());
  titleWatch.observe(el, { childList: true, characterData: true, subtree: true });
}

// ── desktop notifications ───────────────────────────────────────────────────────────────────────────────────────────
/// A browser shows them only to a secure page (https, or this Mac's own 127.0.0.1): not over plain http on the LAN.
export function notificationsAvailable() {
  return typeof window.Notification === 'function' && window.isSecureContext === true;
}
/// The browser's answer — asked ONLY from a click (the setting's row, the Sessions page's ⋯).
export function askNotifications() {
  if (!notificationsAvailable()) return Promise.resolve('unavailable');
  if (window.Notification.permission !== 'default') return Promise.resolve(window.Notification.permission);
  try { return Promise.resolve(window.Notification.requestPermission()).catch(() => 'denied'); } catch (_) { return Promise.resolve('denied'); }
}
/// Turn them on from a click: the browser asks first; only a yes saves the setting. Returns the browser's answer.
export async function turnOnNotifications() {
  const p = await askNotifications();
  if (p === 'granted') await saveSetting(DESKTOP_NOTIFICATIONS, true);
  else pageFailure(p === 'unavailable' ? 'Desktop notifications are not available on this connection (plain http).'
    : 'This browser blocks notifications from this page: allow them in its site settings, then turn them on again.', { tone: 'warn', key: 'desktop-notifications' });
  return p;
}
/// Where a session is, in words: the Mac's name, or its sandbox's.
export function placeWords(place) { return isMac(place) ? macName() : place; }
let seenWaiting = null;               // PLACE/SESSION waiting at the last overview (null before the first: nothing old is told)
function tellNewWaiting(list) {
  const now = new Set(list.map((w) => w.place + '/' + w.session));
  const tell = seenWaiting && setting(DESKTOP_NOTIFICATIONS, false) === true && document.visibilityState === 'hidden'
    && notificationsAvailable() && window.Notification.permission === 'granted';
  if (tell) {
    for (const w of list) {
      const key = w.place + '/' + w.session;
      if (seenWaiting.has(key)) continue;
      try {
        // Our words only: never the program's message.
        const n = new window.Notification(w.session + ' on ' + placeWords(w.place) + ' is waiting on you', { body: 'Click to open the session.', tag: key });
        n.onclick = () => { window.focus(); location.hash = sessionHash(w.place, w.session); n.close(); };
      } catch (_) { /* the browser refused it */ }
    }
  }
  seenWaiting = now;
}
/// The desktop notifications' menu items (the Sessions page's ⋯).
export function notifyItems() {
  if (!notificationsAvailable()) return [{ label: 'Desktop notifications', icon: 'bell-off', disabled: true, why: 'not available on this connection' }];
  const on = setting(DESKTOP_NOTIFICATIONS, false) === true, p = window.Notification.permission;
  if (p === 'denied') return [{ label: 'Desktop notifications', icon: 'bell-off', disabled: true, why: 'this browser blocks them for this page' }];
  if (!on) return [{ label: 'Turn on desktop notifications', icon: 'bell', desc: 'when a session starts waiting while this tab is hidden', onSelect: () => { turnOnNotifications().catch(() => {}); } }];
  if (p !== 'granted') return [{ label: 'Allow desktop notifications here', icon: 'bell', onSelect: () => { askNotifications().catch(() => {}); } }];
  return [{ label: 'Turn off desktop notifications', icon: 'bell-off', onSelect: () => { saveSetting(DESKTOP_NOTIFICATIONS, false).catch(() => {}); } }];
}

// ── 902: the cards — a session that starts waiting on you, a turn that ended ────────────────────────────────────────
const REASON = { permission: 'it needs your permission', question: 'it has a question', auth: 'it needs a sign-in' };
const TURN_FOR_MS = 10000;            // a turn's card goes by itself; a waiting one stays while it waits
const noteId = (key) => 'attention:' + key;
let seenCards = null;                 // PLACE/SESSION → 'waiting' | 'turn', as last told (null before the first overview)
/// Whether the turn that is yours came from an error (the sandbox's status says; the Mac's list, when it was read).
function turnIsError(key) {
  if (macErrors.has(key)) return true;
  const at = key.indexOf('/');
  const s = state.overview && state.overview.sandboxes.find((x) => x.name === key.slice(0, at));
  const st = s && (s.sessionStatuses || []).find((x) => x.session === key.slice(at + 1));
  return !!(st && st.error);
}
function tellCards(o) {
  const now = new Map();
  const waiting = new Map();
  for (const w of (o.attention && o.attention.waiting) || []) { now.set(w.place + '/' + w.session, 'waiting'); waiting.set(w.place + '/' + w.session, w); }
  for (const k of (o.attention && o.attention.yourTurnSessions) || []) if (!now.has(k)) now.set(k, 'turn');
  if (seenCards) {
    // No longer waiting (or your turn): its card is no longer true (first: a new card below may take its place). A turn's
    // card goes by itself.
    for (const [key, kind] of seenCards) if (kind === 'waiting' && now.get(key) !== 'waiting') dropNote(noteId(key));
    for (const [key, kind] of now) {
      if (seenCards.get(key) === kind) continue;
      const at = key.indexOf('/');
      const place = key.slice(0, at), session = key.slice(at + 1);
      if (watching(place, session)) { dropNote(noteId(key)); continue; }
      const open = btn('Open', () => { location.hash = sessionHash(place, session); dropNote(noteId(key)); }, { small: true, quiet: true, title: 'Its pane on Sessions' });
      const where = placeWords(place);
      if (kind === 'waiting') {
        const w = waiting.get(key);
        addNote({ id: noteId(key), tone: 'warn', icon: 'triangle-alert', sticky: true, title: session + ' is waiting on you',
          body: 'On ' + where + (REASON[w && w.reason] ? ' — ' + REASON[w.reason] : '') + '.', actions: [open],
          attrs: { 'data-attention-note': key, 'data-attention-kind': 'waiting' } });
      } else {
        const error = turnIsError(key);
        addNote({ id: noteId(key), tone: error ? 'bad' : 'info', icon: error ? 'circle-x' : 'circle-check', sticky: false, ttl: TURN_FOR_MS,
          title: session + (error ? ' stopped with an error' : ' finished — your turn'), body: 'On ' + where + '.', actions: [open],
          attrs: { 'data-attention-note': key, 'data-attention-kind': 'turn' } });
      }
    }
  }
  seenCards = now;
}

// ── the sidebar's Sessions entry: how many wait on you ─────────────────────────────────────────────────────────────
function paintSessionsCount(list) {
  const el = document.getElementById('sessions-badge');
  if (!el) return;
  const n = list.length;
  el.hidden = !n;
  el.textContent = n ? String(n) : '';
  const first = list[0];
  el.title = n ? n + ' waiting on you — the longest: ' + first.session + ' on ' + placeWords(first.place) : '';
  el.setAttribute('aria-label', n ? n + ' waiting on you' : '');
}

/// After every overview (components/agent-status.js paintAgentStatuses): the title, the Sessions entry's count, a card
/// for each session that has newly started waiting or whose turn it now is, a desktop notification, and "looked".
export function paintAttention() {
  const o = state.overview;
  if (!o) return;
  const list = (o.attention && Array.isArray(o.attention.waiting)) ? o.attention.waiting : [];
  waitingCount = list.length;
  watchTitle();
  paintTitle();
  paintSessionsCount(list);
  tellCards(o);
  tellNewWaiting(list);
  checkLooked();
}
