"""Optional ICM token bridge between the C-Chain and one L1.

With `network: fuji`, the C-Chain side lives on the Fuji C-Chain.

The C-Chain side (ERC20TokenHome) locks CASH, an ERC-20 token the package
deploys. The L1 side (NativeTokenRemote) mints the same amount as the L1's
native token. An ICM relayer carries the messages between the two chains.
"""

constants = import_module("../config/constants.star")
tools = import_module("../tools/launcher.star")


def launch(plan, args, l1_name, state_path, primary_rpc_url, l1_rpc_url, peers=[]):
    """Deploys the bridge contracts, starts the relayer, and funds the bridge.

    Args:
        peers: nodes that the relayer connects to directly, each {"id": node
            ID, "ip": "<IP address>:<port>"}. On Fuji, the L1 validators.
    Returns:
        A dict of contract addresses: `token` and `home` on the C-Chain,
        `remote` on the L1, and `messenger` on both.
    """
    chains = [primary_rpc_url, l1_rpc_url, state_path]

    tools.run_script(
        plan,
        "Deploying the ICM messenger and bridge contracts for {}".format(l1_name),
        "bridge.sh",
        ["deploy"] + chains + [json.encode(peers)],
    )
    addresses = tools.read_json(
        plan,
        state_path + "/bridge/contracts.json",
        {
            "token": ".Token",
            "home": ".Home",
            "remote": ".Remote",
            "messenger": ".Messenger",
        },
    )

    # `bridge.sh deploy` also wrote the relayer configuration.
    relayer_config = plan.store_service_files(
        name=l1_name + "-relayer-config",
        service_name=tools.SERVICE_NAME,
        src=state_path + "/bridge/relayer",
    )
    plan.add_service(
        name=generate_name(l1_name),
        config=ServiceConfig(
            image=args["images"]["icm_relayer"],
            ports={
                "api": PortSpec(
                    number=constants.ICM_RELAYER_API_PORT_NUMBER,
                    application_protocol="http",
                    wait="2m",
                ),
                "metrics": PortSpec(
                    number=constants.ICM_RELAYER_METRICS_PORT_NUMBER,
                    application_protocol="http",
                ),
            },
            files={
                "/config": relayer_config,
                # Remembers the last relayed block of each chain across restarts.
                "/data": Directory(persistent_key=l1_name + "-relayer-data"),
            },
            entrypoint=["/usr/bin/icm-relayer"],
            cmd=["--config-file=/config/config.json"],
            # The persistent directory is owned by root.
            user=User(uid=0, gid=0),
        ),
    )

    # The L1 side registers with the C-Chain side through the relayer. The
    # C-Chain side then receives collateral for the L1's genesis token supply.
    tools.run_script(
        plan,
        "Registering the {} bridge and adding collateral".format(l1_name),
        "bridge.sh",
        ["activate"] + chains,
    )
    return addresses


def generate_name(l1_name):
    """Returns the service name of the ICM relayer of an L1."""
    return l1_name + "-relayer"


def metrics_address(l1_name):
    """Returns the host and port that serve the relayer's metrics."""
    return "{}:{}".format(
        generate_name(l1_name), constants.ICM_RELAYER_METRICS_PORT_NUMBER
    )


def verify(plan, l1_name, state_path, primary_rpc_url, l1_rpc_url):
    """Bridges tokens from the C-Chain and spends them as gas on the L1."""
    tools.run_script(
        plan,
        "Bridging tokens from the C-Chain to {}".format(l1_name),
        "bridge.sh",
        ["smoke", primary_rpc_url, l1_rpc_url, state_path],
    )
