// components/keep-running — an agent on this Mac kept running: Dozable restarts it when it dies, never when it is quiet.
// The chip (kept · restarting · stopped restarting · waiting for you · ended by you), the "Kept running" line (how many
// restarts, the last, after which exit) and the Keep running switch — exactly one action, `agent-keep` {session, keep}
// (the CLI's `doz sessions keep|unkeep @mac S`), this Mac's own browser only: another computer sees the switch read-only.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { actOrThrow } from '../core/operations-d4d2df05019ab596.js';
import { isRemote } from '../core/session-d8c1f2499724d91c.js';
import { pageFailure } from './notices-0c2ff2db323bba12.js';

const WORDS = {
  kept: 'Kept running',
  restarting: 'Restarting',
  'stopped-restarting': 'Stopped restarting',
  waiting: 'Waiting for you',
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
  let text = WORDS[keep.state] || 'Kept running';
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
