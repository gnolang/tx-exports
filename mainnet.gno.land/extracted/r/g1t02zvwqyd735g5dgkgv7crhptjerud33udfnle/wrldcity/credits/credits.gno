// Package credits is the in-game currency, a GRC20 token called City Credits
// (CRED, whole numbers only).
//
// Players cannot transfer or approve credits themselves: the token's ledger is
// private to this realm and no public Transfer/Approve exists. Credits change
// hands only when the game realms say so:
//
//   - Mint: only the city realm (job payouts).
//   - Move: only the city realm (licences, upgrades) and the market realm
//     (car purchases). The calling realm has already checked that the player
//     who signed the transaction is the one paying.
//
// The treasury is the city realm's own address.
package credits

import (
	"chain"
	"strconv"
	"strings"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/p/nt/grc20/v0"
)

var (
	token  *grc20.Token         // read-only view: name, supply, balances
	ledger *grc20.PrivateLedger // write access; never exported
)

func init(cur realm) {
	token, ledger = grc20.NewToken("City Credits", "CRED", 0, 0, cur)
}

// ---------------------------------------------------------------------------
// Reads (anyone)

func Name() string       { return token.GetName() }
func Symbol() string     { return token.GetSymbol() }
func Decimals() int      { return token.GetDecimals() }
func TotalSupply() int64 { return token.TotalSupply() }
func Treasury() address  { return chain.PackageAddress(cfg.CityPath) }
func Holders() int       { return token.KnownAccounts() }

// BalanceOf returns the credits held by addr (0 if none).
func BalanceOf(addr address) int64 { return token.BalanceOf(addr) }

// ---------------------------------------------------------------------------
// Writes (game realms only)

// Mint creates amount new credits for `to`. Only the city realm may call it.
func Mint(cur realm, to address, amount int64) {
	requireCaller(cur, cfg.CityPath)
	if amount <= 0 {
		panic("ERR_AMOUNT: amount must be positive")
	}
	if !to.IsValid() {
		panic("ERR_BAD_ARG: invalid address")
	}
	if err := ledger.Mint(to, amount); err != nil {
		panic("ERR_AMOUNT: " + err.Error())
	}
}

// Move transfers amount credits from `from` to `to`. Only the city and market
// realms may call it; they are responsible for checking that `from` is the
// player who signed the transaction.
func Move(cur realm, from, to address, amount int64) {
	requireCaller(cur, cfg.CityPath, cfg.MarketPath)
	if amount <= 0 {
		panic("ERR_AMOUNT: amount must be positive")
	}
	if !from.IsValid() || !to.IsValid() {
		panic("ERR_BAD_ARG: invalid address")
	}
	if from == to {
		panic("ERR_BAD_ARG: from and to are the same")
	}
	if token.BalanceOf(from) < amount {
		panic("ERR_FUNDS: not enough credits")
	}
	if err := ledger.Transfer(from, to, amount); err != nil {
		panic("ERR_FUNDS: " + err.Error())
	}
}

// requireCaller panics unless the realm that called this crossing function is
// one of the allowed package paths. cur.Previous() is filled in by the VM and
// cannot be forged by the caller.
func requireCaller(cur realm, allowed ...string) {
	caller := cur.Previous().PkgPath()
	for _, p := range allowed {
		if caller == p {
			return
		}
	}
	panic("ERR_FORBIDDEN: only game realms may move credits")
}

// ---------------------------------------------------------------------------
// gnoweb dashboard

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# City Credits (CRED)\n\n")
	b.WriteString("In-game currency. Earned by working jobs in the city; spent on cars, licences and upgrades.\n")
	b.WriteString("Players cannot transfer credits directly.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Total supply | " + strconv.FormatInt(TotalSupply(), 10) + " |\n")
	b.WriteString("| Holders | " + strconv.Itoa(Holders()) + " |\n")
	b.WriteString("| Treasury | " + strconv.FormatInt(BalanceOf(Treasury()), 10) + " |\n")
	b.WriteString("| Treasury address | `" + Treasury().String() + "` |\n")
	return b.String()
}
