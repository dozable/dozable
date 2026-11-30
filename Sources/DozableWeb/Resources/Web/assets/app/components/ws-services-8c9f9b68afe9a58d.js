// components/ws-services — a workspace's services on its Home: a table (name, state, port, health, the folder each runs
// from) with Start, Stop and Pause — each exactly one action (`service-start`, `service-stop`, `service-pause` with
// its name: the CLI's `doz service start|stop|pause`), this Mac's own browser only; another computer reads the table.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { actOrThrow, waitForOp } from '../core/operations-b16f008622061e3b.js';
import { isRemote } from '../core/session-d1ca323148740b13.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { table } from './blocks-6b2d43608253a84f.js';
import { btn } from './button-030d384b64f8d75d.js';
import { pageFailure } from './notices-7542b70b703ac83d.js';

/// The state in words, as `doz service ls` says it.
const WORDS = {
  running: 'Running', stopped: 'Stopped by you', paused: 'Paused', restarting: 'Restarting', 'stopped-restarting': 'Stopped restarting',
  exited: 'Exited', 'managed-elsewhere': 'Managed elsewhere', 'not-running': 'Not running',
};
const TONE = { running: 'ok', paused: 'warn', restarting: 'warn', 'stopped-restarting': 'bad', 'not-running': 'bad' };

async function act(body, onDone) {
  try {
    await waitForOp(await actOrThrow(body), 60);
    if (onDone) onDone();
  } catch (e) { pageFailure(e.message || String(e)); }
}

/// The Services table (null: the workspace has none).
export function servicesBox(services, o = {}) {
  const list = services || [];
  if (!list.length) return null;
  const mine = !isRemote();
  const rows = list.map((s) => {
    const own = s.state !== 'managed-elsewhere';
    const actions = mine && own ? h('span', { class: 'svc-actions' },
      s.state === 'running' || s.state === 'paused'
        ? btn('Stop', () => act({ action: 'service-stop', name: s.name }, o.onDone), { small: true, quiet: true })
        : btn('Start', () => act({ action: 'service-start', name: s.name }, o.onDone), { small: true, quiet: true }),
      s.state === 'running' ? btn('Pause 10 min', () => act({ action: 'service-pause', name: s.name, seconds: 600 }, o.onDone), { small: true, quiet: true }) : null)
      : null;
    return h('tr', { 'data-service': s.name },
      h('td', null, s.name, s.isolation === 'unfenced' ? h('span', { class: 'muted' }, ' · No fence') : null),
      h('td', null, h('span', { class: 'chip ' + (TONE[s.state] || '') }, WORDS[s.state] || s.state)),
      h('td', { class: 'num' }, s.port ? String(s.port) : '—'),
      h('td', null, s.healthState || (s.health ? '—' : 'its process')),
      h('td', { title: s.folder }, own ? tildePath(s.folder) : 'launchd ' + (s.launchd || '')),
      h('td', null, actions));
  });
  return table(['Service', 'State', 'Port', 'Health', 'Runs from', ''], rows, [2]);
}
