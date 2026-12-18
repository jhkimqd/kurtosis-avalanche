# Attach to Fuji

With `network: fuji`, the L1s run in the enclave but register on the P-Chain of **Fuji**, the public Avalanche test network, and their token bridge connects to the Fuji C-Chain. [ADR 0022](adr/0022-attach-l1s-to-fuji.md) and [ADR 0023](adr/0023-required-fuji-c-chain-endpoints.md) record the design.

## What runs where

```mermaid
flowchart LR
    subgraph enclave["Kurtosis enclave"]
        F["fuji<br/>follows the Fuji P-Chain"]
        V["l1-0-validator-0"]
        R["l1-0-rpc-0"]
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
    T -->|P-Chain transactions| P
    T -->|contracts| C
    B <-->|ICM messages| C
```

- `fuji` is a local node that follows the Fuji P-Chain. Every L1 node syncs from it.
- Only Proof of Authority (`l1.validator_management: poa`).
- The package runs no C-Chain explorer; use the public ones below.

## Run it

You need a Fuji key with testnet AVAX: about `0.01 + validator_balance × validators` AVAX per L1 on the P-Chain, and, with the bridge, about `0.05 + 0.02 × L1s` AVAX on the C-Chain.

```sh
cp examples/fuji.yml fuji.local.yml          # git and Kurtosis ignore *.local.yml
$EDITOR fuji.local.yml                       # set the key and the C-Chain endpoints
kurtosis run --enclave fuji . --args-file fuji.local.yml
bash helpers/endpoints.sh fuji               # RPC URLs, the L1 on the Fuji explorer
bash helpers/check-devnet.sh fuji            # check the devnet
```

The first step checks the key, the endpoints, and the balances before anything is spent. A run takes about 20 minutes, most of it syncing the Fuji P-Chain. For messages between L1s, run `nightly.star` with `l1.count: 2`.

## C-Chain endpoints

Both are required; the package never falls back to a public endpoint.

```yaml
fuji:
  c_chain_rpc_url: https://<your endpoint>/ext/bc/C/rpc
  c_chain_ws_url: wss://<your endpoint>/ext/bc/C/ws
```

- With the bridge, use an AvalancheGo endpoint (`/ext/bc/C/rpc`). An endpoint that serves only the Ethereum JSON-RPC API works with `bridge: false`.
- The public endpoints of Avalanche (`https://api.avax-test.network/ext/bc/C/rpc`, `wss://api.avax-test.network/ext/bc/C/ws`) work but limit the rate of requests.
- The run prints only the host of each endpoint. The full URLs stay in the enclave: remove it before you share its files.

## The funded key

`fuji.private_key` pays for every transaction on Fuji.

- Keep it in a `*.local.yml` file, never in the repository. The placeholder in `examples/fuji.yml` stops the run.
- `kurtosis run` does not print it. `--verbosity detailed` does: do not use that flag with a real key.
- It stays in the enclave until you remove the enclave.
- Run one deployment per key at a time.

## What it costs

| Item | Paid from | Amount |
| --- | --- | --- |
| Create and convert each L1 | P-Chain | Below 0.001 AVAX each |
| Validator balance | P-Chain | `fuji.validator_balance` per validator; 0.1 AVAX lasts about 2.2 days |
| Messenger deployer, first deployment only | C-Chain | 0.02 AVAX |
| Relayer of each L1 | C-Chain | 0.02 AVAX |
| Bridge contracts and calls | C-Chain | Gas only |

An L1 whose validators have no balance left stops producing blocks.

## Clean up

Give the remaining validator balance back to the key, then remove the enclave:

```sh
kurtosis service exec fuji tools 'bash /fixtures/scripts/fuji.sh reclaim http://fuji:9650'
kurtosis enclave rm -f fuji
```

## Explorers

`bash helpers/endpoints.sh <enclave>` prints the page of each L1.

| What | Where |
| --- | --- |
| An L1 and its validators | `https://subnets-test.avax.network/subnets/<subnet-id>` |
| A P-Chain transaction | `https://subnets-test.avax.network/p-chain/tx/<tx-id>` |
| A C-Chain transaction or contract | `https://testnet.snowtrace.io/tx/<hash>`, `https://testnet.snowtrace.io/address/<address>` |

## Limits

- Each node of the enclave holds the Fuji P-Chain: about 2.5 GB of memory and 1.5 GB of disk.
- The Primary Network dashboard shows only local validators.
- CI does not deploy to Fuji; test a change to the Fuji path with a funded key.
