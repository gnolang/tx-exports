package launchpad

// Launched tokens are plain GRC20s. Their ledger lives in this realm, so the
// usual transfer, approve and transferFrom calls are exposed here, keyed by
// symbol. Every call acts for the caller and for nobody else.

// Transfer sends amount token units from the caller to `to`.
func Transfer(cur realm, symbol string, to address, amount int64) {
	rec := mustToken(symbol)
	if to == cur.Address() {
		panic("launchpad: do not send tokens to the launchpad itself, use Sell")
	}
	must(rec.ledger.Transfer(cur.Previous().Address(), to, amount))
}

// Approve lets spender move up to amount of the caller's tokens.
func Approve(cur realm, symbol string, spender address, amount int64) {
	rec := mustToken(symbol)
	must(rec.ledger.Approve(cur.Previous().Address(), spender, amount))
}

// TransferFrom moves tokens from owner to `to`, spending the caller's
// allowance.
func TransferFrom(cur realm, symbol string, owner, to address, amount int64) {
	rec := mustToken(symbol)
	if to == cur.Address() {
		panic("launchpad: do not send tokens to the launchpad itself, use Sell")
	}
	must(rec.ledger.TransferFrom(owner, cur.Previous().Address(), to, amount))
}

// BalanceOf returns who's balance of token symbol.
func BalanceOf(symbol string, who address) int64 {
	return mustToken(symbol).token.ReadonlyTeller().BalanceOf(who)
}

// Allowance returns what spender may still move from owner.
func Allowance(symbol string, owner, spender address) int64 {
	return mustToken(symbol).token.ReadonlyTeller().Allowance(owner, spender)
}

// TotalSupply returns the fixed supply of token symbol.
func TotalSupply(symbol string) int64 {
	return mustToken(symbol).token.ReadonlyTeller().TotalSupply()
}
