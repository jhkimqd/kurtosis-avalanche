"""The Primary Network: the devnet's stand-in for Avalanche Mainnet.

Its validators run the three built-in chains:

  P-Chain  staking, validator sets, and the registry of every L1
  X-Chain  creation and transfer of assets
  C-Chain  EVM smart contracts

With `network: fuji`, the L1s attach to Fuji, the public test network, instead.
The package then starts one local node of Fuji in place of the validators. It
follows the Fuji P-Chain, serves its API to the enclave, and every L1 node
syncs from it. The C-Chain is the Fuji C-Chain, through the endpoints in `fuji`.
"""

constants = import_module("../config/constants.star")
node_launcher = import_module("../node/launcher.star")


# How long the Fuji node may take to sync the Fuji P-Chain. About 8 minutes
# were enough for 310,000 blocks (December 2026); the chain keeps growing.
FUJI_SYNC_TIMEOUT = "60m"


def launch(plan, args, network):
    """Starts the Primary Network validators and waits until they are healthy.

    With `network: fuji`, it starts the local Fuji node instead and waits until
    it has synced the Fuji P-Chain.

    Returns:
        struct with
        bootstrap_peer: struct(node_id, ip_address) that later nodes sync from.
        rpc_url: base URL of the first validator (or of the Fuji node); the
            P-Chain and X-Chain paths below extend it.
        p_chain_rpc_url, x_chain_rpc_url, c_chain_rpc_url: chain API endpoints.
            On Fuji, `x_chain_rpc_url` is None (the node does not sync the
            X-Chain) and the C-Chain URLs are `fuji.c_chain_rpc_url` and
            `fuji.c_chain_ws_url`.
        c_chain_ws_url: WebSocket endpoint of the C-Chain, for subscriptions.
    """
    if args["network"] == constants.NETWORK.fuji:
        return _launch_fuji(plan, args, network)
    nodes = []
    bootstrap_peer = None
    for index in range(args["primary_network"]["validator_count"]):
        node = node_launcher.launch(
            plan,
            args,
            network,
            name=generate_name(index),
            role=constants.NODE_ROLE.primary,
            index=index,
            bootstrap_peer=bootstrap_peer,
        )
        nodes.append(node)
        # The first validator starts alone; every later node syncs from it.
        if index == 0:
            bootstrap_peer = struct(
                node_id=network.bootstrap_node_id, ip_address=node.ip_address
            )

    # A node reports healthy once it has bootstrapped the P-, X-, and C-Chain.
    for node in nodes:
        plan.wait(
            service_name=node.name,
            description="Waiting for {} to bootstrap the P-, X-, and C-Chain".format(
                node.name
            ),
            recipe=PostHttpRequestRecipe(
                port_id=constants.NODE_HTTP_PORT_ID,
                endpoint="/ext/health",
                content_type="application/json",
                body=json.encode(
                    {"jsonrpc": "2.0", "id": 1, "method": "health.health", "params": {}}
                ),
                extract={"healthy": ".result.healthy"},
            ),
            field="extract.healthy",
            assertion="==",
            target_value=True,
            timeout="5m",
        )

    urls = _chain_urls(nodes[0].rpc_url, nodes[0].ws_url)
    return struct(
        bootstrap_peer=bootstrap_peer,
        rpc_url=urls["rpc_url"],
        p_chain_rpc_url=urls["p_chain_rpc_url"],
        x_chain_rpc_url=urls["x_chain_rpc_url"],
        c_chain_rpc_url=urls["c_chain_rpc_url"],
        c_chain_ws_url=urls["c_chain_ws_url"],
    )


def _launch_fuji(plan, args, network):
    """Starts the local Fuji node and waits until it has synced the P-Chain."""
    node = node_launcher.launch(
        plan,
        args,
        network,
        name=constants.FUJI_NODE_NAME,
        role=constants.NODE_ROLE.fuji,
        index=0,
    )
    plan.wait(
        service_name=node.name,
        description="Waiting for {} to sync the Fuji P-Chain (several minutes)".format(
            node.name
        ),
        recipe=PostHttpRequestRecipe(
            port_id=constants.NODE_HTTP_PORT_ID,
            endpoint="/ext/info",
            content_type="application/json",
            body=json.encode(
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "method": "info.isBootstrapped",
                    "params": {"chain": "P"},
                }
            ),
            extract={"bootstrapped": ".result.isBootstrapped"},
        ),
        field="extract.bootstrapped",
        assertion="==",
        target_value=True,
        timeout=FUJI_SYNC_TIMEOUT,
        interval="10s",
    )
    return struct(
        bootstrap_peer=struct(
            node_id=network.bootstrap_node_id, ip_address=node.ip_address
        ),
        rpc_url=node.rpc_url,
        p_chain_rpc_url=node.rpc_url + "/ext/bc/P",
        x_chain_rpc_url=None,
        c_chain_rpc_url=args["fuji"]["c_chain_rpc_url"],
        c_chain_ws_url=args["fuji"]["c_chain_ws_url"],
    )


def _chain_urls(rpc_url, ws_url):
    """Returns the API endpoints of the P-, X-, and C-Chain on one node."""
    return {
        "rpc_url": rpc_url,
        "p_chain_rpc_url": rpc_url + "/ext/bc/P",
        "x_chain_rpc_url": rpc_url + "/ext/bc/X",
        "c_chain_rpc_url": rpc_url + "/ext/bc/C/rpc",
        "c_chain_ws_url": ws_url + "/ext/bc/C/ws",
    }


def generate_name(index):
    """Returns the service name of a Primary Network validator."""
    return "primary-{}".format(index)


def planned_nodes(args):
    """Returns the validators that `launch` will start, before any exists.

    The observability stack starts first and needs their names.

    Returns:
        A list of struct(name, role).
    """
    if args["network"] == constants.NETWORK.fuji:
        return [struct(name=constants.FUJI_NODE_NAME, role=constants.NODE_ROLE.fuji)]
    return [
        struct(name=generate_name(index), role=constants.NODE_ROLE.primary)
        for index in range(args["primary_network"]["validator_count"])
    ]
