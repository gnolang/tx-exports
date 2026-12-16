// Package mprobeb is a throwaway probe: coins and an NFT ledger.
package mprobeb

import (
	"chain"
	"chain/banker"
	"strconv"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
)

var (
	ledger *grc721.PrivateLedger
	n      int
)

func init(cur realm) {
	_, ledger = grc721.NewToken("Probe", "PROBE", seqid.ID(1), cur)
}

func Mint(cur realm) {
	n++
	if err := ledger.Mint(cur.Previous().Address(), grc721.TokenID(strconv.Itoa(n))); err != nil {
		panic(err)
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), cur.Previous().Address(), chain.Coins{chain.NewCoin("ugnot", 1)})
}

func Render(path string) string { return "probe b" }
