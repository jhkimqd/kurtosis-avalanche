# 0024. Propose version bumps in a pull request when the version watch fails

Status: Accepted. Supersedes the last paragraph of the decision of 0021. The rule that a push never starts the `bump` job is superseded by 0025.

## Context

ADR 0021 makes the version watch fail while a pin is behind a stable release, and leaves the bump to a contributor. It rejected an automatic pull request for three reasons: the repository did not let GitHub Actions create one, a pull request of the built-in `GITHUB_TOKEN` started no workflow, and a bump needs digests, checksums, regenerated documents, and a review.

The scheduled watch of 2026-12-30 failed for AvalancheGo v1.15.5 and Grafana v13.4.1. GitHub now creates the workflow runs of such a pull request, and holds them until someone with write access approves them. Most of a bump is mechanical: the registry returns the digest of an image index, GitHub records the SHA-256 of each release asset, and `helpers/gen-config-reference.py` writes most of `docs/config/`. The review is not. AvalancheGo v1.15.5 moved the description of most C-Chain options to another file; the generator, until it was changed to read that file, left those options out and still succeeded.

## Decision

- The version watch gets a second job, `bump`. It runs when the watch failed on its schedule or on manual dispatch, never for a push or a pull request.
- `helpers/bump-versions.py` bumps every outdated pin of the watch, one commit for each. A bump that fails changes nothing and does not stop the others. The pull request lists it, and each option that disappeared from `docs/config/`.
- `helpers/open-bump-pr.sh` keeps one pull request, from the branch `version-watch/<base>`. It never replaces a commit of someone else, and never repeats a proposal that was closed. If the latest release of any pin cannot be found, the job proposes nothing, so that an API failure does not look like another set of bumps.
- The job uses `GITHUB_TOKEN`, with write access to contents and pull requests for this job only.
- Nothing merges automatically. A contributor approves the workflow runs, and reviews the release notes and the test results.

The watch still fails while a pin is behind, as in ADR 0021.

## Consequences

- The repository setting "Allow GitHub Actions to create and approve pull requests" must be on. It also lets a workflow with `pull-requests: write` approve a pull request. Give no other job that permission.
- A dependency that the watch covers needs a bump in `helpers/bump-versions.py` too. A test compares the two lists.
- A lookup that stays broken, such as a renamed upstream repository, blocks every bump until someone fixes the watch.
- The pull request can be red: a release may need changes that the script cannot make. One such bump holds up the others in the same pull request; take the commits that work into a separate branch.

## Alternatives

- Start the test workflows with `workflow_dispatch`: it needs `actions: write`, and GitHub does not list those runs on the pull request.
- A personal access token or a GitHub App: its pull requests start the workflows without an approval, but it is a long-lived secret that someone must rotate.
- One pull request for each dependency: most bumps change neighbouring lines of `constants.star`, `README.md`, and `examples/pos.yml`, so the pull requests would conflict, and each one would run four devnets.
- Renovate: a third-party app, and it cannot regenerate `docs/config/`.
