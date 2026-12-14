// Maps the Claude Code workflow API used by .claude/workflows/*.js onto dcode's
// js_eval `task()` primitive. isolation:'worktree' has no dcode equivalent, so it
// becomes an instruction to the subagent.
var log = (...a) => console.log(...a)
var phase = (t) => console.log('## ' + t)
var agent = async (prompt, o = {}) => {
  const description = o.isolation === 'worktree'
    ? prompt + '\n\nIsolation: work in your own git worktree (`git worktree add`), never in the main checkout.'
    : prompt
  try {
    return await task({ description, subagentType: o.agentType, label: o.label, responseSchema: o.schema })
  } catch (e) {
    console.log('agent failed: ' + (o.label || o.agentType) + ': ' + e)
    return null
  }
}
// The workflows call .filter() directly on the (unawaited) result of parallel().
var parallel = (fns) => {
  const p = Promise.all(fns.map((f) => f()))
  p.filter = (fn) => p.then((a) => a.filter(fn))
  return p
}
var pipeline = (items, ...stages) => Promise.all(items.map(async (item) => {
  let v = item
  for (const s of stages) {
    if (v === null || v === undefined) return null
    v = await s(v, item)
  }
  return v
}))
