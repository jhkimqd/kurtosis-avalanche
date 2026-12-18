"""Entry point of the package: `kurtosis run .` calls `run`."""

constants = import_module("./src/config/constants.star")
explorer_launcher = import_module("./src/explorer/launcher.star")
input_parser = import_module("./src/config/input_parser.star")
l1_launcher = import_module("./src/l1/launcher.star")
observability_launcher = import_module("./src/observability/launcher.star")
primary_network_launcher = import_module("./src/primary_network/launcher.star")
tools = import_module("./src/tools/launcher.star")


def run(plan, args={}):
    """Deploys a local Avalanche network: a Primary Network and one or more L1s.

    The Primary Network (P-, X-, and C-Chain) stands in for Avalanche Mainnet.
    Each L1 is a Subnet-EVM blockchain that the package registers on its P-Chain.
    With `network: fuji`, the L1s register on the P-Chain of Fuji, the public
    test network, instead (docs/fuji.md).

    Args:
        args: package arguments. `src/config/input_parser.star` defines every
            argument and its default; `examples/` holds ready-made files.
    Returns:
        The deployment manifest: endpoints, IDs, and contract addresses.
    """
    args = input_parser.parse(args)
    is_fuji = args["network"] == constants.NETWORK.fuji
    # Nodes before the first L1 node: the Primary Network validators, or the
    # one local Fuji node.
    primary_node_count = len(primary_network_launcher.planned_nodes(args))
    l1_node_count = l1_launcher.node_count(args["l1"])

    # 1. Start the tools service and generate the genesis and all node keys.
    #    On Fuji, only the node keys: AvalancheGo knows the genesis of Fuji.
    tools.launch(plan, args)
    network = tools.generate_network(
        plan,
        node_count=primary_node_count + args["l1"]["count"] * l1_node_count,
        primary_validator_count=0 if is_fuji else primary_node_count,
    )

    # 2. Start the observability stack. It runs before the network, so that it
    #    records the whole deployment.
    observability = observability_launcher.launch(
        plan,
        args,
        primary_network_launcher.planned_nodes(args),
        [
            l1_launcher.planned(args, l1_index)
            for l1_index in range(args["l1"]["count"])
        ],
    )

    # 3. Start the Primary Network: the validators of the P-, X-, and C-Chain.
    #    On Fuji, the local Fuji node, once it has synced the Fuji P-Chain.
    primary = primary_network_launcher.launch(plan, args, network)

    # 4. Create each L1 and attach it to the Primary Network.
    l1_manifests = []
    for l1_index in range(args["l1"]["count"]):
        l1 = l1_launcher.launch(
            plan,
            args,
            network,
            primary,
            l1_index,
            first_node_index=primary_node_count + l1_index * l1_node_count,
        )
        l1_manifests.append(l1.manifest)

    # 5. Start a block explorer for the C-Chain and each L1. It indexes each
    #    chain from block 0, so it shows the whole deployment.
    explorers = []
    if args["explorer"]:
        explorers = explorer_launcher.launch(plan, args, primary, l1_manifests)

    # 6. Publish the result: the manifest, a description of the devnet in the
    #    tools service, and a snapshot of the tools state.
    primary_manifest = {
        "network": args["network"],
        "network_id": constants.FUJI_NETWORK_ID if is_fuji else constants.NETWORK_ID,
        "rpc_url": primary.rpc_url,
        "p_chain_rpc_url": primary.p_chain_rpc_url,
        "x_chain_rpc_url": primary.x_chain_rpc_url,
        "c_chain_rpc_url": primary.c_chain_rpc_url,
        "c_chain_ws_url": primary.c_chain_ws_url,
        "c_chain_id": constants.FUJI_C_CHAIN_ID if is_fuji else constants.C_CHAIN_ID,
    }
    if is_fuji:
        # Public explorers of Fuji. The P-Chain explorer shows each L1 under
        # its subnet ID; the C-Chain explorer shows the bridge contracts.
        primary_manifest["explorers"] = constants.FUJI_EXPLORERS
    manifest = {
        "primary_network": primary_manifest,
        "l1s": l1_manifests,
        # URL of each observability service that runs.
        "observability": {
            key: url
            for key, url in [
                ("prometheus_url", observability.prometheus_url),
                ("loki_url", observability.loki_url),
                ("alloy_url", observability.alloy_url),
                ("grafana_url", observability.grafana_url),
            ]
            if url
        },
        # One explorer per EVM chain. Its address on this machine is the
        # published port of its service: helpers/endpoints.sh prints it.
        "explorers": explorers,
        # The arguments, without the funded Fuji key.
        "args": input_parser.redacted(args),
    }
    plan.render_templates(
        name="deployment-manifest",
        config={
            "deployment.json": struct(
                template="{{.content}}", data={"content": json.encode(manifest)}
            )
        },
    )
    tools.describe(plan, manifest)
    plan.store_service_files(
        name="deployment-state", service_name=tools.SERVICE_NAME, src=tools.STATE_PATH
    )
    return manifest
