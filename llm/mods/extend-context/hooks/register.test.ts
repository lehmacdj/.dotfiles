import { expect, test } from 'claude-code/testing'
import type { TestBody } from 'claude-code/testing'
import type { On, SessionMessage } from 'claude-code'

type Engine$ = Parameters<TestBody>[0]

const TOOL = 'mcp__extend-context__extend_context'
const THRESHOLD = 367_000
const MESSAGES: SessionMessage[] = [{ role: 'user', text: 'hi', toolUses: [] }]

// Stands in for the engine beneath the plugin. Tests move the context size
// through `respond`, as a response that calls tools would.
const engine = (on: On, { window = 1_000_000 } = {}) => {
  const world = {
    tokens: 0,
    status: 'busy' as 'busy' | 'idle',
    reminders: [] as string[],
    compactions: 0,
  }
  on('session.start', (_$, e) => ({ cwd: e.cwd }))
  on('session.end', () => ({ sessionId: 'next' }) as never)
  on('tool.register', () => ({ value: { tool: TOOL } }) as never)
  on('ui.toast', () => ({ value: undefined }) as never)
  on('session.info', () => ({
    value: { transcriptPath: '', state: { status: world.status } },
  }) as never)
  on('session.usage', () => ({
    value: {
      startedAt: 0,
      rateLimits: [],
      context: {
        tokens: world.tokens,
        window,
        breakdown: { autoCompactThreshold: THRESHOLD },
      },
    },
  }) as never)
  on('classic.PostToolBatch', () => ({}))
  on('session.compact', () => {
    world.compactions += 1
    return { messages: MESSAGES }
  })
  return world
}

const start = ($: Engine$) =>
  $.session.start({ cwd: '/', surface: 'terminal', isInteractive: true })

const respond = async (
  $: Engine$,
  world: ReturnType<typeof engine>,
  tokens: number,
) => {
  world.tokens = tokens
  const { additionalContext } = await $.classic.PostToolBatch({ tool_calls: [] })
  world.reminders.push(...(additionalContext ?? []))
}

const extend = ($: Engine$, additional_tokens: number, agentId?: string) =>
  $.tool.run({
    tool: TOOL,
    tool_use_id: 'use',
    additional_tokens,
    reason: 'mid-refactor',
    ...(agentId === undefined ? {} : { agentId }),
  } as never)

const compact = (
  $: Engine$,
  trigger: 'auto' | 'manual' | 'precompute' = 'auto',
  agentId?: string,
) =>
  $.session.compact({
    trigger,
    messages: MESSAGES,
    ...(agentId === undefined ? {} : { agentId }),
  } as never)

test('warns once, shortly before the threshold', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 300_000)
  expect(world.reminders.length).toBe(0)
  await respond($, world, 330_000)
  await respond($, world, 340_000)
  expect(world.reminders.length).toBe(1)
  expect(world.reminders[0]).toContain(TOOL)
  expect(world.reminders[0]).toContain('last 45k tokens')
})

test('refuses to extend before the warning', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 120_000)
  expect((await extend($, 100_000)).deny).toContain("isn't close")
  await respond($, world, 370_000)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('asks now and then whether the extension can end', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 200_000)
  await respond($, world, 380_000)
  expect(world.reminders.length).toBe(1)
  await respond($, world, 388_000)
  await respond($, world, 400_000)
  expect(world.reminders.length).toBe(2)
  expect(world.reminders[1]).toContain('additional_tokens 0')
  await respond($, world, 409_000)
  expect(world.reminders.length).toBe(3)
})

test('the agent can end an extension', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  expect((await extend($, 0)).result).toContain('Nothing was extended')
  await extend($, 200_000)
  await respond($, world, 390_000)
  expect((await extend($, 0)).result).toContain('has ended')
  await respond($, world, 391_000)
  expect(world.reminders.length).toBe(2)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('compacts as usual when nothing was asked for', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 370_000)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('skips compaction up to the granted limit, then lets it run', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 100_000)

  await respond($, world, 370_000)
  expect((await compact($)).skip).toBeDefined()
  await respond($, world, 400_000)
  expect((await compact($, 'precompute')).skip).toBeDefined()
  expect((await compact($)).skip).toBeDefined()
  expect(world.compactions).toBe(0)

  await respond($, world, 430_000)
  expect(world.reminders.length).toBe(3)
  expect(world.reminders[2]).toContain('only the last few messages are kept')
  await respond($, world, 468_000)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('an extension ends with the compaction', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 100_000)
  await respond($, world, 370_000)
  await compact($, 'manual')
  await respond($, world, 371_000)
  await compact($)
  expect(world.compactions).toBe(2)
})

test('an extension ends with the conversation', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 100_000)
  await $.session.end({ reason: 'clear' } as never)
  await respond($, world, 370_000)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('lets recovery from a too-long prompt compact', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 100_000)
  await respond($, world, 370_000)
  expect((await compact($)).skip).toBeDefined()
  // No response since the skip: the request failed.
  await compact($)
  expect(world.compactions).toBe(1)
})

test('lets an idle conversation compact', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  await extend($, 100_000)
  await respond($, world, 370_000)
  world.status = 'idle'
  await compact($)
  expect(world.compactions).toBe(1)
})

test('never goes past the ceiling', async ($, on) => {
  const world = engine(on)
  await start($)
  for (const tokens of [330_000, 530_000, 730_000]) {
    await respond($, world, tokens)
    await extend($, 200_000)
  }
  await respond($, world, 890_000)
  expect(world.reminders.at(-1)).toContain('cannot be put off any further')
  expect((await extend($, 200_000)).deny).toContain('cannot be raised')
  await respond($, world, 901_000)
  await compact($)
  expect(world.compactions).toBe(1)
})

test('stays quiet where the model has no room to spare', async ($, on) => {
  const world = engine(on, { window: 400_000 })
  await start($)
  await respond($, world, 350_000)
  expect(world.reminders.length).toBe(0)
})

test('leaves subagents alone', async ($, on) => {
  const world = engine(on)
  await start($)
  await respond($, world, 330_000)
  expect((await extend($, 100_000, 'agent')).deny).toBeDefined()
  await extend($, 100_000)
  await respond($, world, 370_000)
  await compact($, 'auto', 'agent')
  expect(world.compactions).toBe(1)
  // The subagent's compaction leaves the main conversation's extension be.
  expect((await compact($)).skip).toBeDefined()
})
