# 0014. Deploy an XSVM L1 and Simplex consensus as experimental options

Status: Accepted

## Context

AvalancheGo is moving L1s from Snowman to Simplex consensus. No release can run a Simplex chain: on master the chain manager rejects a subnet whose config sets `simplexParameters` (`chains/manager.go`). Integration branches can, for example ava-labs/avalanchego#5154, which wires the static Simplex adapter (`simplex/`) into the chain manager. A test harness that wants to exercise Simplex on real nodes needs a devnet that deploys such an L1.

On that branch Simplex builds a block without a block context (`simplex/block_builder.go`), so Subnet-EVM rejects transactions with Warp predicates, and `lab manager` sends one (`initializeValidatorSet`). A Subnet-EVM L1 with a ValidatorManager therefore cannot be deployed on Simplex yet. Upstream's own Simplex e2e test uses XSVM (`vms/example/xsvm`), which has no EVM and no Warp predicates in its blocks.

Simplex needs every validator's node ID and BLS public key in `simplexParameters.initialValidators` of the subnet config, before the chain starts (`snow/consensus/simplex/parameters.go`). Only the package knows the keys: `lab prepare` generates them.

## Decision

The package gains three L1 arguments:

- `l1.vm`: `subnet-evm` (default) or `xsvm`. `lab create-xsvm` creates the subnet and an XSVM chain whose genesis gives the EWOQ key the whole supply. An XSVM L1 is PoA and has no bridge; the package skips the EVM wait, the signature aggregator, the ValidatorManager, the bridge, the EVM smoke test and `verify-rpcs`. It keeps `lab convert`: the conversion registers the validators on the P-Chain, and L1 nodes that are not registered do not connect to each other. `lab xsvm-smoke` sends transfers to every validator (XSVM does not gossip transactions) and requires that they all accept the same blocks.
- `l1.consensus`: `snowman` (default) or `simplex`. `lab simplex-config` writes `initialValidators` from `network.json` into the subnet config. Other `simplexParameters` pass through from `l1.subnet_config`; `initialValidators` there is rejected.
- `l1.simplex_groups`: for testing a test harness only. Each group of validators gets a config tree that names only that group, so the groups finalize different chains from the same genesis. A harness uses it to prove that its safety oracle fires. Each group is smoke-tested on its own.

The images stay the caller's responsibility: `images.avalanchego` must run Simplex chains, and `images.subnet_evm` must carry the XSVM plugin under XSVM's VM ID.

## Consequences

- A Simplex L1 deploys only with images from an integration branch; the default images reject it at chain creation, so the deploy fails rather than silently running Snowman.
- `l1.rpc_count` may be 0 for an XSVM L1. The static adapter on #5154 refuses a node that is not in `initialValidators`, so a Simplex L1 on that branch must have no RPC nodes; the package does not enforce this, because later branches add non-validator nodes.
- The manifest of an XSVM L1 has `vm`, `consensus` and `simplex_groups`, lists every validator's chain URL in `rpc_urls` (XSVM serves its API at `/ext/bc/<chain ID>`), and has no `evm_chain_id`.

## Alternatives

- Wire Simplex into the chain manager in the package's own image: rejected; a bug in our wiring would be reported as a Simplex bug.
- Subnet-EVM on Simplex without a ValidatorManager: rejected; the package's other steps and every EVM test assume the manager, and block building without a context would still break Warp.
- Skip `lab convert` for XSVM: rejected; unregistered L1 nodes do not connect to each other.
