"""Arguments: defaults, validation, and the shipped arguments files."""

import hashlib
import json
import unittest

import starlark

ROOT = starlark.ROOT
constants = starlark.load("src/config/constants.star")
input_parser = starlark.load("src/config/input_parser.star")
sanity_check = starlark.load("src/config/sanity_check.star")
parse = input_parser.parse

yaml = starlark.import_yaml()


class DefaultsTest(unittest.TestCase):
    def test_empty_arguments_resolve_to_the_documented_defaults(self):
        args = parse({})
        self.assertEqual(set(args), set(input_parser.DEFAULT_ARGS))
        self.assertEqual(args["primary_network"]["validator_count"], 3)
        self.assertEqual(args["l1"]["validator_management"], "native-pos")
        self.assertEqual(args["l1"]["validator_count"], 5)
        self.assertEqual(args["images"], constants.IMAGES)
        self.assertTrue(args["bridge"] and args["metrics"] and args["logs"] and args["dashboards"])
        self.assertTrue(args["explorer"])

    def test_a_key_without_a_value_keeps_its_default(self):
        # YAML parses a key that holds only comments as None.
        args = parse({"l1": None, "primary_network": {"node_config": None}, "bridge": None})
        self.assertEqual(args["l1"]["validator_count"], 5)
        self.assertEqual(
            args["primary_network"]["node_config"], input_parser.DEFAULT_NODE_CONFIG
        )
        self.assertTrue(args["bridge"])

    def test_parsing_does_not_change_the_defaults(self):
        before = json.dumps(input_parser.DEFAULT_ARGS, sort_keys=True)
        parse({"node_config": {"log-level": "debug"}, "l1": {"chain_config": {"a": 1}}})
        self.assertEqual(json.dumps(input_parser.DEFAULT_ARGS, sort_keys=True), before)
        self.assertEqual(parse({"explorer": False})["l1"]["chain_config"], {"warp-api-enabled": True})


class ValidationTest(unittest.TestCase):
    def assert_rejected(self, args):
        # Only the package's own `fail()` counts, not an error of the test loader.
        with self.subTest(args=args), self.assertRaises(starlark.Fail):
            parse(args)

    def test_unknown_arguments(self):
        for args in (
            {"network": "mainnet"},
            {"staking": "poa"},  # Renamed to l1.validator_management.
            {"primary_network": {"count": 3}},
            {"l1": {"validators": 5}},
            {"images": {"avalanche": "image"}},
            {"l1": []},
            ["l1"],
        ):
            self.assert_rejected(args)

    def test_counts_and_chain_ids(self):
        for args in (
            {"primary_network": {"validator_count": 1}},
            {"primary_network": {"validator_count": 101}},
            {"l1": {"count": 0}},
            {"l1": {"validator_count": 0}},
            {"l1": {"validator_count": True}},
            {"l1": {"validator_count": "5"}},
            {"l1": {"rpc_count": 0}},
            {"l1": {"count": 101}},
            {"l1": {"validator_count": 101}},
            {"l1": {"rpc_count": 101}},
            {"l1": {"chain_id": 0}},
            {"l1": {"chain_id": 2147483548}},
            {"l1": {"chain_id": constants.C_CHAIN_ID}},
            {"l1": {"chain_id": constants.C_CHAIN_ID - 1, "count": 2}},
            # Chain IDs of public networks: a devnet transaction must not be valid there.
            {"l1": {"chain_id": 1}},
            {"l1": {"chain_id": 43113}},
            {"l1": {"chain_id": 43114}},
            {"l1": {"chain_id": 43112, "count": 2}},
        ):
            self.assert_rejected(args)
        parse({"l1": {"chain_id": 43115}})
        parse({"l1": {"count": 100, "validator_count": 100, "rpc_count": 100, "chain_id": 2147483447}})
        parse({"l1": {"chain_id": constants.C_CHAIN_ID - 2, "count": 2}})
        parse({"l1": {"chain_id": constants.C_CHAIN_ID + 1}})

    def test_modes_flags_and_images(self):
        for args in (
            {"l1": {"validator_management": "pos"}},
            {"bridge": "yes"},
            {"metrics": 1},
            {"logs": "all"},
            {"dashboards": 0},
            {"dashboards": "grafana"},
            # Grafana would have nothing to show: `dashboards` defaults to true.
            {"metrics": False, "logs": False},
            {"images": {"avalanchego": ""}},
            {"images": {"subnet_evm": []}},
            {"images": {"tools": 1}},
        ):
            self.assert_rejected(args)
        for mode in ("poa", "native-pos", "erc20-pos"):
            self.assertEqual(
                parse({"l1": {"validator_management": mode}})["l1"]["validator_management"],
                mode,
            )
        # One store is enough for Grafana, and no store needs no Grafana.
        for args in ({"metrics": False}, {"logs": False}, {"dashboards": False},
                     {"metrics": False, "logs": False, "dashboards": False}):
            parse(args)
        # An empty tools image selects the local build.
        self.assertEqual(parse({"images": {"tools": ""}})["images"]["tools"], "")

    def test_explorer_arguments(self):
        self.assert_rejected({"explorer": "yes"})

    def test_host_ports_are_not_arguments(self):
        # Kurtosis publishes every port on a random host port (ADR 0019).
        for key in ("rpc_port", "explorer_port"):
            self.assert_rejected({key: 0})

    def test_explorer_rejects_chain_configs_that_hide_data(self):
        for args in (
            {"l1": {"chain_config": {"pruning-enabled": True}}},
            {"l1": {"chain_config": {"eth-apis": ["eth", "net"]}}},
            {"primary_network": {"c_chain_config": {"pruning-enabled": True}}},
            {"primary_network": {"c_chain_config": {"apis": ["chain", "tx"]}}},
            # A YAML key without a value, and a string instead of a list.
            {"l1": {"chain_config": {"eth-apis": None}}},
            {"l1": {"chain_config": {"eth-apis": "eth,debug-tracer"}}},
            {"primary_network": {"c_chain_config": {"apis": None}}},
            # Subnet-EVM serves `debug_trace*` only with "debug-tracer".
            {"l1": {"chain_config": {"eth-apis": ["eth", "debug-file-tracer"]}}},
        ):
            # Without the bridge, only the explorer can reject the C-Chain `apis`.
            self.assert_rejected(dict(args, explorer=True, bridge=False))
            # Without the explorer, the same values are accepted.
            parse(dict(args, explorer=False, bridge=False))
        full = list(input_parser.EXPLORER_L1_ETH_APIS)
        parse({"explorer": True, "l1": {"chain_config": {"eth-apis": full + ["internal-tx-pool"]}}})

    def test_c_chain_rejects_removed_eth_apis(self):
        # AvalancheGo v1.15.2 removed the C-Chain option `eth-apis`; the node
        # ignores it, so the package names `apis` instead.
        for explorer in (True, False):
            for value in (["eth"], ["eth", "debug-tracer"], None):
                self.assert_rejected(
                    {"explorer": explorer, "primary_network": {"c_chain_config": {"apis": ["trace"], "eth-apis": value}}}
                )

    def test_bridge_needs_the_c_chain_logs(self):
        # The ICM relayer calls `eth_getLogs` ("logs") and `eth_subscribe`
        # ("subscription") on the C-Chain.
        for apis in (["chain", "tx"], ["chain", "subscription"], ["chain", "logs"], "logs,subscription", None):
            args = {"explorer": False, "primary_network": {"c_chain_config": {"apis": apis}}}
            self.assert_rejected(dict(args, bridge=True))
        parse({"explorer": False, "bridge": False, "primary_network": {"c_chain_config": {"apis": ["chain"]}}})
        parse({"explorer": True, "bridge": True, "primary_network": {"c_chain_config": {"apis": ["logs", "subscription", "trace"]}}})
        # Without `apis`, the C-Chain serves every default API.
        parse({"bridge": True})

    def test_config_mappings(self):
        for args in (
            {"node_config": []},
            {"primary_network": {"c_chain_config": []}},
            {"l1": {"chain_config": "pruning-enabled"}},
            {"l1": {"subnet_config": "validatorOnly"}},
            {"primary_network": {"p_chain_config": []}},
            {"primary_network": {"x_chain_config": "checksums-enabled"}},
            {"node_config": {1: True}},
            # A private L1 would lock out the RPC nodes and the aggregator.
            {"l1": {"subnet_config": {"validatorOnly": True}}},
        ):
            self.assert_rejected(args)
        parse({"l1": {"subnet_config": {"validatorOnly": False}}})

    def test_managed_node_flags_cannot_be_overridden(self):
        for flag in sanity_check.MANAGED_NODE_FLAGS:
            for args in (
                {"node_config": {flag: True}},
                {"primary_network": {"node_config": {flag: True}}},
                {"l1": {"node_config": {flag: True}}},
            ):
                self.assert_rejected(args)

    def test_managed_genesis_fields_cannot_be_overridden(self):
        self.assertEqual(sanity_check.MANAGED_GENESIS_KEYS, ["gasLimit"])
        for key in sanity_check.MANAGED_GENESIS_KEYS:
            self.assert_rejected({"l1": {"genesis": {key: "0x1"}}})
        for key in sanity_check.MANAGED_GENESIS_CONFIG_KEYS:
            self.assert_rejected({"l1": {"genesis": {"config": {key: {}}}}})
        for genesis in (
            [],
            {"config": []},
            {"alloc": []},
            {"alloc": {"ab": None}},
            {"alloc": {1: {}}},
            # An unquoted balance is a YAML number, which can lose digits.
            {"alloc": {"ab": {"balance": 1000000000000000000}}},
            # Subnet-EVM rejects an account without a balance.
            {"alloc": {"ab": {"code": "0x00"}}},
        ):
            self.assert_rejected({"l1": {"genesis": genesis}})
        parse({"l1": {"genesis": {"alloc": {"ab": {"balance": "0x1"}, "cd": {"balance": "0", "code": "0x00"}}}}})
        # A key without a value is accepted; it keeps the base genesis value.
        parse({"l1": {"genesis": {"config": {"feeConfig": None}, "alloc": None}}})
        parse({"l1": {"genesis": {"config": None}}})
        genesis = {"config": {"feeConfig": {"minBaseFee": 1000}}}
        self.assertEqual(parse({"l1": {"genesis": genesis}})["l1"]["genesis"], genesis)

    def test_reserved_deployers_cannot_shift_contract_addresses(self):
        ewoq = "0x8db97C7cEcE249c2b98bDC0226Cc4C2A57BF52FC"
        bridge_deployers = (
            "0xF7Edc8FA1eCc32967F827C9043FcAe6ba73afA5c",
            "4CCeBa2d7D2B4fdcE4304d3e09a1fea9fbEb1528",
        )
        funded = lambda **account: dict(account, balance="0x1")
        for address in (ewoq,) + bridge_deployers:
            parse({"l1": {"genesis": {"alloc": {address: funded()}}}})
            for account in (funded(nonce="0x1"), funded(nonce=1), funded(nonce="abc"), funded(code="0x00")):
                self.assert_rejected({"l1": {"genesis": {"alloc": {address: account}}}})
        for nonce in (0, "0x0", "0"):
            parse({"l1": {"genesis": {"alloc": {ewoq: funded(nonce=nonce, code="0x")}}}})
        # Without the bridge, only the ValidatorManager deployer is reserved.
        genesis = {"alloc": {bridge_deployers[0]: funded(nonce="0x1")}}
        parse({"bridge": False, "l1": {"genesis": genesis}})
        self.assert_rejected({"bridge": False, "l1": {"genesis": {"alloc": {ewoq: funded(nonce=1)}}}})


class NodeConfigTest(unittest.TestCase):
    def test_later_layers_take_precedence(self):
        args = parse(
            {
                "node_config": {"log-level": "debug", "snow-sample-size": 5},
                "primary_network": {"node_config": {"log-level": "warn"}},
                "l1": {"node_config": {"index-enabled": False}},
            }
        )
        primary, l1 = args["primary_network"]["node_config"], args["l1"]["node_config"]
        self.assertEqual(primary["log-level"], "warn")
        self.assertEqual(l1["log-level"], "debug")
        self.assertEqual(primary["snow-sample-size"], 5)
        self.assertTrue(primary["index-enabled"])
        self.assertFalse(l1["index-enabled"])
        # Untouched package defaults remain.
        self.assertEqual(l1["snow-preference-quorum-size"], 2)

    def test_mainnet_fees_apply_to_every_node(self):
        # MainnetParams.TxFeeConfig in genesis/genesis_mainnet.go of the pinned AvalancheGo.
        mainnet = {
            "validator-fees-min-price": 512,
            "validator-fees-excess-conversion-constant": 1246488515,
            "create-asset-tx-fee": 10000000,
        }
        args = parse({})
        for section in ("primary_network", "l1"):
            for flag, value in mainnet.items():
                self.assertEqual(args[section]["node_config"][flag], value)

    def test_every_package_value_can_be_overridden(self):
        # The Mainnet values are defaults, not rules: any value is accepted,
        # also one that differs between the two sections of nodes.
        args = parse(
            {
                "node_config": {"validator-fees-min-price": 1},
                "l1": {"node_config": {"validator-fees-min-price": 7, "create-asset-tx-fee": 0}},
                "primary_network": {"c_chain_config": {"gas-target": 15000000, "min-delay-target": 0}},
            }
        )
        self.assertEqual(args["primary_network"]["node_config"]["validator-fees-min-price"], 1)
        self.assertEqual(args["l1"]["node_config"]["validator-fees-min-price"], 7)
        self.assertEqual(args["l1"]["node_config"]["create-asset-tx-fee"], 0)
        c_chain = args["primary_network"]["c_chain_config"]
        self.assertEqual((c_chain["gas-target"], c_chain["min-delay-target"]), (15000000, 0))

    def test_package_defaults_do_not_include_managed_flags(self):
        self.assertFalse(
            set(input_parser.DEFAULT_NODE_CONFIG) & set(sanity_check.MANAGED_NODE_FLAGS)
        )

    def test_explorer_turns_on_tracing_and_archive_state(self):
        args = parse({"explorer": True})
        l1 = args["l1"]["chain_config"]
        self.assertEqual(l1["pruning-enabled"], False)
        self.assertEqual(l1["warp-api-enabled"], True)
        self.assertIn("debug-tracer", l1["eth-apis"])
        # `eth-apis` replaces the upstream list, so it repeats every default.
        self.assertEqual(l1["eth-apis"][:7], ["eth", "eth-filter", "net", "web3", "internal-eth", "internal-blockchain", "internal-transaction"])
        # The C-Chain traces by default; it only keeps every state.
        c_chain = input_parser.DEFAULT_C_CHAIN_CONFIG
        self.assertEqual(args["primary_network"]["c_chain_config"], c_chain | {"pruning-enabled": False})
        # The user's values win.
        apis = list(input_parser.EXPLORER_L1_ETH_APIS) + ["internal-tx-pool"]
        args = parse({"explorer": True, "l1": {"chain_config": {"eth-apis": apis}},
                      "primary_network": {"c_chain_config": {"log-level": "debug"}}})
        self.assertEqual(args["l1"]["chain_config"]["eth-apis"], apis)
        self.assertEqual(
            args["primary_network"]["c_chain_config"],
            c_chain | {"pruning-enabled": False, "log-level": "debug"},
        )
        # The explorer runs by default.
        self.assertEqual(parse({})["l1"]["chain_config"], parse({"explorer": True})["l1"]["chain_config"])
        # Without the explorer, nothing changes.
        args = parse({"explorer": False})
        self.assertEqual(args["l1"]["chain_config"], {"warp-api-enabled": True})
        self.assertEqual(args["primary_network"]["c_chain_config"], c_chain)
        # The parsed list is a copy: changing it leaves the constant alone.
        parse({"explorer": True})["l1"]["chain_config"]["eth-apis"].append("x")
        self.assertNotIn("x", input_parser.EXPLORER_L1_ETH_APIS)

    def test_c_chain_validators_vote_the_mainnet_values(self):
        # Decoded from the Mainnet C-Chain headers (docs/network-parameters.md).
        mainnet = {"gas-target": 4000000, "min-delay-target": 700, "min-price-target": 7500000000}
        for explorer in (True, False):
            c_chain = parse({"explorer": explorer})["primary_network"]["c_chain_config"]
            self.assertEqual({key: c_chain[key] for key in mainnet}, mainnet)
        # A user value replaces the vote.
        args = parse({"primary_network": {"c_chain_config": {"gas-target": 1600000}}})
        self.assertEqual(args["primary_network"]["c_chain_config"]["gas-target"], 1600000)
        self.assertEqual(args["primary_network"]["c_chain_config"]["min-delay-target"], 700)

    def test_chain_configs_stay_separate(self):
        args = parse(
            {
                "primary_network": {"c_chain_config": {"apis": ["chain"]}},
                "l1": {"chain_config": {"log-level": "debug"}},
                "explorer": False,
                "bridge": False,
            }
        )
        self.assertEqual(
            args["primary_network"]["c_chain_config"],
            input_parser.DEFAULT_C_CHAIN_CONFIG | {"apis": ["chain"]},
        )
        self.assertEqual(
            args["l1"]["chain_config"], {"warp-api-enabled": True, "log-level": "debug"}
        )
        # A package default of the chain config can be overridden.
        args = parse({"l1": {"chain_config": {"warp-api-enabled": False}}, "explorer": False})
        self.assertEqual(args["l1"]["chain_config"], {"warp-api-enabled": False})


def merge(base, override):
    """Mirrors the merge of l1_genesis in static_files/scripts/l1.sh."""
    for key, value in override.items():
        if value is None:
            continue
        if isinstance(value, dict) and isinstance(base.get(key), dict):
            merge(base[key], value)
        else:
            base[key] = value
    return base


@unittest.skipUnless(yaml, "PyYAML is not installed")
class ArgumentsFilesTest(unittest.TestCase):
    def files(self):
        files = sorted(ROOT.glob("examples/*.yml")) + sorted(ROOT.glob(".github/configs/*.yml"))
        self.assertEqual(
            [file.name for file in sorted(ROOT.glob("examples/*.yml"))], ["fuji.yml", "poa.yml", "pos.yml"]
        )
        return files

    def test_every_arguments_file_is_valid(self):
        for file in self.files():
            with self.subTest(file=file.name):
                parse(yaml.safe_load(file.read_text()))

    def test_pos_example_documents_the_defaults(self):
        written = yaml.safe_load((ROOT / "examples/pos.yml").read_text())
        # The example names every argument. The `images` defaults are long
        # digests; the example shows that argument as a comment.
        self.assertEqual(set(written), set(input_parser.DEFAULT_ARGS) - {"images"})
        for section in ("fuji", "primary_network", "l1"):
            self.assertEqual(set(written[section]), set(input_parser.DEFAULT_ARGS[section]))
        example = parse(written)
        defaults = parse({})
        # The example spells out the genesis defaults; the rest must be equal.
        genesis = example["l1"].pop("genesis")
        defaults["l1"].pop("genesis")
        self.assertEqual(example, defaults)
        base = json.loads((ROOT / "static_files/l1-genesis.json").read_text())
        normalize = lambda alloc: {
            address.lower().removeprefix("0x"): account for address, account in alloc.items()
        }
        base["alloc"] = normalize(base["alloc"])
        genesis["alloc"] = normalize(genesis["alloc"])
        self.assertEqual(merge(json.loads(json.dumps(base)), genesis), base)

    def test_poa_example_spells_out_the_default_fees(self):
        example = yaml.safe_load((ROOT / "examples/poa.yml").read_text())
        base = json.loads((ROOT / "static_files/l1-genesis.json").read_text())
        self.assertEqual(
            example["l1"]["genesis"]["config"]["feeConfig"], base["config"]["feeConfig"]
        )
        self.assertEqual(example["l1"]["validator_management"], "poa")

    def test_base_genesis_uses_the_subnet_evm_default_fees(self):
        # DefaultFeeConfig in graft/subnet-evm/params/extras/config.go of the
        # pinned AvalancheGo.
        base = json.loads((ROOT / "static_files/l1-genesis.json").read_text())
        self.assertEqual(
            base["config"]["feeConfig"],
            {
                "gasLimit": 8000000,
                "minBaseFee": 25000000000,
                "targetGas": 15000000,
                "baseFeeChangeDenominator": 36,
                "minBlockGasCost": 0,
                "maxBlockGasCost": 1000000,
                "targetBlockRate": 2,
                "blockGasCostStep": 200000,
            },
        )
        # ACP-226: without initialMinDelayMS, a block follows its parent after
        # 2000 ms at the earliest, the upstream and Builder Console default.
        self.assertNotIn("initialMinDelayMS", base["config"])


class ContractArtifactTest(unittest.TestCase):
    def test_required_contract_hashes(self):
        directory = ROOT / "static_files/contracts"
        expected = json.loads((directory / "hashes.json").read_text())
        self.assertEqual(
            set(expected),
            {p.stem for p in directory.glob("*.json") if p.name != "hashes.json"},
        )
        for name, digest in expected.items():
            with self.subTest(contract=name):
                data = (directory / (name + ".json")).read_bytes()
                self.assertEqual(hashlib.sha256(data).hexdigest(), digest)
                artifact = json.loads(data)
                self.assertTrue(artifact["abi"])
                self.assertTrue(artifact["bytecode"]["object"])


if __name__ == "__main__":
    unittest.main()


# A key of the right form. It is not funded anywhere.
FUJI_KEY = "0x" + "ab" * 32
# Endpoints of a test provider; no test calls them.
FUJI_ENDPOINTS = {"c_chain_rpc_url": "https://fuji.provider.example/v1/KEY",
                  "c_chain_ws_url": "wss://fuji.provider.example/ws/KEY"}


class FujiArgumentsTest(unittest.TestCase):
    def fuji(self, **sections):
        args = {"network": "fuji", "fuji": dict(FUJI_ENDPOINTS, private_key=FUJI_KEY), "l1": {"validator_management": "poa"}}
        for key, value in sections.items():
            args[key] = dict(args.get(key, {}), **value) if isinstance(value, dict) else value
        return args

    def test_the_default_is_a_local_network(self):
        args = parse({})
        self.assertEqual(args["network"], "local")
        self.assertEqual(args["fuji"]["validator_balance"], 0.1)
        self.assertEqual(args["fuji"]["private_key"], "0x" + "0" * 64)

    def test_fuji_nodes_get_only_the_flags_that_fuji_allows(self):
        args = parse(self.fuji(l1={"node_config": {"log-level": "debug"}}))
        self.assertEqual(args["primary_network"]["node_config"], input_parser.DEFAULT_FUJI_NODE_CONFIG)
        self.assertEqual(
            args["l1"]["node_config"], input_parser.DEFAULT_FUJI_NODE_CONFIG | {"log-level": "debug"}
        )
        # AvalancheGo fixes the fees, the staking limits, and the consensus of Fuji.
        for flag in ("validator-fees-min-price", "min-stake-duration", "snow-sample-size"):
            self.assertNotIn(flag, args["l1"]["node_config"])
        self.assertTrue(args["l1"]["node_config"]["network-allow-private-ips"])

    def test_fuji_takes_proof_of_authority_only(self):
        for mode in ("native-pos", "erc20-pos"):
            with self.subTest(mode=mode), self.assertRaises(starlark.Fail):
                parse(self.fuji(l1={"validator_management": mode}))

    def test_invalid_fuji_arguments(self):
        for fuji in (
            {"private_key": "0x1234"},
            {"private_key": "ab" * 33},
            {"private_key": "0x" + "zz" * 32},
            {"private_key": 12},
            {"validator_balance": 0},
            {"validator_balance": 11},
            {"validator_balance": "0.1"},
            {"c_chain_rpc_url": "api.avax-test.network"},
            {"c_chain_rpc_url": 5},
            {"c_chain_ws_url": "https://api.avax-test.network/ext/bc/C/ws"},
            {"funded": True},
        ):
            with self.subTest(fuji=fuji), self.assertRaises(starlark.Fail):
                parse(self.fuji(fuji=fuji))
        # A local network checks the form of the Fuji arguments too.
        with self.assertRaises(starlark.Fail):
            parse({"fuji": {"private_key": "0x12"}})

    def test_fuji_needs_both_c_chain_endpoints(self):
        # The package never falls back to a public endpoint.
        self.assertEqual(input_parser.DEFAULT_FUJI_ARGS["c_chain_rpc_url"], "")
        self.assertEqual(input_parser.DEFAULT_FUJI_ARGS["c_chain_ws_url"], "")
        for key in FUJI_ENDPOINTS:
            with self.subTest(key=key), self.assertRaises(starlark.Fail) as error:
                parse(self.fuji(fuji={key: ""}))
            self.assertIn("fuji." + key, str(error.exception))
        args = parse(self.fuji())
        self.assertEqual({key: args["fuji"][key] for key in FUJI_ENDPOINTS}, FUJI_ENDPOINTS)
        # A local network needs no Fuji endpoint.
        self.assertEqual(parse({})["fuji"]["c_chain_rpc_url"], "")

    def test_no_public_endpoint_in_the_package(self):
        for path in ("src", "static_files/scripts", "main.star", "nightly.star"):
            files = [ROOT / path] if path.endswith(".star") else sorted((ROOT / path).rglob("*.*"))
            for file in files:
                with self.subTest(file=str(file.relative_to(ROOT))):
                    self.assertNotIn("avax-test.network/ext", file.read_text())

    def test_an_error_never_repeats_the_key(self):
        key = "0x" + "ab" * 31 + "zz"
        with self.assertRaises(starlark.Fail) as error:
            parse(self.fuji(fuji={"private_key": key}))
        self.assertNotIn("ab" * 31, str(error.exception))

    def test_redacted_hides_the_key_and_keeps_the_rest(self):
        args = parse(self.fuji())
        shown = input_parser.redacted(args)
        self.assertEqual(shown["fuji"]["private_key"], input_parser.REDACTED)
        self.assertEqual(args["fuji"]["private_key"], FUJI_KEY)
        self.assertEqual({key: value for key, value in shown.items() if key != "fuji"},
                         {key: value for key, value in args.items() if key != "fuji"})
        self.assertNotIn(FUJI_KEY[2:], json.dumps(shown))
