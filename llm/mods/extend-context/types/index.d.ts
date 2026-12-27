export type Extension = {
  /** Tokens up to which automatic compaction is put off; null: not extended. */
  grantedLimit: number | null
  /** Whether the agent was told that the current limit is close. */
  isWarned: boolean
  /** Context size at which to ask if the extension can end; null: never. */
  remindAt: number | null
  /** Context size when compaction was last skipped; null: not skipped yet. */
  skippedAt: number | null
}

declare module 'claude-code' {
  interface PluginState {
    'extend-context': { extension: Extension }
  }
}
