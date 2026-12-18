# 0022. Attach the L1s to Fuji on request, with a funded key that never leaves a file

Status: Accepted. Supersedes part of 0002: the network ID and the signing guard. Amended by 0023: the C-Chain endpoints.

## Context

ADR 0002 keeps every devnet closed: a local Primary Network with network ID `88888`, and setup scripts that sign only for that network. Some tests need the real thing instead: an L1 that the Fuji P-Chain knows, whose validators pay the Fuji fee, and whose messages reach the Fuji C-Chain. Fuji runs the same AvalancheGo release as the pinned images (v1.15.4, commit `bcbf7be7`, checked with `info.getNodeVersion` on 2026-12-18).

Three facts shape the design. A node that tracks an L1 must sync the P-Chain of its Primary Network: a node with `partial-sync-primary-network` synced the 310,757 blocks of the Fuji P-Chain in about 8 minutes and then held 2.9 GB of memory. AvalancheGo on Fuji ignores the private IP address of a peer unless `network-allow-private-ips` is set (`network/config.go`), so the public nodes of Fuji never tell the L1 nodes, the signature aggregator, or the relayer where the other nodes of the enclave are. Fuji is public, so a key that the package publishes (EWOQ, `dev_key`) holds nothing there that is safe.

## Decision

The argument `network` selects `local` (the default, unchanged) or `fuji`. With `fuji`:

- One node, `fuji`, joins Fuji, syncs only its P-Chain, and serves the P-Chain and info APIs in the enclave. Every L1 node bootstraps from it and learns the other L1 nodes from it. The aggregator and the relayer get the L1 validators as `manually-tracked-peers`.
- The C-Chain is the Fuji C-Chain, through its public endpoints (`fuji.c_chain_rpc_url`, `fuji.c_chain_ws_url`). There is no C-Chain explorer; the manifest links the public Fuji explorers.
- The setup scripts sign for the network that the tools service names in `AVALANCHE_NETWORK_ID` (`network_only` in `lib.sh`): `88888`, or `5` in a Fuji deployment. Any other ID, Mainnet included, stops the script.
- `fuji.private_key` signs every P-Chain transaction and every C-Chain transaction. It reaches the tools service as a file from a template, not as a command argument or an environment variable. platform-cli reads it from its own environment; cast gets it as an argument inside the container. The manifest holds it redacted. The setup scripts derive the TeleporterMessenger deployer (from the key and the messenger code) and the relayer accounts from it, so that one funded key gives the same messenger address on the Fuji C-Chain and on every L1. Because Fuji's genesis never changes, the deployment identity that each journal records adds the node ID of the enclave's Fuji node.
- On the Fuji C-Chain, the public development keys never sign (`refuse_public_key`). They keep their roles on the L1s, which only the enclave reaches.
- Only Proof of Authority L1s: a PoS L1 needs at least four bootstrap validators, each a node that syncs Fuji and a P-Chain balance.

## Consequences

- A Fuji deployment spends testnet AVAX: `fuji.validator_balance` per validator on the P-Chain, a few P-Chain fees, and gas on the C-Chain. `fuji.sh reclaim` disables the validators and returns their remaining balance.
- It is not reproducible. Fuji changes, its public endpoints can lag or limit requests, and each deployment leaves a subnet and a blockchain on the Fuji P-Chain for good.
- CI cannot run it: it would need a funded key as a repository secret. CI plans `examples/fuji.yml` with the placeholder key, and the tests cover the Fuji paths of the Starlark and of the scripts. A change to the Fuji path needs a live run with a funded key.
- `kurtosis run --verbosity detailed` prints the content of every template, the key included. The default verbosity does not.
- `examples/` holds a third file, `fuji.yml`. Git and Kurtosis ignore `*.local.yml`, the suggested name of a copy that holds a real key.

## Alternatives

- Use the public Fuji API for the P-Chain: the L1 nodes must sync the P-Chain themselves anyway, and they need a peer that knows their private addresses.
- Sync the Fuji C-Chain locally: hours of state sync and many gigabytes, for a chain that the public endpoint serves.
- Pass the key through a file outside the package: `kurtosis run` reads only the arguments file and the package, and the request was for one arguments file.
- Deploy the bridge on the Fuji C-Chain with the public development keys: anyone could take their funds or front-run their nonces.
