package leash

// callerUser authenticates the immediate caller. A realm in between (relay/phishing realm)
// is rejected even if the transaction's origin signer is the agent.
// cur.Previous() replaces runtime.PreviousRealm() on v1.8.1-rc.1 (env-notes §2.1).
func callerUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic(ErrNotUser)
	}
	return prev.Address()
}

// callerUserCall is the stricter check for DEPOSIT paths (Create, TopUp): only a direct
// MsgCall from an EOA, never a MsgRun ephemeral realm, which could pre-consume the
// OriginSend envelope. Approved decision, env-notes §5.1.
func callerUserCall(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNotUser)
	}
	return prev.Address()
}

func mustOwner(cur realm, m *Mandate) {
	if callerUser(cur) != m.Owner {
		panic(ErrNotOwner)
	}
}
