// The normalized event stream every harness adapter emits. The session, stats,
// renderer (and later the game engine + fx) only ever see these, never a
// harness's native format.
//
//   { type: 'ready',      sessionId, model }
//   { type: 'text.delta', text }
//   { type: 'tool.start', id, name, kind, summary }
//        kind: edit | write | shell | read | search | subagent | web | other
//   { type: 'tool.end',   id, ok, diff?: { file, added, removed }, error? }
//   { type: 'denied',     tool, summary }
//   { type: 'usage',      costUsd? }            // incremental, not cumulative
//   { type: 'turn.end',   ok, error?, durationMs? }
//   { type: 'exit',       code, stderr }        // emitted by the driver
//
// An adapter is a plain object:
//   { id, label, driver: 'persistent', bin, argv(opts), encode(text),
//     newParseState(), parse(obj, state) -> events[], loadHistory?(opts) }

export const KINDS = ['edit', 'write', 'shell', 'read', 'search', 'subagent', 'web', 'other'];
