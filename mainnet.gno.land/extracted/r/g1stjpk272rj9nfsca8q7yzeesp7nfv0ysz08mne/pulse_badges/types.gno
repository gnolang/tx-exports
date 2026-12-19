package pulse_badges

import (
	"gno.land/p/nt/avl/v0"
)

type PulseBadge struct {
	TokenID     uint64
	Kind        string // "gnome" | "atone" | "badger"
	Seed        string // original minter address (preserves unique traits if traded)
	Owner       address
	MintedBlock int64
}

var (
	adminAddr        address
	transfersEnabled bool
	nextTokenID      uint64
	tokens           *avl.Tree // tokenID string -> *PulseBadge
	mintedByAddr     *avl.Tree // original minter addr -> uint64 (lifetime lock)
	ownerTokens      *avl.Tree // owner addr -> []uint64
)

func init(cur realm) {
	adminAddr = cur.Previous().Address()
	if adminAddr == "" {
		adminAddr = cur.Address()
	}
	tokens = avl.NewTree()
	mintedByAddr = avl.NewTree()
	ownerTokens = avl.NewTree()
}

func Name() string   { return "IDOX Community Pulse Badges" }
func Symbol() string { return "IPULSE" }

func TransfersEnabled() bool { return transfersEnabled }

func HasMinted(addr address) bool {
	return mintedByAddr.Has(addr.String())
}
