package action

// Network is a chain Bob knows how to reach: its gnoweb site, for links
// back to realm pages, and its RPC endpoint, for gnokey commands.
type Network struct {
	ChainID string
	Name    string
	Web     string // gnoweb origin, no trailing slash
	RPC     string // RPC endpoint for gnokey -remote
}

// Networks lists the chains the signing page accepts. The page keeps the
// same table and refuses any chain not in it, so a page can never point a
// wallet at an RPC endpoint of its own choosing.
var networks = []Network{
	{ChainID: "gnoland-1", Name: "gno.land", Web: "https://gno.land", RPC: "https://rpc.gno.land"},
	{ChainID: "onyx-1", Name: "Onyx testnet", Web: "https://onyx.testnets.gno.land", RPC: "https://rpc.onyx.testnets.gno.land"},
	{ChainID: "dev", Name: "Local gnodev", Web: "http://127.0.0.1:8888", RPC: "http://127.0.0.1:26657"},
}

// LookupNetwork returns the network with the given chain ID.
func LookupNetwork(chainID string) (Network, bool) {
	for _, n := range networks {
		if n.ChainID == chainID {
			return n, true
		}
	}
	return Network{}, false
}

// Networks returns the known networks.
func Networks() []Network {
	out := make([]Network, len(networks))
	copy(out, networks)
	return out
}
