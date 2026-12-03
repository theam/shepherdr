# 0001. Integrate through other tools' command lines, not their protocols

- **Status:** Accepted
- **Kind:** Architecture
- **Date:** 2026-11-26, recording what Shepherdr has done since its first version
- **Issue:** none

## Context

Shepherdr sits on tools that already do the hard parts. Herdr runs the sessions and knows each agent's state, `gh` talks to GitHub with the user's own sign-in, `git` and `ssh` reach the code and the other machines, Tailscale carries Shepherdr Remote, and the agents bring their own terminal interfaces. Under each of them there is a protocol or an API that changes on its own schedule.

A client can speak those protocols itself. [sheprd](https://github.com/sheprd-labs/sheprd), another Herdr client, does: it vendors Herdr's binary client protocol from one version, pipelines requests only with the exact Herdr versions it checked, and keeps its own GitHub sign-in and GraphQL client. That gives it speed and reach, and ties it to every upstream change.

## Decision

Shepherdr integrates with other tools through their command lines and their terminal interfaces. It doesn't implement their protocols.

- It runs their commands with an argument array and reads their machine-readable output (`--json`, NDJSON streams, `gh api`), never their human listings or their screens, for application data.
- It shows terminal programs, agents included, in a real terminal through Herdr, instead of rebuilding their interfaces.
- It leaves sign-in, credentials, accounts, and protocol and version negotiation to each tool: `gh auth` for GitHub, Herdr for its client and server compatibility and for reaching remote machines.
- When a tool's command line can't do something Shepherdr needs, the first options are asking upstream for it or going without. Implementing the protocol comes last, and takes a decision that supersedes this one.

What Shepherdr owns, it defines: the relay protocol with Shepherdr Remote, the letters between agents, and the `shepherdr` command it installs for agents, which gives agents a command line into Shepherdr in the same spirit.

## Consequences

- Shepherdr needs those tools installed and does what they expose. Remote machines need Herdr CLI 0.9.3 or later, and without `gh` the GitHub features are limited or off.
- Upstream changes land in the tools, not here. A new Herdr protocol, a change in GitHub's API or a new way to sign in needs no Shepherdr release, as long as the commands keep their output's shape.
- Every call costs a process. Shepherdr bounds them (deadlines, output limits, refreshes that don't overlap) and batches where the tool allows, such as one GraphQL query through `gh api graphql` for the whole GitHub inbox.
- The exceptions today are public and read-only: the updater reads the latest release from GitHub's REST API, and a pull request's branch falls back to GitHub's public API when `gh` isn't installed or doesn't answer.
- Herdr's CLI has no cluster event stream, so Shepherdr polls snapshots ([HERDR-INTEGRATION](../HERDR-INTEGRATION.md#refresh-and-events)). `HerdrClient` and `HerdrTerminalClient` keep the transport behind an interface, and the integration notes describe what a socket transport would have to do. Adopting one would revisit this decision; an event stream in Herdr's CLI, like the one it has for terminal frames, would not.

## Applying it

When weighing a feature, ask which existing command does the work. If it's one Shepherdr already runs, or a documented one it could run, the feature fits. If the work needs a protocol, an undocumented API or file format, or a credential Shepherdr would read for itself, the feature doesn't fit as proposed.
