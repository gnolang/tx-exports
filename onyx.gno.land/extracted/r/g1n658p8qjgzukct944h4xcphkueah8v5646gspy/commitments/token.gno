// SPDX-License-Identifier: MIT

package commitments

import "gno.land/p/nt/grc20/v0"

// Mint sends test deposit tokens to the caller. This is a faucet for the
// testnet token. It is capped per call. The tokens are a commitment deposit
// inside this realm, not a claim on anything off chain.
func Mint(cur realm, amount int64) {
	mustReady()
	if amount <= 0 || amount > MaxMint {
		panic("mint amount")
	}
	must(ledger.Mint(callerOf(cur), amount))
}

// Transfer moves the caller's test deposit tokens.
func Transfer(cur realm, to address, amount int64) {
	mustReady()
	must(userTeller(cur).Transfer(0, cur, to, amount))
}

// Approve lets spender pull the caller's tokens. Joining a pool requires an
// approval of the escrow address for at least the deposit.
func Approve(cur realm, spender address, amount int64) {
	mustReady()
	must(userTeller(cur).Approve(0, cur, spender, amount))
}

// TransferFrom moves tokens using the caller's allowance.
func TransferFrom(cur realm, from, to address, amount int64) {
	mustReady()
	must(userTeller(cur).TransferFrom(0, cur, from, to, amount))
}

func userTeller(cur realm) grc20.Teller {
	return ledger.ImpersonateTeller(callerOf(cur))
}
