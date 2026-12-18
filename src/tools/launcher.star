"""The tools service: existing command-line tools for the work Starlark cannot do.

The image (tools/Dockerfile) holds AvalancheGo, platform-cli, cast, curl, and
jq. The package runs the shell scripts of static_files/scripts in this service
to generate node identities, sign P-Chain and EVM transactions, and verify the
result. The scripts record each step under /state, so the directory holds the
complete history of a deployment. At the end, a script describes each network
of the devnet in /opt/networks.
"""

constants = import_module("../config/constants.star")

SERVICE_NAME = "tools"

# Persistent state: one journal per transaction, plus all generated files.
STATE_PATH = "/state"
# Genesis, upgrade schedule, and node keys (written by `network.sh prepare`).
NETWORK_PATH = STATE_PATH + "/network"
# Description of the devnet for its users, one directory per network: IDs, RPC
# URLs, validators, genesis, and development accounts.
DESCRIPTION_PATH = "/opt/networks"
# The files of ./static_files. The tools read the base L1 genesis, the upgrade
# schedule, the contract artifacts, and the scripts; the observability files
# are for other services.
STATIC_FILES_PATH = "/fixtures"
# The setup scripts (static_files/scripts). A user can change a script there
# and run it again without a rebuild.
SCRIPTS_PATH = STATIC_FILES_PATH + "/scripts"
# Directory of the funded Fuji key, in a Fuji deployment only. lib.sh reads
# the file `key` in it (FUJI_KEY_FILE).
FUJI_KEY_PATH = "/secrets/fuji"
# How long a setup script waits for a transaction, a node, or a relayed
# message, in seconds. On Fuji, every L1 node first syncs the Fuji P-Chain.
FUJI_WAIT_SECONDS = "2700"


def launch(plan, args):
    """Starts the tools service. It idles until the package runs a command.

    With `network: fuji`, it also mounts the funded Fuji key as a file and
    checks the key and its balances before any node starts.
    """
    static_files = plan.upload_files(name="static-files", src="../../static_files")
    image = args["images"]["tools"]
    if image == "":
        image = ImageBuildSpec(
            image_name="avalanche-tools:local", build_context_dir="../../tools"
        )
    files = {
        STATIC_FILES_PATH: static_files,
        STATE_PATH: Directory(persistent_key="tools-state"),
    }
    # The scripts sign only where TOOLS_INSTANCE is set. It guards against an
    # accidental run of a script outside the tools service.
    env_vars = {"TOOLS_INSTANCE": "devnet"}
    is_fuji = args["network"] == constants.NETWORK.fuji
    if is_fuji:
        fuji = args["fuji"]
        plan.print(
            "Fuji C-Chain endpoints: RPC {}, WebSocket {}".format(
                _endpoint_origin(fuji["c_chain_rpc_url"]),
                _endpoint_origin(fuji["c_chain_ws_url"]),
            )
        )
        # The key reaches the service as a file, not as an argument of a
        # command: Kurtosis prints the commands that it runs. It also leaves
        # the environment of the service clean. Kurtosis shows the content of
        # a template only with `--verbosity detailed`.
        files[FUJI_KEY_PATH] = plan.render_templates(
            name="fuji-key",
            config={
                "key": struct(
                    template="{{.content}}",
                    data={"content": args["fuji"]["private_key"]},
                )
            },
            description="Storing the funded Fuji key for the tools service",
        )
        env_vars.update(
            {
                "AVALANCHE_NETWORK_ID": str(constants.FUJI_NETWORK_ID),
                "FUJI_KEY_FILE": FUJI_KEY_PATH + "/key",
                "C_CHAIN_RPC_URL": fuji["c_chain_rpc_url"],
                "C_CHAIN_WS_URL": fuji["c_chain_ws_url"],
                "WAIT_SECONDS": FUJI_WAIT_SECONDS,
                # The node that follows Fuji. Its node ID, generated for this
                # deployment, is part of the deployment identity (lib.sh).
                "FUJI_NODE_URI": "http://%s:%d"
                % (constants.FUJI_NODE_NAME, constants.NODE_HTTP_PORT_NUMBER),
            }
        )
    plan.add_service(
        name=SERVICE_NAME,
        config=ServiceConfig(
            image=image,
            files=files,
            env_vars=env_vars,
            entrypoint=["sleep"],
            cmd=["infinity"],
        ),
    )
    if is_fuji:
        l1_args = args["l1"]
        run_script(
            plan,
            "Checking the funded Fuji key and its balances",
            "fuji.sh",
            [
                "preflight",
                str(l1_args["count"] * l1_args["validator_count"]),
                str(args["fuji"]["validator_balance"]),
                str(l1_args["count"]),
                json.encode(args["bridge"]),
            ],
        )


def run(plan, description, command):
    """Runs a command in the tools service and fails the deployment on error."""
    return plan.exec(
        service_name=SERVICE_NAME,
        description=description,
        recipe=ExecRecipe(command=command),
    )


def run_script(plan, description, script, args):
    """Runs a script of static_files/scripts in the tools service.

    Args:
        script: file name in static_files/scripts, for example "l1.sh".
        args: the arguments of the script, a list of strings.
    """
    return run(plan, description, ["bash", SCRIPTS_PATH + "/" + script] + args)


def read_json(plan, path, fields):
    """Reads fields of a JSON file in the tools service.

    Args:
        path: file inside the tools service.
        fields: mapping of result name to jq path, for example {"id": ".subnet_id"}.
    Returns:
        A dict of result name to runtime value.
    """
    result = plan.exec(
        service_name=SERVICE_NAME,
        description="Reading {}".format(path),
        recipe=ExecRecipe(
            command=["cat", path],
            extract={name: "fromjson | " + query for name, query in fields.items()},
        ),
    )
    return {name: result["extract." + name] for name in fields}


def generate_network(plan, node_count, primary_validator_count):
    """Generates the genesis, the upgrade schedule, and the keys of every node.

    Args:
        node_count: total number of nodes the deployment will ever start.
        primary_validator_count: the first nodes become Primary Network
            validators. 0 generates the node keys only, for a Fuji deployment:
            AvalancheGo knows the genesis of Fuji.
    Returns:
        struct(artifact, bootstrap_node_id): the files to mount at `/network`
        and the node ID of node 0, which every other node syncs from.
    """
    if primary_validator_count == 0:
        run_script(
            plan,
            "Generating {} node identities".format(node_count),
            "network.sh",
            ["identities", NETWORK_PATH, str(node_count)],
        )
    else:
        run_script(
            plan,
            "Generating the Primary Network genesis and {} node identities".format(
                node_count
            ),
            "network.sh",
            ["prepare", NETWORK_PATH, str(node_count), str(primary_validator_count)],
        )
    artifact = plan.store_service_files(
        name="network", service_name=SERVICE_NAME, src=NETWORK_PATH
    )
    node = read_json(plan, NETWORK_PATH + "/network.json", {"id": ".nodes[0].node_id"})
    return struct(artifact=artifact, bootstrap_node_id=node["id"])


def describe(plan, manifest):
    """Describes each network of the devnet in `DESCRIPTION_PATH`.

    A shell script writes one directory per network: `primary-network` and
    one per L1. A user can edit the script under /fixtures and run it again.

    Args:
        manifest: the deployment manifest (main.star).
    Returns:
        The files artifact `network-description` with the same files.
    """
    run_script(
        plan,
        "Describing each network of the devnet in {}".format(DESCRIPTION_PATH),
        "describe-networks.sh",
        [DESCRIPTION_PATH, json.encode(manifest)],
    )
    return plan.store_service_files(
        name="network-description", service_name=SERVICE_NAME, src=DESCRIPTION_PATH
    )


def _endpoint_origin(url):
    """Returns the scheme and host of an endpoint URL, for the run output.

    The path or query of a provider URL can hold an API key, so it is left out.
    """
    scheme, _, rest = url.partition("://")
    host = rest.split("/")[0].split("?")[0].split("@")[-1]
    return "{}://{}/...".format(scheme, host)
