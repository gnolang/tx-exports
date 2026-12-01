package steward

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward/policy"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const attacker = address("g16dverxg6s6vzha89k22c3zusx6sug5ycjyjq2j")

func TestSecurity_NonEOADepositRejected(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	// Simulates a maketx run ephemeral realm or intermediate code realm trying
	// to spoof OriginSend() without actually landing coins at steward.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/ephemeral"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 999999)))
	defer clearOriginSend()

	assertPanicsMsg(t, "direct user call", func() {
		CreateVault(cross(cur), "Phantom Vault", guardA, 10)
	})
}

func TestSecurity_SolvencyAndUnsupportedDenomRejected(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	// Set OriginSend WITHOUT issuing coins to steward (underfunded bank check).
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DenomUgnot, 5000)))
	assertPanicsMsg(t, "below tracked deposit", func() {
		CreateVault(cross(cur), "Underfunded", guardA, 10)
	})

	// Unsupported denom must be rejected.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 100)))
	assertPanicsMsg(t, "only ugnot", func() {
		CreateVault(cross(cur), "BadDenom", guardA, 10)
	})
	clearOriginSend()
}

func TestSecurity_AuthorizationAndGuardianSeparation(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 5000)
	vid := CreateVault(cross(cur), "Guarded", guardA, 10)
	clearOriginSend()
	mid := CreateMandate(cross(cur), vid, agentA, "Ops", 500, 1000, 10, 5, 0, 0, policy.DestOpen, "", "", policy.SessionForbidden, 0, 0)
	eid := CreateEscrow(cross(cur), vid, workerA, arbiterA, 1000, "hash", 200, "Task")

	// Attacker cannot freeze, unfreeze, create mandate, withdraw, revoke, or spend.
	testing.SetRealm(testing.NewUserRealm(attacker))
	assertPanicsMsg(t, "only owner or guardian", func() { FreezeVault(cross(cur), vid) })
	assertPanicsMsg(t, "not owner", func() { WithdrawOwner(cross(cur), vid, attacker, 100) })
	assertPanicsMsg(t, "not owner", func() {
		CreateMandate(cross(cur), vid, attacker, "Rogue", 500, 500, 10, 1, 0, 0, policy.DestOpen, "", "", policy.SessionForbidden, 0, 0)
	})
	assertPanicsMsg(t, "not mandate delegate", func() { Spend(cross(cur), vid, mid, attacker, 100, "theft") })
	assertPanicsMsg(t, "only owner or guardian", func() { RevokeMandate(cross(cur), vid, mid) })

	// Guardian CAN freeze and CAN revoke mandate, but CANNOT unfreeze or withdraw.
	testing.SetRealm(testing.NewUserRealm(guardA))
	FreezeVault(cross(cur), vid)
	assertPanicsMsg(t, "not owner", func() { UnfreezeVault(cross(cur), vid) })
	assertPanicsMsg(t, "not owner", func() { WithdrawOwner(cross(cur), vid, guardA, 100) })
	RevokeMandate(cross(cur), vid, mid)

	// Even Owner cannot release an escrow while frozen.
	testing.SetRealm(testing.NewUserRealm(ownerA))
	assertPanicsMsg(t, "frozen", func() { ApproveEscrow(cross(cur), eid) })
}

func TestSecurity_MultiVaultIsolation(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 1000)
	v1 := CreateVault(cross(cur), "Vault One", guardA, 10)
	clearOriginSend()

	testing.SetRealm(testing.NewUserRealm(workerA))
	fundRealm(cur, 9000)
	v2 := CreateVault(cross(cur), "Vault Two", guardA, 10)
	clearOriginSend()

	// Mandate on v1 with cap 5000 cannot drain v2's 9000 ugnot when v1 only has 1000!
	testing.SetRealm(testing.NewUserRealm(ownerA))
	m1 := CreateMandate(cross(cur), v1, agentA, "V1 Ops", 5000, 5000, 10, 5, 0, 0, policy.DestOpen, "", "", policy.SessionAny, 0, 0)

	testing.SetRealm(testing.NewUserRealm(agentA))
	assertPanicsMsg(t, "insufficient available vault balance", func() {
		Spend(cross(cur), v1, m1, attacker, 2000, "Cross-vault drain attempt")
	})

	// Passing v2 with v1's mandate must fail.
	assertPanicsMsg(t, "does not belong to vault", func() {
		Spend(cross(cur), v2, m1, attacker, 500, "Mandate confusion attack")
	})
}

func TestSecurity_RenderSanitizesXSSAndMarkdownInjection(cur realm, t *testing.T) {
	resetStewardState(t)
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(ownerA))
	fundRealm(cur, 1000)
	evilLabel := "[click](javascript:alert(1)) | <script>"
	vid := CreateVault(cross(cur), evilLabel, guardA, 10)
	clearOriginSend()
	eid := CreateEscrow(cross(cur), vid, workerA, arbiterA, 500, "h<script>", 200, "Task | #evil")

	testing.SetRealm(testing.NewUserRealm(workerA))
	SubmitDeliverable(cross(cur), eid, "proof", "javascript:alert(1)")

	home := Render("")
	if strings.Contains(home, "<script>") {
		t.Fatalf("raw <script> leaked in home render: %s", home)
	}
	if strings.Contains(home, "[click](javascript:alert(1))") {
		t.Fatalf("raw javascript link leaked in home render: %s", home)
	}

	vaultPage := Render("vault/1")
	if want := sanitize.InlineText(evilLabel); !strings.Contains(vaultPage, want) {
		t.Fatalf("vault heading not sanitized via InlineText (%q): %s", want, vaultPage)
	}

	escrowPage := Render("escrow/1")
	if strings.Contains(escrowPage, "(javascript:alert(1))") {
		t.Fatalf("javascript URI survived sanitize.URL in escrow render: %s", escrowPage)
	}
}
