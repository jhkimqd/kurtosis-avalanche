# Attach to Fuji

By default the package runs its own Primary Network in the enclave. With `network: fuji`, the L1s still run in the enclave, but they register on the P-Chain of **Fuji**, the public Avalanche test network, and their token bridge connects to the Fuji C-Chain. Anyone can then see each L1 and its validators on the Fuji explorers, and the Fuji C-Chain can receive messages from the L1. [ADR 0022](adr/0022-attach-l1s-to-fuji.md) records the design.

## What runs where

```mermaid
flowchart LR
    subgraph enclave["Kurtosis enclave"]
        F["fuji<br/>follows the Fuji P-Chain"]
        V["l1-0-validator-0"]
        R["l1-0-rpc-0"]
        A["l1-0-aggregator"]
        B["l1-0-relayer"]
        T["tools<br/>holds the funded key"]
        V -->|syncs from| F
        R -->|syncs from| F
    end
    subgraph fuji["Fuji (public)"]
        P["P-Chain<br/>registry of the L1"]
        C["C-Chain<br/>bridge contracts"]
    end
    F <-->|peer| P
    T -->|P-Chain transactions, via fuji| P
    T -->|contracts, C-Chain endpoint| C
    B <-->|ICM messages| C
```

- `fuji` is an AvalancheGo node of Fuji. It syncs only the Fuji P-Chain (`partial-sync-primary-network`), serves its API inside the enclave, and is the bootstrap peer of every L1 node. The L1 nodes learn each other's private address from it.
- The L1 nodes, the signature aggregator, and the relayer are the same as on a local network. The aggregator and the relayer connect to the L1 validators directly (`manually-tracked-peers`): the public Fuji nodes ignore private addresses.
- The C-Chain is the Fuji C-Chain, through the endpoints that you set ([C-Chain endpoints](#c-chain-endpoints)). The package runs no C-Chain explorer; use the public ones below.
- Only Proof of Authority (`l1.validator_management: poa`). A PoS L1 would need at least four more nodes that each sync Fuji.

## Run it

You need a Fuji key with testnet AVAX: about `0.01 + validator_balance × validators` AVAX per L1 on the P-Chain, and, with the bridge, about `0.05 + 0.02 × L1s` AVAX on the C-Chain. A faucet funds the C-Chain; `platform-cli transfer c-to-p` moves AVAX to the P-Chain.

```sh
cp examples/fuji.yml fuji.local.yml          # git and Kurtosis ignore *.local.yml
$EDITOR fuji.local.yml                       # set fuji.private_key and the C-Chain endpoints
kurtosis run --enclave fuji . --args-file fuji.local.yml
bash helpers/endpoints.sh fuji               # RPC URLs, the L1 on the Fuji explorer
bash helpers/check-devnet.sh fuji            # check the devnet from the outside
```

The first step checks the key and its balances, before any node starts. Then `fuji` syncs the Fuji P-Chain, which takes about 8 minutes (310,000 blocks in December 2026), and each L1 node syncs it again from `fuji`. The nightly test of messages between L1s also works: `kurtosis run --enclave fuji-icm . --args-file <file> --main-file nightly.star` with `l1.count: 2`.

## C-Chain endpoints

The bridge, its relayer, and the nightly test reach the Fuji C-Chain through two required arguments. The package never falls back to a public endpoint: a Fuji deployment without them stops before it starts a service.

```yaml
fuji:
  c_chain_rpc_url: https://<your endpoint>/ext/bc/C/rpc
  c_chain_ws_url: wss://<your endpoint>/ext/bc/C/ws
```

- Both endpoints must report the chain ID of the Fuji C-Chain, `43113`. The first step checks it, and the scripts check the RPC endpoint again before each signature.
- With the bridge (`bridge: true`), the host of the RPC URL must also serve the AvalancheGo API: the relayer calls `proposervm.getCurrentEpoch` at `<scheme>://<host>/ext/bc/<C-Chain ID>/proposervm`, and drops the path of the URL (`vms/evm/destination_client.go` of icm-relayer v1.8.4). An endpoint that serves only the Ethereum JSON-RPC API deploys the contracts but never delivers a message to the C-Chain, so the first step stops on it. Without the bridge, any EVM endpoint works.
- The public endpoints of Avalanche (`https://api.avax-test.network/ext/bc/C/rpc`, `wss://api.avax-test.network/ext/bc/C/ws`) meet both rules but limit the rate of requests. The package uses them only if you write them in your arguments file.
- The run prints the scheme and host of each endpoint at its start, not the path, which can hold an API key. The full URLs are in the manifest (`deployment-manifest`), in the environment of the `tools` service, and in the relayer configuration. Remove the enclave before you share its files.
- `examples/fuji.yml` holds placeholders under `.invalid`, a domain that never resolves: the first step stops on them.

## The funded key

`fuji.private_key` signs every transaction on Fuji: the P-Chain transactions that create and convert each L1, and the bridge contracts on the C-Chain. The package keeps it out of sight:

- It reaches the `tools` service as the file `/secrets/fuji/key`, not as a command argument or an environment variable, so the default output of `kurtosis run` never shows it. `kurtosis run --verbosity detailed` prints the content of every template, the key included: do not use it with a real key.
- platform-cli reads the key from its own environment; no journal under `/state` and no log holds it. cast receives it as an argument, which only processes inside the `tools` container can see.
- The key stays in the enclave as the files artifact `fuji-key` until you remove the enclave: `kurtosis files download <enclave> fuji-key` reads it. Remove the enclave when you are done.
- The manifest (`deployment-manifest`) shows it as `<redacted>`, and `/opt/networks` lists the Fuji accounts by address only.
- `examples/fuji.yml` holds a placeholder of zeros. The deployment stops at its first step until you replace it. Keep the real key in a `*.local.yml` file, or outside the repository.

The setup scripts never sign for Mainnet: they sign only for network `5` in a Fuji deployment (`network_only` in `static_files/scripts/lib.sh`). The public development keys (EWOQ, `dev_key`) never sign for the Fuji C-Chain (`refuse_public_key`); they keep their roles on the L1s, which only the enclave reaches.

The scripts derive two kinds of accounts from the funded key, so that only its holder can recreate them: the deployer of TeleporterMessenger and one relayer account per L1. The messenger must have the same address on both sides of a message, so its deployer must use nonce 0 on every chain. The deployer depends on the funded key and on the code of the messenger: with the same key and the same package version, every deployment finds the messenger that the first one deployed on the Fuji C-Chain and deploys only the L1 side. A package version with a new messenger gets a new deployer.

Run one deployment per funded key at a time. Two deployments that share a key compete for its C-Chain nonces and P-Chain outputs.

## What it costs

| Item | Paid from | Amount |
| --- | --- | --- |
| Create subnet, create chain, convert | P-Chain | Well below 0.001 AVAX each at the Fuji price of December 2026 |
| Validator balance | P-Chain | `fuji.validator_balance` per L1 validator. The P-Chain takes at least 512 nAVAX per second: 0.1 AVAX lasts about 2.2 days. |
| Messenger deployer, once per funded key and messenger version | C-Chain | 0.02 AVAX |
| Relayer of each L1 | C-Chain | 0.02 AVAX |
| Bridge contracts and calls | C-Chain | Gas only |

The subnet and the blockchain stay on the Fuji P-Chain for good. An L1 whose validators have no balance left stops producing blocks.

## Clean up

Before you remove the enclave, give the remaining validator balance back to the funded key:

```sh
kurtosis service exec fuji tools 'bash /fixtures/scripts/fuji.sh reclaim http://fuji:9650'
kurtosis enclave rm -f fuji
```

`fuji.sh reclaim` sends a `DisableL1ValidatorTx` for each active validator of every L1 of the deployment. The L1 then stops producing blocks.

## Explorers

The manifest names the public Fuji explorers under `primary_network.explorers`, and `bash helpers/endpoints.sh <enclave>` prints the page of each L1:

| What | Where |
| --- | --- |
| An L1 and its validators | `https://subnets-test.avax.network/subnets/<subnet-id>` |
| A P-Chain transaction (create, convert, disable) | `https://subnets-test.avax.network/p-chain/tx/<tx-id>`; the IDs are in `/state/l1-<n>/*.pchain.json` of the tools service |
| A C-Chain transaction or contract | `https://testnet.snowtrace.io/tx/<hash>`, `https://testnet.snowtrace.io/address/<address>` |

The explorer of each L1 runs in the enclave, as on a local network.

## Limits

- The C-Chain amounts assume a gas price below about 2.5 nAVAX (gwei): a contract deployment reserves 8,000,000 gas, and the messenger deployer receives 0.02 AVAX. At a higher price, the deployment fails for lack of funds.
- Not reproducible: Fuji changes, an endpoint can lag or limit requests, and the P-Chain sync grows with Fuji.
- CI does not deploy to Fuji: it would need a funded key as a secret. It plans `examples/fuji.yml` with the placeholder key. A change to the Fuji path needs a live run with a funded key.
- The observability stack runs, but the Primary Network dashboard shows only the validators of a local network.
- Each node of the enclave syncs the Fuji P-Chain and holds it: about 2.5 GB of memory (the Go runtime keeps it below `GOMEMLIMIT`, 2.5 GiB) and 1.5 GB of disk per node in December 2026.
