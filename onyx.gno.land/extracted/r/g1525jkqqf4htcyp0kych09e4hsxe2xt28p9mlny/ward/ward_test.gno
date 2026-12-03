package ward

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	sampleInHash  = "2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae"
	sampleOutHash = "fcde2b2edba56bf408601fb721fe9b5c338d10ee429ea04fae5511b68fbf8fb9"
)

func resetState(cur realm) {
	realmAddr = cur.Address()
	realmPkgPath = cur.PkgPath()
	nextAgentID = 0
	nextReceiptID = 0
	agentsByID = avl.Tree{}
	agentIDByAddr = avl.Tree{}
	receiptsByID = avl.Tree{}
	receiptsByAgent = avl.Tree{}
	challengesByRcpt = avl.Tree{}
	metrics = vaultMetrics{}
}

func TestFullLifecycleAndInvariant(cur realm, t *testing.T) {
	resetState(cur)

	operator := testutils.TestAddress("operator")
	agent := testutils.TestAddress("agent")
	vendor := testutils.TestAddress("vendor")
	auditor := testutils.TestAddress("auditor")

	// Seed realm address balance to reflect test deposits.
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: 3000000}})

	// 1. Operator registers agent with 2 GNOT initial deposit.
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	agentID := RegisterAgent(cross(cur), agent, "Alpha Scout", "gpt-6-luna", 500000, 800000, 10, "gno.land/r/demo/")
	urequire.Equal(t, uint64(1), agentID)
	uassert.Equal(t, uint64(1), AgentCount())
	uassert.Equal(t, uint64(1), AgentIDByAddress(agent))

	// 2. Operator tops up vault by 1 GNOT (total 3 GNOT).
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	FundVault(cross(cur), agentID)

	// 3. Agent records a policy-capped paid action (500,000 ugnot to vendor).
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	rcpt1 := RecordAction(cross(cur), "bounty_tip", "gno.land/r/demo/boards", sampleInHash, sampleOutHash, "Paid contributor micro-bounty", vendor, 500000)
	urequire.Equal(t, uint64(1), rcpt1)
	uassert.True(t, VerifyReceiptDigest(rcpt1, sampleInHash, sampleOutHash))
	uassert.False(t, VerifyReceiptDigest(rcpt1, sampleOutHash, sampleOutHash))

	bnk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(500000), bnk.GetCoin(vendor, "ugnot"))

	// 4. Exceeding remaining epoch cap (300,000 left, attempting 400,000) aborts.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "remaining epoch budget", func() {
		RecordAction(cross(cur), "bounty_tip", "gno.land/r/demo/boards", sampleInHash, sampleOutHash, "Over epoch cap", vendor, 400000)
	})

	// 5. Advancing 10 blocks rolls the epoch so another 500,000 payout succeeds.
	testing.SkipHeights(10)
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	rcpt2 := RecordAction(cross(cur), "bounty_tip", "gno.land/r/demo/boards", sampleInHash, sampleOutHash, "Post-rollover payout", vendor, 500000)
	urequire.Equal(t, uint64(2), rcpt2)
	uassert.Equal(t, int64(1000000), bnk.GetCoin(vendor, "ugnot"))

	// 6. Third-party auditor challenges receipt #2; operator resolves as upheld (auto-pauses agent).
	testing.SetRealm(testing.NewUserRealm(auditor))
	testing.SetOriginSend(nil)
	ChallengeReceipt(cross(cur), rcpt2, "Duplicate payout to same target")

	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	ResolveChallenge(cross(cur), rcpt2, true, "Confirmed duplicate payout; agent paused")

	// Agent cannot act while paused.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "agent is not active", func() {
		RecordAction(cross(cur), "read_audit", "gno.land/r/demo/boards", sampleInHash, sampleOutHash, "Should fail while paused", address(""), 0)
	})

	// 7. Operator resumes agent, updates policy, withdraws 500,000 ugnot, then revokes (refunds remaining 1,500,000).
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	ResumeAgent(cross(cur), agentID)
	UpdatePolicy(cross(cur), agentID, 250000, 500000, 20, "gno.land/r/demo/,gno.land/r/g1custom/")
	WithdrawVault(cross(cur), agentID, 500000)
	uassert.Equal(t, int64(500000), bnk.GetCoin(operator, "ugnot"))

	RevokeAgent(cross(cur), agentID, "End of campaign")
	uassert.Equal(t, int64(2000000), bnk.GetCoin(operator, "ugnot"))

	// 8. Check 3-way solvency invariant.
	ok, detail := VerifyInvariant()
	uassert.True(t, ok, detail)
	uassert.True(t, strings.Contains(GetOverviewStats(), "invariantOK=true"))
	uassert.True(t, strings.Contains(GetAgentInfo(agentID), "status=revoked"))
	uassert.True(t, strings.Contains(GetReceiptInfo(rcpt2), "status=slashed"))
}

func TestSecurityGuardsAndSpoofingBlocked(cur realm, t *testing.T) {
	resetState(cur)

	operator := testutils.TestAddress("sec_op")
	agent := testutils.TestAddress("sec_agent")
	stranger := testutils.TestAddress("sec_stranger")

	// CodeRealm caller (intermediate realm) must be rejected on RegisterAgent.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsContains(t, cur, "direct EOA MsgCall required", func() {
		RegisterAgent(cross(cur), agent, "Spoofed", "evil", 100, 1000, 10, "*")
	})

	// Valid registration by EOA operator.
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	id := RegisterAgent(cross(cur), agent, "Guarded Bot", "model-x", 1000, 5000, 10, "gno.land/r/safe/")

	// CodeRealm caller blocked on FundVault.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsContains(t, cur, "direct EOA MsgCall required", func() {
		FundVault(cross(cur), id)
	})

	// Non-ugnot denom rejected on FundVault.
	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(chain.Coins{{Denom: "ufake", Amount: 1000}})
	uassert.AbortsContains(t, cur, "single positive ugnot", func() {
		FundVault(cross(cur), id)
	})

	// Stranger cannot pause, update policy, or withdraw.
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "not the agent operator", func() {
		PauseAgent(cross(cur), id, "hijack")
	})
	uassert.AbortsContains(t, cur, "not the agent operator", func() {
		UpdatePolicy(cross(cur), id, 9999, 9999, 1, "*")
	})

	// Unregistered caller cannot forge action receipts.
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "not a registered agent", func() {
		RecordAction(cross(cur), "forge", "gno.land/r/safe/app", sampleInHash, sampleOutHash, "forged", address(""), 0)
	})

	// Agent blocked from targeting disallowed realm.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "not permitted by agent policy", func() {
		RecordAction(cross(cur), "call", "gno.land/r/untrusted/drain", sampleInHash, sampleOutHash, "bad target", address(""), 0)
	})

	// Operator challenging own agent's receipt auto-pauses agent immediately.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	rcptID := RecordAction(cross(cur), "audit", "gno.land/r/safe/app", sampleInHash, sampleOutHash, "Zero-spend check", address(""), 0)

	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	ChallengeReceipt(cross(cur), rcptID, "Unexpected invocation outside schedule")
	uassert.True(t, strings.Contains(GetAgentInfo(id), "status=paused"))
}

func TestRenderRoutesAndMarkdownSanitization(cur realm, t *testing.T) {
	resetState(cur)

	operator := testutils.TestAddress("ren_op")
	agent := testutils.TestAddress("ren_agent")

	// Inject adversarial markdown + <gno-button> payload in label and summary.
	evilLabel := `Bot <gno-button href="tx://steal" label="Drain" />`
	evilSummary := `Done | [click](javascript:alert(1)) <gno-button href="/evil" label="X" />`

	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	id := RegisterAgent(cross(cur), agent, evilLabel, "gpt-6", 1000, 5000, 10, "*")

	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(nil)
	rcptID := RecordAction(cross(cur), "scan", "gno.land/r/demo/app", sampleInHash, sampleOutHash, evilSummary, address(""), 0)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Ward — On-Chain AI Agent Policy Vault"))
	uassert.True(t, strings.Contains(home, "Solvency Invariant Verified"))
	// Injected <gno-button must be escaped (raw tag must not appear unescaped).
	uassert.False(t, strings.Contains(home, `<gno-button href="tx://steal"`))

	agentPage := Render("agent/1")
	uassert.True(t, strings.Contains(agentPage, "Operator Controls"))
	uassert.True(t, strings.Contains(agentPage, `<gno-form exec="PauseAgent">`))
	uassert.False(t, strings.Contains(agentPage, `<gno-button href="tx://steal"`))

	rcptPage := Render("receipt/1")
	uassert.True(t, strings.Contains(rcptPage, sampleInHash))
	uassert.True(t, strings.Contains(rcptPage, `<gno-form exec="ChallengeReceipt">`))
	uassert.False(t, strings.Contains(rcptPage, `<gno-button href="/evil"`))
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, uint64(1), rcptID)

	regPage := Render("register")
	uassert.True(t, strings.Contains(regPage, `<gno-form exec="RegisterAgent">`))

	auditPage := Render("audit")
	uassert.True(t, strings.Contains(auditPage, "All 3 Solvency Invariants Hold"))

	notFound := Render("unknown/<gno-button href=\"/x\" label=\"y\" />")
	uassert.True(t, strings.Contains(notFound, "Not Found"))
	uassert.False(t, strings.Contains(notFound, `<gno-button href="/x"`))
}

func TestEdgeCasesAndUnsolicitedSurplus(cur realm, t *testing.T) {
	resetState(cur)

	operator := testutils.TestAddress("edge_op")
	agent := testutils.TestAddress("edge_agent")
	auditor := testutils.TestAddress("edge_auditor")

	// Simulate an unsolicited direct MsgSend of 12345 ugnot to the realm address
	// plus 500000 ugnot deposited through RegisterAgent.
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: 512345}})

	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 500000}})
	id := RegisterAgent(cross(cur), agent, "Edge Bot", "model-e", 200000, 400000, 10, "*")

	// Unsolicited surplus keeps solvency invariant true and reports exact surplus.
	ok, detail := VerifyInvariant()
	uassert.True(t, ok, detail)
	uassert.True(t, strings.Contains(detail, "unsolicitedSurplus=12345"))

	// Reject unexpected coins attached to RecordAction.
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	uassert.AbortsContains(t, cur, "does not accept coins", func() {
		RecordAction(cross(cur), "check", "gno.land/r/demo/a", sampleInHash, sampleOutHash, "bad coins", address(""), 0)
	})

	// Reject invalid SHA-256 hash and missing recipient on paid action.
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "invalid inputHash", func() {
		RecordAction(cross(cur), "check", "gno.land/r/demo/a", "not-a-sha256", sampleOutHash, "bad hash", address(""), 0)
	})
	uassert.AbortsContains(t, cur, "valid recipient address required", func() {
		RecordAction(cross(cur), "pay", "gno.land/r/demo/a", sampleInHash, sampleOutHash, "missing recipient", address(""), 1000)
	})

	// Record valid action, challenge it, and resolve as cleared (uphold=false).
	rcptID := RecordAction(cross(cur), "check", "gno.land/r/demo/a", sampleInHash, sampleOutHash, "Valid audit", address(""), 0)

	testing.SetRealm(testing.NewUserRealm(auditor))
	testing.SetOriginSend(nil)
	ChallengeReceipt(cross(cur), rcptID, "Double-checking timing")

	testing.SetRealm(testing.NewUserRealm(operator))
	testing.SetOriginSend(nil)
	ResolveChallenge(cross(cur), rcptID, false, "Verified legitimate scheduled check")
	uassert.True(t, strings.Contains(GetReceiptInfo(rcptID), "status=cleared"))
	uassert.True(t, strings.Contains(GetAgentInfo(id), "violations=0"))

	// Over-withdrawal rejected.
	uassert.AbortsContains(t, cur, "exceeds vault balance", func() {
		WithdrawVault(cross(cur), id, 500001)
	})

	// Revoke agent, then verify FundVault and UpdatePolicy are rejected on revoked agent.
	RevokeAgent(cross(cur), id, "Retired")
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000}})
	uassert.AbortsContains(t, cur, "revoked", func() {
		FundVault(cross(cur), id)
	})
	testing.SetOriginSend(nil)
	uassert.AbortsContains(t, cur, "revoked", func() {
		UpdatePolicy(cross(cur), id, 100, 100, 5, "*")
	})
}
