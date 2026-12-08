package xanpad_token_v2_cendra

// Xanpad token template — one GRC20 realm per launched token.
//
// This file is a TEMPLATE. The deployer (deploy/deploy-xanpad.py)
// copies it per launch and substitutes three exact lines:
//   grc20.NewToken("Xanpad Test Token", "TEST", ...) — name + symbol
//   const TokenKey = "gno.land/r/.../xanpad_token.TEST" — grc20reg key
//   const poolPath = "gno.land/r/.../xanpad_pool_test" — pool realm path
// The template's own defaults describe a test token so the package
// still passes `gno test` unmodified.
//
// Model: tavern-dice's ale_token (CallerTeller pattern — the teller
// derives the caller from the realm context, so no function takes an
// explicit origin address and nobody can spend someone else's tokens).
//
// Economics: 6 decimals, fixed supply of 1,000,000,000 whole tokens
// (1e15 base units), minted once at deploy to the bonding-curve pool
// realm. No faucet, no further minting, no burn entry point — the
// supply can never grow after deploy.

import (
	"chain"
	"strconv"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// TokenKey is the grc20reg lookup key for this token, substituted
// per launch by the deployer.
const TokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_v2_cendra.CENDRA"

// poolPath is the bonding-curve pool realm that receives the full
// supply at deploy, substituted per launch by the deployer.
const poolPath = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_pool_v2_cendra"

const decimals = 6

// supply is the fixed total supply in base units:
// 1,000,000,000 whole tokens * 10^6.
const supply = 1_000_000_000_000_000

var (
	Token         *grc20.Token
	privateLedger *grc20.PrivateLedger
	userTeller    grc20.Teller
	owner         address
	totalMinted   int64
)

func init(cur realm) {
	// Save the deployer (the realm itself at deploy time) as owner.
	// Only init() ever sees cur.Previous() as the deployer.
	owner = cur.Previous().Address()
	Token, privateLedger = grc20.NewToken("Cendrawasih", "CENDRA", decimals, 0, cur)
	userTeller = privateLedger.CallerTeller()
	mintInitial(chain.PackageAddress(poolPath))
	// Register in grc20reg so the pool realm can resolve this token
	// via grc20reg.MustGet(TokenKey). WITHOUT this, the pool's
	// token() panics and every Buy/Sell fails — the token would be
	// a GRC20 nobody can trade. (Same pattern as ale_token.)
	grc20reg.Register(cross(cur), Token, "")
}

// mintInitial mints the fixed supply to the pool realm. It runs once
// from init(); there is no other mint entry point.
func mintInitial(poolAddr address) {
	if err := privateLedger.Mint(poolAddr, supply); err != nil {
		panic(err.Error())
	}
	totalMinted = supply
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Name returns the token's display name.
func Name() string {
	return Token.GetName()
}

// Symbol returns the token's symbol.
func Symbol() string {
	return Token.GetSymbol()
}

// Decimals returns the token's decimals (6).
func Decimals() int {
	return Token.GetDecimals()
}

// TotalSupply returns the fixed total supply in base units (1e15).
func TotalSupply() int64 {
	return Token.TotalSupply()
}

// TotalMinted returns how many base units were ever minted (== supply).
func TotalMinted() int64 {
	return totalMinted
}

// BalanceOf returns the balance of an address in base units.
func BalanceOf(addr address) int64 {
	return Token.BalanceOf(addr)
}

// Allowance returns how much spender may draw from owner.
func Allowance(ownerAddr, spender address) int64 {
	return Token.Allowance(ownerAddr, spender)
}

// Owner returns the deployer address saved at init.
func Owner() address {
	return owner
}

// PoolAddress returns the pool realm's address (the supply holder).
func PoolAddress() address {
	return chain.PackageAddress(poolPath)
}

// Transfer moves the caller's tokens to another address.
func Transfer(cur realm, to address, amount int64) {
	checkErr(userTeller.Transfer(0, cur, to, amount))
}

// Approve lets spender draw up to amount of the caller's tokens.
func Approve(cur realm, spender address, amount int64) {
	checkErr(userTeller.Approve(0, cur, spender, amount))
}

// TransferFrom moves amount tokens from one address to another,
// spending the caller's allowance (the caller is the spender).
func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(userTeller.TransferFrom(0, cur, from, to, amount))
}

// Render shows the token's identity, supply (in whole tokens) and
// the pool that holds it. No user-supplied text is rendered.
func Render(path string) string {
	str := ""
	str += "# " + Name() + " ($" + Symbol() + ")\n\n"
	str += "* **Decimals**: " + strconv.Itoa(Decimals()) + "\n"
	str += "* **Total supply**: " + whole(supply) + "\n"
	str += "* **Pool (supply holder)**: " + PoolAddress().String() + "\n"
	str += "* **Minting**: fixed at deploy, no further minting\n"
	str += "* **Xanpad token — trade it on the Xanpad bonding curve.**\n"
	return str
}

// whole renders a base-unit amount as whole tokens with commas.
func whole(amount int64) string {
	wholePart := amount / 1_000_000
	fracPart := amount % 1_000_000
	s := ""
	if wholePart == 0 {
		s = "0"
	} else {
		for wholePart > 0 {
			if s != "" {
				s = "," + s
			}
			group := wholePart % 1000
			wholePart /= 1000
			if wholePart > 0 {
				s = pad3(group) + s
			} else {
				s = strconv.FormatInt(group, 10) + s
			}
		}
	}
	if fracPart == 0 {
		return s
	}
	frac := strconv.FormatInt(fracPart, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	return s + "." + frac
}

// pad3 renders a 0-999 group as exactly three digits.
func pad3(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 3 {
		s = "0" + s
	}
	return s
}
