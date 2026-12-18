#!/usr/bin/env bash
# Describe the devnet for its users, one directory per network:
#
#   bash describe-networks.sh <output-dir> [deployment-manifest-json]
#
# The package runs this script in the tools service at the end of a
# deployment, with the output directory /opt/networks and the deployment
# manifest (main.star). Run it again without the manifest to refresh the files
# from the network; it then reads <output-dir>/deployment.json:
#
#   kurtosis service exec <enclave> tools 'bash /fixtures/scripts/describe-networks.sh /opt/networks'
#
# It writes:
#
#   <output-dir>/deployment.json   the deployment manifest
#   <output-dir>/primary-network/  the P-, X-, and C-Chain
#   <output-dir>/<l1>/             one directory per L1, such as l1-0
#
# Each network directory holds network.json (IDs and RPC URLs),
# validators.json (platform.getCurrentValidators), genesis.json, and
# accounts.json (the development keys that the package uses on that network).
# primary-network/ adds blockchains.json (platform.getBlockchains); an L1
# directory adds subnet.json (platform.getSubnet).
#
# For a Fuji deployment (`network: fuji`), primary-network/ describes Fuji:
# no genesis.json, and its accounts.json lists addresses only. The funded
# Fuji key, and the keys derived from it, are never written here.
#
# It needs bash, curl, and jq. STATE_DIR (default /state) is the state of the
# setup scripts: the genesis files and the bridge relayer configuration.
set -euo pipefail

out=${1:?Usage: $0 <output-dir> [deployment-manifest-json]}
out=${out%/}
state=${STATE_DIR:-/state}
# The script replaces the output directory. It refuses one that holds files it
# did not write.
if [[ -z $out || ( -d $out && -n $(ls -A "$out") && ! -f $out/deployment.json ) ]]; then
    echo "Refusing to replace $out: it is not a description of this script" >&2
    exit 1
fi

# ── Constants ────────────────────────────────────────────────────────────────

# The P-Chain is not in platform.getBlockchains. Its blockchain ID, the ID of
# the Primary Network, and the ID of its VM are all the empty ID.
EMPTY_ID=11111111111111111111111111111111LpoYY

# The public EWOQ key funds the genesis of every chain (network.sh). The
# P-Chain and X-Chain addresses use the prefix "custom" of network 88888.
EWOQ_KEY=0x56289e99c94b6912bfc12adc093c9b51124f0dc54ac7a766b2bc5ccf558d8027
EWOQ_CB58_KEY=PrivateKey-ewoqjP7PxY4yr3iLTpLisriqt94hdyDFNgchSxGGztUrTXtNN
EWOQ_ADDRESS=0x8db97C7cEcE249c2b98bDC0226Cc4C2A57BF52FC
EWOQ_P_ADDRESS=P-custom18jma8ppw3nhx5r4ap8clazz0dps7rv5u9xde7p
EWOQ_X_ADDRESS=X-custom18jma8ppw3nhx5r4ap8clazz0dps7rv5u9xde7p

# Development keys of the bridge: the private key is the number itself
# (dev_key in lib.sh, used in bridge.sh).
BRIDGE_RECIPIENT_KEY=0x0000000000000000000000000000000000000000000000000000000000000008
BRIDGE_RECIPIENT_ADDRESS=0xF1F6619B38A98d6De0800F1DefC0a6399eB6d30C
MESSENGER_DEPLOYER_KEY=0x0000000000000000000000000000000000000000000000000000000000000009
MESSENGER_DEPLOYER_ADDRESS=0xF7Edc8FA1eCc32967F827C9043FcAe6ba73afA5c
TOKEN_REMOTE_DEPLOYER_KEY=0x000000000000000000000000000000000000000000000000000000000000000a
TOKEN_REMOTE_DEPLOYER_ADDRESS=0x4CCeBa2d7D2B4fdcE4304d3e09a1fea9fbEb1528

# ── Helpers ──────────────────────────────────────────────────────────────────

# rpc <url> <method> <params-json>: one JSON-RPC call; prints the result.
rpc() {
    local response
    response=$(curl -sS -m 30 -X POST -H 'content-type: application/json' \
        --data "$(jq -cn --arg method "$2" --argjson params "$3" \
            '{jsonrpc: "2.0", id: 1, method: $method, params: $params}')" "$1") ||
        { echo "$2: no answer from $1" >&2; return 1; }
    jq -e '.result' <<<"$response" 2>/dev/null ||
        { echo "$2: $(jq -c '.error // .' <<<"$response" 2>/dev/null || echo "$response")" >&2; return 1; }
}

# account <name> <role> <private-key> <evm-address>: one entry of accounts.json.
# An empty private key leaves it out.
account() {
    jq -n --arg name "$1" --arg role "$2" --arg key "$3" --arg address "$4" \
        '{name: $name, role: $role} + (if $key == "" then {} else {private_key: $key} end) + {evm_address: $address}'
}

ewoq() {
    account ewoq "$1" "$EWOQ_KEY" "$EWOQ_ADDRESS" | jq \
        --arg cb58 "$EWOQ_CB58_KEY" --arg p "$EWOQ_P_ADDRESS" --arg x "$EWOQ_X_ADDRESS" \
        '. + {p_chain_private_key: $cb58, p_chain_address: $p, x_chain_address: $x}'
}

# relayer <l1-name>: the account of the bridge relayer of one L1, from the
# relayer configuration that bridge.sh wrote. The relayer pays its gas from
# this key and names the same account as its reward address.
relayer() {
    local config=$state/$1/bridge/relayer/config.json key
    key=0x$(jq -r '."destination-blockchains"[0]."account-private-key"' "$config")
    # On Fuji the relayer key derives from the funded key.
    [[ $fuji == false ]] || key=""
    account "relayer-$1" "Pays the gas of the ICM relayer $1-relayer, which delivers the bridge messages between the C-Chain and $1. Funded on both chains." \
        "$key" "$(jq -r '[."source-blockchains"[0]."message-contracts"[].settings."reward-address"][0]' "$config")"
}

# ── Inputs ───────────────────────────────────────────────────────────────────

work=$(mktemp -d "$out.XXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ $# -ge 2 ]]; then
    jq . <<<"$2" >"$work/deployment.json"
elif [[ -f $out/deployment.json ]]; then
    cp "$out/deployment.json" "$work/deployment.json"
else
    echo "No deployment manifest: pass it, or keep $out/deployment.json" >&2
    exit 1
fi
manifest=$work/deployment.json
fuji=$(jq -r '.primary_network.network == "fuji"' "$manifest")
primary=$(jq -r .primary_network.rpc_url "$manifest")
network_id=$(rpc "$primary/ext/info" info.getNetworkID '{}' | jq -r .networkID)
if [[ $network_id != "$(jq -r .primary_network.network_id "$manifest")" ]]; then
    echo "$primary serves network $network_id, not the network of the manifest" >&2
    exit 1
fi
blockchains=$(rpc "$primary/ext/bc/P" platform.getBlockchains '{}')
bridged=$(jq -r '[.l1s[] | select(.bridge != null) | .name] | join(", ")' "$manifest")

# ── Primary Network ──────────────────────────────────────────────────────────

dir=$work/primary-network
mkdir -p "$dir"
jq . <<<"$blockchains" >"$dir/blockchains.json"
rpc "$primary/ext/bc/P" platform.getCurrentValidators '{}' >"$dir/validators.json"
# AvalancheGo knows the genesis of Fuji; the package generates only its own.
[[ $fuji == true ]] || cp "$state/network/genesis.json" "$dir/genesis.json"
# Fuji lists thousands of blockchains: too many for a command argument.
jq --slurpfile blockchains "$dir/blockchains.json" --arg empty "$EMPTY_ID" '
    .primary_network as $p
    | def chain($name): $blockchains[0].blockchains[] | select(.subnetID == $empty and .name == $name);
    {
        name: "primary-network",
        network_id: $p.network_id,
        subnet_id: $empty,
        chains: [
            {name: "P-Chain", blockchain_id: $empty, vm_id: $empty,
             rpc_url: $p.p_chain_rpc_url},
            (chain("X-Chain") | {name, blockchain_id: .id, vm_id: .vmID,
             rpc_url: $p.x_chain_rpc_url}),
            (chain("C-Chain") | {name, blockchain_id: .id, vm_id: .vmID, evm_chain_id: $p.c_chain_id,
             rpc_url: $p.c_chain_rpc_url, ws_url: $p.c_chain_ws_url})
        ]
    }' "$manifest" >"$dir/network.json"

role="Funded at genesis on the P-, X-, and C-Chain. Signs every setup transaction on the P-Chain and the C-Chain."
[[ -z $bridged ]] || role+=" Holds the CASH test token, and is the TeleporterManager of its ERC20TokenHome on the C-Chain."
{
    if [[ $fuji == true ]]; then
        # The funded key and the messenger deployer are secret on Fuji.
        if [[ -n $bridged ]]; then
            for name in $(jq -r '.l1s[] | select(.bridge != null) | .name' "$manifest"); do relayer "$name"; done
        fi
    else
        ewoq "$role"
    fi
    if [[ $fuji == false && -n $bridged ]]; then
        account messenger-deployer "Deploys TeleporterMessenger on the C-Chain and on each L1 with a bridge ($bridged), so that it has the same address everywhere." \
            "$MESSENGER_DEPLOYER_KEY" "$MESSENGER_DEPLOYER_ADDRESS"
        for name in $(jq -r '.l1s[] | select(.bridge != null) | .name' "$manifest"); do relayer "$name"; done
    fi
} | jq -s . >"$dir/accounts.json"

# ── Each L1 ──────────────────────────────────────────────────────────────────

for ((i = 0; i < $(jq '.l1s | length' "$manifest"); i++)); do
    l1=$(jq ".l1s[$i]" "$manifest")
    name=$(jq -r .name <<<"$l1")
    subnet_id=$(jq -r .subnet_id <<<"$l1")
    blockchain_id=$(jq -r .blockchain_id <<<"$l1")
    mode=$(jq -r .validator_management <<<"$l1")
    has_bridge=$(jq -r '.bridge != null' <<<"$l1")
    dir=$work/$name
    mkdir -p "$dir"

    chain=$(jq --arg id "$blockchain_id" '.blockchains[] | select(.id == $id)' <<<"$blockchains")
    if [[ -z $chain ]]; then
        echo "The P-Chain does not list blockchain $blockchain_id of $name" >&2
        exit 1
    fi
    rpc "$primary/ext/bc/P" platform.getSubnet "$(jq -cn --arg id "$subnet_id" '{subnetID: $id}')" >"$dir/subnet.json"
    rpc "$primary/ext/bc/P" platform.getCurrentValidators "$(jq -cn --arg id "$subnet_id" '{subnetID: $id}')" >"$dir/validators.json"
    cp "$state/$name/genesis.json" "$dir/genesis.json"
    jq --argjson chain "$chain" '
        {name, chain_name: $chain.name, subnet_id, blockchain_id, vm_id: $chain.vmID, evm_chain_id,
         rpc_url: .rpc_urls[0], ws_url: .ws_urls[0],
         rpc_urls, ws_urls, validator_management, validator_manager_address}
        + (if .staking_manager_address then {staking_manager_address} else {} end)
        + (if .bridge then {bridge} else {} end)' <<<"$l1" >"$dir/network.json"

    role="Funded in the L1 genesis. Signs every setup transaction on $name."
    if [[ $mode == poa ]]; then
        role+=" Owns the ValidatorManager, so it adds and removes validators (Proof of Authority)."
    else
        role+=" Owns every validator of the L1 and receives its rewards. The staking manager owns the ValidatorManager ($mode)."
    fi
    [[ $has_bridge == false ]] || role+=" Is the TeleporterManager of NativeTokenRemote."
    {
        ewoq "$role"
        if [[ $has_bridge == true ]]; then
            account bridge-recipient "Receives the tokens of the bridge smoke test on $name, and spends one wei of them." \
                "$BRIDGE_RECIPIENT_KEY" "$BRIDGE_RECIPIENT_ADDRESS"
            # On Fuji, a key derived from the funded key deploys it.
            [[ $fuji == true ]] || account messenger-deployer "Deploys TeleporterMessenger, at the same address as on the C-Chain." \
                "$MESSENGER_DEPLOYER_KEY" "$MESSENGER_DEPLOYER_ADDRESS"
            account token-remote-deployer "Deploys NativeTokenRemote, at the address that the L1 genesis allows to mint the native token." \
                "$TOKEN_REMOTE_DEPLOYER_KEY" "$TOKEN_REMOTE_DEPLOYER_ADDRESS"
            relayer "$name"
        fi
    } | jq -s . >"$dir/accounts.json"
done

# Replace the old description in one step, so that a reader never sees half of it.
count=$(jq '.l1s | length + 1' "$manifest")
chmod -R a+rX "$work"
rm -rf "$out"
mv "$work" "$out"
trap - EXIT
echo "Described $count networks in $out"
