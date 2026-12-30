// views/mac — The sessions held on the Mac (`doz hold`, `doz run @mac`, a workspace's agents there): the list the daemon
// gives (`mac/sessions`, read for Sessions — views/sessions.js — and an agent's screen) and ONE pane that watches, types
// into (on a click), ends, restarts, keeps running and — this Mac's own browser only — forgets them (each carried back
// first; never a workspace's); it never opens one (that is the person's command on the Mac, or New session on the Mac…,
// the wizard). 902: the pane is built once and moved into the page that shows it (Sessions' pane slot, or `#mac` for an
// agent's screen framed by its workspace), so a live refresh never tears it down. An unfenced session runs as you, with
// your files, Keychain and network: its chip says No isolation; a session whose own command line bypasses its permissions
// is marked so. The pane opens in WATCH mode (nothing typed reaches the session); its two-state toggle (Watching |
// Controlling) attaches interactively; its ⋯ holds everything that changes it. Another computer gets what
// `serve.mac_sessions` allows (the server says, in `access`).
// 683 M5: a FENCED session (doz run @mac --fenced) is held to its folder and Dozable's proxy — its pane carries the
// server's chips (Fenced / Fenced (Xcode) / Guard rail / Keychain open / Shared config / GitHub: push, then "+N"), and the
// marks that are news (stopped for git, network waiting, refusals). The pane has four tabs: the screen, "What it can do"
// (the host's capability rows; the bridges switched live), Network (read-only permissions + the log) and Conversations
// (archived transcripts, exported by a typed download).
import { $, h } from '../dom/h-f853cc7eb6672c45.js';
import { icon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { when } from '../core/format-b2e68384da8d2f36.js';
import { tildePath } from '../core/paths-074fefdb8b1d48aa.js';
import { MAC } from '../core/places-7ba88f68608c4f76.js';
import { setting, terminalsAllowed } from '../core/settings-1dd31ee086a35147.js';
import { btn } from '../components/button-030d384b64f8d75d.js';
import { callout } from '../components/callout-a906e34ef11cba9d.js';
import { confirmAction } from '../components/dialog-2540b4d9a6d03159.js';
import { noteMacStatuses, showingMacSession } from '../components/attention-2d57bbfbe2b13d30.js';
import { bootTerm, closeTerminal, newTerm, paintCover } from '../components/terminal-4afe85c9e17e7e40.js';
import { actOrThrow } from '../core/operations-f3ac7eb0f329eac2.js';
import { bytes } from '../core/format-b2e68384da8d2f36.js';
import { dialog } from '../components/dialog-2540b4d9a6d03159.js';
import { panel, table } from '../components/blocks-6b2d43608253a84f.js';
import { capChips, capabilitiesPanel, fenceMarks } from './mac-capabilities-1e08894c72c11372.js';
import { openMacWizard } from './mac-wizard-253e9794d658cc77.js';
import { frameBar, frameOf, memberStrip } from '../components/agent-frame-a92680fd6b2fb544.js';
import { moreMenu } from '../components/menus-2bfb74f31fa5969c.js';
import { consentLine, keepChip, keepLine, startAtLoginSwitch } from '../components/keep-running-d32f5c6fd818e1fa.js';
import { pageFailure } from '../components/notices-3070b97612c22653.js';
import { isRemote, macName } from '../core/session-9ffd1ff6fb7c6f8a.js';
import { filingRefusal, putInWorkspace } from '../components/put-in-workspace-c17599117dc5a349.js';
import { networkPanel } from './sandbox-network-0675ee86f377e14b.js';
import { canDoHash, placeHash } from '../core/routes-0afd54d698e480ff.js';
import { state } from '../core/state-f551ebce9066b2c8.js';

const mac = { built: false, active: false, sessions: [], access: 'interactive', plan: false, refused: '', notices: [], lastList: 0, timer: null,
              listeners: new Set(), root: null, notes: null, empty: null,
              pane: null, term: null, open: null, tab: 'screen', tabBody: null, tabs: null, head: null, bridgeErr: '' };

/// The permanent mark of everything here: no sandbox, no proxy, nothing around it.
export function noIsolationChip() {
  return h('span', { class: 'mac-chip', title: 'Runs as you on this Mac: your files, Keychain and network. No sandbox, no proxy.' },
    icon('triangle-alert'), 'No isolation');
}
/// A session whose command line bypasses its permissions — its own, or (809: since 0.60.23) a workspace's No-fence worker
/// started bypassed because the workspace asked for it (`doz workspace edit W --worker-bypass on`).
export function bypassedChip() {
  return h('span', { class: 'mac-chip mac-bypassed', title: 'It runs without asking permission: its own command asked for it, or its workspace starts No-fence workers bypassed' }, 'permissions bypassed');
}
/// 942: a session that still runs an older doz than the one running now (after an upgrade) — amber; its click opens the
/// usual Restart confirmation (this browser may act: `can`), which brings it up to date. null: it is not behind.
export function outdatedChip(s, can) {
  const hd = s && s.holder;
  if (!hd || !hd.behind) return null;
  const runs = hd.sameVersion ? 'another build of doz ' + (hd.version || hd.current) : hd.version ? 'doz ' + hd.version : 'an older doz';
  const title = 'Runs ' + runs + '; doz ' + hd.current + ' runs now. Restart brings it up to date — '
    + (s.holderContinues ? 'its conversation continues.' : 'it starts afresh.');
  if (!can) return h('span', { class: 'mac-chip mac-outdated', title, 'data-mac-outdated': s.name }, '↻ older doz');
  return h('button', { type: 'button', class: 'mac-chip mac-outdated mac-outdated-act', title, 'data-mac-outdated': s.name,
                       on: { click: (ev) => { ev.stopPropagation(); macRestart(s); } } }, '↻ older doz');
}

// ── 902: the list, read for Sessions (views/sessions.js) and an agent's screen ──────────────────────────────────────
/// What the last read said: the sessions, what this browser may do (`access`), whether it is the Mac's own browser
/// (`plan`), the notices that need you, and why it was refused (another computer without serve.mac_sessions).
export function macList() {
  return { sessions: mac.sessions, access: mac.access, plan: mac.plan, notices: mac.notices, refused: mac.refused };
}
/// Told after every read of the list (Sessions draws its rows from it).
export function onMacList(fn) { mac.listeners.add(fn); return () => mac.listeners.delete(fn); }

/// The list (at most every 2 s unless forced; looking never starts a host — the server reads the Mac's socket folder).
export async function macRefresh(force) {
  if (!force && Date.now() - mac.lastList < 2000) return;
  mac.lastList = Date.now();
  try {
    const r = await api('mac/sessions');
    mac.sessions = Array.isArray(r.sessions) ? r.sessions : [];
    noteMacStatuses(mac.sessions);                 // 859: a turn that is yours, looked at in the pane
    mac.access = r.access === 'watch' ? 'watch' : 'interactive';
    mac.plan = r.plan === true;
    mac.notices = Array.isArray(r.needsYou) ? r.needsYou : [];
    mac.refused = '';
  } catch (e) {
    mac.sessions = [];
    mac.refused = e.status === 403 ? 'The Mac’s sessions are not shared with this browser (the Mac’s setting serve.mac_sessions).' : (e.message || String(e));
  }
  for (const fn of mac.listeners) fn();
  if (mac.active) renderFramed();
  if (mac.open && !mac.sessions.some((x) => x.name === mac.open.session)) closeMacPane();
  else if (mac.open) paintPaneHead();
}

/// The wizard's starting folder: the newest session's — never a temporary folder (/tmp, /var/folders and their /private
/// spellings: a session started from one is no project to offer again); then it starts empty.
export function isTemporaryFolder(p) {
  return /^(\/private)?\/(tmp|var\/folders)(\/|$)/.test(String(p || ''));
}
function lastFolder() {
  const s = mac.sessions.filter((x) => x.folder).sort((a, b) => String(b.openedAt || '').localeCompare(String(a.openedAt || '')))[0];
  return s && !isTemporaryFolder(s.folder) ? s.folder : '';
}
/// New session on the Mac… — the wizard (this Mac's own browser: `plan`).
export function openNewMacSession() { openMacWizard({ folder: lastFolder() }); }

/// Ended or gone, and in no workspace (a workspace's own session is forgotten by its workspace): what Forget takes.
export function macRemovable(s) { return s.state !== 'running' && !s.workspace; }

// ── an agent's screen (#/w/NAME/agent/AGENT for an agent on the Mac): the pane alone, framed by its workspace ───────
function buildFramed() {
  mac.root = $('mac');
  mac.notes = h('div', { class: 'mac-old-login' });
  mac.empty = h('div', { class: 'empty', hidden: true });
  mac.built = true;
}
export async function macEnter(session) {
  if (!mac.built) buildFramed();
  mac.active = true;
  mac.root.replaceChildren(mac.notes, mac.empty);
  mountMacPane(mac.root);
  await macRefresh(true);
  clearInterval(mac.timer);
  mac.timer = setInterval(() => macRefresh(false), 5000);
  if (session && mac.sessions.some((s) => s.name === session)) openMacPane(session, 'watch');
  renderFramed();
}
export function macLeave() {
  if (!mac.active) return;
  mac.active = false;
  clearInterval(mac.timer);
  closeMacPane(true);                              // quiet: the address is already the next page's
}
/// The framed page is the pane alone (what needs you on the Mac is said on Sessions); with no such session, why.
function renderFramed() {
  if (!mac.root) return;
  const s = state.session ? mac.sessions.find((x) => x.name === state.session) : null;
  mac.empty.hidden = !!(s || mac.open);
  mac.empty.textContent = mac.refused || (state.session ? state.session + ' is not running on ' + macName() + ' now.' : '');
}

export function macRestart(s) {
  // 942: a session on an older doz comes back on the one running now.
  const back = s.holder && s.holder.behind ? ' It comes back on doz ' + s.holder.current + '.' : '';
  confirmAction('Restart ' + s.name, 'Its program stops and starts again in ' + (s.folder ? tildePath(s.folder) : 'its folder') + '. Claude continues the folder’s newest conversation when there is one.' + back,
    s.name, { action: 'mac-session-restart', session: s.name });
}
export function macEnd(s) {
  confirmAction('End ' + s.name, 'Its program on ' + macName() + ' is hung up, then terminated, then killed if it must be. What it is doing now is lost.', s.name,
    { action: 'mac-session-end', session: s.name });
}
/// Remove (forget) ended and gone sessions: each one's conversations are carried back first; a gone one can no longer be
/// restarted. The dialog names them; the action names exactly them (the daemon keeps any that is running again by then).
function removeDialog(list, body) {
  const gone = list.filter((s) => s.state === 'gone').map((s) => s.name);
  const text = 'Dozable forgets ' + list.map((s) => s.name).join(', ') + ': their records, screens and session folders. '
    + 'Their conversations are carried back first. '
    + (gone.length ? (gone.length === 1 ? gone[0] + ' is gone and' : gone.join(', ') + ' are gone and') + ' can no longer be restarted. ' : '')
    + 'Nothing running is touched.';
  dialog(list.length === 1 ? 'Forget ' + list[0].name : 'Clear ' + list.length + ' ended sessions', text, [], list.length === 1 ? 'Forget' : 'Clear ended',
    async () => { await actOrThrow(body); macRefresh(true); }, { danger: true, icon: 'trash-2' });
}
/// Forget one ended or gone session (this Mac's own browser: the server refuses another computer).
export function macForget(s) { removeDialog([s], { action: 'mac-session-forget', session: s.name }); }
/// Clear ended: forget every ended or gone session in no workspace — the names the page shows (never a workspace's).
export function macForgetEnded() {
  const list = mac.sessions.filter(macRemovable);
  if (list.length) removeDialog(list, { action: 'mac-sessions-forget-ended', sessions: list.map((s) => s.name) });
}

// ── the pane: watch by default, interactive on a click ──────────────────────────
/// The pane lives in whichever page shows it (Sessions, or an agent's screen): built once, moved there.
export function mountMacPane(container) {
  if (!mac.pane) mac.pane = h('div', { class: 'mac-pane', hidden: true });
  if (mac.pane.parentElement !== container) container.append(mac.pane);
}
/// The session whose pane is open (null: none).
export function macPaneSession() { return mac.open ? mac.open.session : null; }
/// Open the pane on `session` — `mode` 'watch' (the default: nothing typed reaches it) or 'interactive'; `tab` one of its
/// tabs (screen, can, network, conversations).
export function openMacPane(session, mode, tab) {
  if (!terminalsAllowed()) return;
  if (!mac.pane) return;
  if (mode === 'interactive' && mac.access !== 'interactive') mode = 'watch';
  if (mac.open && mac.open.session === session && mac.open.mode === mode) { if (tab) showTab(tab); return; }
  closeMacPane(true);
  mac.tab = tab || 'screen';
  const s = mac.sessions.find((x) => x.name === session) || {};
  const t = newTerm(MAC, session, mode);
  t.grid = true;                                   // never a tab of a sandbox page
  if (s.state === 'gone') t.saved = { savedAt: null, reason: 'gone' };
  mac.term = t;
  mac.open = { session, mode };
  const host = h('div', { class: 'mac-pane-host' });
  mac.head = h('div', { class: 'mac-pane-head' });
  mac.tabs = h('div', { class: 'segmented mac-tabs', role: 'tablist', 'aria-label': 'Session' });
  mac.tabBody = h('div', { class: 'mac-tab-body' });
  mac.stop = h('div', { class: 'mac-stop' });
  mac.modeBox = h('div', { class: 'mac-mode-box' });   // Watching | Controlling, right-aligned in the tab strip
  // An agent's screen (#/w/NAME/agent/AGENT): the workspace's frame; its own address: where it is filed, if anywhere.
  const frame = frameOf('mac', session);
  mac.frame = frame ? frameBar(frame) : memberStrip('@mac/' + session);
  mac.pane.replaceChildren(mac.frame, mac.head, mac.stop, h('div', { class: 'mac-tabs-row' }, mac.tabs, mac.modeBox), host, mac.tabBody);
  mac.host = host;
  paintPaneHead();
  mac.pane.hidden = false;
  host.append(t.els.wrap);
  showTab(mac.tab);
  paintCover(t);
  history.replaceState(history.state, '', location.pathname + placeHash('mac', session, null, state.frame));
  if (state.view === 'sessions') { state.param = MAC; state.session = session; }
  showingMacSession(session);                      // 859: shown in a focused window counts as looked
  bootTerm(t, setting('ui.terminal_font_size', 13));
  for (const fn of mac.listeners) fn();
}
function current() { return mac.open ? mac.sessions.find((x) => x.name === mac.open.session) || null : null; }

/// The pane's head, tabs and stop notice — painted again at each list (the terminal is never rebuilt).
function paintPaneHead() {
  const s = current();
  if (!s || !mac.head) return;
  const mode = mac.open.mode, session = s.name;
  // 902: where it runs — the Mac's name and its folder (never "this Mac"); the details of its isolation are the chips.
  mac.head.replaceChildren(
    h('span', { class: 'mac-pane-title' }, icon('monitor'), session),
    h('span', { class: 'mac-pane-where', title: s.folder || '' }, macName() + (s.folder ? ' · ' + tildePath(s.folder) : '')),
    capChips(s, () => canTab(s)), ...fenceMarks(s, (tab) => showTab(tab)), ...(s.bypassed ? [bypassedChip()] : []),
    ...[outdatedChip(s, mac.access === 'interactive')].filter(Boolean),
    ...(s.keep ? [keepChip(s.keep), keepLine(s.keep)] : []), ...[consentLine(s)].filter(Boolean),
    h('span', { class: 'mac-pane-acts' },
      ...[s.keep ? startAtLoginSwitch(s.name, s, { onDone: () => macRefresh(true) }) : null].filter(Boolean), paneMore(s),
      btn('Close', () => closeMacPane(), { small: true, quiet: true, iconOnly: true, icon: 'x' })));
  mac.modeBox.replaceChildren(
    ...(mode === 'watch' ? [h('span', { class: 'mac-pane-mode' }, 'what you type does not reach it')] : []),
    modeToggle(s, mode));
  mac.pane.classList.toggle('is-fenced', !!s.fenced);
  // Stopped for a git config change: Review (what was taken out) and Resume (the host refuses while it is there again).
  const f = s.fence;
  mac.stop.replaceChildren(...(f && f.stoppedForGit ? [callout('bad', { compact: true, cls: 'mac-stopped', attrs: { 'data-stopped': '' }, title: 'Stopped: git config',
    body: 'It changed a git config in a way a fenced session may not (' + f.stoppedForGit + '). The change was taken out and kept aside; every process of its fence is paused until you resume it.',
    actions: [btn('Review…', () => review(s), { small: true, icon: 'list-checks' }),
      mac.access === 'interactive' ? btn('Resume', () => resume(s), { small: true, primary: true, icon: 'play' }) : null] })] : []));
  const tabs = [['screen', 'Screen', 'monitor'], ['can', 'What it can do', 'shield'], ...(s.fenced ? [['network', 'Network', 'activity'], ['conversations', 'Conversations', 'history']] : [])];
  if (!tabs.some(([id]) => id === mac.tab)) mac.tab = 'screen';
  // Framed by a workspace, "What it can do" is the agent's Can do there (the same rows, with its control and its room).
  const framed = frameOf('mac', s.name);
  if (framed && mac.tab === 'can') mac.tab = 'screen';
  mac.tabs.replaceChildren(...tabs.map(([id, label, ic]) => framed && id === 'can'
    ? h('a', { class: 'seg', role: 'tab', 'data-mac-tab': id, 'aria-selected': 'false', href: canDoHash(framed.workspace, framed.agent) }, icon(ic), 'Can do')
    : h('button', { type: 'button', class: 'seg' + (id === mac.tab ? ' active' : ''), role: 'tab', 'data-mac-tab': id,
      'aria-selected': id === mac.tab ? 'true' : 'false', on: { click: () => showTab(id) } }, icon(ic), label)));
  if (mac.tab === 'can') paintTab();
}

/// The pane's ⋯ (902: everything that changes the session is here, the screen stays the pane's): Restart, End, Keep
/// running, Forget (an ended one in no workspace — this Mac's own browser), and Put in a workspace (a loose one; one in a
/// workspace: the strip above says where).
function paneMore(s) {
  return moreMenu('More for ' + s.name, macSessionItems(s, { pane: true }), { small: true, data: { macPaneMore: s.name } }).el;
}
/// The things one session on the Mac can have done to it — the pane's ⋯ and its row's on Sessions.
export function macSessionItems(s, o = {}) {
  const can = mac.access === 'interactive';
  const watchOnly = 'This browser may only watch (the Mac’s setting serve.mac_sessions)';
  const remote = isRemote(), running = s.state === 'running';
  const l = state.workspaces;
  const loose = !!l && !l.workspaces.some((w) => (w.places || []).includes('@mac/' + s.name));
  const why = filingRefusal();
  const items = [];
  if (!o.pane) items.push({ label: 'Watch', icon: 'eye', desc: 'Its screen here — what you type does not reach it', onSelect: () => o.open && o.open('watch') },
    { label: 'Control', icon: 'terminal', desc: 'Attached: what you type reaches it', disabled: !can || !running, why: !can ? watchOnly : 'It is not running',
      onSelect: () => o.open && o.open('interactive') });
  items.push({ label: 'Restart…', icon: 'rotate-ccw', desc: 'Stop it and start it again in its folder', disabled: !can, why: watchOnly, data: { macRestart: s.name }, onSelect: () => macRestart(s) });
  if (running) items.push({ label: 'End…', icon: 'power', danger: true, desc: 'Its program stops', disabled: !can, why: watchOnly, data: { macEnd: s.name }, onSelect: () => macEnd(s) });
  items.push(s.keep
    ? { label: 'Stop keeping it running', icon: 'pause', desc: 'Dozable no longer restarts it when it dies', disabled: remote, why: 'Only in this Mac’s own browser (doz sessions unkeep @mac ' + s.name + ')',
      data: { macKeep: s.name }, onSelect: () => keep(s, false) }
    : { label: 'Keep running', icon: 'rotate-ccw', desc: 'Restarted when it dies, never when it is quiet', disabled: remote, why: 'Only in this Mac’s own browser (doz sessions keep @mac ' + s.name + ')',
      data: { macKeep: s.name }, onSelect: () => keep(s, true) });
  if (macRemovable(s)) items.push({ label: 'Forget…', icon: 'trash-2', danger: true, desc: 'Its record, screen and session folder (its conversations are carried back first)',
    disabled: !mac.plan, why: 'Only in this Mac’s own browser (doz sessions @mac --forget ' + s.name + ')', data: { macForget: s.name }, onSelect: () => macForget(s) });
  items.push(loose ? { label: 'Put in a workspace…', icon: 'folder-input', desc: 'Only the workspace’s record changes', disabled: !!why, why, data: { 'put-in': '@mac/' + s.name },
    onSelect: () => putInWorkspace('@mac/' + s.name, { running }) }
    : { label: 'In a workspace' + (s.workspace ? ' — ' + s.workspace : ''), icon: 'layers', disabled: true, why: l ? 'Take it out there first' : 'The workspaces are being read' });
  return items;
}
/// Keep running on or off — exactly `agent-keep` (the CLI's `doz sessions keep|unkeep @mac S`), this Mac's own browser only.
async function keep(s, on) {
  try { await actOrThrow({ action: 'agent-keep', session: s.name, keep: on }); macRefresh(true); }
  catch (e) { pageFailure(e.message || String(e)); }
}

/// The pane's two-state toggle: Watching (nothing typed reaches it) | Controlling (attached for real). Controlling is
/// offered only to a browser that may type (`access` interactive) and only while the session runs; otherwise it is
/// disabled with the reason in its title.
function modeToggle(s, mode) {
  const why = mac.access !== 'interactive' ? 'This browser may only watch (the Mac’s setting serve.mac_sessions)'
    : s.state !== 'running' ? 'It is not running' : '';
  const seg = (id, label, ic, disabled, title) => h('button', { type: 'button', class: 'seg' + (mode === id ? ' active' : ''),
    'aria-pressed': mode === id ? 'true' : 'false', 'data-mac-mode': id, disabled: disabled || null, title: title || null,
    on: { click: () => { if (mode !== id) openMacPane(s.name, id, mac.tab); } } }, icon(ic), label);
  return h('span', { class: 'segmented mac-mode-toggle', role: 'group', 'aria-label': 'Watching or controlling' },
    seg('watch', 'Watching', 'eye', false, 'Read-only: nothing you type reaches it'),
    seg('interactive', 'Controlling', 'terminal', !!why && mode !== 'interactive', why || 'Attached: what you type reaches the program'));
}

/// "What it can do": framed by a workspace, its Can do there; else this pane's tab.
function canTab(s) {
  const f = frameOf('mac', s.name);
  if (f) { location.hash = canDoHash(f.workspace, f.agent); return; }
  showTab('can');
}

function showTab(tab) {
  mac.tab = tab;
  for (const b of mac.tabs ? mac.tabs.children : []) { const on = b.dataset.macTab === tab; b.classList.toggle('active', on); b.setAttribute('aria-selected', on ? 'true' : 'false'); }
  if (mac.host) mac.host.hidden = tab !== 'screen';
  paintTab();
}

async function paintTab() {
  const s = current();
  if (!s || !mac.tabBody) return;
  const tab = mac.tab;
  mac.tabBody.hidden = tab === 'screen';
  if (tab === 'screen') { mac.tabBody.replaceChildren(); return; }
  if (tab === 'can') {
    mac.tabBody.replaceChildren(
      mac.bridgeErr ? callout('bad', { compact: true, body: mac.bridgeErr, dismiss: () => { mac.bridgeErr = ''; paintTab(); } }) : '',
      capabilitiesPanel(s, { canEdit: mac.access === 'interactive' && s.state === 'running', onBridge: (field, v) => bridge(s, field, v), onNetwork: () => showTab('network') }));
    return;
  }
  if (tab === 'network') {
    try {
      const r = await api('mac/sessions/' + encodeURIComponent(s.name) + '/network');
      if (mac.tab !== 'network' || current()?.name !== s.name) return;
      const denials = r.denials.slice().reverse().map((x) => h('tr', null, h('td', null, when(x.time)), h('td', { class: 'mono' }, x.process), h('td', null, x.operation), h('td', { class: 'mono' }, x.target)));
      mac.tabBody.replaceChildren(networkPanel(r.network, { commands: r.commands }),
        h('h2', null, 'What its fence refused'),
        h('div', { class: 'toolbar' }, r.denialLog === 'on' ? r.denials.length + ' seen (macOS folds repeats of one)' : r.denialLog === 'unavailable' ? 'This account may not read the system log — the refusals are not shown (nothing else is affected).' : 'Shown while a host runs.'),
        panel(table(['When', 'Program', 'What', 'Refused'], denials), 'No refusals seen.'));
    } catch (e) { mac.tabBody.replaceChildren(callout('bad', { compact: true, body: e.message || String(e) })); }
    return;
  }
  if (tab === 'conversations') {
    try {
      const r = await api('mac/sessions/' + encodeURIComponent(s.name) + '/transcripts');
      if (mac.tab !== 'conversations') return;
      const base = '/api/v1/mac/sessions/' + encodeURIComponent(s.name) + '/transcripts/';
      const rows = r.items.map((x) => h('tr', { 'data-transcript': x.name }, h('td', null, stamp(x.endedAt)), h('td', { class: 'mono' }, x.name), h('td', { class: 'num' }, bytes(x.bytes)),
        h('td', null, mac.access === 'interactive' ? h('a', { class: 'btn sm quiet', href: base + encodeURIComponent(x.endedAt) + '/' + encodeURIComponent(x.name), download: x.endedAt + '-' + x.name }, icon('download'), 'Export') : '')));
      mac.tabBody.replaceChildren(
        h('p', { class: 'sub' }, 'Conversations of this fenced session, kept in Dozable’s archive when it ended (history: keep)'
          + (r.carriedTo ? ' — and copied into ' + tildePath(r.carriedTo) + ', where a later claude --resume finds them' : '') + '. Transcripts only: never its memory or settings.'),
        panel(table(['Ended', 'Conversation', 'Size', ''], rows, [2]), 'None kept yet — they are archived when the session ends.'));
    } catch (e) { mac.tabBody.replaceChildren(callout(e.status === 404 ? 'info' : 'bad', { compact: true, body: e.message || String(e) })); }
  }
}
/// An archive stamp (`20261113T101500Z`) as a time.
function stamp(st) {
  const m = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/.exec(st || '');
  return m ? new Date(Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6])).toLocaleString() : st;
}

async function bridge(s, field, value) {
  try { mac.bridgeErr = ''; await actOrThrow({ action: 'mac-session-bridges', session: s.name, [field]: value }); setTimeout(() => macRefresh(true), 600); }
  catch (e) { mac.bridgeErr = e.message || String(e); paintTab(); }
}
async function review(s) {
  let items = [];
  try { items = (await api('mac/sessions/' + encodeURIComponent(s.name) + '/quarantine')).items; } catch (e) { items = [{ name: 'error', text: e.message || String(e) }]; }
  const list = h('div', { class: 'mac-quarantine' }, items.length ? items.map((x) => h('div', null, h('div', { class: 'muted' }, x.name), h('pre', { class: 'mac-q-text' }, x.text)))
    : h('div', { class: 'empty' }, 'Nothing kept aside.'));
  dialog('What was taken out of ' + s.name, 'The git guard took these out of the session’s git config and kept them here. Resume continues the session without them.',
    [{ name: 'q', type: 'custom', el: list, get: () => null }], mac.access === 'interactive' ? 'Resume' : 'Close',
    async () => { if (mac.access === 'interactive') await resume(s); }, { icon: mac.access === 'interactive' ? 'play' : 'x' });
}
async function resume(s) {
  try { await actOrThrow({ action: 'mac-session-resume', session: s.name }); setTimeout(() => macRefresh(true), 600); }
  catch (e) { mac.bridgeErr = e.message || String(e); showTab('can'); }
}

/// Close the pane (`quiet`: another is opening in its place). On Sessions the address goes back to the page's own.
export function closeMacPane(quiet) {
  const was = mac.open;
  if (mac.term) { closeTerminal(mac.term.id); mac.term = null; }
  mac.open = null;
  showingMacSession(null);
  if (mac.pane) { mac.pane.hidden = true; mac.pane.replaceChildren(); }
  if (quiet || !was) return;
  if (state.view === 'sessions' && state.param === MAC) {
    state.param = null; state.session = null;
    history.replaceState(history.state, '', location.pathname + '#/sessions');
  }
  for (const fn of mac.listeners) fn();
}
