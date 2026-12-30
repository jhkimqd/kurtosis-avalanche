# 0021. Fail the version watch while a pin is behind a stable release

Status: Accepted. Supersedes 0011. The last paragraph of the decision, bumps by hand only, is superseded by 0024.

## Context

ADR 0011 made the version watch report a newer stable release as a warning, and ADR 0012 runs it daily. A warning leaves the run green. A run on 2026-12-09 reported four releases ahead of the pins (AvalancheGo v1.15.4 for both node images, Grafana v13.4.0, Kurtosis CLI 1.23.0) and still passed, so nothing asked for a bump.

An automatic bump pull request is not practical here. The repository does not let GitHub Actions create pull requests. A pull request that the built-in `GITHUB_TOKEN` opens starts no workflow, so its functionality tests would not run. A bump also needs more than a new tag: the digest of the multi-platform image index, a new checksum for the Kurtosis CLI, the regenerated `docs/config/`, a review of the upstream release notes, and a live run of both examples (see "Where to make a change" in `AGENTS.md`).

## Decision

Keep the version watch of ADR 0011 and its daily schedule from ADR 0012. Change what a newer stable release does: `helpers/watch-versions.py` writes an error annotation for it, lists it in the report, and exits with status 1, so the run fails. A pin that is current, or newer than the latest release, passes.

The watch covers the AvalancheGo release of both node images, the signature aggregator, the ICM relayer, Alloy, Grafana, Loki, Prometheus, the Kurtosis CLI, Foundry, and platform-cli. It excludes drafts, prereleases, and network-specific ICM tags. An API failure or a missing pin still fails the run.

The watch still changes no pin. A contributor bumps the pin by hand, with the review and the live runs that `AGENTS.md` lists.

## Consequences

- The run on the default branch stays red until every watched pin reaches the latest stable release. GitHub notifies the user who last changed the schedule of the workflow when a scheduled run fails.
- A pull request that changes one of the watch inputs (`src/config/constants.star`, the setup action, `contracts/Dockerfile`, `tools/Dockerfile`, the script, or the workflow) fails the version watch while any watched pin is behind, even a pin that the pull request does not touch.
- No list of ignored releases exists. To hold back a release that is not compatible, change the script and record the reason in a new ADR.
- The read-only token and the standard-library script of ADR 0011 stay the same.

## Alternatives

- Keep warnings: a green run with warnings let four releases go unnoticed.
- Open a bump pull request from the workflow: Actions cannot create pull requests in this repository, its pull request would start no tests, and the bump needs a review that a script cannot do.
- Use Renovate or Dependabot for the images: Dependabot does not read the Starlark pins in `constants.star`, and Renovate is a third-party app that the repository does not install.
