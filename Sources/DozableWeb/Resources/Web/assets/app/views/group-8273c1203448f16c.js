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
import { currentTheme } from '../core/space-pictures-0421ea32da3ddc9e.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { workspaceHash } from '../core/routes-bbf32923220ec52d.js';
import { AGENT_MARKS } from '../core/agent-marks-d472ddc1fa6fd61e.js';
import { panel, table } from '../components/blocks-6b2d43608253a84f.js';
import { callout } from '../components/callout-a906e34ef11cba9d.js';
import { cmdLine } from '../components/cmd-line-a5ed11036d5d5e13.js';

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
/// agent's or any other vendor's. The engine's `avatar` (0.40.1): 'orb' only for Grok; unset is its neutral session box.
export function avatarFor(agent) { return /grok/i.test(agent || '') ? 'orb' : 'session'; }

/// 799: each agent drawn as an agent (engine 0.42.0's `model.agents`, the v6 look), its body by its program. The owner, 2 Dec
/// (replacing "the sphere is the Grok bot's alone"): every known program is a sphere, told apart by its colour — all light,
/// v6's palette (avatars-v6), Cursor white like Grok (their logos tell them apart); any other program a neutral grey
/// geodesic (no vendor's colour).
export const AGENT_BODIES = Object.freeze({
  grok: { shape: 'sphere', colour: '#f4f4f2' },
  claude: { shape: 'sphere', colour: '#e2ab8e' },
  antigravity: { shape: 'sphere', colour: '#a9c8f2' },
  codex: { shape: 'sphere', colour: '#d7e2f2' },
  cursor: { shape: 'sphere', colour: '#f4f4f2' },
});
export const GENERIC_BODY = Object.freeze({ shape: 'geodesic', colour: '#b4b3ad' });   // 806: the studies' warm neutral grey
export function bodyFor(agent) {
  const a = String(agent || '').toLowerCase();
  for (const k of Object.keys(AGENT_BODIES)) if (a.includes(k)) return AGENT_BODIES[k];
  return GENERIC_BODY;
}
/// 799 (the owner, 2 Dec: "Yes, all five"): a known program's agent wears its logo on the floor under it (core/agent-marks,
/// registered with the engine before the drawing); any other program the engine's plain mark.
export function markFor(agent) {
  const a = String(agent || '').toLowerCase();
  return Object.keys(AGENT_MARKS).find((k) => a.includes(k));
}

/// The model drawn with agents: each member's body from its program (`bodyFor`) and its logo (`markFor`), its avatar 'orb'
/// only for Grok (what the engine falls back to). A floor's "N more" (no one program) is no agent — a body would say a
/// program it does not have — so it leaves the floor's members and its count goes on the floor's name ("engine · +2").
export function withAgents(model, agents) {
  const look = (a) => { const k = markFor(a); return k ? { ...bodyFor(a), mark: k } : { ...bodyFor(a) }; };
  const set = (m) => (m ? { ...m, agent: look(agents[m.id]), ...(avatarFor(agents[m.id]) === 'orb' ? { avatar: 'orb' } : {}) } : m);
  return { ...model, agents: { mark: 'floor' },
    roof: model.roof ? { ...model.roof, members: (model.roof.members || []).map(set) } : model.roof,
    floors: model.floors.map((f) => {
      const more = (f.members || []).filter((m) => m.id.startsWith('n-'));
      const count = more.reduce((n, m) => n + (parseInt(m.name, 10) || 0), 0);
      return { ...f, label: count ? f.label + ' · +' + count : f.label, manager: f.manager ? set(f.manager) : f.manager,
        members: (f.members || []).filter((m) => !m.id.startsWith('n-')).map(set) };
    }) };
}

/// A press on the drawing (the engine's `select`, since 0.44.0): an agent opens its workspace's page (the group manager, on the roof,
/// has no one workspace: nothing). A floor opens or closes itself — the engine's own — and its page is the words list's link.
export function selectTarget(detail) {
  const id = String(detail?.modelId || detail?.id || '');
  if (detail?.kind === 'floor') return null;
  const m = /^(?:mgr|n)-(.+)$/.exec(id);
  return m ? m[1] : null;
}

/// The drawing's pose: the engine's "all" opening, fully open — every floor out, a staircase.
export const GROUP_POSE = Object.freeze({ opening: 'all', open: true });

/// The group drawn by the pinned isometric engine's <isometric-diagram> (loaded once, lazily; it defines the element):
/// fitted, with its own zoom (⌘/Ctrl-wheel, pinch), pan (drag), refit (double-click) and Enlarge. The list under it says
/// the same in words.
function stack(d) {
  const fig = h('figure', { class: 'grp-stack', 'data-grp-stack': '', 'aria-label': 'The group ' + d.name + ', drawn' });
  const el = h('isometric-diagram', { class: 'grp-drawing', opening: GROUP_POSE.opening, open: '', mode: currentTheme(),
    label: 'The group ' + d.name + ': ' + d.members.map((m) => m.workspace).join(', '), 'data-grp-drawing': '' });
  fig.append(el);
  const agents = groupAgents(d);
  const model = withAgents(groupStackModel(d), agents);
  el.addEventListener('select', (ev) => { const w = selectTarget(ev.detail); if (w) location.hash = workspaceHash(w); });
  import('/assets/vendor-isometric-engine-745e3dbed8d372c9/isometric-diagram.js').then((engine) => {
    engine.registerAgentMarks(AGENT_MARKS);
    el.stack = model;
    fig.dataset.grpAvatars = Object.keys(agents).filter((id) => !id.startsWith('n-')).map((id) => id + '=' + bodyFor(agents[id]).shape + ':' + (markFor(agents[id]) || 'plain')).join(' ');
    fig.dataset.grpDrawn = '1';
  }).catch((e) => { fig.dataset.grpDrawn = 'failed'; el.replaceWith(h('p', { class: 'muted' }, 'The drawing could not be made: ' + (e.message || e))); });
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
