# 0023. Require the Fuji C-Chain endpoints from the user, and never fall back to a public one

Status: Accepted. Amends 0022: the C-Chain endpoints and the signing guard of the C-Chain.

## Context

ADR 0022 sent every Fuji C-Chain request of a deployment (contracts, bridge calls, the relayer's subscription and deliveries) to the public endpoints of Avalanche, `api.avax-test.network`, by default. A default hides which endpoint a deployment depends on, and a public endpoint limits the rate of requests. Users want to choose their own provider.

Most providers serve only the Ethereum JSON-RPC API, often under a path that holds an API key. The signing guard (`network_only` in `static_files/scripts/lib.sh`) and the deployment identity called the AvalancheGo info and P-Chain APIs next to the C-Chain URL, so such an endpoint failed before the first transaction. The ICM relayer has its own need: for a message to the C-Chain it calls `proposervm.getCurrentEpoch` at `<scheme>://<host>/ext/bc/<C-Chain ID>/proposervm`, built from the scheme and host of the RPC URL alone (`vms/evm/destination_client.go` of icm-relayer v1.8.4). A live run with an EVM-only endpoint deployed the bridge contracts, and then the relayer never delivered the registration message: the endpoint answered 404.

## Decision

- `fuji.c_chain_rpc_url` and `fuji.c_chain_ws_url` are required with `network: fuji`. `sanity_check.star` stops on an empty value. No public URL is a default anywhere in the package; a user who wants the public endpoints writes them in the arguments file.
- `examples/fuji.yml` holds placeholders under `.invalid`, which never resolves. The first step (`fuji.sh preflight`) stops on them, as it stops on the placeholder key, while CI can still plan the file.
- The first step checks that both endpoints report chain ID `43113`. With the bridge, it also checks that the host of the RPC URL serves the ProposerVM API of the C-Chain, before any AVAX is spent.
- The run prints the scheme and host of each endpoint, never the path, which can hold an API key.
- In a Fuji deployment, `network_only` checks the C-Chain endpoint by its chain ID instead of the network ID of an info API. The deployment identity reads the P-Chain genesis and the node ID from the enclave's own Fuji node. The journal fingerprint names that chain `C` whatever its URL.

## Consequences

- Every Fuji deployment names its endpoints in its arguments file, so a reader sees which provider it depends on.
- Without the bridge, any EVM endpoint of the Fuji C-Chain works. With the bridge, the host must serve the AvalancheGo API.
- The guard still refuses Mainnet (chain ID `43114`) and any other chain. It trusts the endpoint to report its chain ID truthfully; the user chose that endpoint.
- The full URLs stay in the manifest, the tools service, and the relayer configuration; `docs/fuji.md` says so.
- Tests and CI never call these endpoints: they stub them or compare URLs as strings.

## Alternatives

- Default to the public endpoints: a silent dependency on a rate-limited third party, which the user did not choose.
- Fall back to the public endpoint when the user's endpoint fails: a silent switch hides a broken configuration.
- Run a C-Chain in the enclave: a full Fuji C-Chain sync takes far longer than the P-Chain sync and much more disk.
