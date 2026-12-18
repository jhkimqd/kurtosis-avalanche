"""Fixed values shared by every module: networks, enums, images, ports, and limits."""

# ── Networks ─────────────────────────────────────────────────────────────────

# Avalanche network ID of the local Primary Network. With `network: local`, the
# setup scripts sign only for a node that reports this ID.
NETWORK_ID = 88888

# EVM chain ID of the local C-Chain. The generated genesis reuses the network ID.
C_CHAIN_ID = 88888

# Fuji is the public Avalanche test network. With `network: fuji`, the L1s
# register on the Fuji P-Chain instead of a local one (ADR 0022). The setup
# scripts then sign only for a node that reports this ID, never for Mainnet.
FUJI_NETWORK_ID = 5

# EVM chain ID of the Fuji C-Chain.
FUJI_C_CHAIN_ID = 43113

# Public explorers of Fuji. Append a transaction ID, a subnet ID, or an EVM
# address to the matching URL.
FUJI_EXPLORERS = {
    "p_chain_tx": "https://subnets-test.avax.network/p-chain/tx/",
    "subnet": "https://subnets-test.avax.network/subnets/",
    "c_chain_tx": "https://testnet.snowtrace.io/tx/",
    "c_chain_address": "https://testnet.snowtrace.io/address/",
}

# ── Enums ────────────────────────────────────────────────────────────────────

# Which Primary Network the L1s attach to.
NETWORK = struct(
    local="local",  # A Primary Network that the package starts in the enclave.
    fuji="fuji",  # The public Fuji test network.
)

# How an L1 decides who may validate it.
VALIDATOR_MANAGEMENT = struct(
    poa="poa",  # Proof of Authority: the contract owner adds and removes validators.
    native_pos="native-pos",  # Proof of Stake: validators lock the L1's native token.
    erc20_pos="erc20-pos",  # Proof of Stake: validators lock the STAKE ERC-20 token.
)

NODE_ROLE = struct(
    primary="primary",  # Primary Network validator: runs the P-, X-, and C-Chain.
    validator="validator",  # L1 validator: runs the L1 chain and follows the P-Chain.
    bootstrap="bootstrap",  # Temporary L1 validator that exists only during PoS setup.
    rpc="rpc",  # L1 node that serves the RPC API and does not validate.
    # Local node of the Fuji network (`network: fuji`). It follows the Fuji
    # P-Chain, serves its API to the enclave, and connects the L1 nodes to Fuji.
    fuji="fuji",
)

# ── Images ───────────────────────────────────────────────────────────────────

# Every image is pinned by digest. Override one with the `images` argument.
IMAGES = {
    # AvalancheGo v1.15.4. Runs the Primary Network validators.
    "avalanchego": "avaplatform/avalanchego@sha256:074601e111d19237e3f58207576b70058e8aebfa394dc7fde2a1348c461ecf12",
    # AvalancheGo v1.15.4 with the Subnet-EVM plugin. Runs every L1 node.
    "subnet_evm": "avaplatform/subnet-evm@sha256:8b00b31703bbad9ddf03459f75a1eebc609902f9a2fe3e80ed436b1bbaf6abe1",
    # Signature aggregator v0.6.1. Collects validator signatures for ICM messages.
    "signature_aggregator": "avaplatform/signature-aggregator@sha256:04896d3ca37a33c5ff333bca1d839c8ab471ae1a41ed19ff0bb7c78938196992",
    # ICM relayer v1.8.4. Delivers bridge messages between the C-Chain and an L1.
    "icm_relayer": "avaplatform/icm-relayer@sha256:08a079301a7863a562389e84f6a5abd58444abe3ceb7241f4c49a24b3b066074",
    # Alloy v1.23.0. Collects the metrics and logs and sends them to the stores.
    "alloy": "grafana/alloy@sha256:b209f37fad4426ba7ce4bc9911a5b4db3d369502543558845c7d3699fd48fb74",
    # Grafana v13.4.0. Shows the metrics and logs on dashboards.
    "grafana": "grafana/grafana@sha256:0dcf4655bb133fe9f477dadc16c89b28d3da234b4598221ea693c391ac0d68b2",
    # Loki v3.7.11. Stores the logs.
    "loki": "grafana/loki@sha256:4c86f2ad5003304c8da84d29da2279b04eb999d716f8089c88e4fa4a44b0781e",
    # Prometheus v3.17.0. Stores the metrics.
    "prometheus": "prom/prometheus@sha256:a6f2ddb4d32d78318cb4b13444db5bc15121785be19b74599ae1067a9a20761c",
    # Blockscout 9.0.2, the newest GPL-3.0 release with a public image (see
    # ADR 0014). Indexes an EVM chain and serves the explorer API.
    "blockscout": "ghcr.io/blockscout/blockscout@sha256:7659f168e4e2f6b73dd559ae5278fe96ba67bc2905ea01b57a814c68adf5a9dc",
    # Blockscout frontend v2.3.5, the newest GPL-3.0 release with a public
    # image. The explorer web app.
    "blockscout_frontend": "ghcr.io/blockscout/frontend@sha256:4b69f44148414b55c6b8550bc3270c63c9f99e923d54ef0b307e762af6bac90a",
    # PostgreSQL 17.12 (Alpine). Stores the index of every explorer.
    "postgres": "postgres@sha256:526f86d93c6ea08fd3f1fe5605650cacc781b2c6013169a0ad8f42c7d3d84f32",
    # nginx 1.30.8 (Alpine). Serves the web app and the API of one explorer
    # on one address.
    "nginx": "nginx@sha256:8eb04fe3b385090e9aa02961f77398ad09b6bf33ab07f6669a5bb7acce22c0d3",
    # Tools service: AvalancheGo, platform-cli, cast, curl, and jq. Empty
    # builds the image from ./tools.
    "tools": "",
}

# ── Ports ────────────────────────────────────────────────────────────────────

NODE_HTTP_PORT_ID = "rpc"
NODE_HTTP_PORT_NUMBER = 9650
NODE_STAKING_PORT_ID = "staking"
NODE_STAKING_PORT_NUMBER = 9651

SIGNATURE_AGGREGATOR_API_PORT_NUMBER = 8080
SIGNATURE_AGGREGATOR_METRICS_PORT_NUMBER = 8081

# Fixed by the relayer configuration that `bridge.sh deploy` writes
# (static_files/scripts/bridge.sh).
ICM_RELAYER_API_PORT_NUMBER = 9091
ICM_RELAYER_METRICS_PORT_NUMBER = 9092

ALLOY_PORT_NUMBER = 12345
GRAFANA_PORT_NUMBER = 3000
LOKI_PORT_NUMBER = 3100
PROMETHEUS_PORT_NUMBER = 9090

EXPLORER_DB_PORT_NUMBER = 5432
EXPLORER_API_PORT_NUMBER = 4000
EXPLORER_WEB_PORT_NUMBER = 3000
EXPLORER_PROXY_PORT_NUMBER = 80

# ── Metrics and logs ─────────────────────────────────────────────────────────

# Value of the `job` label on the metrics of each kind of service. The logs of
# a node carry the same `job` as its metrics.
METRICS_JOB = struct(
    node="avalanche",
    icm_relayer="icm-relayer",
    signature_aggregator="signature-aggregator",
)

# Key of the persistent directory that holds the log files of every node.
# Kurtosis gives every service that names this key the same volume: each node
# writes to it, and Alloy reads from it.
NODE_LOGS_VOLUME_KEY = "node-logs"

# ── Resource limits ──────────────────────────────────────────────────────────

# Upper bounds, not reservations: CPU in millicores, memory in megabytes.
NODE_MAX_CPU = 1000
NODE_MAX_MEMORY = 1536
# A node of a Fuji deployment syncs the whole Fuji P-Chain on its first start.
# A sync of 310,000 blocks took two cores for about 8 minutes (December 2026).
# The node then held 1.2 GB of live heap, but 2.9 GB of memory: Go collects
# garbage only when the heap has doubled. A soft limit for the Go runtime
# (GOMEMLIMIT) makes it collect earlier, so that several nodes fit on one
# machine; the hard limit stays above it.
FUJI_NODE_MAX_CPU = 2000
FUJI_NODE_MAX_MEMORY = 4096
FUJI_NODE_GO_MEMORY_LIMIT = "2560MiB"

# The service name of the node that follows Fuji in a `network: fuji`
# deployment.
FUJI_NODE_NAME = "fuji"
BOOTSTRAP_NODE_MAX_CPU = 500
BOOTSTRAP_NODE_MAX_MEMORY = 512
# Alloy and Prometheus hold every metric series of every node, so their limit
# grows with the network: a base amount plus an amount for each node.
ALLOY_BASE_MEMORY = 384
ALLOY_NODE_MEMORY = 48
PROMETHEUS_BASE_MEMORY = 384
PROMETHEUS_NODE_MEMORY = 32
LOKI_MAX_MEMORY = 512
GRAFANA_MAX_MEMORY = 768
# One explorer per EVM chain: an indexer with its API, a web app, and a proxy
# in front of both. The database holds every explorer, so its limit grows with
# the number of chains.
# Measured after the PoS example with a C-Chain and one L1 explorer: each API
# used 370 MB, each web app 180 MB, and the database 250 MB.
EXPLORER_API_MAX_MEMORY = 1024
EXPLORER_WEB_MAX_MEMORY = 512
EXPLORER_PROXY_MAX_MEMORY = 64
EXPLORER_DB_BASE_MEMORY = 384
EXPLORER_DB_CHAIN_MEMORY = 128

# ── L1 setup ─────────────────────────────────────────────────────────────────

# Address of the ValidatorManager contract on every L1. The P-Chain needs it
# before the contract exists, so it is predicted: the EWOQ account deploys a
# library with its first L1 transaction and the manager with its second.
VALIDATOR_MANAGER_ADDRESS = "0x17aB05351fC94a1a67Bf3f56DdbB941aE6c63E25"

# P-Chain weight of each PoA validator.
POA_VALIDATOR_WEIGHT = 1000000

# P-Chain weight of each PoS validator. It follows from the staking settings in
# static_files/scripts/staking.sh: a stake of 1 token divided by a
# weight-to-value factor of 5e12.
POS_VALIDATOR_WEIGHT = 200000

# P-Chain balance of each L1 validator of a local network, in AVAX. The P-Chain
# takes its continuous validator fee from it.
LOCAL_VALIDATOR_BALANCE = "100"

# Transfers sent on each L1 as a final smoke test.
SMOKE_TRANSACTION_COUNT = 5
