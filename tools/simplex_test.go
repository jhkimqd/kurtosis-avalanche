package main

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/ava-labs/avalanchego/ids"
	"github.com/ava-labs/avalanchego/utils/crypto/bls/signer/localsigner"
	"github.com/ava-labs/avalanchego/vms/example/xsvm/genesis"
	"github.com/ava-labs/avalanchego/vms/platformvm/signer"
)

func TestParseGroups(t *testing.T) {
	for in, want := range map[string][][]int{
		"0,1,2,3":  {{0, 1, 2, 3}},
		"5, 6;7,8": {{5, 6}, {7, 8}},
	} {
		got, err := parseGroups(in)
		if err != nil || !reflect.DeepEqual(got, want) {
			t.Fatalf("%q: %v %v", in, got, err)
		}
	}
	for _, bad := range []string{"", "0,0", "0;0", "a", "-1", "0,1;"} {
		if _, err := parseGroups(bad); err == nil {
			t.Fatalf("%q parsed", bad)
		}
	}
}

func testNetwork(t *testing.T, n int) []networkNode {
	t.Helper()
	var nodes []networkNode
	for i := 0; i < n; i++ {
		sk, err := localsigner.New()
		if err != nil {
			t.Fatal(err)
		}
		pop, err := signer.NewProofOfPossession(sk)
		if err != nil {
			t.Fatal(err)
		}
		nodes = append(nodes, networkNode{ID: ids.GenerateTestNodeID().String(), POP: *pop})
	}
	return nodes
}

// simplex-config writes initialValidators that AvalancheGo can read back:
// the node IDs and the compressed BLS keys of the group, in order, keeping
// the user's simplexParameters and other keys. A split writes one config tree
// per group.
func TestSimplexConfig(t *testing.T) {
	dir, net := t.TempDir(), t.TempDir()
	nodes := testNetwork(t, 6)
	if err := save(filepath.Join(net, "network.json"), map[string]any{"nodes": nodes}); err != nil {
		t.Fatal(err)
	}
	subnet := ids.GenerateTestID().String()
	if err := save(filepath.Join(dir, "chain.json"), map[string]any{"subnet_id": subnet}); err != nil {
		t.Fatal(err)
	}
	if err := writeL1Config(filepath.Join(dir, "config"), subnet, ids.GenerateTestID().String(), `{}`,
		`{"simplexParameters":{"maxNetworkDelay":1000000000},"proposerMinBlockDelay":0}`); err != nil {
		t.Fatal(err)
	}
	read := func(tree string) map[string]any {
		b, err := os.ReadFile(filepath.Join(dir, tree, "subnets", subnet+".json"))
		if err != nil {
			t.Fatal(err)
		}
		var c map[string]any
		if err := json.Unmarshal(b, &c); err != nil {
			t.Fatal(err)
		}
		return c
	}
	check := func(c map[string]any, group []int) {
		t.Helper()
		if c["proposerMinBlockDelay"] != float64(0) {
			t.Fatalf("other keys lost: %v", c)
		}
		p := c["simplexParameters"].(map[string]any)
		if p["maxNetworkDelay"] != float64(1000000000) {
			t.Fatalf("user parameters lost: %v", p)
		}
		vals := p["initialValidators"].([]any)
		if len(vals) != len(group) {
			t.Fatalf("%d validators, want %d", len(vals), len(group))
		}
		for k, i := range group {
			v := vals[k].(map[string]any)
			pk, err := base64.StdEncoding.DecodeString(v["publicKey"].(string))
			if err != nil || v["nodeID"] != nodes[i].ID || string(pk) != string(nodes[i].POP.PublicKey[:]) || len(pk) != 48 {
				t.Fatalf("validator %d: %v %v", k, v, err)
			}
		}
	}

	if err := simplexConfig(dir, net, "2;3"); err != nil {
		t.Fatal(err)
	}
	check(read("config-g0"), []int{2})
	check(read("config-g1"), []int{3})
	if _, ok := read("config")["simplexParameters"].(map[string]any)["initialValidators"]; ok {
		t.Fatal("a split rewrote the shared config")
	}
	if err := simplexConfig(dir, net, "2,3,4,5"); err != nil {
		t.Fatal(err)
	}
	check(read("config"), []int{2, 3, 4, 5})
	// Twice is refused: the package writes the list, a user never does.
	if err := simplexConfig(dir, net, "2,3,4,5"); err == nil {
		t.Fatal("initialValidators written twice")
	}
	if err := simplexConfig(dir, net, "2,9"); err == nil {
		t.Fatal("an index beyond network.json accepted")
	}
}

func TestSimplexConfigRefusesSnowParameters(t *testing.T) {
	dir, net := t.TempDir(), t.TempDir()
	if err := save(filepath.Join(net, "network.json"), map[string]any{"nodes": testNetwork(t, 1)}); err != nil {
		t.Fatal(err)
	}
	subnet := ids.GenerateTestID().String()
	if err := save(filepath.Join(dir, "chain.json"), map[string]any{"subnet_id": subnet}); err != nil {
		t.Fatal(err)
	}
	if err := writeL1Config(filepath.Join(dir, "config"), subnet, ids.GenerateTestID().String(), `{}`, `{"snowParameters":{"k":1}}`); err != nil {
		t.Fatal(err)
	}
	if err := simplexConfig(dir, net, "0"); err == nil {
		t.Fatal("snowParameters and simplexParameters together accepted")
	}
}

func TestXSVMGenesis(t *testing.T) {
	b, err := xsvmGenesis(1700000000)
	if err != nil {
		t.Fatal(err)
	}
	g, err := genesis.Parse(b)
	if err != nil || g.Timestamp != 1700000000 || len(g.Allocations) != 1 {
		t.Fatalf("%+v %v", g, err)
	}
}

func TestXSVMNodeBase(t *testing.T) {
	for in, want := range map[string]string{
		"http://l1-0-validator-0:9650/ext/bc/abc":  "http://l1-0-validator-0:9650",
		"http://l1-0-validator-0:9650/ext/bc/abc/": "http://l1-0-validator-0:9650",
		"http://l1-0-validator-0:9650":             "http://l1-0-validator-0:9650",
	} {
		if got := xsvmNodeBase(in, "abc"); got != want {
			t.Errorf("%s: %s, want %s", in, got, want)
		}
	}
}
