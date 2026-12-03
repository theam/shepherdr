# Decisions

Shepherdr's architecture and product decisions, and why they were made, one per file. Read the ones that touch your change before you start, and add or update one when your change makes, reverses or narrows a decision.

| # | Decision | Kind | Status | Date |
| --- | --- | --- | --- | --- |
| [0001](0001-integrate-through-command-line-tools.md) | Integrate through other tools' command lines, not their protocols | Architecture | Accepted | 2026-11-26 |

## What gets a record

- **Architecture:** how Shepherdr talks to other tools, where its state lives, what it depends on.
- **Product:** what Shepherdr does and deliberately doesn't do, and how a feature fits its interface. A proposal that's turned down gets a record too, so the reasons outlive the conversation.

Bugs and routine changes don't. Decisions made before this folder existed are in [CONTRIBUTING](../../CONTRIBUTING.md), [DEVELOPMENT](../DEVELOPMENT.md) and the [Herdr integration notes](../HERDR-INTEGRATION.md); one gets a record here when it's revisited.

## Writing one

Name the file `NNNN-what-was-decided.md`, with the next number, and follow the shape of [0001](0001-integrate-through-command-line-tools.md): a title that states the decision; status, kind, date and issue; then **Context**, **Decision** and **Consequences**. Write what someone needs to understand the decision a year from now.

- **Status:** Proposed while a pull request discusses it, then Accepted or Rejected. A later decision that replaces it marks it Superseded by NNNN; the old record keeps its text.
- **Issue:** the GitHub issue that plans the work, for an accepted product decision.
- Small product calls that share their context can go in one record, one heading each.

Add the record to the table above.
