// components/terminal — A browser terminal (591): its sandboxed frame, socket, cover, paste, saved screen and boot log.
import { buildLogNode } from './build-log-801d4b20884dc30f.js';
import { upcall } from '../core/hooks-a4b871a481b363cd.js';
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { icon, PHASE_GLYPH, setButton, withIcon } from '../dom/icons-aaec6b77d82a3494.js';
import { api } from '../core/api-496fd9f39af2a514.js';
import { bytes, elapsedText, ms, when } from '../core/format-b2e68384da8d2f36.js';
import { act, TRANSITION_LABEL, transitionOf, waitForOp } from '../core/operations-f3ac7eb0f329eac2.js';
import { sandboxBusy, sandboxImage, sandboxPhase } from '../core/sandboxes-00ef9eae41f10eb7.js';
import { bootViewOnStart, setting, terminalsAllowed } from '../core/settings-1dd31ee086a35147.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { INPUT_CHUNK, PASTE_CONFIRM_BYTES, PASTE_MAX_BYTES, sview, terminals, termUI } from '../core/terminals-e2028f16ee8fa887.js';
import { isInt, quietly, safeLink, utf8 } from '../core/util-470f8f8eecbc69db.js';
import { validGrid } from '../core/grid-4b92452852ac3a96.js';
import { placePath, screenPath } from '../core/places-7ba88f68608c4f76.js';
import { bridgeNotice, failureFor } from './notices-3070b97612c22653.js';
import { placeHash } from '../core/routes-0afd54d698e480ff.js';
import { openExternal } from '../core/windows-392fe33565b4f8f7.js';
// Calls up the layers (provided by app.js — core/hooks.js):
const lifecycle = upcall('lifecycle'), paintTabs = upcall('paintTabs'), renderTerminals = upcall('renderTerminals'), syncConsoleTab = upcall('syncConsoleTab');

// This page opens no window by itself: only a link the person Cmd-clicked in a terminal (636), checked by safeLink, and
// Dozable's own two pages (core/windows.js, which keeps the browser's open — it runs first: this module imports it).
window.open = function refuseToOpen() { return null; };

function openLink(t, s) {
  const href = safeLink(s);
  if (!href) { failureFor(t.sandbox, 'That link was not opened — only a web address (http or https) to another computer opens from a terminal'); return; }
  openExternal(href);
}

function wasmURL() {
  const m = document.querySelector('meta[name="doz-ghostty-wasm"]');
  return m ? m.getAttribute('content') : null;
}
/// The engine's WebAssembly, fetched once from this origin; each frame gets its own copy to compile.
let engineWasm = null;
function engineBytes() {
  if (!engineWasm) engineWasm = fetch(wasmURL(), { credentials: 'omit' }).then((r) => { if (!r.ok) throw new Error('HTTP ' + r.status); return r.arrayBuffer(); });
  return engineWasm;
}
/// 608: scroll what the pane shows into its scrollback (a restarted session's new screen then starts below it).
export function keepScrollback(t) { toFrame(t, { t: 'keep-scrollback' }); }
function toFrame(t, msg, transfer) {
  if (t.frame && t.frame.contentWindow) t.frame.contentWindow.postMessage(msg, '*', transfer || []);
}
function validFrameMessage(m) {
  if (!m || typeof m !== 'object' || Array.isArray(m) || typeof m.t !== 'string') return false;
  const n = Object.keys(m).length;
  switch (m.t) {
    case 'ready': case 'failed': return n === 1;
    case 'opened': case 'resize': return n === 3 && isInt(m.cols, 1, 1000) && isInt(m.rows, 1, 500);
    case 'data': return n === 2 && typeof m.s === 'string' && m.s.length <= 65536;
    case 'title': return n === 2 && typeof m.s === 'string' && m.s.length <= 200;
    case 'paste': return n === 3 && typeof m.text === 'string' && m.text.length <= PASTE_MAX_BYTES && typeof m.bracketed === 'boolean';
    case 'paste-too-big': return n === 2 && isInt(m.bytes, 0, Number.MAX_SAFE_INTEGER);
    case 'key': return n === 1;
    case 'link': return n === 2 && typeof m.url === 'string' && m.url.length <= 2048;
    // 648: the screen as a grid (Home's picture of a session that has a tab), or that it did not change.
    case 'grid': return n === 2 && (m.same === true || (m.grid !== undefined && validGrid(m.grid)));
    default: return false;
  }
}
/// 648: the frame's screen as a GRID for Home's picture of this tab's session — `gen`: the last one painted. Resolves
/// with the grid, 'same' (unchanged), or null (no engine, no answer within a second). One question at a time per tab.
export function requestGrid(t, gen) {
  if (!t || t.closed || !t.booted || !t.frame) return Promise.resolve(null);
  if (t.gridAsk) return t.gridAsk.promise;
  const ask = {};
  ask.promise = new Promise((resolve) => {
    ask.resolve = (v) => { clearTimeout(ask.timer); if (t.gridAsk === ask) t.gridAsk = null; resolve(v); };
    ask.timer = setTimeout(() => ask.resolve(null), 1000);
  });
  t.gridAsk = ask;
  toFrame(t, { t: 'grid', gen: isInt(gen, 0, 0xffffffff) ? gen : 0 });
  return ask.promise;
}
window.addEventListener('message', (ev) => {
  const t = [...terminals.values()].find((x) => x.frame && x.frame.contentWindow === ev.source);
  if (!t || ev.origin !== 'null' || !validFrameMessage(ev.data)) { termUI.dropped++; return; }
  const m = ev.data;
  switch (m.t) {
    case 'ready': if (t.onReady) { t.onReady(); t.onReady = null; } break;
    case 'opened': t.cols = m.cols; t.rows = m.rows; if (t.onOpened) { t.onOpened(); t.onOpened = null; } break;
    case 'failed': if (t.onFailed) { t.onFailed(new Error('the terminal engine did not load')); t.onFailed = null; } break;
    case 'data': sendInput(t, touch.t === t ? withTouchMods(m.s) : m.s); break;
    case 'resize':
      t.cols = m.cols; t.rows = m.rows;
      if (t.mode === 'interactive') sendJSON(t, { t: 'resize', cols: m.cols, rows: m.rows });
      break;
    case 'title': t.title = m.s.slice(0, 120); paintTabs(); break;
    case 'paste': safePaste(t, m.text, m.bracketed); break;
    case 'paste-too-big': failureFor(t.sandbox, 'That paste is too big — a terminal takes at most 1 MiB at once'); break;
    case 'key': savedKey(t); break;
    case 'link': openLink(t, m.url); break;
    case 'grid': if (t.gridAsk) t.gridAsk.resolve(m.same ? 'same' : m.grid); break;
  }
});

/// Open the image's own session (starting it when needed — an explicit request), then attach.
export async function openDefaultTerminal(name) {
  if (!terminalsAllowed()) return;
  const op = await act({ action: 'open-session', sandbox: name });
  if (!op) return;
  const done = await waitForOp(op);
  if (done && done.state === 'done') openTerminal(name, null, 'interactive');
}

/// 593: a terminal record (a page terminal, or a grid tile's when `grid`).
export function newTerm(sandbox, session, mode) {
  const t = { id: termUI.nextId++, sandbox, session, mode, pane: 0, grid: false, saved: null, lazy: false,
              ws: null, frame: null, cols: 80, rows: 24, state: null, ended: false, endText: '', errorText: '', disconnected: '',
              closed: false, title: '', pinger: null, coverAction: null, onReady: null, onOpened: null, onFailed: null };
  t.els = terminalElements(t);
  terminals.set(t.id, t);
  return t;
}
/// Load the engine into the terminal's frame, then connect. False when it could not.
export async function bootTerm(t, fontSize) {
  try {
    const wasm = await engineBytes();
    if (t.closed) return false;
    const opened = new Promise((resolve, reject) => { t.onOpened = resolve; t.onFailed = reject; });
    t.onReady = () => {
      t.initMode = t.saved ? 'saved' : t.mode === 'console' ? 'watch' : t.mode;     // 617: the console is read-only
      toFrame(t, { t: 'init', wasm: wasm.slice(0), mode: t.initMode, fontSize: isInt(fontSize, 9, 32) ? fontSize : 13 });
    };
    // The engine's frame: an opaque origin (allow-scripts only — no same-origin, no popups, no forms).
    t.frame = h('iframe', { class: 'term-frame', src: '/terminal-frame', sandbox: 'allow-scripts', allow: 'clipboard-write',
                            referrerpolicy: 'no-referrer', name: 'term-' + t.id, title: 'Terminal: ' + t.sandbox + ' · ' + (t.session || 'default') });
    t.els.host.append(t.frame);
    await opened;
  } catch (e) {
    t.errorText = 'the terminal engine did not load (' + (e.message || e) + ')'; wakeStateWaiters(t);
    paintCover(t);
    return false;
  }
  if (t.closed) return false;
  t.booted = true;
  if (t.saved) { loadSavedScreen(t); return true; }       // 593 §9: no socket — the saved screen
  // A saved pane whose sandbox ran again while its engine loaded: the frame leaves saved mode first.
  if (t.initMode === 'saved') toFrame(t, { t: 'live', mode: t.mode === 'console' ? 'watch' : t.mode });
  connectTerminal(t);
  return true;
}
/// A terminal on the sandbox's page (593: each sandbox's page has its own tabs and split).
export async function openTerminal(sandbox, session, mode, pane, opts = {}) {
  if (!terminalsAllowed()) return;
  const v = sview(sandbox);
  const t = newTerm(sandbox, session, mode);
  t.bootIntent = !!opts.bootIntent;
  t.pane = v.split ? (pane ?? v.focusedPane) : 0;
  v.selected[t.pane] = t.id;
  paintCover(t);
  if (state.view !== 'sandbox' || state.param !== sandbox) location.hash = placeHash('sandbox', sandbox, null, state.frame);
  else renderTerminals();
  // The body must be laid out before the engine measures it.
  await new Promise((r) => setTimeout(r, 0));
  renderTerminals();
  if (await bootTerm(t, setting('ui.terminal_font_size', 13))) focusTerm(t);
}

/// 617 (owner: the agent's tab "appears once, ready"): the agent's terminal of a start, PREPARED but not shown — no tab,
/// its pane laid out under the others (it has a size; a hidden frame has none) — attached QUIETLY once the sandbox
/// runs (nothing of the boot written into it: tab zero, Console, shows that). It becomes a tab when it has drawn its
/// first frame (`revealPending`): selected at once — or, with ui.boot_view_on_start (stay on Console), marked with an
/// activity dot.
export async function openPendingTerminal(sandbox) {
  if (!terminalsAllowed()) return null;
  const t = newTerm(sandbox, null, 'interactive');
  t.pending = true;
  t.quiet = true;
  t.pane = 0;
  paintCover(t);
  if (state.view !== 'sandbox' || state.param !== sandbox) location.hash = placeHash('sandbox', sandbox, null, state.frame);
  else renderTerminals();
  await new Promise((r) => setTimeout(r, 0));
  renderTerminals();
  bootTerm(t, setting('ui.terminal_font_size', 13));
  return t;
}
function revealPending(t) {
  if (!t.pending) return;
  t.pending = false;
  const v = sview(t.sandbox);
  if (bootViewOnStart() && !t.errorText && !t.ended) t.activity = true;    // stay on Console; the agent's tab says it has something
  else { v.selected[t.pane] = t.id; v.focusedPane = t.pane; }
  renderTerminals();
  if (!t.activity) focusTerm(t);
}
/// 617 (owner: "keep its log as a small tab to the LEFT of Console"): the build log of the sandbox's image — read-only,
/// no socket (the frame's saved mode, like a Boot log), any phase: it stays across shutdown and sleep while the page
/// shows the sandbox. Opened behind the others (never selected by itself). No log kept → no tab (404 closes it).
export function openBuildLogTerminal(sandbox, log) {
  const t = newTerm(sandbox, null, 'watch');
  t.buildlog = true;
  t.buildlogInfo = log ? { state: log.state, finishedAt: log.finishedAt, image: log.image } : null;
  t.pane = 0;
  // A document, not a terminal (owner: "show how the image was made including all the commands"): headings, the
  // commands verbatim in monospace, the files folded when long — no engine, no socket.
  t.savedShown = true;
  t.els.host.replaceChildren(buildLogNode(log.document));
  t.els.wrap.dataset.saved = 'build';
  paintCover(t);
  renderTerminals();
  return t;
}
/// 635: a sandbox page's Home — its first tab: a document in the terminal area (no engine, no socket, never persisted,
/// never closed). `views/sandbox-home.js` draws what is in it.
export function openHomePane(sandbox) {
  const t = newTerm(sandbox, null, 'home');
  t.home = true;
  t.pane = 0;
  t.savedShown = true;
  t.els.wrap.dataset.home = sandbox;
  t.els.cover.hidden = true;
  return t;
}
/// 617: the sandbox's system console (read-only, the stream `doz console NAME` shows), while its VM is powered on —
/// 635: an ordinary tab now, closable. `select`: it becomes the pane's shown tab (a start under way); else it waits
/// behind the others.
export async function openConsoleTerminal(sandbox, select) {
  if (!terminalsAllowed()) return null;
  const t = newTerm(sandbox, null, 'console');
  t.pane = 0;
  const v = sview(sandbox);
  if (select || v.selected[0] == null) v.selected[0] = t.id;
  paintCover(t);
  renderTerminals();
  await new Promise((r) => setTimeout(r, 0));
  renderTerminals();
  bootTerm(t, setting('ui.terminal_font_size', 13));
  return t;
}

/// 605: `opts.reattach` — the page had this terminal (doz ui restarted, or a sign-in again): the server
/// keeps its scrollback; the answer is 'ok', 'retry' (busy: too many terminals or tickets) or 'failed'.
async function connectTerminal(t, opts = {}) {
  const body = { mode: t.mode };
  if (t.session) body.session = t.session;
  if (opts.reattach) body.reattach = true;
  if (t.quiet) body.quiet = true;
  if (t.mode === 'interactive') {
    body.cols = Math.max(2, Math.min(1000, t.cols));
    body.rows = Math.max(1, Math.min(500, t.rows));
  }
  let ticket;
  try {
    // A sandbox's, or (`@mac`) one on this Mac — its own route; never a sandbox's with a made-up name.
    ticket = (await api(placePath(t.sandbox) + '/terminal-ticket', { method: 'POST', json: body })).ticket;
  } catch (e) {
    if (opts.reattach) {
      if (e.status === 503) return 'retry';
      if (e.status === 401) { t.reattach = true; paintCover(t); return 'failed'; }     // signedOut() follows
      t.disconnected = 'it could not reattach (' + (e.message || e) + ')';
    } else {
      t.errorText = e.message || String(e); wakeStateWaiters(t);
    }
    paintCover(t);
    paintTabs();
    return 'failed';
  }
  if (t.closed) return 'failed';
  // The ticket rides in the subprotocol list, never in the URL; it works once, within 30 s. 605: wss on an
  // https page (the dashboard served to other machines).
  const scheme = location.protocol === 'https:' ? 'wss://' : 'ws://';
  const ws = new WebSocket(scheme + location.host + '/api/v1/' + placePath(t.sandbox) + '/terminal-socket',
                           ['doz-terminal.v1', 'doz-ticket.' + ticket]);
  ticket = null;
  ws.binaryType = 'arraybuffer';
  t.ws = ws;
  t.opened = false;
  ws.addEventListener('open', () => {
    t.opened = true;
    t.pinger = setInterval(() => sendJSON(t, { t: 'ping' }), 25000);
  });
  ws.addEventListener('message', (ev) => onTerminalMessage(t, ev));
  ws.addEventListener('close', (ev) => onTerminalClose(t, ws, ev));
  return 'ok';
}

/// 605 (C.2): terminals come back by themselves — after doz ui restarted (`hello`), a sign-in again, or a
/// socket that dropped while doz ui still answers. One at a time, at most 16, a back-off when the server
/// is busy. What was typed in the gap is dropped, never queued (591).
export async function reattachTerminals() {
  if (state.reattaching) { state.reattachAgain = true; return; }
  state.reattaching = true;
  try {
    let n = 0;
    for (const t of [...terminals.values()]) {
      if (!t.reattach || t.closed) continue;
      if (state.uiDown || state.signedOut || state.uiMoved || !state.csrf) break;
      if (++n > 16) break;
      for (let attempt = 0; attempt < 4; attempt++) {
        t.reattach = false;
        t.state = null;
        t.disconnected = '';
        t.reattached = true;
        paintCover(t);
        const r = await connectTerminal(t, { reattach: true });
        if (r !== 'retry') break;
        t.reattach = true;
        await new Promise((res) => setTimeout(res, 1000 * 2 ** attempt));
      }
      if (t.reattach && !state.signedOut && !state.uiDown) { t.reattach = false; t.disconnected = 'it could not reattach — the server is busy'; paintCover(t); }
    }
  } finally {
    state.reattaching = false;
    if (state.reattachAgain) { state.reattachAgain = false; reattachTerminals(); }
  }
  paintTabs();
}
function termNote(t, text, ms = 4000) {
  const n = t.els.note;
  n.textContent = text.slice(0, 80);
  n.hidden = false;
  t.els.wrap.dataset.notice = n.textContent;
  clearTimeout(t.noticeTimer);
  t.noticeTimer = setTimeout(() => { n.hidden = true; }, ms);
}

function onTerminalMessage(t, ev) {
  if (typeof ev.data !== 'string') {
    toFrame(t, { t: 'write', data: ev.data }, [ev.data]);
    if (t.pending) revealPending(t);                 // 617: its first frame — now it is a tab
    if (t.reattached) { t.reattached = false; t.els.wrap.dataset.reattached = String((+t.els.wrap.dataset.reattached || 0) + 1); termNote(t, 'Reconnected', 3000); }
    return;
  }
  let m;
  try { m = JSON.parse(ev.data); } catch (_) { return; }
  if (m.t === 'state') {
    t.state = m;
    // 617: a start waiting for this pane to follow the host (startWithBootView) hears it at once — no polling.
    wakeStateWaiters(t);
    if (t.bootIntent && m.cover && !['shutDown', 'failed', 'reattaching'].includes(m.cover.kind)) t.bootIntent = false;
    if (m.session) t.session = m.session;
    // 635: a watch is laid out at its SESSION's size, scaled — never its own (a smaller one scrolled the program's
    // full-screen redraws: a thumbnail of cmatrix streamed upward).
    if (t.mode === 'watch' && Number.isInteger(m.cols) && Number.isInteger(m.rows) && (m.cols !== t.sessionCols || m.rows !== t.sessionRows)) {
      t.sessionCols = m.cols; t.sessionRows = m.rows;
      toFrame(t, { t: 'size', cols: Math.min(1000, Math.max(2, m.cols)), rows: Math.min(500, Math.max(1, m.rows)) });
    }
    // 617: the VM is on (the agent's quiet terminal hears it first): tab zero, Console, appears.
    if (t.pending && ['booting', 'running', 'paused'].includes(m.phase)) syncConsoleTab(t.sandbox, m.phase);
    // "woke in 0.4 s": one line over the screen, for a few seconds.
    if (typeof m.notice === 'string' && m.notice) termNote(t, m.notice);
  } else if (m.t === 'notice') {
    if (typeof m.kind === 'string' && typeof m.text === 'string') bridgeNotice(m.kind, m.text);
    return;
  } else if (m.t === 'boot-done') {
    toFrame(t, { t: 'keep-scrollback' });           // the boot log's end scrolls into the scrollback
    return;
  } else if (m.t === 'ended') {
    // 608: a restart under way (session-actions.js) — the pane waits for the session to come back.
    if (t.restarting) { paintCover(t); return; }
    t.ended = true;
    t.endText = m.text || (m.ending === 'exited' ? 'exit ' + m.code : m.ending);
  } else if (m.t === 'error') {
    t.errorText = m.message || m.code; wakeStateWaiters(t);
  }
  // 617: a quiet terminal that ended or failed before drawing anything is shown — with why.
  if (t.pending && (t.ended || t.errorText)) revealPending(t);
  paintCover(t);
  paintTabs();
}

function onTerminalClose(t, ws, ev) {
  if (ws === t.frozenWs) { t.frozenWs = null; return; }   // 642: a parked tab let go of its socket on purpose (freezeTerm)
  if (t.ws === ws) t.ws = null;
  clearInterval(t.pinger);
  if (t.closed || t.ended || t.errorText) return;
  if (t.restarting) { paintCover(t); paintTabs(); return; }       // 608: it reattaches when the restart is done
  // 605: a terminal that was attached comes back by itself — when doz ui restarts or stops (it reattaches
  // on the next `hello`), when this page must sign in again (after the sign-in), or when the socket
  // dropped while doz ui still answers (now). Never after an end, a long silence or a refusal.
  if (t.opened && (['session-ended', 'shutdown', 'restarting'].includes(ev.reason) || ev.code === 1006)) {
    t.reattach = true;
    t.disconnected = '';
    paintCover(t);
    paintTabs();
    setTimeout(() => { if (!state.uiDown && !state.signedOut) reattachTerminals(); }, 1000);
    return;
  }
  t.disconnected = !t.opened ? 'the terminal socket was refused — open it again'
    : ev.reason === 'shutdown' ? 'the doz ui process stopped'
    : ev.reason === 'idle' ? 'closed after a long silence'
    : 'the socket closed (' + (ev.reason || ev.code) + ')';
  paintCover(t);
  paintTabs();
}

function sendJSON(t, obj) {
  if (t.ws && t.ws.readyState === WebSocket.OPEN) t.ws.send(JSON.stringify(obj));
}
export function sendInput(t, s) {
  if (t.mode !== 'interactive' || !t.ws || t.ws.readyState !== WebSocket.OPEN) return;
  const b = utf8.encode(s);
  for (let i = 0; i < b.length; i += INPUT_CHUNK) t.ws.send(b.subarray(i, i + INPUT_CHUNK));
}

export function closeTerminal(id) {
  const t = terminals.get(id);
  if (!t) return;
  t.closed = true; wakeStateWaiters(t);
  clearInterval(t.pinger);
  if (t.ws) { try { t.ws.close(1000, 'closed'); } catch (_) { /* */ } }
  t.els.wrap.remove();                                 // its frame — and its engine instance — go with it
  terminals.delete(id);
  if (t.grid) return;
  const v = sview(t.sandbox);
  for (const p of [0, 1]) if (v.selected[p] === id) v.selected[p] = null;
  renderTerminals();
}
export function focusTerm(t) {
  if (!t.frame) return;
  quietly(() => t.frame.focus());
  toFrame(t, { t: 'focus' });
}

// ── a terminal's elements: the frame's host, and the cover over it (the guards live in the frame)
function terminalElements(t) {
  const host = h('div', { class: 'term-frame-host' });
  const note = h('div', { class: 'term-notice', role: 'status', hidden: true });
  const spin = h('div', { class: 'tc-spin', 'aria-hidden': 'true' });
  const glyph = h('div', { class: 'tc-glyph', hidden: true });
  const head = h('div', { class: 'tc-head' });
  const detail = h('div', { class: 'tc-detail' });
  const action = h('button', { type: 'button', class: 'btn sm tc-act' });
  action.addEventListener('click', (ev) => { ev.stopPropagation(); coverAction(t); });
  const cover = h('div', { class: 'term-cover', role: 'status', 'aria-live': 'polite' }, h('div', { class: 'tc-box' }, spin, glyph, head, detail, action));
  const wrap = h('div', { class: 'term-wrap', 'data-terminal': String(t.id) }, host, cover, note);
  return { wrap, host, cover, spin, glyph, head, detail, action, note };
}

// ── paste (Ghostty 1.3.0's `encode`, after xterm): these become a space, in either paste mode —
// NUL, ENQ, EOT, BS, ESC, DEL, and the line-discipline characters (^C ^\ ^U ^Z ^Q ^S ^V ^W ^R ^O ^Y
// ^T); C1 controls too. A newline is sent as CR (what a terminal sends for Return).
const UNSAFE_PASTE = new Set([0x00, 0x03, 0x04, 0x05, 0x08, 0x0f, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x19, 0x1a, 0x1b, 0x1c, 0x7f]);
function encodePaste(raw) {
  let out = '', replaced = 0;
  for (const ch of raw.replace(/\r\n|\n/g, '\r')) {
    const c = ch.codePointAt(0);
    if (UNSAFE_PASTE.has(c) || (c >= 0x80 && c <= 0x9f)) { out += ' '; replaced++; } else out += ch;
  }
  return { text: out, replaced };
}
/// A paste the frame caught (with whether the program turned on bracketed paste): made safe here,
/// asked about when unsafe or large, then handed back to the frame to type.
function safePaste(t, raw, bracketed) {
  if (t.mode !== 'interactive' || !t.frame) return;
  const size = utf8.encode(raw).length;
  if (size > PASTE_MAX_BYTES) { failureFor(t.sandbox, 'That paste is ' + bytes(size) + ' — a terminal takes at most 1 MiB at once'); return; }
  const { text, replaced } = encodePaste(raw);
  const reasons = [];
  if (replaced) reasons.push(replaced + ' control character' + (replaced === 1 ? ' was' : 's were') + ' replaced with spaces.');
  if (!bracketed && text.includes('\r')) reasons.push('It has line breaks and the program did not turn on bracketed paste — each line may run as a command.');
  if (size > PASTE_CONFIRM_BYTES) reasons.push('It is large (' + bytes(size) + ').');
  if (!reasons.length) { toFrame(t, { t: 'paste', text }); return; }
  const lines = text.split('\r');
  const d = h('dialog', { class: 'dlg paste-dialog' });
  const ok = h('button', { type: 'button', class: 'btn primary' }, withIcon('clipboard-paste', 'Paste'));
  const cancel = h('button', { type: 'button', class: 'btn quiet' }, withIcon('x', 'Cancel'));
  ok.addEventListener('click', () => { d.close(); toFrame(t, { t: 'paste', text }); focusTerm(t); });
  cancel.addEventListener('click', () => { d.close(); focusTerm(t); });
  d.append(h('form', { method: 'dialog' },
    h('div', { class: 'dlg-head' }, h('h2', { class: 'h-title' }, 'Paste ' + lines.length + ' line' + (lines.length === 1 ? '' : 's') + ' (' + bytes(size) + ') into ' + t.sandbox + '?')),
    h('div', { class: 'dlg-body' }, ...reasons.map((r) => h('p', { class: 'sub' }, r)),
      h('pre', { class: 'paste-preview' }, lines.slice(0, 5).join('\n').slice(0, 2000) + (lines.length > 5 ? '\n…' : ''))),
    h('div', { class: 'dlg-foot dlg-buttons' }, cancel, ok)));
  d.addEventListener('close', () => d.remove());
  document.body.append(d);
  d.showModal();
  ok.focus();
}
export function paintCover(t) {
  const e = t.els;
  let kind = 'none', headline = '', detail = '', action = null, spinner = false, glyphKey = null;
  if (t.home) { e.cover.hidden = true; return; }                   // 635: Home is a document, never covered
  if (t.errorText) { kind = 'error'; headline = 'This terminal could not open'; detail = t.errorText; }
  else if (t.bootlog || t.buildlog) { kind = t.savedShown ? 'none' : 'reattaching'; headline = 'Loading…'; spinner = !t.savedShown; }
  else if (t.saved) { ({ headline, detail, action, glyphKey } = savedCover(t)); kind = 'saved'; }
  // A boot view asked for by Start: "Starting…" from its first paint until the host's steps take over
  // (never the shut-down cover the sandbox had a moment before the start reached the host).
  else if (t.bootIntent && !t.ended && (!t.state || ['shutDown', 'failed', 'reattaching'].includes(t.state.cover.kind))) {
    kind = 'working'; headline = 'Starting the sandbox…'; spinner = true;
  }
  else if (t.restarting) { kind = 'reattaching'; headline = 'Restarting the session…'; detail = 'it comes back here when it is running again'; spinner = true; }
  else if (t.ended) { kind = 'ended'; headline = 'The session ended'; detail = t.endText; }
  else if (t.reattach) {
    kind = 'reattaching'; headline = 'Reconnecting…'; spinner = true;
    detail = state.signedOut ? 'it reattaches once this page is signed in again' : 'it reattaches by itself when doz ui answers again';
  }
  else if (t.disconnected) { kind = 'disconnected'; headline = 'Disconnected'; detail = t.disconnected; action = 'Reconnect'; }
  else if (!t.state) { kind = 'reattaching'; headline = 'Attaching…'; spinner = true; }
  else {
    const c = t.state.cover;
    kind = c.kind;
    headline = c.headline;
    const el = elapsedText(c.elapsedVerb, c.since);
    detail = [c.detail, el].filter(Boolean).join(' · ');
    action = c.action || null;
    spinner = !!c.spinner;
  }
  e.wrap.dataset.cover = kind;
  e.wrap.dataset.phase = (t.saved ? sandboxPhase(t.sandbox) : t.state && t.state.phase) || '';
  e.wrap.dataset.reports = String((t.state && t.state.reportsIgnored) || 0);
  e.wrap.dataset.wakes = String((t.state && t.state.keystrokeWakes) || 0);
  // The boot view draws the boot in the terminal itself: no cover.
  e.cover.hidden = kind === 'none' || kind === 'boot';
  e.head.textContent = headline;
  e.detail.textContent = detail;
  e.detail.hidden = !detail;
  e.spin.hidden = !spinner;
  // 593: the state's own glyph over the cover (the two sleeps told apart: RAM kept / on disk).
  const g = PHASE_GLYPH[glyphKey || kind] || null;
  e.glyph.hidden = !g || spinner;
  if (g && e.glyph.dataset.icon !== g) { e.glyph.dataset.icon = g; e.glyph.replaceChildren(icon(g)); }
  e.action.hidden = !action;
  if (action) setButton(e.action, action); else e.action.replaceChildren();
  e.action.title = action === 'Reconnect' ? 'Open the terminal again' : action === 'Start' ? 'Start it (a cold boot: new sessions)'
    : action ? action + ' — so does any key typed in the terminal' : '';
  t.coverAction = action;
}
function coverAction(t) {
  const a = t.coverAction;
  if (a === 'Reconnect') {
    t.disconnected = '';
    t.state = null;
    paintCover(t);
    connectTerminal(t);
  } else if (a === 'Start' && t.saved) {
    lifecycle('start', t.sandbox);                        // 593: a saved screen's Start is the page's Start
    return;
  } else if (a) {
    act({ action: { Resume: 'resume', Wake: 'wake', Start: 'start' }[a], sandbox: t.sandbox });
  }
  focusTerm(t);
}

// ── saved screens (593 §9 — S3): a session's last saved screen, drawn read-only (and selectable) by the
// engine in its sandboxed frame while the sandbox does not run; no socket, so it keeps no host alive.
// A key pressed on it wakes (or resumes) the sandbox — the frame only says that a key was pressed —
// and once the sandbox runs, each pane becomes its live session IN PLACE (`goLive`).
/// The sandbox's phase as this page last read it (its own page's detail, else the overview).
/// 599 (594.B4): a terminal's tab says what `doz attach` puts in the terminal's title — ui.terminal_title
/// ({sandbox} {session} {image} {time} {phase}; "" = the session's name, as before). {time} is this Mac's
/// (the page runs on it), refreshed each minute.
const TITLE_PHASES = { asleep: 'asleep', hibernated: 'hibernated', paused: 'paused', booting: 'starting', off: 'shut down' };
export function terminalTitle(t) {
  const tpl = String(setting('ui.terminal_title', '{sandbox} · {session} · {time}'));
  if (!tpl) return t.session || '…';
  const d = new Date();
  const time = String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
  const phase = (t.state && t.state.phase) || sandboxPhase(t.sandbox) || '';
  const vars = { sandbox: t.sandbox, session: t.session || '…', image: String(sandboxImage(t.sandbox)).replace(/^custom:/, ''),
                 time, phase: TITLE_PHASES[phase] || phase };
  return tpl.replace(/\{([a-z]+)\}/g, (m, k) => (k in vars ? vars[k] : m)).replace(/[\u0000-\u001f\u007f-\u009f]/g, '').slice(0, 200);
}
const SAVED_WAKE = { paused: ['Resume', 'resume'], asleep: ['Wake', 'wake'], hibernated: ['Wake', 'wake'] };
export const PHASE_WORD = { paused: 'paused', asleep: 'asleep', hibernated: 'hibernated', off: 'shut down', failed: 'failed', booting: 'starting', running: 'running' };
function savedCover(t) {
  const c = savedCoverFor(t);
  // A grid tile takes no keys (its overlay opens the page): the tile's head has the Wake button.
  if (t.grid) { c.detail = ''; c.action = null; }
  return c;
}
function savedCoverFor(t) {
  const s = t.saved, phase = sandboxPhase(t.sandbox);
  const saved = 'saved ' + when(s.savedAt);
  // An action under way: say what (never the phase it is leaving).
  const tr = transitionOf(t.sandbox);
  if (tr) return { headline: TRANSITION_LABEL[tr.action] + ' — its saved screen', detail: saved, action: null, glyphKey: null };
  const w = SAVED_WAKE[phase];
  if (phase === 'running') return { headline: 'Attaching…', detail: saved, action: null, glyphKey: null };
  return { headline: (PHASE_WORD[phase] || phase || 'not running').replace(/^./, (c) => c.toUpperCase()) + ' ' + when(s.savedAt) + ' — its saved screen',
           detail: w && !sandboxBusy(t.sandbox) ? 'press any key to ' + w[1] : sandboxBusy(t.sandbox) ? 'under way…' : '',
           action: w && !sandboxBusy(t.sandbox) ? w[0] : null, glyphKey: phase };
}
/// A key on a saved screen: the ordinary wake / resume action (the page's own; never a cold boot).
function savedKey(t) {
  if (!t.saved || t.grid || t.buildlog) return;      // 617: a build log is only read
  const w = SAVED_WAKE[sandboxPhase(t.sandbox)];
  if (!w || sandboxBusy(t.sandbox)) return;
  act({ action: w[1], sandbox: t.sandbox });
}
/// The saved screen's VT (base64 from the API) into the frame, in writes the frame accepts (≤ 1 MiB).
async function loadSavedScreen(t) {
  let s;
  try {
    // 593: a Boot log terminal draws a kept boot (rendered by the host's boot-view renderer) the same way.
    // 617: the build log's tab draws the image's build (rendered by the host) the same way.
    s = await api(t.buildlog ? 'sandboxes/' + t.sandbox + '/build-log' : t.bootlog ? 'sandboxes/' + t.sandbox + '/boots/' + t.bootlog : screenPath(t.sandbox, t.session));
  } catch (e) {
    if (t.buildlog && e.status === 404) { closeTerminal(t.id); return; }     // no build log is kept: no tab
    t.errorText = e.status === 404 ? (t.bootlog ? 'that boot is no longer kept' : 'no saved screen of ' + t.session) : e.message || String(e);
    paintCover(t);
    return;
  }
  if (t.closed || !t.saved) return;
  if (!t.bootlog && !t.buildlog) t.saved = { ...t.saved, savedAt: s.savedAt, reason: s.reason };
  // 635 (owner: "the top is chopped off the terminal thumbnail"): a thumbnail draws a saved screen at the size it was
  // saved at, scaled — laid out at its own (fewer rows), the screen's first lines scrolled out of sight.
  if (t.grid && Number.isInteger(s.cols) && Number.isInteger(s.rows) && s.cols > 1 && s.rows > 0) {
    t.sessionCols = s.cols; t.sessionRows = s.rows;
    toFrame(t, { t: 'size', cols: Math.min(1000, s.cols), rows: Math.min(500, s.rows) });
  }
  const bin = atob(s.vt);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  for (let i = 0; i < bytes.length; i += 1 << 20) {
    const chunk = bytes.slice(i, i + (1 << 20)).buffer;
    toFrame(t, { t: 'write', data: chunk }, [chunk]);
  }
  if (t.bootlog || t.buildlog) toFrame(t, { t: 'top' });   // a Boot log (and a build log) opens at its steps
  t.savedShown = true;
  if (t.els.wrap) t.els.wrap.dataset.saved = t.buildlog ? 'build' : t.bootlog ? 'boot' : s.reason;
  paintCover(t);
  paintTabs();
}
// ── the Boot log (593 — owner: "where is the bootup terminal output stored so i can look at it after the
// machine has booted"): the host keeps the last daemon.boot_logs_kept boots of each sandbox; this draws one
// EXACTLY as the boot view did (the host renders it with the boot view's own renderer), read-only and
// selectable in the terminal frame's saved mode. A picker switches boots; the latest opens first (a
// failed one is marked ✕). Any phase — it reads files; nothing is woken.
function bootLabel(b) {
  const took = b.milliseconds ? ms(b.milliseconds) : '…';
  const res = b.result === 'failed' ? '✕ failed' : b.result === 'ok' ? '✓' : 'booting…';
  return '#' + b.number + ' · ' + new Date(b.startedAt).toLocaleString() + ' · ' + b.kind + ' · ' + took + ' · ' + res;
}
export async function bootLogDialog(name) {
  let boots;
  try { boots = (await api('sandboxes/' + name + '/boots')).boots; } catch (e) { failureFor(name, e.message || String(e)); return; }
  const d = h('dialog', { class: 'dlg bootlog-dialog', 'data-sandbox': name });
  const picker = h('select', { 'aria-label': 'Which boot', class: 'bootlog-picker' },
    boots.map((b) => h('option', { value: String(b.number), 'data-result': b.result }, bootLabel(b))));
  const area = h('div', { class: 'bootlog-area' });
  const why = h('div', { class: 'bootlog-error', role: 'status' });
  const close = h('button', { type: 'button', class: 'btn quiet' }, withIcon('x', 'Close'));
  d.append(h('div', { class: 'bootlog-head' }, h('h2', null, 'Boot log — ' + name), picker, close),
    h('p', { class: 'sub' }, 'Each start and wake of ' + name + ': Dozable’s steps as the boot view showed them, then the kernel console. The last '
      + setting('daemon.boot_logs_kept', 5) + ' are kept (Settings › daemon.boot_logs_kept); doz console ' + name + ' --list shows them too.'),
    why, area);
  let term = null;
  const show = (n) => {
    if (term) closeTerminal(term.id);
    const b = boots.find((x) => x.number === n);
    why.textContent = b && b.result === 'failed' ? '✕ This boot failed' + (b.error ? ': ' + b.error : '') : '';
    why.hidden = !why.textContent;
    const t = newTerm(name, null, 'watch');
    t.grid = true;                                      // not a tab of the page
    t.bootlog = n;
    t.saved = { reason: 'boot' };
    paintCover(t);
    area.replaceChildren(t.els.wrap);
    bootTerm(t, setting('ui.terminal_font_size', 13));
    term = t;
    d.dataset.boot = String(n);
  };
  picker.addEventListener('change', () => show(Number(picker.value)));
  close.addEventListener('click', () => d.close());
  d.addEventListener('close', () => { if (term) closeTerminal(term.id); d.remove(); });
  document.body.append(d);
  d.showModal();
  if (boots.length) show(1);
  else area.replaceChildren(h('div', { class: 'empty' }, 'No boot of ' + name + ' is kept yet — one is recorded each time it starts or wakes.'));
}

/// The sandbox runs again: this saved pane becomes its session's live terminal, in place — the saved
/// screen is cleared and the attach's SNAPSHOT draws the live one.
export function goLive(t) {
  if (!t.saved) return;
  t.saved = null;
  t.state = null;
  if (t.els.wrap) delete t.els.wrap.dataset.saved;
  paintCover(t);
  // Not booted yet (a hidden tab, or its engine still loading): it attaches once it is (bootTerm).
  if (!t.booted) return;
  const clear = utf8.encode('\x1bc\x1b[3J\x1b[H\x1b[2J').buffer;
  toFrame(t, { t: 'write', data: clear }, [clear]);
  toFrame(t, { t: 'live', mode: t.mode });
  t.initMode = t.mode;
  connectTerminal(t);
}

/// 642: a terminal lets go of its socket and keeps its last frame (a parked tab, below); a reattach redraws it in place.
function freezeTerm(t) {
  if (!t || !t.ws) return;
  const ws = t.ws;
  t.frozenWs = ws; t.ws = null;
  clearInterval(t.pinger);
  try { ws.close(1000, 'closed'); } catch (_) { /* already closing */ }
}

/// 642 (owner: "do the proper fix"): the tabs of a sandbox whose page is not shown let go of their sockets (the UI has
/// 16 in all — every open tab of every sandbox held one, and the pictures and the sidebar's peek found none left), after
/// PARK_AFTER_MS away; arriving on the page attaches them again with their scrollback (a reattach ticket: the SNAPSHOT
/// keeps it). The session runs on in the sandbox all the while — only this page stops watching it.
const PARK_AFTER_MS = 5000;
function pageShows(t) { return state.view === 'sandbox' && state.param === t.sandbox; }
function parkable(t) {
  return !t.grid && !t.closed && !t.ended && !t.errorText && !t.restarting && !t.pending && !t.bootIntent && !t.saved
    && (t.mode === 'interactive' || t.mode === 'watch');
}
function parkTerminals() {
  const now = Date.now();
  for (const t of [...terminals.values()]) {
    if (!parkable(t)) continue;
    if (pageShows(t)) {
      t.awaySince = 0;
      if (t.parked && !t.ws && !t.thawing) {
        t.thawing = true;
        connectTerminal(t, { reattach: true }).then((r) => { if (r !== 'retry') t.parked = false; }).finally(() => { t.thawing = false; });
      }
    } else if (t.ws && t.opened && !t.parked) {
      if (!t.awaySince) t.awaySince = now;
      else if (now - t.awaySince >= PARK_AFTER_MS) { t.parked = true; t.awaySince = 0; freezeTerm(t); }
    }
  }
}
setInterval(parkTerminals, 1000);
window.addEventListener('hashchange', () => setTimeout(parkTerminals, 50));

/// 617: a start waiting for this pane (startWithBootView) is woken by its state, its error or its close — no polling.
function wakeStateWaiters(t) {
  if (!t.stateWaiters) return;
  const ws = t.stateWaiters;
  t.stateWaiters = null;
  for (const w of ws) w();
}

// ── 902: the touch key row — on a touch screen, above its keyboard while a terminal you control has the focus: the keys a
// phone's keyboard lacks (Esc, Tab, Ctrl, Alt, the arrows, Home/End, PgUp/PgDn, a few symbols, ^C). An arrow or Home is
// encoded by the frame (it knows the program's cursor-key mode); Ctrl and Alt apply to the NEXT key — on the row or typed —
// one tap for one key, a second tap locks it, a third lets go. A press never takes the focus from the terminal (the
// keyboard would close). Nothing is shown with a mouse, nor for a watched or saved screen.
const TOUCH_KEYS = [['esc', 'Esc'], ['tab', 'Tab'], ['ctrl', 'Ctrl', true], ['alt', 'Alt', true],
  ['left', '←', false, 'Left'], ['down', '↓', false, 'Down'], ['up', '↑', false, 'Up'], ['right', '→', false, 'Right'],
  ['^c', '^C', false, 'Control-C'], ['|', '|'], ['~', '~'], ['/', '/'], ['-', '-'],
  ['home', 'Home'], ['end', 'End'], ['pgup', 'PgUp', false, 'Page up'], ['pgdn', 'PgDn', false, 'Page down']];
const touch = { bar: null, t: null, ctrl: 0, alt: 0 };          // a modifier: 0 off, 1 the next key, 2 locked
const coarsePointer = window.matchMedia('(pointer: coarse)');
function touchTarget() {
  const a = document.activeElement;
  if (!coarsePointer.matches || !a || a.tagName !== 'IFRAME' || !terminalsAllowed()) return null;
  for (const t of terminals.values()) if (t.frame === a) return t.mode === 'interactive' && !t.saved && !t.closed && t.booted ? t : null;
  return null;
}
/// Ctrl or Alt on one typed character: Ctrl-A is 0x01 … Ctrl-[ is Esc, Ctrl-? is DEL; Alt is Esc before it.
function withTouchMods(s) {
  if ((!touch.ctrl && !touch.alt) || [...s].length !== 1 || s < ' ') return s;
  let out = s;
  if (touch.ctrl) {
    const c = s.toLowerCase().codePointAt(0);
    if (c >= 0x61 && c <= 0x7a) out = String.fromCharCode(c - 0x60);
    else if (s === ' ' || s === '@' || s === '2') out = '\x00';
    else if ('[\\]^_'.includes(s)) out = String.fromCharCode('@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_'.indexOf(s));
    else if (s === '?') out = '\x7f';
  }
  if (touch.alt) out = '\x1b' + out;
  usedTouchMods();
  return out;
}
function usedTouchMods() {
  if (touch.ctrl === 1) touch.ctrl = 0;
  if (touch.alt === 1) touch.alt = 0;
  paintTouchMods();
}
function paintTouchMods() {
  if (!touch.bar) return;
  for (const k of ['ctrl', 'alt']) {
    const b = touch.bar.querySelector('[data-tk="' + k + '"]');
    b.setAttribute('aria-pressed', touch[k] ? 'true' : 'false');
    b.classList.toggle('locked', touch[k] === 2);
  }
}
function touchPress(k) {
  const t = touch.t;
  if (!t) return;
  if (k === 'ctrl' || k === 'alt') { touch[k] = (touch[k] + 1) % 3; paintTouchMods(); return; }
  if (k === '^c') { sendInput(t, '\x03'); usedTouchMods(); return; }
  if (k.length === 1) { sendInput(t, withTouchMods(k)); return; }
  toFrame(t, { t: 'softkey', k, ctrl: !!touch.ctrl, alt: !!touch.alt });
  usedTouchMods();
}
function touchBar() {
  if (touch.bar) return touch.bar;
  const bar = h('div', { class: 'touch-keys', role: 'toolbar', 'aria-label': 'Terminal keys', 'data-touch-keys': '', hidden: true },
    ...TOUCH_KEYS.map(([k, label, mod, name]) => h('button', { type: 'button', class: 'tk' + (mod ? ' tk-mod' : ''), tabindex: '-1', 'data-tk': k,
      'aria-label': name || label, ...(mod ? { 'aria-pressed': 'false' } : {}) }, label)));
  // The terminal keeps the focus: no press here may take it (the phone's keyboard would close). Scrolling the row still works.
  // If the press took the focus anyway, it is given back to the terminal at once (inside the tap, so the keyboard stays).
  bar.addEventListener('pointerdown', (ev) => { touch.pressedAt = Date.now(); ev.preventDefault(); });
  bar.addEventListener('mousedown', (ev) => ev.preventDefault());
  bar.addEventListener('click', (ev) => {
    const b = ev.target.closest('[data-tk]');
    if (b) touchPress(b.dataset.tk);
    if (touch.t) focusTerm(touch.t);
  });
  touch.bar = bar;
  return bar;
}
/// Shown while a terminal you control has the focus on a touch screen, just above the on-screen keyboard.
function placeTouchKeys() {
  // A tap on the row may move the focus for a moment: the row and its terminal stay while it is being pressed.
  if (touch.t && touch.pressedAt && Date.now() - touch.pressedAt < 1500 && !touch.t.closed) return;
  const t = touchTarget();
  if (t !== touch.t) { touch.ctrl = 0; touch.alt = 0; paintTouchMods(); }
  touch.t = t;
  if (!t) { if (touch.bar) touch.bar.hidden = true; document.body.classList.remove('touch-keys-on'); return; }
  const bar = touchBar();
  if (!bar.isConnected) document.body.append(bar);
  bar.hidden = false;
  document.body.classList.add('touch-keys-on');
  const vv = window.visualViewport;
  const covered = vv ? Math.max(0, window.innerHeight - vv.height - vv.offsetTop) : 0;
  bar.style.transform = covered ? 'translateY(' + (-covered) + 'px)' : '';
}
for (const ev of ['focus', 'blur']) window.addEventListener(ev, () => setTimeout(placeTouchKeys, 0));
if (window.visualViewport) { window.visualViewport.addEventListener('resize', placeTouchKeys); window.visualViewport.addEventListener('scroll', placeTouchKeys); }
// A frame taking the focus from another frame tells this page nothing: look again now and then, only on a touch screen.
setInterval(() => { if (coarsePointer.matches || touch.t) placeTouchKeys(); }, 500);
