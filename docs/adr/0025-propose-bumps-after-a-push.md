# 0025. Propose version bumps after a push to the default branch too

Status: Accepted. Supersedes the first bullet of the decision of 0024 where it excludes a push.

## Context

ADR 0024 runs the `bump` job only when the version watch fails on its schedule or on manual dispatch. The watch also runs on a push that changes one of its inputs. The merge of the `bump` job itself on 2026-12-30 was such a push: the watch failed on `main` for two outdated pins, the job was skipped, and nothing proposed the bumps until someone dispatched the workflow.

## Decision

The `bump` job also runs when the watch failed for a push to the default branch. It still never runs for a pull request or for a push to another branch.

## Consequences

- A red watch on `main` always starts the job that proposes the bumps.
- A merge that bumps only some of the outdated pins updates an open bump pull request at once, because the set of bumps changed.
- The other rules of ADR 0024 apply: the job does not repeat an open or a declined proposal, and never replaces a commit of someone else.

## Alternatives

- Wait for the next scheduled run: the watch stays red for up to a day without a proposal.
- Run for a push to any branch: each feature branch would get its own bump pull request.
