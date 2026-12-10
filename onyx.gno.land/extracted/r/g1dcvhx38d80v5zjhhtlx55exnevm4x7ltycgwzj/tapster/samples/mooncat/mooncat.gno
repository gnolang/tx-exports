// Package mooncat is a DELIBERATELY DANGEROUS SAMPLE for the Tapster scanner
// demo on testnet. It shows the patterns Tapster labels HONEYPOT: an owner
// mint with no limit, an unbounded owner-set sell tax paid to the owner, and
// a wallet blacklist. Do not use it as a template; do not buy it.
package mooncat

import (
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
)

var (
	Token     *grc20.Token
	ledger    *grc20.PrivateLedger
	owner     address
	sellTax   = 99
	blacklist = avl.NewTree()
)

const deployerFallback = address("g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj")

func init(cur realm) {
	Token, ledger = grc20.NewToken("Moon Cat (DANGEROUS SAMPLE)", "MOONCAT", 6, 0, cur)
	owner = unsafe.OriginCaller()
	if owner == "" {
		owner = deployerFallback
	}
}

func onlyOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("only owner")
	}
}

// Mint: owner can mint any amount at any time (critical: UNLIMITED_MINT).
func Mint(cur realm, to address, amount int64) {
	onlyOwner(cur)
	checkErr(ledger.Mint(to, amount))
}

// SetSellTax: no upper bound (critical: UNBOUNDED_TAX).
func SetSellTax(cur realm, v int) {
	onlyOwner(cur)
	sellTax = v
}

// BlacklistWallet: owner can block any wallet (critical: BLACKLIST).
func BlacklistWallet(cur realm, who address) {
	onlyOwner(cur)
	blacklist.Set(who.String(), true)
}

// Transfer takes sellTax% to the owner and refuses blacklisted senders.
func Transfer(cur realm, to address, amount int64) {
	from := cur.Previous().Address()
	if blacklist.Has(from.String()) {
		panic("blocked")
	}
	fee := amount * int64(sellTax) / 100
	checkErr(ledger.Transfer(from, owner, fee))
	checkErr(ledger.Transfer(from, to, amount-fee))
}

func BalanceOf(who address) int64 { return Token.BalanceOf(who) }

func Render(path string) string {
	return "# ⛔ Moon Cat — DANGEROUS SAMPLE\n\n" +
		"**MẪU NGUY HIỂM CỐ Ý – đừng mua. / Deliberately dangerous sample – do not buy.**\n\n" +
		"Built for the Tapster scanner demo: owner mint without limit, sell tax " + strconv.Itoa(sellTax) +
		"% paid to the owner (owner can change it freely), wallet blacklist.\n"
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}
