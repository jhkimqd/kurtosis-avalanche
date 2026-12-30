# Continuous integration

Pushes and pull requests run two workflows on GitHub-hosted Ubuntu runners:

- **package checks** runs the Python tests, lints the setup scripts with shellcheck, builds the tools image and generates node identities in it, checks contract artifacts, lints Starlark, plans every arguments file, and loads the Alloy pipelines in the pinned Alloy.
- **functionality tests** deploys the PoA, native-token PoS, ERC-20 PoS, and two-L1 networks. It also runs nightly at 03:17 UTC and on manual dispatch.

Each functionality job deploys a fresh enclave, then runs `helpers/check-devnet.sh` and `helpers/check-observability.sh`. The checks read the deployment manifest to discover the configured validators and L1s. They verify validator registration, contract ownership, transfers, contract deployment and calls, block production, and agreement between L1 nodes. The package itself also tests bridge transfers when the bridge is enabled.

`helpers/check-observability.sh` checks the observability stack that the arguments of the job enabled: Alloy scrapes every node, relayer, and signature aggregator; Loki holds the log lines of every node with their level and their own time; every query of every dashboard returns data; and Grafana reaches its datasources. The PoA job runs no stack, and the ERC-20 PoS job runs it without logs.

The PoA, native-token PoS, and ERC-20 PoS jobs run the block explorers, which are on by default; the two-L1 job turns them off (`explorer: false`) to keep its memory low. `helpers/check-devnet.sh` checks each explorer: its web app answers, it holds the transaction that the script sent and its token transfer, it holds the internal calls of the bridge (C-Chain) or of the ValidatorManager (L1), and it reports its indexing finished.

Each functionality job first removes preinstalled toolchains that it does not use. A devnet with the observability stack needs several gigabytes for images, node databases, and the enclave dump; a runner that started with little free space ran out of disk. `disk.txt` in the artifacts records the free space after the deployment.

The jobs upload deployment output, check results, and an enclave dump as artifacts retained for seven days. Log capture and removal of the job's enclave run even after a failed deployment. Jobs use read-only repository permissions and public images; they need no repository secrets or self-hosted runner.

Both workflows install the same checksum-verified Kurtosis CLI through `.github/actions/setup-kurtosis`. Update its version and checksum together.

## Nightly interchain tests

The two-L1 profile uses `nightly.star`, which runs the normal deployment first. It then starts a temporary relayer configured for direct routes between all L1s and deploys an authenticated `MessageReceiver` test contract on each L1. The normal bridge relayers connect the C-Chain to each L1.

For every ordered pair of L1s, the test sends a nonempty application message. It verifies the source transaction, then requires a successful destination transaction in a canonical block, a receiver event and stored hash matching the source chain, sender, and payload, and the destination messenger's delivery record. Every destination RPC must report the same delivery transaction and block. The two-L1 fixture has multiple RPC nodes to exercise this agreement check. The existing external checks then verify transfers, contract calls, and agreement across validators and RPC nodes.

`nightly-results` records message IDs, source and destination transaction hashes, and destination block hashes and heights. CI includes that proof in the integration artifact. The test relayer is removed after success; failure leaves it available for the workflow's diagnostic capture before enclave cleanup.

Run the same scenario locally with a fresh enclave:

```sh
enclave="avalanche-nightly-$(date +%s)-$$"
kurtosis run --enclave "$enclave" . --args-file .github/configs/two-l1s.yml --main-file nightly.star
bash helpers/check-devnet.sh "$enclave"
kurtosis enclave rm -f "$enclave"
```

## Version watch

The **version watch** workflow runs daily at 06:43 UTC, on manual dispatch, and when its inputs change. It compares the recorded versions of both node images, the signature aggregator, ICM relayer, Alloy, Grafana, Loki, Prometheus, Kurtosis CLI, Foundry, and platform-cli with stable GitHub releases. ICM component releases are checked separately, excluding prerelease and network-specific tags.

GitHub runs [scheduled workflows from the default branch](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule). Merge the workflows there to activate their daily schedules.

A newer stable release fails the job (ADR 0021). Each one produces an error annotation, a line in the job summary, and a line in the `version-watch` artifact. An API failure also fails the job and marks the affected component as unavailable. Missing or malformed pins fail the job with an error report. A release is a prompt for a review, not proof that a newer image can replace the pinned one. GitHub Actions updates are proposed separately by Dependabot.

Run the same report locally with `python3 helpers/watch-versions.py`; it exits with status 1 while an update is available. An optional `GITHUB_TOKEN` raises the public API rate limit.

### Bump pull request

When the watch fails on its schedule, on manual dispatch, or after a push to `main`, its `bump` job proposes the bumps (ADR 0024, ADR 0025). It is skipped for a pull request and for a push to another branch. `helpers/bump-versions.py` makes one commit for each outdated pin: the version, the digest or checksums, and the documents that name the version. For AvalancheGo it also regenerates `docs/config/`. `helpers/open-bump-pr.sh` then pushes the branch `version-watch/main` and opens or updates one pull request.

- GitHub holds back the workflows of a pull request that `GITHUB_TOKEN` opened. Select "Approve workflows to run" on the pull request to start **package checks** and **functionality tests**.
- The pull request lists what the script could not do, such as an image that is not published yet, or options that disappeared from `docs/config/`. Finish that work on the branch, and work through the checklist in the pull request before you merge it.
- After someone else commits to the branch, the job stops replacing it. It fails when the set of bumps changes, or when a step that failed before now works, until the pull request is merged or closed and the branch is deleted.
- Close the pull request without a merge to decline its bumps. The job proposes them again only when the set of bumps changes. The watch itself stays red.
- To rebuild an open pull request after `main` moved on, delete the `version-watch` comment at the end of its description, then dispatch the workflow.
- The job needs the repository setting "Allow GitHub Actions to create and approve pull requests" (Settings, Actions, General).

Make the same bumps in your checkout with `python3 helpers/bump-versions.py`. It needs Docker, and commits nothing without `--commit`.

The workflow structure follows the deployment, monitoring, and artifact collection patterns in [kurtosis-cdk](https://github.com/0xPolygon/kurtosis-cdk/tree/main/.github) and [kurtosis-pos](https://github.com/0xPolygon/kurtosis-pos/tree/main/.github).
