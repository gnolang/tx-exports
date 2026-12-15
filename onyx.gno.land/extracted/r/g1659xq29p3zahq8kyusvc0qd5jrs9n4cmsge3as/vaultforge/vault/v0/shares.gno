package vault

import "chain"

func Transfer(cur realm, to address, amount int64) {
	begin()
	requireInitialized()
	if cur.Previous().Address() == Address() {
		panic("vault: reserved core shares")
	}
	if err := shareLedger.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
	reconcileShares()
	finish()
}

func Approve(cur realm, spender address, amount int64) {
	begin()
	requireInitialized()
	if cur.Previous().Address() == Address() {
		panic("vault: reserved core shares")
	}
	if err := shareLedger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
	finish()
}

func TransferFrom(cur realm, owner, to address, amount int64) {
	begin()
	requireInitialized()
	if owner == Address() || cur.Previous().Address() == Address() {
		panic("vault: reserved core shares")
	}
	if err := shareLedger.CallerTeller().TransferFrom(0, cur, owner, to, amount); err != nil {
		panic(err)
	}
	reconcileShares()
	finish()
}

func PauseRisk(cur realm) {
	requireInitialized()
	if cur.Previous().Address() != guardian {
		panic("vault: guardian only")
	}
	begin()
	riskPaused = true
	finish()
	chain.Emit("RiskPaused", "guardian", string(cur.Previous().Address()))
}

func ResumeRisk(cur realm, expectedPolicyVersion int64) {
	requireInitialized()
	if cur.Previous().Address() != guardian || expectedPolicyVersion != policyVersion {
		panic("vault: guardian or policy mismatch")
	}
	begin()
	riskPaused = false
	finish()
	chain.Emit("RiskResumed", "guardian", string(cur.Previous().Address()), "policyVersion", decimal(policyVersion))
}
