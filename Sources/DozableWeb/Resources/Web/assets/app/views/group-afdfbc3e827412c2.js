// views/group — A workspace group's page (#/g/NAME): the group drawn as a stack by the pinned isometric engine (stack/1,
// vendor/isometric-engine, loaded by the one lazy import the compiler allows here) — one floor per member, the group
// manager on the roof (on no floor), the group's own services and schedules on the base —, then one row per member (who
// watches it, its seat, its agents and open run, what needs looking at), the group room and the group's services and
// schedules. Read only: a group is changed in a terminal on this Mac (`doz group …`); the page shows the commands. The
// read is `doz group show G`'s (GET /api/v1/groups/NAME); another computer sees this Mac's sessions only as
// serve.mac_sessions allows.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { GROUP_THEME } from '../core/group-theme-177d5e523ae9bd28.js';
import { currentTheme } from '../core/space-pictures-7b553dd8f7bded0c.js';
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

/// The engine's stack model of a group: a floor per member (its own manager, else an empty desk that reports to the group
/// manager), the group manager on the roof, the group's services and schedules on the base floor.
/// Each drawn member's id → its agent program (the group manager's, each member's manager's; the "N more" have none).
export function groupAgents(d) {
  const out = {};
  if (d.manager) out['gm-' + d.manager.name] = d.manager.agent || '';
  for (const m of d.members) {
    if (m.manager) out['mgr-' + m.workspace] = m.managerAgent || '';
    out['n-' + m.workspace] = '';           // the members' "N more": no one program, never the sphere
  }
  return out;
}

export function groupStackModel(d) {
  const st = (m) => m.state || (m.running ? 'running' : 'stopped');
  const floors = [];
  const base = [...d.services.map((s) => ({ id: 'svc-' + s.name, kind: 'service', label: s.name, sub: s.port ? ':' + s.port : undefined, state: s.state })),
    ...d.schedules.map((s) => ({ id: 'sch-' + s.name, kind: 'schedule', label: s.name, sub: s.when, state: s.state }))];
  if (base.length) floors.push({ id: 'base', label: 'the group', kind: 'base', resources: base });
  for (const m of d.members) {
    floors.push({ id: 'w-' + m.workspace, label: m.workspace, problems: m.problems.length || undefined,
      manager: m.manager ? { id: 'mgr-' + m.workspace, name: m.manager, role: 'manager', state: m.running ? 'running' : 'stopped' } : null,
      members: m.agents > (m.manager ? 1 : 0) ? [{ id: 'n-' + m.workspace, name: (m.agents - (m.manager ? 1 : 0)) + ' more', role: 'member', state: m.running ? 'running' : 'stopped' }] : [] });
  }
  return { version: 1, id: 'g-' + d.name, marking: d.name, floors,
    roof: d.manager ? { members: [{ id: 'gm-' + d.manager.name, name: d.manager.name, role: 'manager', state: st(d.manager), plinth: d.manager.isolationWords }] } : undefined,
    states: { running: { tone: 'working', glyph: 'play' }, stopped: { tone: 'off', glyph: 'stop' }, 'not started': { tone: 'idle', glyph: 'dot' },
      'needs you': { tone: 'warning', glyph: 'ask' }, paused: { tone: 'idle', glyph: 'pause' }, active: { tone: 'good', glyph: 'check' },
      waiting: { tone: 'idle', glyph: 'pause' }, 'stopped-restarting': { tone: 'critical', glyph: 'cross' }, exited: { tone: 'off', glyph: 'stop' },
      restarting: { tone: 'warning', glyph: 'play' }, 'not-running': { tone: 'off', glyph: 'stop' }, 'managed-elsewhere': { tone: 'idle', glyph: 'dot' } },
    words: { emptyDesk: 'manager’s desk · empty', emptyDeskSub: d.manager ? 'reports to ' + d.manager.name : 'reports to you' } };
}

/// Each agent's avatar by its program (the owner's ruling): the sphere with eyes is the Grok bot's alone — never a Claude
/// agent's or any other vendor's. The pinned engine draws every member as that sphere and has no dome yet, so every other
/// agent is drawn as the engine's agent-session box (neutral) until an engine release brings the dome.
export function avatarFor(agent) { return /grok/i.test(agent || '') ? 'orb' : 'session'; }

/// `painted` with each member in `ids` drawn as it is in `plain` (the same drawing compiled with its avatar changed): the
/// member's group `<g … data-id="ID" …>…</g>` taken whole (balanced) from one and put in the other.
export function swapMembers(painted, plain, ids) {
  const span = (s, id) => {
    const at = s.indexOf('data-id="' + id + '"');
    if (at < 0) return null;
    const start = s.lastIndexOf('<g ', at);
    let depth = 0, i = start;
    const re = /<g[\s>]|<\/g>/g;
    re.lastIndex = start;
    for (let m = re.exec(s); m; m = re.exec(s)) {
      depth += m[0] === '</g>' ? -1 : 1;
      if (depth === 0) { i = m.index + 4; break; }
    }
    return [start, i];
  };
  let out = painted;
  for (const id of ids) {
    const a = span(out, id), b = span(plain, id);
    if (a && b) out = out.slice(0, a[0]) + plain.slice(b[0], b[1]) + out.slice(a[1]);
  }
  return out;
}

/// The still drawing's pose: the engine's "all" opening, fully open — every floor out, a staircase.
export const GROUP_POSE = Object.freeze({ opening: 'all', open: true });

/// The group drawn by the pinned isometric engine (loaded once, lazily); the list under it says the same in words.
function stack(d) {
  const fig = h('figure', { class: 'grp-stack', 'data-grp-stack': '', 'aria-label': 'The group ' + d.name + ', drawn' });
  const img = h('img', { class: 'grp-drawing', alt: 'The group ' + d.name + ': ' + d.members.map((m) => m.workspace).join(', '), decoding: 'async', 'data-grp-drawing': '' });
  fig.append(img);
  import('/assets/vendor-isometric-engine-99ff849b7b673b82.js').then((engine) => {
    const model = groupStackModel(d), mode = currentTheme();
    // Drawn exploded (the owner's choice): every floor slid out, so each member's desks and the base's services show.
    const pose = GROUP_POSE;
    let svg = engine.systems.stack.renderStackSvg(model, { theme: GROUP_THEME, mode, ...pose });
    // Avatars by program: the members that are not the Grok bot, drawn again with the neutral avatar and put in place.
    const agents = groupAgents(d);
    const swap = Object.keys(agents).filter((id) => avatarFor(agents[id]) !== 'orb');
    if (swap.length) {
      const { doc } = engine.systems.stack.stackDocument(model, pose);
      const visit = (n) => { if (swap.includes(n.id) && n.asset === 'orb') n.asset = 'session'; (n.nodes || []).forEach(visit); };
      for (const sc of doc.scenes) (sc.nodes || []).forEach(visit);
      const c = engine.systems.compile(JSON.stringify(doc), GROUP_THEME, { mode, resolveVars: true });
      if (c.ok) svg = swapMembers(svg, c.scenes[0].rendered.svg, swap);
    }
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg);
    fig.dataset.grpAvatars = Object.keys(agents).map((id) => id + '=' + (svg.includes('orb" data-id="' + id + '"') ? 'orb' : 'session')).join(' ');
    fig.dataset.grpDrawn = '1';
  }).catch((e) => { fig.dataset.grpDrawn = 'failed'; img.replaceWith(h('p', { class: 'muted' }, 'The drawing could not be made: ' + (e.message || e))); });
  // In words too (and the stable handles the walk reads): the roof, a floor per member, what is below.
  fig.append(h('div', { class: 'grp-floors grp-words' },
    h('div', { class: 'grp-roof', 'data-grp-roof': '' }, d.manager ? d.manager.name : 'no group manager'),
    ...d.members.map((m) => h('a', { class: 'grp-floor' + (m.manager ? '' : ' is-reports'), href: workspaceHash(m.workspace), 'data-grp-floor': m.workspace },
      h('span', { class: 'grp-floor-name' }, m.workspace),
      h('span', { class: 'grp-floor-desk' }, m.manager ? 'manager: ' + m.manager : 'manager’s desk · empty, reports to ' + (d.manager ? d.manager.name : 'you')))),
    h('div', { class: 'grp-base' }, ...d.services.map((s) => h('span', { class: 'grp-base-item', 'data-grp-service': s.name }, icon('server'), ' ', s.name)),
      ...d.schedules.map((s) => h('span', { class: 'grp-base-item', 'data-grp-schedule': s.name }, icon('clock'), ' ', s.name, ' → ', s.to)))));
  return fig;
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
