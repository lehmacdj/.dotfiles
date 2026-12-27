import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Extension } from '../types'

// Turns the auto-compact threshold into a soft limit: the agent is warned
// shortly before it and may ask for more room, case by case. An agent that does
// nothing is compacted as usual.
//
// Why skip compactions, rather than raise the window to 1M and compact from
// here at the soft limit: `$.session.compact()` only runs between turns, so a
// long turn would sail past the limit. Skipping also fails safe: if this mod
// breaks, the engine's own threshold still applies.
// https://code.claude.com/docs/en/hooks#precompact

const TOOL = 'mcp__extend-context__extend_context'

/** How long before the limit the agent is warned, in tokens. */
const WARNING_MARGIN = 40_000

/**
 * About how much of the end of the conversation a compaction keeps word for
 * word: the engine summarizes ahead of time, this long before its threshold,
 * and what comes after that summary stays as it is. Measured in transcripts of
 * 2.1.357 and 2.1.358 with a threshold of 367k. It doesn't hold after an
 * extension: the engine uses up the ready summary before it asks whether to
 * compact, so the first skip discards it, and it doesn't prepare another (seen
 * on 2.1.358). Only a few messages are kept then. Letting `precompute` through
 * near the granted limit doesn't help, since it never fires there.
 */
const KEPT_TAIL = 45_000

/** How often an agent past the engine's threshold is asked if it is done. */
const REMINDER_STEP = 20_000

/**
 * The most one call can add. Every request resends the whole context, so room
 * is granted in steps that the agent has to justify again.
 */
const MAX_STEP = 200_000

/** Share of the model's window past which compaction always goes ahead. */
const CEILING = 0.9

/** With less room than this under the ceiling, extending isn't worth offering. */
const MIN_ROOM = 20_000

const NONE: Extension = {
  grantedLimit: null,
  isWarned: false,
  remindAt: null,
  skippedAt: null,
}

const extension = atom(
  { plugin: 'extend-context', key: 'extension' } as const,
  NONE,
)

const inThousands = (tokens: number) => `${Math.round(tokens / 1000)}k`

/** Where compaction runs now and could run at most; null when it is off. */
const readLimits = async ($: EngineInterface) => {
  const { context } = await $.session.usage({ breakdown: 'summary' })
  const threshold = context.breakdown?.autoCompactThreshold
  if (threshold === undefined) return null

  const { grantedLimit } = await read($, extension)
  return {
    threshold,
    limit: Math.max(threshold, grantedLimit ?? 0),
    ceiling: Math.floor(context.window * CEILING),
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    await $.tool.register({
      name: 'extend_context',
      title: 'Extend context',
      description:
        'Puts off automatic compaction of this conversation by raising the ' +
        'context size at which it runs. Use it only when compacting soon ' +
        'would lose detail that you are still using and that is costly to ' +
        'recover. It is available once you are warned that compaction is ' +
        'close. A larger context makes every later request cost more, so ' +
        'ask for what the current piece of work needs, and call this again ' +
        'with 0 as soon as that work is done.',
      inputSchema: {
        type: 'object',
        properties: {
          additional_tokens: {
            type: 'integer',
            minimum: 0,
            maximum: MAX_STEP,
            description:
              'Tokens to add to the current limit; 0 ends the extension.',
          },
          reason: {
            type: 'string',
            description:
              'One line, shown to the user: what compaction would lose now, ' +
              'or why the extension can end.',
          },
        },
        required: ['additional_tokens', 'reason'],
        additionalProperties: false,
      },
      // Needed at short notice, so it shouldn't wait behind a tool search.
      isDeferred: false,
    })
    return next(e)
  })

  // `session.measure` looks like the event for this, but it doesn't fire between
  // the steps of a turn in every kind of session (seen with `claude -p` on
  // 2.1.356), and long turns are exactly when the warning matters.
  on('classic.PostToolBatch', async ($, e, next) => {
    const result = await next(e)
    // A subagent has a context of its own, which the figures don't describe.
    if (e.agent_id !== undefined) return result

    const { isWarned, grantedLimit, remindAt } = await read($, extension)
    if (isWarned && grantedLimit === null) return result
    const { tokens } = (await $.session.usage()).context
    if (tokens === undefined) return result
    const limits = await readLimits($)
    if (limits === null) return result

    const { limit, ceiling } = limits
    const remind = (text: string) => ({
      ...result,
      additionalContext: [...(result.additionalContext ?? []), text],
    })

    if (isWarned || tokens < limit - WARNING_MARGIN) {
      if (remindAt === null || tokens < remindAt) return result
      await update($, extension, now => ({
        ...now,
        remindAt: tokens + REMINDER_STEP,
      }))
      return remind(
        `The context holds about ${inThousands(tokens)} tokens, on an ` +
          'extension. If the work you asked it for is done, end it now: call ' +
          `${TOOL} with additional_tokens 0.`,
      )
    }

    const hasRoom = ceiling - limit >= MIN_ROOM
    // Nothing to offer, and nothing was promised: stay out of the way.
    if (!hasRoom && grantedLimit === null) return result

    await update($, extension, now => ({ ...now, isWarned: true }))
    const kept = grantedLimit === null
      ? `Roughly the last ${inThousands(KEPT_TAIL)} tokens before that, so ` +
        'also what you read from now on, are kept word for word; what is ' +
        'older is summarized. Usually that is fine and you need do nothing.'
      : 'After an extension only the last few messages are kept word for ' +
        'word, so write down anything else that must survive.'
    const offer = hasRoom
      ? 'If you still need older detail that is costly to recover, call ' +
        `${TOOL} to put it off (${inThousands(ceiling)} at most).`
      : 'It cannot be put off any further.'
    return remind(
      `The context holds about ${inThousands(tokens)} tokens and will be ` +
        `compacted automatically near ${inThousands(limit)}. ${kept} ${offer}`,
    )
  })

  on('tool.run', { tool: TOOL }, async ($, e) => {
    if (e.agentId !== undefined) {
      return { deny: 'Only the main conversation can be extended.' }
    }

    const { additional_tokens: asked, reason } = e as unknown as {
      additional_tokens: number
      reason: string
    }
    if (!Number.isFinite(asked) || asked < 0) {
      return { deny: 'additional_tokens must be 0 or more.' }
    }

    const { grantedLimit, isWarned } = await read($, extension)
    if (asked === 0) {
      if (grantedLimit === null) return { result: 'Nothing was extended.' }
      // Still warned: whoever ends an extension needn't be offered the next.
      await update($, extension, () => ({ ...NONE, isWarned: true }))
      $.ui.toast(`Context extension ended: ${reason}`)
      return {
        result:
          'The extension has ended: automatic compaction runs at its usual ' +
          'size again, which can be right away.',
      }
    }

    const limits = await readLimits($)
    if (limits === null) {
      return { result: 'Automatic compaction is off: nothing to put off.' }
    }
    const { threshold, limit, ceiling } = limits
    if (!isWarned) {
      return {
        deny:
          `Compaction isn't close: it runs near ${inThousands(limit)} tokens. ` +
          'You will be warned before that, and can extend then if you need to.',
      }
    }
    const granted = Math.min(limit + Math.min(asked, MAX_STEP), ceiling)
    if (granted <= limit) {
      return {
        deny:
          `The limit is already ${inThousands(limit)} tokens and cannot be ` +
          'raised further. Write down anything that must survive compaction.',
      }
    }

    await update($, extension, now => ({
      ...now,
      grantedLimit: granted,
      isWarned: false,
      remindAt: threshold + REMINDER_STEP,
    }))
    $.ui.toast(`Context extended to ${inThousands(granted)}: ${reason}`)
    return {
      result:
        `Automatic compaction is put off until about ${inThousands(granted)} ` +
        'tokens. When the work you need it for is done, end the extension: ' +
        'call this again with additional_tokens 0.',
    }
  })

  on('session.compact', async ($, e, next) => {
    // Subagents compact on their own; the person's /compact always runs.
    if (e.agentId !== undefined) return next(e)

    if (e.trigger === 'auto' || e.trigger === 'precompute') {
      const { grantedLimit, skippedAt } = await read($, extension)
      // As of the last response, so tool output since then isn't counted and
      // compaction can run that much past the limit.
      const { tokens } = (await $.session.usage()).context
      const isWithinGrant =
        grantedLimit !== null && tokens !== undefined && tokens < grantedLimit

      if (isWithinGrant && e.trigger === 'precompute') {
        return { skip: 'the agent extended the context' }
      }
      // `auto` also covers two cases that must go ahead, and the event doesn't
      // tell them apart from the threshold:
      // - Recovery from a "prompt too long" error, where a skip would fail the
      //   request. The size comes from the last response, so finding it
      //   unchanged since the last skip means that no request got through.
      // - Compaction of a conversation left idle, whose cache has expired.
      const isRecovery = tokens === skippedAt
      const isIdle = (await $.session.info()).state?.status === 'idle'
      if (isWithinGrant && !isRecovery && !isIdle) {
        await update($, extension, now => ({ ...now, skippedAt: tokens }))
        return {
          skip: `the agent extended the context to ${inThousands(grantedLimit)}`,
        }
      }
    }

    const compacted = await next(e)
    if (e.trigger !== 'precompute' && compacted.skip === undefined) {
      await update($, extension, () => NONE)
    }
    return compacted
  })

  // /clear and /resume swap the conversation but keep the process's state.
  on('session.end', async ($, e, next) => {
    await update($, extension, () => NONE)
    return next(e)
  })
}
