"""Package arguments: defaults, parsing, and the AvalancheGo flags of each node.

`examples/pos.yml` shows every default below as an arguments file.
`docs/config/` lists every AvalancheGo option that the mappings accept.
"""

constants = import_module("./constants.star")
sanity_check = import_module("./sanity_check.star")

# The Primary Network is the local stand-in for Avalanche Mainnet. Its
# validators run the P-Chain (staking and L1 registry), the X-Chain (asset
# transfers), and the C-Chain (EVM contracts).
DEFAULT_PRIMARY_NETWORK_ARGS = {
    # Number of Primary Network validators.
    "validator_count": 3,
    # AvalancheGo flags of the Primary Network validators.
    "node_config": {},
    # Chain configs, written to <chain-config-dir>/{P,X,C}/config.json.
    "p_chain_config": {},
    "x_chain_config": {},
    "c_chain_config": {},
}

# An Avalanche L1 is a Subnet-EVM blockchain with its own validator set. The
# package registers it on the P-Chain of the local Primary Network.
DEFAULT_L1_ARGS = {
    # Number of identical L1s. L1 number n is named `l1-<n>`.
    "count": 1,
    # How validators join the L1: see `constants.VALIDATOR_MANAGEMENT`.
    "validator_management": constants.VALIDATOR_MANAGEMENT.native_pos,
    # Number of validators and of non-validating RPC nodes, per L1.
    "validator_count": 5,
    "rpc_count": 1,
    # EVM chain ID of the first L1. L1 number n uses `chain_id + n`.
    "chain_id": 77777,
    # Changes to the Subnet-EVM genesis, merged into static_files/l1-genesis.json.
    # Gas fees (`config.feeConfig`) and funded accounts (`alloc`) are set here.
    "genesis": {},
    # Subnet config, written to <subnet-config-dir>/<subnet-id>.json.
    "subnet_config": {},
    # Subnet-EVM chain config, written to <chain-config-dir>/<blockchain-id>/config.json.
    "chain_config": {},
    # AvalancheGo flags of the L1 validators and RPC nodes.
    "node_config": {},
}

# With `network: fuji`, the L1s attach to Fuji, the public Avalanche test
# network, instead of a local Primary Network (ADR 0022, docs/fuji.md).
DEFAULT_FUJI_ARGS = {
    # Private key of a funded Fuji account: 0x and 64 hex digits. It pays the
    # P-Chain fees, the P-Chain balance of each L1 validator, and the gas of
    # the bridge contracts on the Fuji C-Chain. The package never prints it and
    # redacts it in the manifest. The placeholder below is not a usable key:
    # the deployment stops before its first transaction until you replace it.
    # Never commit a funded key.
    "private_key": "0x0000000000000000000000000000000000000000000000000000000000000000",
    # P-Chain balance of each L1 validator, in AVAX, from 0.01 to 10. The
    # P-Chain takes a fee of at least 512 nAVAX per second from it, so 0.1
    # AVAX keeps a validator active for about 2.2 days. The key owns what is
    # left; `fuji.sh reclaim` returns it (docs/fuji.md).
    "validator_balance": 0.1,
    # The endpoints of the Fuji C-Chain that the deployment uses: an RPC URL
    # (https:// or http://) and a WebSocket URL (wss:// or ws://). Both are
    # required with `network: fuji`; the package never falls back to a public
    # endpoint. The bridge, its relayer, and the nightly test use them; the
    # local Fuji node follows only the P-Chain.
    "c_chain_rpc_url": "",
    "c_chain_ws_url": "",
}

DEFAULT_ARGS = {
    # The Primary Network that the L1s attach to: "local" starts one in the
    # enclave; "fuji" attaches to the public Fuji test network. See
    # `constants.NETWORK`.
    "network": constants.NETWORK.local,
    # Settings of `network: fuji`. Ignored for a local network.
    "fuji": DEFAULT_FUJI_ARGS,
    "primary_network": DEFAULT_PRIMARY_NETWORK_ARGS,
    "l1": DEFAULT_L1_ARGS,
    # AvalancheGo flags of every node. A `node_config` inside `primary_network`
    # or `l1` takes precedence for the nodes of that section.
    "node_config": {},
    # Deploy an ICM token bridge between the C-Chain and each L1, with a relayer.
    "bridge": True,
    # Collect the metrics of every node and support service: Alloy scrapes
    # them, and Prometheus stores them.
    "metrics": True,
    # Collect the logs of every node: Alloy reads the log files, and Loki
    # stores the lines.
    "logs": True,
    # Run Grafana with dashboards for the collected metrics and logs.
    "dashboards": True,
    # Run a Blockscout block explorer for the C-Chain and for each L1. It keeps
    # the state of every block on the nodes; false saves its memory and disk.
    "explorer": True,
    # Container images: see `constants.IMAGES`.
    "images": constants.IMAGES,
}

# AvalancheGo flags that the package changes from the upstream defaults. They
# make a network of a few local nodes start fast and stay healthy. Any of them
# can be overridden through `node_config`.
DEFAULT_NODE_CONFIG = {
    # Expose the Admin API and index every accepted block and transaction.
    "api-admin-enabled": True,
    "index-enabled": True,
    # Accept API requests addressed to a service name such as `primary-0`.
    # Services in the enclave reach each other by name, not by IP address.
    "http-allowed-hosts": "*",
    # Find peers, reconnect, and report health quickly.
    "network-peer-list-pull-gossip-frequency": "250ms",
    "network-max-reconnect-delay": "1s",
    "health-check-frequency": "2s",
    # Keep running on a development machine with a nearly full disk.
    "system-tracker-disk-required-available-space-percentage": 0,
    "system-tracker-disk-warning-available-space-percentage": 0,
    # Build each block against the latest P-Chain height. A validator set
    # change then takes effect on the L1 without the usual delay.
    "proposervm-use-current-height": True,
    # The genesis validators stake for ten years, so the limits must allow it.
    "max-stake-duration": "87600h",
    "stake-minting-period": "87600h",
    # Let tests add Primary Network validators that stake for only seconds.
    "min-stake-duration": "2s",
    "helicon-min-stake-duration": "1s",
    # Snowman consensus for a small network. Each poll samples 3 validators
    # (Mainnet: 20) and needs 2 matching answers (Mainnet: 15).
    "snow-sample-size": 3,
    "snow-preference-quorum-size": 2,
    "snow-confidence-quorum-size": 2,
    # Fees of Avalanche Mainnet (MainnetParams in genesis/genesis_mainnet.go).
    # For any other network ID AvalancheGo uses LocalParams, which are lower.
    # Every node checks P-Chain blocks against these values, the L1 nodes
    # included. To change one for the whole network, set it in the top-level
    # `node_config`; a value in only one section makes the other nodes reject
    # its P-Chain blocks.
    #
    # An L1 validator pays the P-Chain a continuous fee from its balance: at
    # least 512 nAVAX per second (about 1.33 AVAX per 30 days; LocalParams:
    # 1 nAVAX). The price rises while more than 10,000 L1 validators are
    # active. At the capacity of 20,000 it doubles once a day (LocalParams:
    # once a minute).
    "validator-fees-min-price": 512,
    "validator-fees-excess-conversion-constant": 1246488515,
    # An X-Chain CreateAssetTx costs 0.01 AVAX, in nAVAX (LocalParams: 0.001).
    "create-asset-tx-fee": 10000000,
}


# AvalancheGo flags of every node of a Fuji deployment, in place of
# `DEFAULT_NODE_CONFIG`. AvalancheGo fixes the fees, the staking limits, and
# the consensus of Fuji, so only the flags below remain. `node_config` can
# override any of them.
DEFAULT_FUJI_NODE_CONFIG = {
    "api-admin-enabled": True,
    "http-allowed-hosts": "*",
    "health-check-frequency": "2s",
    "system-tracker-disk-required-available-space-percentage": 0,
    "system-tracker-disk-warning-available-space-percentage": 0,
    "proposervm-use-current-height": True,
    # Every node of the enclave has a private IP address. On Fuji, AvalancheGo
    # ignores the private address of a peer unless this is true, so the L1
    # nodes could not find each other.
    "network-allow-private-ips": True,
}


# C-Chain config options that the package changes from the upstream defaults.
# Any of them can be overridden through `primary_network.c_chain_config`.
#
# The C-Chain has no fixed gas limit or block time. Each validator votes for
# three values when it builds a block, and every block moves each value a
# bounded step toward the vote:
#
#   gas-target        gas per second at which the gas price stays stable
#                     (ACP-176). The block gas limit follows it: 20 times
#                     the target.
#   min-delay-target  minimum time between two blocks, in milliseconds
#                     (ACP-226)
#   min-price-target  lowest gas price, in wei (aAVAX) (ACP-283)
#
# The values below are those of Avalanche Mainnet, decoded from its block
# headers: 4,000,000 gas per second (a block gas limit of 80,000,000), 700 ms,
# and 7.5 gwei. A new chain starts from the protocol's initial values
# (1,000,000 gas per second, 2000 ms, 1 wei; vms/evm/imp/dynamic) and
# needs many blocks to reach the votes: about 1,400 for the gas target, 5,500
# for the delay, and 118,000 for the price, which doubles at most once per
# 3,600 blocks. docs/network-parameters.md compares them with Fuji.
DEFAULT_C_CHAIN_CONFIG = {
    "gas-target": 4000000,
    "min-delay-target": 700,
    "min-price-target": 7500000000,
}

# Subnet-EVM chain config options that the package changes from the upstream
# defaults. Any of them can be overridden through `l1.chain_config`.
DEFAULT_L1_CHAIN_CONFIG = {
    # Serve the `warp_*` RPC methods, so that ICM tools can fetch the Warp
    # messages of the L1 and their signatures.
    "warp-api-enabled": True,
}

# Chain config options that the block explorer needs, added with `explorer`.
# The explorer indexes a chain from block 0 after the deployment. It reads the
# balance of an account at old blocks and replays old transactions, so the
# nodes keep the state of every block ("archive" mode) instead of only recent
# state.
EXPLORER_CHAIN_CONFIG = {"pruning-enabled": False}

# The explorer replays each transaction with `debug_traceTransaction` to find
# its internal calls. Subnet-EVM serves the `debug_trace*` methods only with
# `debug-tracer` in `eth-apis`, and that list replaces the upstream default.
# The C-Chain serves them by default.
EXPLORER_L1_ETH_APIS = [
    # The upstream default (graft/subnet-evm/plugin/evm/config/default_config.go).
    "eth",
    "eth-filter",
    "net",
    "web3",
    "internal-eth",
    "internal-blockchain",
    "internal-transaction",
    # Added for the explorer.
    "debug-tracer",
]


def parse(input_args):
    """Applies the defaults to the user arguments and validates the result.

    Args:
        input_args: the arguments of `kurtosis run`, usually from `--args-file`.
    Returns:
        A dict with every key of `DEFAULT_ARGS`. Each `node_config`, the L1
        `chain_config`, and the C-Chain config hold the final values, package
        defaults included.
    """
    input_args = _with_defaults(input_args, DEFAULT_ARGS, "the arguments")
    args = {}
    for key, default in DEFAULT_ARGS.items():
        if key in ["fuji", "primary_network", "l1", "images"]:
            args[key] = _with_defaults(input_args[key], default, key)
        else:
            args[key] = input_args[key]

    sanity_check.check(args)

    # Later layers win: package defaults, `node_config`, then the section. In
    # a Fuji deployment, `primary_network.node_config` applies to the local
    # Fuji node.
    defaults = DEFAULT_NODE_CONFIG
    if args["network"] == constants.NETWORK.fuji:
        defaults = DEFAULT_FUJI_NODE_CONFIG
    for section in ["primary_network", "l1"]:
        node_config = dict(defaults)
        node_config.update(args["node_config"])
        node_config.update(args[section]["node_config"])
        args[section]["node_config"] = node_config

    # The user's values win; sanity_check rejects those that the explorer
    # cannot work with.
    c_chain_config = dict(DEFAULT_C_CHAIN_CONFIG)
    l1_chain_config = dict(DEFAULT_L1_CHAIN_CONFIG)
    if args["explorer"]:
        c_chain_config.update(EXPLORER_CHAIN_CONFIG)
        l1_chain_config.update(EXPLORER_CHAIN_CONFIG)
        l1_chain_config["eth-apis"] = list(EXPLORER_L1_ETH_APIS)
    args["primary_network"]["c_chain_config"] = (
        c_chain_config | args["primary_network"]["c_chain_config"]
    )
    args["l1"]["chain_config"] = l1_chain_config | args["l1"]["chain_config"]

    return args


def _with_defaults(input_args, defaults, label):
    """Returns a copy of `input_args` with a default for each missing key.

    A YAML key that holds only comments parses as None; it counts as missing.
    """
    if input_args == None:
        input_args = {}
    sanity_check.check_keys(input_args, defaults, label)
    args = {}
    for key, default in defaults.items():
        value = input_args.get(key)
        args[key] = default if value == None else value
    return args


# Text that replaces a secret argument in the manifest.
REDACTED = "<redacted>"


def redacted(args):
    """Returns parsed arguments without secrets, for the manifest.

    Args:
        args: the result of `parse`.
    Returns:
        A copy of `args` with `fuji.private_key` replaced by `REDACTED`.
    """
    fuji = dict(args["fuji"])
    fuji["private_key"] = REDACTED
    result = dict(args)
    result["fuji"] = fuji
    return result
