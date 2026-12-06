package probe5

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudos/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var tree avl.Tree
var n int

func Ping(cur realm, to address) int {
	sent := unsafe.OriginSend()
	_ = sent
	n++
	tree.Set(strconv.Itoa(n), n)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(kudos.Denom, 0)})
	chain.Emit("Ping", "n", strconv.Itoa(n), "h", strconv.FormatInt(runtime.ChainHeight(), 10))
	return n
}

func Get() string {
	return ufmt.Sprintf("n=%d season=%d", n, kudos.SeasonOf(0))
}

func Render(path string) string { return Get() }
