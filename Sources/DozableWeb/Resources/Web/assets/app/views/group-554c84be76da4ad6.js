// views/group — A workspace group's page (#/g/NAME): the group drawn as a stack — one floor per member, the group manager on
// no floor (above them, with its seats), the group's own services and schedules below —, then one row per member (who
// watches it, its seat, its agents and open run, what needs looking at), the group room and the group's services and
// schedules. Read only: a group is changed in a terminal on this Mac (`doz group …`); the page shows the commands. The
// read is `doz group show G`'s (GET /api/v1/groups/NAME); another computer sees this Mac's sessions only as
// serve.mac_sessions allows.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { plural } from '../core/format-b2e68384da8d2f36.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { workspaceHash } from '../core/routes-bbf32923220ec52d.js';
import { panel, table } from '../components/blocks-6b2d43608253a84f.js';
import { callout } from '../components/callout-a906e34ef11cba9d.js';
import { cmdLine } from '../components/cmd-line-471c08b813d63f0b.js';

/// The manager in words: how it runs and its role apart; No fence is said every time (it acts as you).
function managerLine(m, d) {
  if (!m) return h('p', { class: 'grp-manager is-none', 'data-grp-manager': '' }, 'No group manager yet.');
  return h('p', { class: 'grp-manager' + (m.actsAsYou ? ' is-acts-as-you' : ''), 'data-grp-manager': m.name },
    h('b', null, m.name), ' · ', h('span', { 'data-grp-isolation': m.isolation }, m.isolationWords), ' · ', h('span', { 'data-grp-role': '' }, m.roleWords),
    m.state ? h('span', { 'data-grp-state': m.state }, ' · ' + m.state) : null,
    m.state === 'not started' || m.state === 'stopped' ? h('span', { class: 'muted' }, ' — ', cmdLine('doz group start ' + d.name)) : null);
}

/// The stack: the group manager on no floor, a floor per member (its own manager, else "reports to" the group manager),
/// the group's services and schedules below.
function stack(d) {
  const top = h('div', { class: 'grp-roof', 'data-grp-roof': '' }, icon('crown'), ' ', d.manager ? d.manager.name : 'no group manager',
    d.manager ? h('span', { class: 'muted' }, ' — a seat in ' + plural(d.members.filter((m) => m.seat).length, 'member')) : null);
  const floors = d.members.map((m) => h('a', { class: 'grp-floor' + (m.manager ? '' : ' is-reports'), href: workspaceHash(m.workspace), 'data-grp-floor': m.workspace },
    h('span', { class: 'grp-floor-name' }, m.workspace),
    h('span', { class: 'grp-floor-desk' }, m.manager ? 'manager: ' + m.manager : 'manager’s desk · empty, reports to ' + (d.manager ? d.manager.name : 'you')),
    h('span', { class: 'grp-floor-count muted' }, plural(m.agents, 'agent') + (m.problems.length ? ' · ' + plural(m.problems.length, 'problem') : ''))));
  const base = [...d.services.map((s) => h('span', { class: 'grp-base-item', 'data-grp-service': s.name }, icon('server'), ' ', s.name, s.port ? ' :' + s.port : '')),
    ...d.schedules.map((s) => h('span', { class: 'grp-base-item', 'data-grp-schedule': s.name }, icon('clock'), ' ', s.name, ' → ', s.to))];
  return h('figure', { class: 'grp-stack', 'data-grp-stack': '', 'aria-label': 'The group ' + d.name + ', drawn' },
    top, h('div', { class: 'grp-floors' }, floors.length ? floors : h('div', { class: 'grp-floor is-empty' }, 'no members yet')),
    h('div', { class: 'grp-base' }, base.length ? base : h('span', { class: 'muted' }, 'no services or schedules of the group')));
}

export async function viewGroup() {
  const d = await api('groups/' + encodeURIComponent(state.param));
  const rows = d.members.map((m) => h('tr', { 'data-grp-member': m.workspace },
    h('td', null, h('a', { href: workspaceHash(m.workspace) }, h('b', null, m.workspace))),
    h('td', { 'data-grp-watcher': m.watcher }, m.watcherWords),
    h('td', null, m.seatWords),
    h('td', null, m.agents + ' (' + m.running + ' running)'),
    h('td', null, m.openRun || '—'),
    h('td', null, m.problems.length ? m.problems.map((p) => h('div', { class: 'grp-problem' }, p)) : '—')));
  const services = d.services.map((s) => h('tr', { 'data-grp-service-row': s.name }, h('td', null, h('b', null, s.name)), h('td', null, s.state),
    h('td', null, s.port ? String(s.port) : '—'), h('td', null, s.isolation === 'unfenced' ? 'No fence' : 'Fenced'), h('td', null, tildePath(s.folder))));
  const schedules = d.schedules.map((s) => h('tr', { 'data-grp-schedule-row': s.name }, h('td', null, h('b', null, s.name)), h('td', null, s.to),
    h('td', null, s.when), h('td', null, s.state)));
  return h('div', { class: 'grp-page', 'data-grp-page': d.name },
    h('div', { class: 'head' }, h('h1', null, d.name), h('span', { class: 'muted' }, ' a workspace group')),
    managerLine(d.manager, d),
    d.manager && d.manager.actsAsYou ? callout('warn', { compact: true, title: d.manager.name + ' acts as you',
      body: 'It runs with No fence: it uses your files and your logins. Its role is recorded and shown, never enforced.' }) : null,
    stack(d),
    h('section', null, h('h2', null, 'Members'),
      panel(table(['Workspace', 'Watched by', 'Seat', 'Agents', 'Open run', 'Needs looking at'], rows), 'No members yet.'),
      h('p', null, cmdLine('doz group add ' + d.name + ' WORKSPACE'))),
    h('section', null, h('h2', null, 'Group room'),
      d.room ? h('p', null, h('a', { href: '#/chat/' + d.room, 'data-grp-room': d.room }, '#' + d.room),
        d.roomMembers ? h('span', { class: 'muted' }, ' — ' + d.roomMembers.join(', ')) : null)
        : h('p', { class: 'muted' }, 'No room yet: chat was off when the group was made.')),
    h('section', null, h('h2', null, 'Services and schedules'),
      panel(table(['Service', 'State', 'Port', 'Runs', 'Folder'], services), 'No services of the group.'),
      panel(table(['Schedule', 'To', 'When', 'State'], schedules), 'No schedules of the group.'),
      h('p', { class: 'sub' }, 'The group’s own folder: ', h('code', null, tildePath(d.folder)), '. ', cmdLine('doz service add NAME --group ' + d.name + ' --folder DIR -- COMMAND'))),
    callout('info', { compact: true, title: 'Changed in a terminal on this Mac', body: 'Groups are made and changed with doz group (new, add, remove, rm); this page only shows one.' }));
}
