package main

// Simplex L1s and XSVM chains.
//
// AvalancheGo can run an L1 on Simplex consensus instead of Snowman when the
// subnet config carries `simplexParameters` (subnets/config.go). Simplex
// needs every validator's node ID and BLS public key in
// `simplexParameters.initialValidators` before the chain is created, and only
// this tool knows the generated node keys, so it writes that list. Simplex is
// experimental: no AvalancheGo release creates a Simplex chain yet, so it runs
// only on a build of a branch that does (an image the caller supplies).
//
// XSVM (vms/example/xsvm) is the VM upstream's Simplex e2e test runs: a
// minimal transfer VM with a JSON-RPC API at /ext/bc/<blockchain-id>, no
// mempool gossip, and no Warp predicates in its block building.
//
// Commands:
//
//	create-xsvm <uri> <dir> <chain-config-json> <subnet-config-json>
//	simplex-config <dir> <network-dir> <groups>
//	xsvm-smoke <blockchain-id> <count> <url>...

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/ava-labs/avalanchego/genesis"
	"github.com/ava-labs/avalanchego/ids"
	"github.com/ava-labs/avalanchego/utils/constants"
	avaunits "github.com/ava-labs/avalanchego/utils/units"
	"github.com/ava-labs/avalanchego/vms/example/xsvm/api"
	xsblock "github.com/ava-labs/avalanchego/vms/example/xsvm/block"
	xsvmgenesis "github.com/ava-labs/avalanchego/vms/example/xsvm/genesis"
	xsvmtx "github.com/ava-labs/avalanchego/vms/example/xsvm/tx"
	"github.com/ava-labs/avalanchego/vms/platformvm/signer"
	"github.com/ava-labs/avalanchego/vms/secp256k1fx"
	pwallet "github.com/ava-labs/avalanchego/wallet/chain/p/wallet"
	"github.com/ava-labs/avalanchego/wallet/subnet/primary/common"
)

// xsvmGenesis is the genesis of an XSVM chain: the EWOQ address holds the
// whole supply of the native asset (whose asset ID is the blockchain ID).
func xsvmGenesis(timestamp int64) ([]byte, error) {
	return xsvmgenesis.Codec.Marshal(xsvmgenesis.CodecVersion, &xsvmgenesis.Genesis{
		Timestamp:   timestamp,
		Allocations: []xsvmgenesis.Allocation{{Address: genesis.EWOQKey.Address(), Balance: math.MaxUint64}},
	})
}

// createXSVM registers a new subnet and an XSVM blockchain on the P-Chain,
// and writes the L1's config files and chain.json, as create does for
// Subnet-EVM.
func createXSVM(ctx context.Context, uri, dir, chainConfig, subnetConfig string) error {
	if e := localOnly(ctx, uri); e != nil {
		return e
	}
	data, e := xsvmGenesis(time.Now().Unix())
	if e != nil {
		return e
	}
	if e = os.MkdirAll(dir, 0o755); e != nil {
		return e
	}
	if e = os.WriteFile(filepath.Join(dir, "genesis.bin"), data, 0o644); e != nil {
		return e
	}
	owner := &secp256k1fx.OutputOwners{Threshold: 1, Addrs: []ids.ShortID{genesis.EWOQKey.Address()}}
	subnet, e := issue(ctx, uri, filepath.Join(dir, "subnet.journal.json"), owner, func() (pwallet.Wallet, txsUnsigned, error) {
		w, e := pWallet(ctx, uri)
		if e != nil {
			return nil, nil, e
		}
		u, e := w.Builder().NewCreateSubnetTx(owner, common.WithContext(ctx))
		return w, u, e
	})
	if e != nil {
		return e
	}
	chain, e := issue(ctx, uri, filepath.Join(dir, "chain.journal.json"), map[string]any{"subnet": subnet.String(), "genesis_sha256": fmt.Sprintf("%x", sha256.Sum256(data))}, func() (pwallet.Wallet, txsUnsigned, error) {
		w, e := pWallet(ctx, uri, subnet)
		if e != nil {
			return nil, nil, e
		}
		u, e := w.Builder().NewCreateChainTx(subnet, data, constants.XSVMID, nil, "Avalanche Devnet XSVM", common.WithContext(ctx))
		return w, u, e
	})
	if e != nil {
		return e
	}
	if e = writeL1Config(filepath.Join(dir, "config"), subnet.String(), chain.String(), chainConfig, subnetConfig); e != nil {
		return e
	}
	return save(filepath.Join(dir, "chain.json"), map[string]any{"version": 1, "vm": "xsvm", "subnet_id": subnet.String(), "blockchain_id": chain.String(), "genesis_sha256": fmt.Sprintf("%x", sha256.Sum256(data))})
}

// parseGroups reads "0,1,2,3" (one group) or "0,1;2,3" (one group per
// semicolon) as lists of node indexes. Every index appears once.
func parseGroups(s string) ([][]int, error) {
	var groups [][]int
	seen := map[int]bool{}
	for _, g := range strings.Split(s, ";") {
		var group []int
		for _, f := range strings.Split(g, ",") {
			i, e := strconv.Atoi(strings.TrimSpace(f))
			if e != nil || i < 0 {
				return nil, fmt.Errorf("groups %q: %q is not a node index", s, f)
			}
			if seen[i] {
				return nil, fmt.Errorf("groups %q: node %d appears twice", s, i)
			}
			seen[i] = true
			group = append(group, i)
		}
		groups = append(groups, group)
	}
	if len(groups) == 0 || len(groups[0]) == 0 {
		return nil, errors.New("no groups")
	}
	return groups, nil
}

type networkNode struct {
	ID  string                   `json:"node_id"`
	POP signer.ProofOfPossession `json:"pop"`
}

// initialValidators is simplexParameters.initialValidators for the given node
// indexes: node ID and compressed BLS public key, in index order.
func initialValidators(nodes []networkNode, group []int) ([]map[string]any, error) {
	out := make([]map[string]any, 0, len(group))
	for _, i := range group {
		if i >= len(nodes) {
			return nil, fmt.Errorf("node %d: network.json has %d nodes", i, len(nodes))
		}
		pk := nodes[i].POP.PublicKey
		if pk == [len(pk)]byte{} {
			return nil, fmt.Errorf("node %d has no BLS public key", i)
		}
		// []byte marshals as base64, which is how AvalancheGo reads
		// ValidatorInfo.PublicKey.
		out = append(out, map[string]any{"nodeID": nodes[i].ID, "publicKey": append([]byte(nil), pk[:]...)})
	}
	return out, nil
}

// simplexConfig adds simplexParameters.initialValidators to the L1's subnet
// config, so the L1 runs Simplex. With one group it rewrites config/ in place.
// With several (a deliberately split network, to show that the harness sees a
// fork; never a working L1) it writes config-g<k>/ for group k, each with the
// whole config tree and that group alone as initialValidators.
func simplexConfig(dir, networkDir, spec string) error {
	groups, e := parseGroups(spec)
	if e != nil {
		return e
	}
	var chain struct {
		Subnet string `json:"subnet_id"`
	}
	b, e := os.ReadFile(filepath.Join(dir, "chain.json"))
	if e != nil {
		return e
	}
	if e = json.Unmarshal(b, &chain); e != nil {
		return e
	}
	var network struct {
		Nodes []networkNode `json:"nodes"`
	}
	b, e = os.ReadFile(filepath.Join(networkDir, "network.json"))
	if e != nil {
		return e
	}
	if e = json.Unmarshal(b, &network); e != nil {
		return e
	}
	base := filepath.Join(dir, "config")
	subnetFile := filepath.Join("subnets", chain.Subnet+".json")
	b, e = os.ReadFile(filepath.Join(base, subnetFile))
	if e != nil {
		return e
	}
	var subnetConfig map[string]any
	if e = json.Unmarshal(b, &subnetConfig); e != nil {
		return e
	}
	for _, k := range []string{"snowParameters", "consensusParameters"} {
		if _, ok := subnetConfig[k]; ok {
			return fmt.Errorf("subnet config sets %s: a Simplex L1 sets only simplexParameters", k)
		}
	}
	params, _ := subnetConfig["simplexParameters"].(map[string]any)
	if params == nil {
		params = map[string]any{}
	}
	if _, ok := params["initialValidators"]; ok {
		return errors.New("subnet config already sets simplexParameters.initialValidators; the package writes them")
	}
	for k, group := range groups {
		vals, e := initialValidators(network.Nodes, group)
		if e != nil {
			return e
		}
		out := base
		if len(groups) > 1 {
			out = fmt.Sprintf("%s-g%d", base, k)
			if e = copyTree(base, out); e != nil {
				return e
			}
		}
		p := map[string]any{}
		for key, v := range params {
			p[key] = v
		}
		p["initialValidators"] = vals
		c := map[string]any{}
		for key, v := range subnetConfig {
			c[key] = v
		}
		c["simplexParameters"] = p
		if e = save(filepath.Join(out, subnetFile), c); e != nil {
			return e
		}
	}
	return save(filepath.Join(dir, "simplex.json"), map[string]any{"version": 1, "groups": groups})
}

func copyTree(src, dst string) error {
	return filepath.WalkDir(src, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(src, path)
		if err != nil {
			return err
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(target, b, 0o644)
	})
}

// xsvmSmoke sends count transfers from the EWOQ key and waits until every
// node has accepted each one, at the same block. XSVM does not gossip
// transactions, so each one is issued to every node (any of them may lead
// the next round), as upstream's Simplex e2e test does. The nodes must agree
// on the block ID at every height from 1 to the last.
func xsvmSmoke(ctx context.Context, chainID string, count int, urls []string) error {
	cid, e := ids.FromString(chainID)
	if e != nil {
		return e
	}
	if len(urls) == 0 || count < 1 {
		return errors.New("xsvm-smoke needs a count of at least 1 and at least one URL")
	}
	clients := make([]*api.Client, len(urls))
	for i, u := range urls {
		// The URLs are the chain's endpoints (the manifest's rpc_urls);
		// api.NewClient appends /ext/bc/<chain> to the node's base URL.
		clients[i] = api.NewClient(xsvmNodeBase(u, chainID), chainID)
	}
	// A node registers the chain's API only once it has created the chain,
	// which can be after the package's last step; wait until each answers.
	for i, c := range clients {
		if e := waitServing(ctx, c); e != nil {
			return fmt.Errorf("%s does not serve the chain: %w", urls[i], e)
		}
	}
	key := genesis.EWOQKey
	for n := 0; n < count; n++ {
		nonce, e := clients[0].Nonce(ctx, key.Address())
		if e != nil {
			return fmt.Errorf("nonce: %w", e)
		}
		t, e := xsvmtx.Sign(&xsvmtx.Transfer{ChainID: cid, Nonce: nonce, MaxFee: 0, AssetID: cid, Amount: avaunits.Schmeckle, To: ids.GenerateTestShortID()}, key)
		if e != nil {
			return e
		}
		for i, c := range clients {
			if _, e := c.IssueTx(ctx, t); e != nil {
				return fmt.Errorf("issue to %s: %w", urls[i], e)
			}
		}
		for i, c := range clients {
			if e = waitNonce(ctx, c, key.Address(), nonce+1); e != nil {
				return fmt.Errorf("%s: %w", urls[i], e)
			}
		}
		fmt.Fprintf(os.Stderr, "xsvm-smoke: transfer %d (nonce %d) accepted on %d nodes\n", n+1, nonce, len(urls))
	}
	return xsvmAgree(ctx, clients, urls)
}

// xsvmBlock reads one block by ID with xsvm.block. api.Client.Block cannot be
// used: it sends xsvm.lastAccepted (vms/example/xsvm/api/client.go, at least
// through AvalancheGo master of 2026-12), so it returns the tip for any ID.
func xsvmBlock(ctx context.Context, c *api.Client, id ids.ID) (*xsblock.Stateless, error) {
	reply := new(api.BlockReply)
	if err := c.Req.SendRequest(ctx, "xsvm.block", &api.BlockArgs{BlockID: id}, reply); err != nil {
		return nil, err
	}
	return xsblock.Parse(reply.BlockBytes)
}

// xsvmNodeBase returns the node's base URL of a chain endpoint URL
// (http://node:9650/ext/bc/<chain> -> http://node:9650); a base URL is
// returned unchanged.
func xsvmNodeBase(u, chainID string) string {
	return strings.TrimSuffix(strings.TrimSuffix(u, "/"), "/ext/bc/"+chainID)
}

// waitServing polls xsvm.lastAccepted until it answers, for at most 3 minutes.
func waitServing(ctx context.Context, c *api.Client) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	for {
		_, _, e := c.LastAccepted(ctx)
		if e == nil {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("last error %v: %w", e, ctx.Err())
		case <-time.After(500 * time.Millisecond):
		}
	}
}

func waitNonce(ctx context.Context, c *api.Client, addr ids.ShortID, want uint64) error {
	for {
		got, e := c.Nonce(ctx, addr)
		if e == nil && got >= want {
			return nil
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("nonce did not reach %d (last %d, %v): %w", want, got, e, ctx.Err())
		case <-time.After(250 * time.Millisecond):
		}
	}
}

// xsvmAgree compares every node's accepted chain by height, walking parents
// back from the shortest last accepted block to height 1.
func xsvmAgree(ctx context.Context, clients []*api.Client, urls []string) error {
	type tip struct {
		id     ids.ID
		height uint64
	}
	tips := make([]tip, len(clients))
	low := uint64(math.MaxUint64)
	for i, c := range clients {
		id, b, e := c.LastAccepted(ctx)
		if e != nil {
			return fmt.Errorf("%s: last accepted: %w", urls[i], e)
		}
		tips[i] = tip{id, b.Height}
		low = min(low, b.Height)
	}
	if low == 0 {
		return errors.New("a node is still at genesis")
	}
	byHeight := make([]map[uint64]ids.ID, len(clients))
	for i, c := range clients {
		byHeight[i] = map[uint64]ids.ID{}
		id, h := tips[i].id, tips[i].height
		for h >= 1 {
			b, e := xsvmBlock(ctx, c, id)
			if e != nil {
				return fmt.Errorf("%s: block %s: %w", urls[i], id, e)
			}
			if b.Height != h {
				return fmt.Errorf("%s: block %s has height %d, want %d", urls[i], id, b.Height, h)
			}
			if h <= low {
				byHeight[i][h] = id
			}
			id, h = b.ParentID, h-1
		}
	}
	for h := uint64(1); h <= low; h++ {
		for i := 1; i < len(clients); i++ {
			if byHeight[i][h] != byHeight[0][h] {
				return fmt.Errorf("height %d: %s has %s, %s has %s", h, urls[0], byHeight[0][h], urls[i], byHeight[i][h])
			}
		}
	}
	fmt.Fprintf(os.Stderr, "xsvm-smoke: %d nodes agree on heights 1..%d\n", len(clients), low)
	return nil
}
