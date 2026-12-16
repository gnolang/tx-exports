// Package ethclient (v2) is the Ethereum light-client realm of Spectre on gno
// for chains with 512-member sync committees (Sepolia, mainnet): it registers
// client type "spectre" (ids "spectre-N", as on AtomOne) with the Router realm
// and keeps one gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ethclient Client per client id, verified
// with gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ethgroth16/v2's keys. It is gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ethclient
// (committee size 4, devnet keys) with the other verifier: a deployed package
// cannot change its imports, so the keys get their own realm path. Deploy one of
// the two per network. Only the router may call it.
package ethclient

import (
	"errors"

	"gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ethclient"
	"gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ethgroth16/v2"
	"gno.land/p/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/ibc"
	"gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/router"
)

const (
	ClientType = "spectre"
	routerPath = "gno.land/r/g1k0mme0wv97cu6l9p9l9wn7l2czqq8sxu7mdyea/v3/spectre/router"
)

// LightClient implements ibc.LightClient.
type LightClient struct{}

var clients = map[string]*ethclient.Client{}

func init(cur realm) {
	router.RegisterLightClient(cross(cur), ClientType, &LightClient{})
}

func assertRouter(cur realm) {
	if cur.Previous().PkgPath() != routerPath {
		panic("caller is not the router")
	}
}

func get(clientID string) *ethclient.Client {
	c, ok := clients[clientID]
	if !ok {
		panic("unknown client " + clientID)
	}
	return c
}

func (*LightClient) Initialize(cur realm, clientID string, clientState, consensusState []byte) error {
	assertRouter(cur)
	if _, ok := clients[clientID]; ok {
		return errors.New("ethclient: client already exists")
	}
	c, err := ethclient.Initialize(ethgroth16.Verifier{}, clientState, consensusState)
	if err != nil {
		return err
	}
	clients[clientID] = c
	return nil
}

func (*LightClient) UpdateState(cur realm, clientID string, clientMsg []byte) error {
	assertRouter(cur)
	return get(clientID).Update(clientMsg)
}

// Status is always Active: misbehaviour freezing is not implemented (as the
// router's other light clients, no misbehaviour messages exist yet).
func (*LightClient) Status(cur realm, clientID string) string {
	get(clientID)
	return ibc.Active
}

func (*LightClient) LatestHeight(cur realm, clientID string) uint64 {
	return get(clientID).LatestSlot
}

// TimestampAtHeight returns the execution timestamp stored at slot, in nanoseconds.
func (*LightClient) TimestampAtHeight(cur realm, clientID string, height uint64) (uint64, error) {
	ts, err := get(clientID).TimestampAtHeight(height)
	return ts * 1000000000, err
}

func (*LightClient) VerifyMembership(cur realm, clientID string, height uint64, proof []byte, path [][]byte, value []byte) error {
	assertRouter(cur)
	return get(clientID).VerifyMembership(height, proof, path, value)
}

func (*LightClient) VerifyNonMembership(cur realm, clientID string, height uint64, proof []byte, path [][]byte) error {
	assertRouter(cur)
	return get(clientID).VerifyNonMembership(height, proof, path)
}

// Read-only getters for relayers. They are not crossing functions, so
// vm/qeval can call them; an unknown client id returns 0.

// LatestSlot returns the client's latest finalized slot.
func LatestSlot(clientID string) uint64 {
	c, ok := clients[clientID]
	if !ok {
		return 0
	}
	return c.LatestSlot
}

// LatestCommitteePeriod returns the highest period with a registered sync
// committee (a finality signed past it needs a rotation first).
func LatestCommitteePeriod(clientID string) uint64 {
	c, ok := clients[clientID]
	if !ok {
		return 0
	}
	var max uint64
	for p := range c.Committees {
		if p > max {
			max = p
		}
	}
	return max
}
