// core/space-compact — The text a workspace's Home picture is drawn from, in the engine's compact layout (800).

/// 800: the hero in the engine's compact layout (x-editor compact, gap 1.5) — only the text handed to the renderer; a
/// file that sets compact keeps it. A record's picture writes each key's value as one line of JSON.
export function compacted(t) {
  if (typeof t !== 'string' || /^\s+compact:|"compact"\s*:/m.test(t)) return t;
  const f = /^("?x-editor"?):[ \t]*(\{.*\})[ \t]*$/m.exec(t);
  if (f) { try { return t.replace(f[0], f[1] + ': ' + JSON.stringify({ compact: true, gap: 1.5, ...JSON.parse(f[2]) })); } catch (_) { return t; } }
  const b = /^x-editor:[ \t]*$/m.exec(t);
  if (!b) return /^"?x-editor"?:/m.test(t) ? t : t.replace(/\s*$/, '\n') + 'x-editor:\n  compact: true\n  gap: 1.5\n';
  const i = b.index + b[0].length, ind = (/^\n([ \t]+)\S/.exec(t.slice(i)) || [0, '  '])[1];
  return t.slice(0, i) + '\n' + ind + 'compact: true\n' + ind + 'gap: 1.5' + t.slice(i);
}
