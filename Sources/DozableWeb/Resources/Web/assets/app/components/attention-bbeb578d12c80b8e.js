// components/attention — What needs you (859): the sessions waiting on you and the turns that are yours, from the
// overview's `attention` (every place, This Mac included; longest-waiting first). It paints "(N) waiting · " in front of
// the tab's title, the sidebar's line "N waiting on you" (a click opens the session that has waited longest), a desktop
// notification when a session newly starts waiting while the tab is hidden (`ui.desktop_notifications`, off by default;
// the browser is asked only from a click), and it tells the daemon when a person LOOKED at a session whose turn it is —
// its tab shown in a focused window (a background pane does not count). Words and a mark, never colour alone; a
// program's message never reaches any of it (textContent only, and the notification carries words of ours).
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { isMac } from '../core/places-7ba88f68608c4f76.js';
import { placeHash } from '../core/routes-bbf32923220ec52d.js';
import { saveSetting, setting } from '../core/settings-1dd31ee086a35147.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { ATTENTION_PREFIX } from '../core/util-470f8f8eecbc69db.js';
import { moreMenu } from './menus-2bfb74f31fa5969c.js';
import { pageFailure } from './notices-0ae09a5cb5706315.js';

export const DESKTOP_NOTIFICATIONS = 'ui.desktop_notifications';

// ── who is looking ──────────────────────────────────────────────────────────────────────────────────────────────────
let macShown = null;                 // the This Mac session whose pane is open (views/mac.js says)
let macTurns = new Map();            // @mac/SESSION → since, from This Mac's own list (views/mac.js)

/// 635.B2: the session is in front of the person — its tab is the one shown (a sandbox's page, or This Mac's pane), in a
/// window that has the focus. A pane in a background tab or window is not looking.
export function watching(place, session) {
  if (state.modal || document.visibilityState !== 'visible' || !document.hasFocus()) return false;
  if (isMac(place)) return state.view === 'mac' && macShown === session;
  return state.view === 'sandbox' && state.param === place && state.session === session;
}
/// views/mac.js: the session its pane shows now (null: none).
export function showingMacSession(session) { macShown = session || null; checkLooked(); }
/// views/mac.js: the statuses of This Mac's sessions, as its list read them.
export function noteMacStatuses(sessions) {
  macTurns = new Map((sessions || []).filter((s) => s.status && s.status.attention === 'your-turn').map((s) => ['@mac/' + s.name, s.status.since || '']));
  checkLooked();
}

/// The address of a session's own page.
export function sessionHash(place, session) {
  return isMac(place) ? placeHash('mac', session) : placeHash('sandbox', place, session, null);
}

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
/// After every overview, This Mac's list, a change of the session shown, and the window's focus or visibility: each
/// session whose turn it is and that is being watched is told to the daemon once (POST /api/v1/looked).
export function checkLooked() {
  const turns = yourTurns();
  for (const k of [...lookedSent.keys()]) if (!turns.has(k)) lookedSent.delete(k);
  for (const [k, since] of turns) {
    const at = k.indexOf('/');
    if (at < 1) continue;
    const place = k.slice(0, at), session = k.slice(at + 1);
    if (!watching(place, session)) continue;
    const prev = lookedSent.get(k);
    if (prev !== undefined && (since === '' || prev === '' || prev === since)) continue;
    lookedSent.set(k, since || prev || '');
    api('looked', { method: 'POST', json: { place, session } }).catch(() => lookedSent.delete(k));
  }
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
/// The browser's answer — asked ONLY from a click (the setting's row, the sidebar line's ⋯).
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
function placeWords(place) { return isMac(place) ? '@mac' : place; }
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

// ── the sidebar's line ──────────────────────────────────────────────────────────────────────────────────────────────
function waitLine() {
  let box = document.getElementById('nav-waiting');
  if (box) return box;
  const nav = document.getElementById('nav');
  if (!nav) return null;
  const words = h('span', { class: 'nw-words' });
  const go = h('button', { type: 'button', class: 'nav-waiting-go', 'data-nav-waiting': '' },
    h('span', { class: 'nw-mark', 'aria-hidden': 'true' }), words);
  go.addEventListener('click', () => {
    const w = state.overview && state.overview.attention && state.overview.attention.waiting[0];
    if (w) location.hash = sessionHash(w.place, w.session);
  });
  box = h('div', { class: 'nav-waiting', id: 'nav-waiting', hidden: true }, go, h('span', { class: 'nav-waiting-more' }));
  nav.prepend(box);
  return box;
}
function notifyItems() {
  if (!notificationsAvailable()) return [{ label: 'Desktop notifications', icon: 'bell-off', disabled: true, why: 'not available on this connection' }];
  const on = setting(DESKTOP_NOTIFICATIONS, false) === true, p = window.Notification.permission;
  if (p === 'denied') return [{ label: 'Desktop notifications', icon: 'bell-off', disabled: true, why: 'this browser blocks them for this page' }];
  if (!on) return [{ label: 'Turn on desktop notifications', icon: 'bell', desc: 'when a session starts waiting while this tab is hidden', onSelect: () => { turnOnNotifications().catch(() => {}); } }];
  if (p !== 'granted') return [{ label: 'Allow desktop notifications here', icon: 'bell', onSelect: () => { askNotifications().catch(() => {}); } }];
  return [{ label: 'Turn off desktop notifications', icon: 'bell-off', onSelect: () => { saveSetting(DESKTOP_NOTIFICATIONS, false).catch(() => {}); } }];
}
function paintWaitLine(list) {
  const box = waitLine();
  if (!box) return;
  box.hidden = !list.length;
  if (!list.length) return;
  const n = list.length, first = list[0];
  const say = n + ' waiting on you';
  const go = box.querySelector('.nav-waiting-go');
  box.querySelector('.nw-words').textContent = say;
  go.title = 'Open the one that has waited longest: ' + first.session + ' on ' + placeWords(first.place);
  go.setAttribute('aria-label', say + '. ' + go.title);
  const more = box.querySelector('.nav-waiting-more');
  if (!more.querySelector('.menu:not([hidden])')) {
    const m = moreMenu('Notifications for sessions waiting on you', notifyItems(), { small: true, data: { navWaitingMore: '' } });
    more.replaceChildren(m.el);
  }
}

/// After every overview (components/agent-status.js paintAgentStatuses): the title, the sidebar's line, a notification for
/// each session that has newly started waiting, and "looked".
export function paintAttention() {
  const o = state.overview;
  if (!o) return;
  const list = (o.attention && Array.isArray(o.attention.waiting)) ? o.attention.waiting : [];
  waitingCount = list.length;
  watchTitle();
  paintTitle();
  paintWaitLine(list);
  tellNewWaiting(list);
  checkLooked();
}
