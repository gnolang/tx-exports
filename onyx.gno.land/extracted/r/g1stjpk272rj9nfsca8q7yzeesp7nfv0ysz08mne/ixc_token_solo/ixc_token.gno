package ixc_token_solo

import (
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const GovDAOPath = "gno.land/r/gov/dao"

var (
	token        *grc20.Token
	ledger       *grc20.PrivateLedger
	govAddr      address
	cdpRealmPath string
	totalMinted  int64
	totalBurned  int64
)

func init(cur realm) {
	govAddr = cur.Previous().Address()
	if govAddr == "" {
		govAddr = cur.Address()
	}
	token, ledger = grc20.NewToken("Idox Credit", "IXC", 6, seqid.ID(1), cur)
	grc20reg.Register(cross(cur), token, "")
}

func isGov(cur realm) bool {
	return cur.Previous().PkgPath() == GovDAOPath || cur.Previous().Address() == govAddr
}

func GovSetCDPRealm(cur realm, path string) {
	if !isGov(cur) {
		panic("unauthorized: GovDAO required")
	}
	if cdpRealmPath != "" {
		panic("cdpRealmPath is permanently locked")
	}
	if path == "" {
		panic("cdpRealmPath cannot be empty")
	}
	cdpRealmPath = path
}

func Mint(cur realm, to address, amount int64) {
	if cdpRealmPath == "" || cur.Previous().PkgPath() != cdpRealmPath {
		panic("unauthorized: only idox_cdp may mint IXC")
	}
	if amount <= 0 {
		panic("mint amount must be positive")
	}
	if err := ledger.Mint(to, amount); err != nil {
		panic(err)
	}
	totalMinted += amount
}

func Burn(cur realm, from address, amount int64) {
	if cdpRealmPath == "" || cur.Previous().PkgPath() != cdpRealmPath {
		panic("unauthorized: only idox_cdp may burn IXC")
	}
	if amount <= 0 {
		panic("burn amount must be positive")
	}
	if err := ledger.Burn(from, amount); err != nil {
		panic(err)
	}
	totalBurned += amount
}

func BalanceOf(owner address) int64 { return token.BalanceOf(owner) }
func TotalSupply() int64            { return token.TotalSupply() }

func Render(path string) string {
	return ufmt.Sprintf(
		"# $IXC — Idox Credit\n\n- **Active Supply:** %d uixc\n- **Total Minted:** %d uixc\n- **Total Burned:** %d uixc\n- **Authorized CDP:** `%s`\n",
		TotalSupply(), totalMinted, totalBurned, cdpRealmPath,
	)
}
