# Agent rules for Hyperbolic

- No comments in code (Swift, TypeScript, shell). Put the meaning in names and types. Docs live in Markdown files only.
- The engineering lead never edits product code; workers do, on a branch in their own worktree, and the lead reviews, merges, deploys and installs.
- Build with `-derivedDataPath` under /private/tmp, never the default DerivedData (Spotlight finds stale builds there, and they share the live database).
- Never launch or install the app from a worker; it shares the user's real task database.
- Data writes, sync, auth and the Cloudflare Worker are hard lines: tests come with the change.
- Read STATUS.md first.
- Any commit that changes user-visible behavior, a rule, the schema or an MCP tool updates PRODUCT.md in the same commit.
