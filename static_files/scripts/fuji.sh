#!/usr/bin/env bash
# Steps of a Fuji deployment (`network: fuji`, ADR 0022, docs/fuji.md).
#
#   fuji.sh preflight VALIDATORS BALANCE L1_COUNT BRIDGE
#       check the funded key and its balances before any node starts
#   fuji.sh reclaim URI
#       disable every L1 validator of this deployment on the Fuji P-Chain, so
#       that the funded key gets back what is left of their balances
#
# VALIDATORS is the number of L1 validators of the deployment, BALANCE the
# P-Chain balance of each in AVAX, BRIDGE true or false, and URI the URL of the
# local Fuji node. The funded key is the file FUJI_KEY_FILE (lib.sh); no
# command line and no output holds it.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# P-Chain fees of one L1 (create subnet, create chain, convert), in AVAX, with
# a wide margin: each costs less than 0.001 AVAX at the Fuji gas price of
# December 2026.
P_CHAIN_FEES_PER_L1=0.01
# AVAX on the Fuji C-Chain that the bridge needs: gas for the contracts, and
# the accounts that bridge.sh funds (FUJI_GAS_FUNDING per relayer and one for
# the messenger deployer).
C_CHAIN_BASE=0.05
C_CHAIN_PER_L1=0.02

# avax_of NANO prints an amount in nAVAX as AVAX.
avax_of() { awk -v n="$1" 'BEGIN { printf "%.9f", n / 1e9 }'; }

# nano_of AVAX prints an amount in AVAX as nAVAX.
nano_of() { awk -v a="$1" 'BEGIN { printf "%.0f", a * 1e9 }'; }

# p_balance prints the unlocked P-Chain balance of the funded key, in nAVAX.
# platform-cli asks the public Fuji API: the local node may not be synced yet.
p_balance() {
    local output key
    key=$(funded_key)
    output=$(AVALANCHE_PRIVATE_KEY=$key platform-cli wallet balance --network fuji 2>&1) ||
        die "platform-cli wallet balance failed: $output"
    [[ $output =~ Balance:\ ([0-9.]+)\ AVAX ]] || die "no balance in the output of platform-cli"
    nano_of "${BASH_REMATCH[1]}"
}

# endpoint_origin URL prints the scheme and host of URL.
endpoint_origin() {
    local rest=${1#*://}
    rest=${rest%%/*}
    rest=${rest%%\?*}
    echo "${1%%://*}://${rest##*@}"
}

# check_endpoints BRIDGE checks the Fuji C-Chain endpoints that the user set:
# no placeholder of examples/fuji.yml, and the chain ID of the Fuji C-Chain on
# both. With the bridge, the relayer also calls the ProposerVM API of the
# C-Chain at the host of the RPC URL (icm-relayer vms/evm/destination_client.go),
# so that host must serve the AvalancheGo API.
check_endpoints() {
    local bridge=$1 url origin
    for url in "$C_CHAIN_RPC_URL" "$C_CHAIN_WS_URL"; do
        origin=$(endpoint_origin "$url")
        [[ $origin != *.invalid ]] ||
            die "set fuji.c_chain_rpc_url and fuji.c_chain_ws_url: they are still the placeholders"
        [[ $(cast chain-id -r "$url") == "$FUJI_C_CHAIN_ID" ]] ||
            die "$origin is not the Fuji C-Chain (chain ID $FUJI_C_CHAIN_ID)"
    done
    if [[ $bridge == true ]]; then
        origin=$(endpoint_origin "$C_CHAIN_RPC_URL")
        (rpc "$origin/ext/bc/$FUJI_C_CHAIN_BLOCKCHAIN_ID/proposervm" proposervm.getCurrentEpoch >/dev/null) 2>/dev/null ||
            die "with the bridge, fuji.c_chain_rpc_url must be an AvalancheGo endpoint; $origin is not one (or set bridge: false)"
    fi
}

preflight() {
    local validators=$1 balance=$2 l1s=$3 bridge=$4 address c_rpc have need c_have c_need
    [[ $validators =~ ^[1-9][0-9]*$ && $l1s =~ ^[1-9][0-9]*$ ]] || die "invalid counts"
    [[ $balance =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "invalid validator balance $balance"
    on_fuji || die "preflight runs only in a Fuji deployment"
    address=$(funded_address)
    check_endpoints "$bridge"
    c_rpc=$(c_chain_rpc -)
    network_only "$c_rpc"

    have=$(p_balance)
    need=$(nano_of "$(awk -v v="$validators" -v b="$balance" -v l="$l1s" -v f="$P_CHAIN_FEES_PER_L1" \
        'BEGIN { printf "%.9f", v * b + l * f }')")
    log "Fuji account $address: $(avax_of "$have") AVAX on the P-Chain; the deployment needs about $(avax_of "$need")"
    ((have >= need)) || die "the funded key holds $(avax_of "$have") AVAX on the Fuji P-Chain and needs $(avax_of "$need"): fund it, lower fuji.validator_balance, or move AVAX from the C-Chain with platform-cli transfer c-to-p"

    if [[ $bridge == true ]]; then
        c_have=$(cast balance "$address" -r "$c_rpc")
        c_need=$(cast to-wei "$(awk -v l="$l1s" -v b="$C_CHAIN_BASE" -v p="$C_CHAIN_PER_L1" 'BEGIN { printf "%.9f", b + l * p }')" ether)
        log "Fuji account $address: $(cast from-wei "$c_have") AVAX on the C-Chain; the bridge needs about $(cast from-wei "$c_need")"
        big_ge "$c_have" "$c_need" || die "the funded key holds $(cast from-wei "$c_have") AVAX on the Fuji C-Chain and the bridge needs $(cast from-wei "$c_need"): fund it, or set bridge: false"
    fi
}

# reclaim disables each active validator of every L1 in the state directory.
# The P-Chain returns the remaining balance to its owner, the funded key. The
# L1 stops producing blocks once no validator is active.
reclaim() {
    local uri=$1 dir subnet validators id remaining
    on_fuji || die "reclaim runs only in a Fuji deployment"
    network_only "$uri"
    for dir in "$STATE"/l1-*; do
        [[ -f $dir/chain.json ]] || continue
        subnet=$(jq -r .subnet_id "$dir/chain.json")
        validators=$(rpc "$uri/ext/bc/P" platform.getCurrentValidators "$(jq -cn --arg id "$subnet" '{subnetID: $id}')")
        for id in $(jq -r '.validators[] | select((.balance // "0") != "0") | .validationID' <<<"$validators"); do
            remaining=$(jq -r --arg id "$id" '.validators[] | select(.validationID == $id) | .balance' <<<"$validators")
            VALIDATION_ID=$id URI=$uri
            # platform-cli prints "Disable L1 Validator TX: <id>".
            pchain_step "$uri" "$dir" "disable-$id" disabled 'Validator TX: ([[:alnum:]]+)' -- \
                l1 disable-validator --validation-id "$id" >/dev/null
            log "$(basename "$dir"): disabled validator $id and reclaimed $(avax_of "$remaining") AVAX"
        done
    done
}

# disabled prints "disabled" if the P-Chain shows VALIDATION_ID without
# balance, and "retry" otherwise.
disabled() {
    local balance
    balance=$(rpc "$URI/ext/bc/P" platform.getL1Validator "$(jq -cn --arg id "$VALIDATION_ID" '{validationID: $id}')" |
        jq -r '.balance // "0"')
    if [[ $balance == 0 ]]; then echo disabled; else echo retry; fi
}

main() {
    require_tools_service
    writer_lock
    case ${1:-} in
    preflight)
        (($# == 5)) || die "usage: fuji.sh preflight VALIDATORS BALANCE L1_COUNT BRIDGE"
        preflight "${@:2}"
        ;;
    reclaim)
        (($# == 2)) || die "usage: fuji.sh reclaim URI"
        reclaim "$2"
        ;;
    *) die "usage: fuji.sh preflight|reclaim ..." ;;
    esac
}

# Run only when executed, so that a test can source the functions.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
