package probea

import (
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Probe A", "PROBEA", 0, 0, cur)
	grc20reg.Register(cross(cur), Token, "")
}

func Render(path string) string {
	return "probe a: token registered in grc20reg"
}
