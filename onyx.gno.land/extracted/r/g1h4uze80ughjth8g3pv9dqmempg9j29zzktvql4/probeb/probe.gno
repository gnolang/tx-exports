package probeb

import (
	"gno.land/p/nt/grc20/v0"
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Probe B", "PROBEB", 0, 0, cur)
}

func Render(path string) string {
	return "probe b: token not registered"
}
