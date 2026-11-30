// components/keep-running — an agent on this Mac kept running: Dozable restarts it when it dies, never when it is quiet.
// The chip (kept · restarting · stopped restarting · waiting for you · ended by you), the "Kept running" line (how many
// restarts, the last, after which exit) and the Keep running switch — exactly one action, `agent-keep` {session, keep}
// (the CLI's `doz sessions keep|unkeep @mac S`), this Mac's own browser only: another computer sees the switch read-only.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { actOrThrow } from '../core/operations-d4d2df05019ab596.js';
import { isRemote } from '../core/session-d1ca323148740b13.js';
import { pageFailure } from './notices-0c2ff2db323bba12.js';
import { dialog } from './dialog-bae4e8002b142b21.js';
import { callout } from './callout-a906e34ef11cba9d.js';
import { btn } from './button-030d384b64f8d75d.js';

const WORDS = {
  kept: 'Kept running',
  restarting: 'Restarting',
  'stopped-restarting': 'Stopped restarting',
  waiting: 'Waiting for you',
  'waiting-consent': 'Start at login needs your consent',
  'waiting-login': 'Waiting for your login',
  'waiting-question': 'Waiting for you: a question',
  'ended-by-you': 'Ended by you',
};

/// "09:02".
function hhmm(iso) {
  const d = new Date(iso);
  return isNaN(d) ? '' : d.toTimeString().slice(0, 5);
}

/// The chip for a kept agent's state (null: not kept).
export function keepChip(keep) {
  if (!keep) return null;
  let text = (keep.state === 'waiting' && keep.waiting === 'consent' && keep.waitingWhy && /restarting it needs your consent/.test(keep.waitingWhy)
    ? 'Restarting needs your consent' : null) || (keep.state === 'waiting' && WORDS['waiting-' + keep.waiting]) || WORDS[keep.state] || 'Kept running';
  if (keep.state === 'restarting' && keep.nextAt) {
    const s = Math.max(0, Math.ceil((new Date(keep.nextAt) - Date.now()) / 1000));
    text = 'Restarting in ' + s + ' s';
  }
  const title = keep.state === 'stopped-restarting' ? (keep.stoppedWhy || 'It stopped restarting') + ' — restart it to keep it running again'
    : keep.state === 'ended-by-you' ? 'You ended it: it is not restarted until you start it'
    : 'Restarted when it dies, never when it is quiet';
  return h('span', { class: 'ws-chip keep-chip', 'data-keep': keep.state, title }, icon(keep.state === 'stopped-restarting' ? 'triangle-alert' : 'rotate-ccw'), text);
}

/// The "Kept running" line: "Kept running · restarted 2× (last 09:02, after exit 137)" (null: not kept).
export function keepLine(keep) {
  if (!keep) return null;
  const parts = [WORDS[keep.state] || 'Kept running'];
  if (keep.total > 0 && keep.state !== 'stopped-restarting') {
    const last = [keep.lastRestartAt ? 'last ' + hhmm(keep.lastRestartAt) : null, keep.lastExit != null ? 'after exit ' + keep.lastExit : null].filter(Boolean);
    parts.push('restarted ' + keep.total + '×' + (last.length ? ' (' + last.join(', ') + ')' : ''));
  }
  if (keep.state === 'stopped-restarting' && keep.stoppedWhy) parts.push(keep.stoppedWhy);
  if (keep.state === 'waiting' && keep.waitingWhy) parts.push(keep.waitingWhy);
  if (keep.lost && keep.state !== 'stopped-restarting' && keep.state !== 'waiting') parts.push('its last restart ' + keep.lost);
  return h('div', { class: 'keep-line', 'data-keep-line': keep.state }, parts.join(' · '));
}

/// The Keep running switch for the agent in session `session` (on this Mac). o: {name, onDone}.
export function keepSwitch(session, keep, o = {}) {
  const remote = isRemote();
  const sw = h('input', { type: 'checkbox', role: 'switch', 'aria-label': 'Keep ' + (o.name || session) + ' running', 'data-keep-switch': session,
    disabled: remote || null, title: remote ? 'Only in this Mac’s own browser (doz sessions keep @mac ' + session + ')' : null });
  sw.checked = !!keep;
  sw.addEventListener('change', async () => {
    sw.disabled = true;
    try { await actOrThrow({ action: 'agent-keep', session, keep: sw.checked }); if (o.onDone) o.onDone(); }
    catch (e) { sw.checked = !sw.checked; pageFailure(e.message || String(e)); }
    finally { sw.disabled = false; }
  });
  return h('label', { class: 'keep-switch' }, sw, h('span', null, 'Keep running'));
}

/// "29 Nov".
function day(iso) {
  const d = new Date(iso);
  return isNaN(d) ? '' : d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
}

/// 790b: the Start at login line of a kept agent with No fence that bypasses its permissions (null: none needed).
/// a: {consentNeeded, consent, keep}.
export function consentLine(a) {
  if (!a || !a.consentNeeded) return null;
  const text = a.consent ? 'Starts at login · your consent of ' + day(a.consent.at)
    : 'Start at login needs your consent';
  return h('div', { class: 'keep-line', 'data-consent-line': a.consent ? 'given' : 'needed' }, text);
}

/// 790b: the Start at login switch — on opens the consent dialog (one plain line: what it starts, with No fence, as you;
/// no tick), exactly `agent-consent` with the command's hash the page showed; off takes it away (`agent-consent-revoke`).
/// This Mac's own browser only: another computer sees it read-only. a: {consentNeeded, consent, consentQuestion,
/// consentCommand}; o: {name, onDone}.
export function startAtLoginSwitch(session, a, o = {}) {
  if (!a || !a.consentNeeded) return null;
  const remote = isRemote();
  const name = o.name || session;
  const sw = h('input', { type: 'checkbox', role: 'switch', 'aria-label': 'Start ' + name + ' at login', 'data-consent-switch': session,
    disabled: remote || !a.consentCommand || null,
    title: remote ? 'Only in this Mac’s own browser (doz sessions consent @mac ' + session + ' --start-at-login)' : null });
  sw.checked = !!a.consent;
  sw.addEventListener('change', async () => {
    if (!sw.checked) {
      sw.disabled = true;
      try { await actOrThrow({ action: 'agent-consent-revoke', session }); if (o.onDone) o.onDone(); }
      catch (e) { sw.checked = true; pageFailure(e.message || String(e)); }
      finally { sw.disabled = false; }
      return;
    }
    sw.checked = false;
    let given = false;
    const d = dialog('Start ' + name + ' at login', a.consentQuestion || '', [], 'Agree', async () => {
      await actOrThrow({ action: 'agent-consent', session, ifCommand: a.consentCommand });
      given = true;
      if (o.onDone) o.onDone();
    }, { icon: 'log-in' });
    d.dataset.consentDialog = session;
    d.addEventListener('close', () => { sw.checked = given; });
  });
  return h('label', { class: 'keep-switch' }, sw, h('span', null, 'Start at login'));
}

/// 790b: the "left in the old login" notice — agents still running in a login that has ended (they were not kept, so they
/// were not started again): each with Restart (exactly `mac-session-restart`). null: none.
/// rows: [{name, session}]; o: {onDone}.
export function oldLoginNotice(rows, o = {}) {
  if (!rows || !rows.length) return null;
  const remote = isRemote();
  const acts = remote ? [] : rows.map((r) => btn('Restart ' + r.name, async () => {
    try { await actOrThrow({ action: 'mac-session-restart', session: r.session }); if (o.onDone) o.onDone(); }
    catch (e) { pageFailure(e.message || String(e)); }
  }, { small: true, icon: 'rotate-ccw' }));
  return callout('warn', { compact: true, attrs: { 'data-old-login': rows.map((r) => r.name).join(' ') },
    title: rows.length === 1 ? rows[0].name + ' was left in the old login' : rows.length + ' agents were left in the old login',
    body: (rows.length === 1 ? 'It still runs' : rows.map((r) => r.name).join(', ') + ' still run')
      + ' in a login that has ended, without network names or the Keychain. Not kept, so not started again: restart '
      + (rows.length === 1 ? 'it' : 'them') + ' to bring ' + (rows.length === 1 ? 'it' : 'them') + ' into your login.'
      + (remote ? ' Restart in this Mac’s own browser.' : ''),
    actions: acts });
}

/// 790a-fix (F1): what loose agents on this Mac need you for — they have no room, so This Mac says it: stopped restarting,
/// or waiting for your consent. null: nothing.
export function looseNeedsYouNotice(sessions) {
  const rows = (sessions || []).filter((s) => !s.workspace && s.keep && (s.keep.state === 'stopped-restarting' || s.keep.state === 'waiting'));
  // (A question Claude asks — the bypass question — says so in waitingWhy: answer it in the agent.)
  if (!rows.length) return null;
  return callout('warn', { compact: true, attrs: { 'data-needs-you': rows.map((s) => s.name).join(' ') },
    title: rows.length === 1 ? rows[0].name + ' needs you' : rows.length + ' agents need you',
    body: rows.map((s) => s.name + ': ' + (s.keep.state === 'waiting' ? (s.keep.waitingWhy || 'waiting for you') : (s.keep.stoppedWhy || 'stopped restarting'))).join(' · ') });
}

/// 790c (F7): this Mac's notices that only inform (a restart and what it lost, a Remote Control nudge) — each with
/// Dismiss (exactly `needs-you-dismiss`, this Mac's own browser only); they also age out. null: none.
export function macNoticesList(items, o = {}) {
  const info = (items || []).filter((n) => n.dismissible && n.id);
  if (!info.length || isRemote()) return null;
  return callout('info', { compact: true, attrs: { 'data-mac-notices': String(info.length) },
    title: info.length === 1 ? info[0].title : info.length + ' notices',
    body: info.map((n) => h('div', { class: 'mac-notice', 'data-notice': n.id }, n.title + (n.text ? ' — ' + n.text : '') + ' ',
      btn('Dismiss', async () => {
        try { await actOrThrow({ action: 'needs-you-dismiss', id: n.id }); if (o.onDone) o.onDone(); }
        catch (e) { pageFailure(e.message || String(e)); }
      }, { small: true, quiet: true }))) });
}
