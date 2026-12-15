package footfall

import "chain/runtime"

// Admin is the address that deploys Footfall. It can add and remove attestors,
// revoke snapshots, and can always attest. For local development with gnodev,
// swap in the test1 key: g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5.
const Admin address = "g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt"

// HomeNetwork is the network this realm is deployed on, read from the chain
// ID, so the same code runs on Onyx and on mainnet. Realms on it can be
// registered by their namespace owner; Badge reads from it by default.
var HomeNetwork = homeNetwork()

func homeNetwork() string {
	if runtime.ChainID() == "gnoland-1" {
		return "mainnet"
	}
	return "onyx"
}
