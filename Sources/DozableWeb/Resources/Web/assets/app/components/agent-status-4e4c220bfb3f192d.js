// components/agent-status — What the agent is doing (612): the program's own status (OSC 7501), as chips and notices.
// Claude Code and pi say when they are working, blocked (a permission, a question, a sign-in), done or failed; deckhold
// in the sandbox keeps it and the host holds it per session (the overview carries it — no guest call). The words come
// from the server (`label`); a program's message and title are ITS text (untrusted): textContent and tooltips only.
import { h } from '../dom/h-f853cc7eb6672c45.js';
import { state } from '../core/state-f551ebce9066b2c8.js';
import { btn } from './button-030d384b64f8d75d.js';
import { dropPageNotice, pageFailure } from './notices-3070b97612c22653.js';
import { placeHash } from '../core/routes-0afd54d698e480ff.js';
import { paintAttention, watching } from './attention-2d57bbfbe2b13d30.js';

/// The status of `session` in `sandbox` (null: its program said nothing — Codex, a shell, an older holder).
export function agentStatusOf(sandbox, session) {
  const s = state.overview && state.overview.sandboxes.find((x) => x.name === sandbox);
  return (s && s.sessionStatuses && s.sessionStatuses.find((x) => x.session === session)) || null;
}

/// A few words for a small place (a tab, a tile): the kind of a block, else the state.
const KIND_WORD = { permission: 'needs permission', question: 'has a question', auth: 'needs sign-in' };
function shortWord(st) {
  if (st.state === 'blocked') return KIND_WORD[st.kind] || 'blocked';
  if (st.state === 'working' && st.progress != null) return 'working ' + st.progress + '%';
  return st.state;
}
/// 859: what it needs from a person, when the daemon says (`attention`; absent — an older daemon, or a program that reports
/// nothing — the state as before): waiting pulses, your turn is soft, a turn that ended in an error reads so in red (no
/// motion), idle is quiet. `tight`: a tab or the sidebar's line, where the shorter word fits.
function attentionLook(st, tight) {
  switch (st.attention) {
    case 'waiting': return { cls: 'ag-wait', word: tight ? 'waiting' : 'waiting on you',
      says: 'Waiting on you' + (KIND_WORD[st.reason] ? ': it ' + KIND_WORD[st.reason] : '') };
    case 'your-turn': return st.error
      ? { cls: 'ag-error', word: tight ? 'error' : 'stopped with an error', says: 'Stopped with an error: your turn' }
      : { cls: 'ag-turn', word: 'your turn', says: 'Your turn: it has finished and you have not looked yet' };
    case 'idle': return { cls: 'ag-idle', word: 'idle', says: 'Idle' };
    case 'working': return { cls: 'ag-working', word: shortWord(st), says: 'Working' };
    default: return null;
  }
}
/// The program's own message only while it is blocked or failed (the server drops any other; this is the second guard).
function tooltip(st, look) {
  const msg = st.state === 'blocked' || st.state === 'error' ? st.message : null;
  return [look ? look.says : null, st.label, st.title, msg].filter(Boolean).join(' — ');
}

/// A chip for one session — kept up to date in place by `paintAgentStatuses` (it carries `data-agent-for`).
/// opts.tight (859): a tab or a sidebar line — the shorter words ("waiting").
export function agentChip(sandbox, session, opts) {
  const el = h('span', { class: 'ag-chip', 'data-agent-for': sandbox + '/' + session, 'data-tight': opts && opts.tight ? '1' : null, hidden: true });
  paintChip(el, agentStatusOf(sandbox, session));
  return el;
}
/// A chip for a status the caller holds (a session on this Mac carries its own; nil: hidden). Repaint with `paintStatusChip`.
export function statusChip(st) {
  const el = h('span', { class: 'ag-chip', hidden: true });
  paintChip(el, st || null);
  return el;
}
export function paintStatusChip(el, st) { paintChip(el, st || null); }
function paintChip(el, st) {
  const tight = el.dataset.tight === '1';
  const key = st ? [st.state, st.label, st.message || '', st.title || '', st.attention || '', st.reason || '', st.error ? 1 : 0, tight ? 1 : 0].join('|') : '';
  if (el.dataset.painted === key) return;
  el.dataset.painted = key;
  el.hidden = !st;
  if (!st) { el.replaceChildren(); return; }
  const look = attentionLook(st, tight);
  el.className = 'ag-chip ' + (look ? look.cls : 'ag-' + st.state);
  if (look) el.dataset.attention = st.attention; else delete el.dataset.attention;
  el.title = tooltip(st, look);
  el.replaceChildren(h('span', { class: 'ag-mark', 'aria-hidden': 'true' }), h('span', { class: 'ag-word' }, look ? look.word : shortWord(st)));
}

/// The sidebar's dot for a sandbox: its most urgent agent (idle says nothing there).
export function agentDot(row) {
  const st = row && row.agentStatus;
  if (!st) return null;
  const look = attentionLook(st, true);
  if (look ? st.attention === 'idle' : st.state === 'idle') return null;
  const words = look ? look.word : st.label;
  return h('span', { class: 'ag-dot ' + (look ? look.cls : 'ag-' + st.state), role: 'img', 'aria-label': 'agent: ' + words, title: 'agent: ' + words + (st.session ? ' (' + st.session + ')' : '') });
}

// ── notices: an agent that finished, is blocked or failed — told once per change, on any page ──────────
let seen = null;          // sandbox/session → state|kind, as last painted (null until the first overview: nothing old is told)
const said = (st) => st.state + '|' + (st.kind || '');
const TELL = {
  done: { tone: 'ok', says: 'is done' },
  error: { tone: 'bad', says: 'stopped with an error' },
  blocked: { tone: 'warn', says: 'is blocked' },
};
const BLOCKED_SAYS = { permission: 'needs permission', question: 'has a question', auth: 'needs sign-in' };

/// 635.B2 (owner: "these should automatically dismiss and are not needed when the session is focused"): `watching`
/// (components/attention.js) — the session is in front of the person; its own tab says it already.
/// A done notice goes by itself after this long; blocked and error stay until they are no longer true (they need you).
const DONE_FOR_MS = 10000;
const doneTimers = new Map();
function tell(sandbox, st) {
  const key = 'agent:' + sandbox + '/' + st.session;
  clearTimeout(doneTimers.get(key)); doneTimers.delete(key);
  if (watching(sandbox, st.session)) { dropPageNotice(key); return; }
  if (st.state === 'done') doneTimers.set(key, setTimeout(() => { doneTimers.delete(key); dropPageNotice(key); }, DONE_FOR_MS));
  const t = TELL[st.state];
  const says = st.state === 'blocked' ? (BLOCKED_SAYS[st.kind] || t.says) : t.says;
  const open = btn('Open', () => { location.hash = placeHash('sandbox', sandbox, st.session, state.frame); }, { small: true, quiet: true, title: 'Its session, on its sandbox’s page' });
  pageFailure(st.message || '', { key, tone: t.tone, title: sandbox + ' · ' + st.session + ' ' + says, actions: [open] });
}

/// After every overview: the chips on screen, and a notice for each session whose program has just become done,
/// blocked or failed. One that works again (or is gone) takes its notice away — it is no longer true. None is told for
/// the session being watched, and a done one goes by itself (635.B2).
export function paintAgentStatuses() {
  const o = state.overview;
  if (!o) return;
  for (const el of document.querySelectorAll('[data-agent-for]')) {
    const at = el.dataset.agentFor.indexOf('/');
    paintChip(el, agentStatusOf(el.dataset.agentFor.slice(0, at), el.dataset.agentFor.slice(at + 1)));
  }
  const now = new Map();
  for (const s of o.sandboxes) for (const st of s.sessionStatuses || []) now.set(s.name + '/' + st.session, { sandbox: s.name, st });
  if (seen) {
    for (const [key, { sandbox, st }] of now) {
      if (seen.get(key) === said(st)) continue;
      // 902: a status the daemon stamped with what it needs from you is told by components/attention.js — the same card
      // for every session, the Mac's too; these notices stay only for one it did not (an older daemon).
      if (TELL[st.state] && !st.attention) tell(sandbox, st);
      else dropPageNotice('agent:' + key);
    }
    for (const key of seen.keys()) if (!now.has(key)) dropPageNotice('agent:' + key);
  }
  // A notice told while the person was elsewhere goes once they are looking at its session.
  for (const [key, { sandbox, st }] of now) if (watching(sandbox, st.session)) dropPageNotice('agent:' + key);
  seen = new Map([...now].map(([k, v]) => [k, said(v.st)]));
  paintAttention();                                  // 859: the title, the sidebar's line, a notification, "looked"
}
