package bank

// The v2 bank's whole admin surface: one pause key, no parameter setters and
// no reserve withdrawal.
//
// The key is the deployer literal (alice), the same direct-call rule the
// oracle and the demo vault use. It cannot mint WUSD, move collateral or move
// the reserve. Pausing stops new risk only; exits and savings stay open
// (repay-in-GNOT still needs a fresh price).

import "chain"

var admin = address("g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh")

// assertAdmin panics unless the caller is the admin signing directly. A realm
// must not be able to pass its user's identity along (confused deputy).
func assertAdmin(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank v2: admin functions require a direct user call")
	}
	if caller.Address() != admin {
		panic("bank v2: caller is not the admin")
	}
}

// Admin exposes the pause key so anyone can check it without reading source.
func Admin() address {
	return admin
}

// Paused reports whether new risk is stopped.
func Paused() bool {
	return pausedFlag
}

// Pause stops or resumes new risk. It cannot move funds or change a parameter.
func Pause(cur realm, stop bool) {
	assertAdmin(cur)
	refuseSentCoins("Pause")
	if pausedFlag == stop {
		return
	}
	pausedFlag = stop
	state := "false"
	if stop {
		state = "true"
	}
	chain.Emit(PauseEvent, "paused", state, "by", admin.String())
}
