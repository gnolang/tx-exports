package latido

import (
	"chain/runtime"
	"time"
)

// Call runtime.AssertOriginCall directly at each entry point, before
// passing the authenticated immediate caller to internal helpers.
func requireAdmin(caller address) {
	if caller != admin {
		panic("latido: admin required")
	}
}

func chainID() string {
	return runtime.ChainID()
}

func blockTime() int64 {
	return time.Now().Unix()
}
