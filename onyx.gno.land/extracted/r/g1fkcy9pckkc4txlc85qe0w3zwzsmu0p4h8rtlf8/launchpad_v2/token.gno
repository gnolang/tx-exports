package launchpad_v2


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


func TransferFrom(cur realm, symbol string, owner, to address, amount int64) {
	rec := mustToken(symbol)
	if to == cur.Address() {
		panic("launchpad: do not send tokens to the launchpad itself, use Sell")
	}
	must(rec.ledger.TransferFrom(owner, cur.Previous().Address(), to, amount))
}


func BalanceOf(symbol string, who address) int64 {
	return mustToken(symbol).token.ReadonlyTeller().BalanceOf(who)
}

func Allowance(symbol string, owner, spender address) int64 {
	return mustToken(symbol).token.ReadonlyTeller().Allowance(owner, spender)
}

func TotalSupply(symbol string) int64 {
	return mustToken(symbol).token.ReadonlyTeller().TotalSupply()
}
