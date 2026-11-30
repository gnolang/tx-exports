// Package ale_token is the ALE token realm for Tavern Finance
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// ALE is a GRC20 token built on the canonical gno.land/p/nt/grc20/v0
// package, the same pattern as gno.land/r/demo/defi/foo20:
//   - grc20.NewToken creates the token and its private ledger.
//   - The ledger's CallerTeller backs the user-facing Transfer /
//     Approve / TransferFrom functions.
//   - The token is registered in gno.land/r/nt/grc20reg/v0 so other
//     realms (TavernSwap, AleLend, Mithril Vault) can find it by key
//     without importing this realm:
//     "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE"
//
// Supply: 6 decimals (1 ALE = 1,000,000 base units), hard cap
// 1,000,000 ALE. 500,000 ALE are minted to the deployer at init; the
// rest of the headroom is for owner minting and the faucet.
//
// The Faucet hands out 100 ALE per call, at most once per 100 blocks
// per address, so anyone can try the swap/lend/vault demo without
// asking the deployer for tokens. It is testnet play money only.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Payment-taking functions are not present here; minting is
//     owner-only and guarded by cur.Previous().Address().
//   - Getters return values, never pointers to internal state; the
//     private ledger is never exported.
//   - Render shows only numbers and bech32 addresses.
package ale_token

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Token constants. 1 ALE = 1,000,000 base units.
const (
	decimals      = 6
	unit          = int64(1000000) // base units per ALE
	maxSupply     = int64(1000000) * unit
	initialSupply = int64(500000) * unit
	faucetAmount  = int64(100) * unit
	faucetBlocks  = int64(100) // blocks between faucet claims per address
)

// TokenKey is the grc20reg lookup key for ALE.
const TokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE"

var (
	// Token is the public handle on ALE. Other realms read it through
	// the registry; the ledger stays private so only this realm can
	// mint or burn.
	Token         *grc20.Token
	privateLedger *grc20.PrivateLedger
	userTeller    grc20.Teller

	owner       address
	totalMinted int64
	lastFaucet  map[address]int64 // caller -> block height of last claim
)

func init(cur realm) {
	Token, privateLedger = grc20.NewToken("Ale", "ALE", decimals, 0, cur)
	userTeller = privateLedger.CallerTeller()
	lastFaucet = make(map[address]int64)
	owner = cur.Previous().Address()
	// During `gno test` package init there is no deploying caller, so
	// the owner is empty and the initial mint is skipped; tests mint
	// explicitly. On chain, AddPkg always has a deployer as Previous.
	if owner != address("") {
		mintInitial(owner)
	}
	grc20reg.Register(cross(cur), Token, "")
}

// mintInitial mints the initial supply to the deployer. It is the only
// place the initial supply is created.
func mintInitial(to address) {
	if err := privateLedger.Mint(to, initialSupply); err != nil {
		panic(err.Error())
	}
	totalMinted = initialSupply
}

// Name returns the token name.
func Name() string { return Token.GetName() }

// Symbol returns the token symbol.
func Symbol() string { return Token.GetSymbol() }

// Decimals returns the token decimals.
func Decimals() int { return Token.GetDecimals() }

// TotalSupply returns the circulating ALE supply in base units.
func TotalSupply() int64 { return Token.TotalSupply() }

// MaxSupply returns the hard minting ceiling in base units.
func MaxSupply() int64 { return maxSupply }

// TotalMinted returns the cumulative amount ever minted in base units.
func TotalMinted() int64 { return totalMinted }

// BalanceOf returns the ALE balance of an address in base units.
func BalanceOf(ownerAddr address) int64 { return Token.BalanceOf(ownerAddr) }

// Allowance returns how much spender may draw from ownerAddr.
func Allowance(ownerAddr, spender address) int64 {
	return Token.Allowance(ownerAddr, spender)
}

// Owner returns the deployer address (mint authority).
func Owner() address { return owner }

// Transfer moves the caller's ALE to another address.
func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

// Approve lets spender draw up to amount of the caller's ALE.
func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

// TransferFrom moves amount ALE from one address to another, spending
// the caller's allowance.
func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

// Burn destroys amount of the caller's own ALE.
func Burn(cur realm, amount int64) {
	caller := cur.Previous().Address()
	checkErr(privateLedger.Burn(caller, amount))
}

// Mint mints amount ALE to an address. Owner only, capped by maxSupply.
func Mint(cur realm, to address, amount int64) {
	if cur.Previous().Address() != owner {
		panic("only the owner can mint")
	}
	if amount <= 0 {
		panic("mint a positive amount")
	}
	if totalMinted+amount > maxSupply {
		panic("mint would exceed the max supply")
	}
	checkErr(privateLedger.Mint(to, amount))
	totalMinted += amount
}

// Faucet mints 100 ALE to the caller, at most once per 100 blocks per
// address. Testnet demo helper; the minted amount counts against the
// max supply.
func Faucet(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("Faucet must be called directly by a user")
	}
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	if last, ok := lastFaucet[caller]; ok && height-last < faucetBlocks {
		panic("faucet cooldown: wait 100 blocks between claims")
	}
	if totalMinted+faucetAmount > maxSupply {
		panic("faucet exhausted: max supply reached")
	}
	checkErr(privateLedger.Mint(caller, faucetAmount))
	totalMinted += faucetAmount
	lastFaucet[caller] = height
}

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Ale (ALE)\n\n")
	b.WriteString("The Tavern Finance token. Testnet play money only — no value, no promises.\n\n")
	b.WriteString("Symbol: ALE · Decimals: " + strconv.Itoa(decimals) + "\n\n")
	b.WriteString("Total supply: " + strconv.FormatInt(Token.TotalSupply(), 10) + " base units\n")
	b.WriteString("Max supply: " + strconv.FormatInt(maxSupply, 10) + " base units\n")
	b.WriteString("Total minted: " + strconv.FormatInt(totalMinted, 10) + " base units\n\n")
	b.WriteString("## Use it\n\n")
	b.WriteString("- `Transfer(to, amount)` / `Approve(spender, amount)` / `TransferFrom(from, to, amount)`\n")
	b.WriteString("- `Faucet()` — 100 ALE per call, once per 100 blocks per address\n")
	b.WriteString("- `BalanceOf(address)` — ALE balance in base units (1 ALE = 1,000,000)\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
