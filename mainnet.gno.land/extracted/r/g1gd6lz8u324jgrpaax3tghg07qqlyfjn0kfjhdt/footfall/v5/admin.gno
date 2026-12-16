package footfall

import (
	"chain/runtime"
	"strings"
)

// Admin is the address that deploys Footfall. It can add and remove attestors,
// revoke snapshots, and attest like an attestor, including the suspension a
// proven dispute brings (see Suspension). For local development with gnodev,
// swap in the test1 key: g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5.
const Admin address = "g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt"

// HomeNetwork is the network this realm is deployed on, read from the chain
// ID, so the same code runs on Onyx and on mainnet. Realms on it can be
// registered by their namespace owner; Badge reads from it by default.
var HomeNetwork = homeNetwork()

// homeNetwork names the chain this realm runs on.
func homeNetwork() string {
	return networkName(runtime.ChainID())
}

// networkName maps a chain ID to a network name: "mainnet" for gnoland-1,
// "onyx" for onyx-1 and for "dev", the chain ID of gno test and gnodev, which
// run Footfall as on the testnet. Any other chain is named by its chain ID,
// lowercased, or "unknown" if that is not a valid network name.
func networkName(chainID string) string {
	switch chainID {
	case "gnoland-1":
		return "mainnet"
	case "onyx-1", "dev":
		return "onyx"
	}
	n := strings.ToLower(chainID)
	if validateNetwork(n) != "" {
		return "unknown"
	}
	return n
}
