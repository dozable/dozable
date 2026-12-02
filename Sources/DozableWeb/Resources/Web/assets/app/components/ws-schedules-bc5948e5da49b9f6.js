// components/ws-schedules — a workspace's schedules on its Home: a table (name, to whom, when, quiet hours and their
// zone, the next send, the last outcome) with Pause, Resume and Run now — each exactly one action (`schedule-pause`,
// `schedule-resume`, `schedule-run-now` with its name: the CLI's `doz schedule pause|resume|run-now`), this Mac's own
// browser only; another computer reads the table.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { actOrThrow, waitForOp } from '../core/operations-a8114e0077c755be.js';
import { isRemote } from '../core/session-d1ca323148740b13.js';
import { when as ago } from '../core/format-b2e68384da8d2f36.js';
import { table } from './blocks-6b2d43608253a84f.js';
import { btn } from './button-030d384b64f8d75d.js';
import { pageFailure } from './notices-967384a1de836e55.js';

/// The last outcome in words, as `doz schedule ls` says it.
const OUTCOME = {
  delivered: 'Delivered', collapsed: 'Delivered once (collapsed)', 'skipped-busy': 'Skipped: working', 'skipped-quiet': 'Skipped: quiet hours',
  'agent-down': 'Skipped: agent not running', 'prompt-missing': 'Skipped: prompt file unreadable',
};
const TONE = { delivered: 'ok', collapsed: 'ok', 'skipped-busy': 'warn', 'skipped-quiet': '', 'agent-down': 'bad', 'prompt-missing': 'bad' };

async function act(body, onDone) {
  try {
    await waitForOp(await actOrThrow(body), 60);
    if (onDone) onDone();
  } catch (e) { pageFailure(e.message || String(e)); }
}

/// A time in the schedule's zone: `14:04`, or `Tue 14:04` when it is not today there.
function zoned(iso, zone) {
  if (!iso) return '—';
  const d = new Date(iso);
  try {
    const day = (x) => new Intl.DateTimeFormat('en-CA', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(x);
    const opts = { timeZone: zone, hour: '2-digit', minute: '2-digit', hourCycle: 'h23' };
    if (day(d) !== day(new Date())) opts.weekday = 'short';
    return new Intl.DateTimeFormat('en-GB', opts).format(d);
  } catch (_) { return d.toLocaleTimeString(); }
}

/// The Schedules table (null: the workspace has none).
export function schedulesBox(schedules, o = {}) {
  const list = schedules || [];
  if (!list.length) return null;
  const mine = !isRemote();
  const rows = list.map((s) => {
    const actions = mine ? h('span', { class: 'svc-actions' },
      s.state === 'paused'
        ? btn('Resume', () => act({ action: 'schedule-resume', name: s.name }, o.onDone), { small: true, quiet: true })
        : btn('Pause', () => act({ action: 'schedule-pause', name: s.name }, o.onDone), { small: true, quiet: true }),
      btn('Run now', () => act({ action: 'schedule-run-now', name: s.name }, o.onDone), { small: true, quiet: true }))
      : null;
    const zone = s.zone + (s.zoneIsMac ? ' (this Mac’s)' : '');
    const next = s.state === 'paused' ? 'Paused' : s.state === 'waiting' ? 'Waiting for it to be idle' : zoned(s.next, s.zone);
    const last = s.lastOutcome
      ? h('span', { title: (s.lastNote || '') + (s.lastAt ? ' · ' + ago(s.lastAt) : '') },
        h('span', { class: 'chip ' + (TONE[s.lastOutcome] || '') }, OUTCOME[s.lastOutcome] || s.lastOutcome))
      : h('span', { class: 'muted' }, 'Not run yet');
    return h('tr', { 'data-schedule': s.name },
      h('td', null, s.name),
      h('td', null, s.to),
      h('td', null, s.when, s.quiet ? h('span', { class: 'muted' }, ' · quiet ' + s.quiet.replace('-', '–')) : null),
      h('td', null, zone),
      h('td', null, next),
      h('td', null, last),
      h('td', null, actions));
  });
  return table(['Schedule', 'To', 'When', 'Zone', 'Next', 'Last', ''], rows);
}
