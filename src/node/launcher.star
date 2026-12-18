"""One AvalancheGo node. Every node of the devnet is started here.

A node's role decides its image and what it syncs:

  primary    Primary Network validator. Runs the P-, X-, and C-Chain.
  validator  L1 validator. Runs the L1 chain and follows the P-Chain.
  bootstrap  Temporary L1 validator, removed after PoS setup.
  rpc        L1 node that serves the RPC API and does not validate.
  fuji       With `network: fuji`: local node of Fuji. It follows the Fuji
             P-Chain, and every L1 node syncs from it.
"""

constants = import_module("../config/constants.star")

# Mount points inside the node container.
CONFIG_PATH = "/config"  # node.json, and the P-, X-, and C-Chain configs
L1_CONFIG_PATH = "/l1"  # chain config and subnet config of the node's L1
NETWORK_PATH = "/network"  # genesis, upgrade schedule, node keys
DATA_PATH = "/data"  # database, and the logs when they are not collected
LOGS_PATH = "/logs"  # log files of every node, when they are collected


def launch(plan, args, network, name, role, index, bootstrap_peer=None, l1=None):
    """Starts one AvalancheGo node and returns its context.

    Args:
        args: parsed package arguments.
        network: struct(artifact, ...) from `tools.generate_network`.
        name: service name, also the node's hostname inside the enclave.
        role: one of `constants.NODE_ROLE`.
        index: which generated identity (`/network/nodes/<index>`) the node uses.
        bootstrap_peer: struct(node_id, ip_address) of the node to sync from,
            or None for the first node of the network. The Fuji node syncs
            from the bootstrap nodes of Fuji that AvalancheGo knows.
        l1: struct(subnet_id, blockchain_id, config_artifact) of the L1 the
            node tracks, or None for a Primary Network validator.
    Returns:
        struct(name, role, ip_address, rpc_url, ws_url). `rpc_url` and
        `ws_url` are the HTTP and WebSocket bases of the node's API inside the
        enclave; a chain path such as `/ext/bc/C/rpc` or `/ext/bc/C/ws` extends
        them. Kurtosis publishes the API port on a random port of this machine;
        `kurtosis port print <enclave> <name> rpc` prints it.
    """
    is_fuji = role == constants.NODE_ROLE.fuji
    # The Fuji node takes the place of the Primary Network validators: the
    # same image and the same `primary_network` section.
    is_primary = role == constants.NODE_ROLE.primary or is_fuji
    is_bootstrap = role == constants.NODE_ROLE.bootstrap
    section = args["primary_network"] if is_primary else args["l1"]
    keys_path = "{}/nodes/{}".format(NETWORK_PATH, index)

    # User flags first; the flags below wire the node into this devnet and win.
    flags = dict(section["node_config"])
    if args["network"] == constants.NETWORK.fuji:
        # AvalancheGo knows the genesis and the upgrades of Fuji.
        flags["network-id"] = "fuji"
    else:
        flags.update(
            {
                "network-id": str(constants.NETWORK_ID),
                "genesis-file": NETWORK_PATH + "/genesis.json",
                "upgrade-file": NETWORK_PATH + "/upgrade.json",
            }
        )
    flags.update(
        {
            # Node identity: the TLS key pair defines the node ID, the BLS key
            # signs Warp messages.
            "staking-tls-key-file": keys_path + "/staker.key",
            "staking-tls-cert-file": keys_path + "/staker.crt",
            "staking-signer-key-file": keys_path + "/signer.key",
            # Storage and listeners.
            "data-dir": DATA_PATH,
            "log-dir": log_dir(name) if args["logs"] else DATA_PATH + "/logs",
            "http-host": "0.0.0.0",
            "http-port": constants.NODE_HTTP_PORT_NUMBER,
            "staking-port": constants.NODE_STAKING_PORT_NUMBER,
        }
    )
    # Peers. AvalancheGo accepts only IP addresses here, not hostnames. The
    # Fuji node keeps the default: the bootstrap nodes of Fuji.
    if not is_fuji:
        flags.update(
            {
                "bootstrap-ids": bootstrap_peer.node_id if bootstrap_peer else "",
                "bootstrap-ips": (
                    "{}:{}".format(
                        bootstrap_peer.ip_address, constants.NODE_STAKING_PORT_NUMBER
                    )
                    if bootstrap_peer
                    else ""
                ),
            }
        )

    files = {NETWORK_PATH: network.artifact}
    # A temporary node keeps its data in the container, which is removed with it.
    if not is_bootstrap:
        files[DATA_PATH] = Directory(persistent_key=name + "-data")
    # Every node writes its log files to one shared volume, which Alloy reads.
    # The logs of a temporary node therefore outlive the node.
    if args["logs"]:
        files[LOGS_PATH] = Directory(persistent_key=constants.NODE_LOGS_VOLUME_KEY)
    config_files = {"node.json": flags}
    if is_fuji:
        # Of Fuji, sync only the P-Chain: the registry of every L1. The C-Chain
        # of Fuji is reached through the endpoints in `fuji`.
        flags["partial-sync-primary-network"] = True
    if is_primary:
        flags["chain-config-dir"] = CONFIG_PATH + "/chains"
        config_files.update(
            {
                "chains/P/config.json": section["p_chain_config"],
                "chains/X/config.json": section["x_chain_config"],
                "chains/C/config.json": section["c_chain_config"],
            }
        )
    else:
        flags.update(
            {
                # Sync the L1 chain, and of the Primary Network only the P-Chain.
                "track-subnets": l1.subnet_id,
                "partial-sync-primary-network": True,
                "chain-config-dir": L1_CONFIG_PATH + "/chains",
                "subnet-config-dir": L1_CONFIG_PATH + "/subnets",
                # The Subnet-EVM image ships the VM plugin in this directory.
                "plugin-dir": "/avalanchego/build/plugins",
            }
        )
        files[L1_CONFIG_PATH] = l1.config_artifact
    files[CONFIG_PATH] = plan.render_templates(
        name=name + "-config",
        config={path: _json_file(content) for path, content in config_files.items()},
    )

    service = plan.add_service(
        name=name,
        config=ServiceConfig(
            image=args["images"]["avalanchego" if is_primary else "subnet_evm"],
            ports={
                constants.NODE_HTTP_PORT_ID: PortSpec(
                    number=constants.NODE_HTTP_PORT_NUMBER,
                    application_protocol="http",
                    wait="2m",
                ),
                constants.NODE_STAKING_PORT_ID: PortSpec(
                    number=constants.NODE_STAKING_PORT_NUMBER, wait="2m"
                ),
            },
            files=files,
            env_vars=(
                {"GOMEMLIMIT": constants.FUJI_NODE_GO_MEMORY_LIMIT}
                if args["network"] == constants.NETWORK.fuji
                else {}
            ),
            entrypoint=["/avalanchego/build/avalanchego"],
            cmd=[
                "--config-file={}/node.json".format(CONFIG_PATH),
                # Kurtosis replaces the placeholder with the container's IP address.
                "--public-ip=KURTOSIS_IP_ADDR_PLACEHOLDER",
            ],
            max_cpu=_max_cpu(args, is_bootstrap),
            max_memory=_max_memory(args, is_bootstrap),
        ),
    )

    return struct(
        name=name,
        role=role,
        ip_address=service.ip_address,
        rpc_url="http://{}:{}".format(name, constants.NODE_HTTP_PORT_NUMBER),
        ws_url="ws://{}:{}".format(name, constants.NODE_HTTP_PORT_NUMBER),
    )


def log_dir(name):
    """Returns the directory of a node's log files when logs are collected.

    AvalancheGo writes one file per logger: `main.log`, and for each chain
    `P.log`, `X.log`, `C.log`, or `<blockchain ID>.log`.
    """
    return "{}/{}".format(LOGS_PATH, name)


def _max_cpu(args, is_bootstrap):
    if args["network"] == constants.NETWORK.fuji:
        return constants.FUJI_NODE_MAX_CPU
    if is_bootstrap:
        return constants.BOOTSTRAP_NODE_MAX_CPU
    return constants.NODE_MAX_CPU


def _max_memory(args, is_bootstrap):
    if args["network"] == constants.NETWORK.fuji:
        return constants.FUJI_NODE_MAX_MEMORY
    if is_bootstrap:
        return constants.BOOTSTRAP_NODE_MAX_MEMORY
    return constants.NODE_MAX_MEMORY


def _json_file(content):
    """Returns a template that writes `content` as a JSON file."""
    return struct(template="{{.content}}", data={"content": json.encode(content)})
