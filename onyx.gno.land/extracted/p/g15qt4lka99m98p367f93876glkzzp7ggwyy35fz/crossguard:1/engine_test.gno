package crossguard

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	ownerAddr    = testutils.TestAddress("owner")
	guardianAddr = testutils.TestAddress("guardian")
	agentAddr    = testutils.TestAddress("agent_eoa")
	recipAddr    = testutils.TestAddress("safe_recipient")
	attackerAddr = testutils.TestAddress("attacker")
	sessionAddr  = testutils.TestAddress("session_key_1")
)

const (
	vaultPkgPath = "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_vault"
	agentPkgPath = "gno.land/r/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard_agent"
	roguePkgPath = "gno.land/r/evil/drainer"
)

func newTestEngine(cur realm, t *testing.T) *Engine {
	t.Helper()
	p := DefaultAgentPolicy()
	e := NewEngine("TestVaultGuard", ownerAddr, guardianAddr, p)

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		urequire.NoError(t, e.AllowRealm(0, cur, agentPkgPath))
		urequire.NoError(t, e.AllowCaller(0, cur, agentAddr))
		urequire.NoError(t, e.AllowRecipient(0, cur, recipAddr))
	}(cross(cur))

	return e
}

func TestAllowlistAndDirectEOASpend(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Allowlisted EOA within cap -> ALLOWED
	testing.SetRealm(testing.NewUserRealm(agentAddr))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "spend",
			Recipient: recipAddr,
			Amount:    100_000,
			Memo:      "routine payment",
		})
		urequire.NoError(t, err)
		uassert.True(t, dec.Allowed)
		uassert.Equal(t, string(dec.Reason), string(ReasonAllowed))
		uassert.Equal(t, string(dec.CallerClass), string(CallerUserCall))
	}(cross(cur))

	// Unlisted EOA -> BLOCKED
	testing.SetRealm(testing.NewUserRealm(attackerAddr))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "spend",
			Recipient: recipAddr,
			Amount:    10_000,
			Memo:      "unauthorized attempt",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.Reason), string(ReasonCallerNotAllowed))
	}(cross(cur))

	st := e.Stats()
	uassert.Equal(t, st.TotalAllowed, uint64(1))
	uassert.Equal(t, st.TotalDenied, uint64(1))
	uassert.Equal(t, st.TotalVolumeAllowed, int64(100_000))
	uassert.Equal(t, st.TotalVolumeBlocked, int64(10_000))
}

func TestAntiForgeryNonCurrentRealmRejected(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Construct a synthetic non-current realm value (IsCurrent() == false)
	forgedUser := testing.MakeRealm(ownerAddr, "", testing.OriginRealm())
	forgedVault := testing.MakeRealm(chain.PackageAddress(vaultPkgPath), vaultPkgPath, forgedUser)

	dec, err := e.CheckAndRecord(0, forgedVault, Request{
		Action:    "spend",
		Recipient: recipAddr,
		Amount:    50_000,
		Memo:      "forged realm handle",
	})
	uassert.Error(t, err)
	uassert.False(t, dec.Allowed)
	uassert.Equal(t, string(dec.Reason), string(ReasonInvalidRealmContext))

	// Admin mutations must also reject non-current realms
	uassert.Error(t, e.Pause(0, forgedVault, "forged pause"))
	uassert.False(t, e.IsPaused())
}

func TestEphemeralMsgRunBlocked(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Simulate `gnokey maketx run` ephemeral realm: gno.land/e/<addr>/run
	ephemeralPath := "gno.land/e/" + ownerAddr.String() + "/run"
	testing.SetRealm(runtime.NewRealm(ownerAddr, ephemeralPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "spend",
			Recipient: recipAddr,
			Amount:    50_000,
			Memo:      "ad-hoc maketx run bypass",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.CallerClass), string(CallerEphemeralRun))
		uassert.Equal(t, string(dec.Reason), string(ReasonEphemeralBlocked))
	}(cross(cur))
}

func TestCrossRealmAllowlistEnforcement(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Trusted CodeRealm -> ALLOWED
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "agent_spend",
			Recipient: recipAddr,
			Amount:    120_000,
			Memo:      "autonomous agent payout",
		})
		urequire.NoError(t, err)
		uassert.True(t, dec.Allowed)
		uassert.Equal(t, string(dec.CallerClass), string(CallerCodeRealm))
		uassert.Equal(t, dec.CallerPkgPath, agentPkgPath)
	}(cross(cur))

	// Rogue CodeRealm -> BLOCKED
	testing.SetRealm(testing.NewCodeRealm(roguePkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "agent_spend",
			Recipient: recipAddr,
			Amount:    1_000,
			Memo:      "rogue proxy call",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.CallerClass), string(CallerCodeRealm))
		uassert.Equal(t, string(dec.Reason), string(ReasonRealmNotAllowed))
	}(cross(cur))
}

func TestRecipientAllowlistStopsRedirect(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Even an allowlisted Agent Realm cannot send funds to an unapproved attacker address
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "agent_spend",
			Recipient: attackerAddr,
			Amount:    50_000,
			Memo:      "prompt-injected exfiltration",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.Reason), string(ReasonRecipientNotAllowed))
	}(cross(cur))
}

func TestPerTxCapAndTimelockThreshold(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Above TimelockThreshold (200_000) -> ReasonTimelockRequired
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "spend",
			Recipient: recipAddr,
			Amount:    220_000,
			Memo:      "large direct withdrawal",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.Reason), string(ReasonTimelockRequired))
	}(cross(cur))

	// Disable timelock to verify hard MaxPerTx cap (250_000)
	p := e.Policy()
	p.TimelockThreshold = 0
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		urequire.NoError(t, e.SetPolicy(0, cur, p))
	}(cross(cur))

	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{
			Action:    "spend",
			Recipient: recipAddr,
			Amount:    300_000,
			Memo:      "over max per tx",
		})
		uassert.Error(t, err)
		uassert.False(t, dec.Allowed)
		uassert.Equal(t, string(dec.Reason), string(ReasonPerTxCap))
	}(cross(cur))
}

func TestRollingWindowBudgetAndRateLimitWithRecovery(cur realm, t *testing.T) {
	p := DefaultAgentPolicy()
	p.TimelockThreshold = 0
	p.MaxPerTx = 400_000
	p.WindowSeconds = 100
	p.MaxPerWindow = 500_000
	p.MaxCallsPerWindow = 3

	e := NewEngine("VelocityGuard", ownerAddr, guardianAddr, p)
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		urequire.NoError(t, e.AllowRealm(0, cur, agentPkgPath))
		urequire.NoError(t, e.AllowRecipient(0, cur, recipAddr))
	}(cross(cur))

	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		// 200k + 200k = 400k OK
		_, err := e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 200_000})
		urequire.NoError(t, err)
		_, err = e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 200_000})
		urequire.NoError(t, err)

		// Another 200k would exceed 500k rolling budget -> BLOCKED
		dec, err := e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 200_000})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonWindowBudget))

		// Smaller 50k (total 450k, call #3) -> ALLOWED
		_, err = e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 50_000})
		urequire.NoError(t, err)

		// Call #4 within window -> BLOCKED by rate limit
		dec, err = e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 1_000})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonRateLimit))
	}(cross(cur))

	// Advance chain > 100 seconds (25 blocks * 5s = 125s) -> window resets!
	testing.SkipHeights(25)
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 200_000})
		urequire.NoError(t, err)
		uassert.True(t, dec.Allowed)
	}(cross(cur))
}

func TestNativeV181SessionKeyEnforcement(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)
	now := time.Now().Unix()

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	func(cur realm) {
		// 1. Immortal session (ExpiresAt == 0) rejected
		dec, err := e.CheckAndRecordWithSession(0, cur, Request{
			Action: "spend", Recipient: recipAddr, Amount: 50_000,
		}, SessionMeta{PubKeyAddr: sessionAddr, ExpiresAt: 0, IsSession: true})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonSessionNoExpiry))

		// 2. Expired session rejected
		dec, err = e.CheckAndRecordWithSession(0, cur, Request{
			Action: "spend", Recipient: recipAddr, Amount: 50_000,
		}, SessionMeta{PubKeyAddr: sessionAddr, ExpiresAt: now - 10, IsSession: true})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonSessionExpired))

		// 3. Valid bounded session succeeds until SessionMaxSpend (500k)
		validSess := SessionMeta{
			PubKeyAddr: sessionAddr,
			ExpiresAt:  now + 3600,
			AllowPaths: []string{"vm/exec:" + vaultPkgPath},
			IsSession:  true,
		}
		for i := 0; i < 2; i++ {
			dec, err = e.CheckAndRecordWithSession(0, cur, Request{
				Action: "spend", Recipient: recipAddr, Amount: 200_000,
			}, validSess)
			urequire.NoError(t, err)
			uassert.True(t, dec.IsSession)
		}

		// 400k + 150k = 550k > 500k SessionMaxSpend -> BLOCKED
		dec, err = e.CheckAndRecordWithSession(0, cur, Request{
			Action: "spend", Recipient: recipAddr, Amount: 150_000,
		}, validSess)
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonSessionSpendCap))
	}(cross(cur))

	// 4. Guardian revokes compromised session key immediately
	testing.SetRealm(testing.NewUserRealm(guardianAddr))
	func(cur realm) {
		urequire.NoError(t, e.RevokeSession(0, cur, sessionAddr))
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(agentAddr))
	func(cur realm) {
		dec, err := e.CheckAndRecordWithSession(0, cur, Request{
			Action: "spend", Recipient: recipAddr, Amount: 1_000,
		}, SessionMeta{PubKeyAddr: sessionAddr, ExpiresAt: now + 3600, IsSession: true})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonSessionRevoked))
	}(cross(cur))
}

func TestCircuitBreakerGuardianSeparation(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	// Guardian trips circuit breaker
	testing.SetRealm(testing.NewUserRealm(guardianAddr))
	func(cur realm) {
		urequire.NoError(t, e.Pause(0, cur, "anomalous bot velocity"))
	}(cross(cur))
	uassert.True(t, e.IsPaused())

	// Even owner spend is blocked while paused
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		dec, err := e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 1_000})
		uassert.Error(t, err)
		uassert.Equal(t, string(dec.Reason), string(ReasonPaused))
	}(cross(cur))

	// Guardian CANNOT unpause (freeze-only privilege separation)
	testing.SetRealm(testing.NewUserRealm(guardianAddr))
	func(cur realm) {
		uassert.Error(t, e.Unpause(0, cur))
	}(cross(cur))
	uassert.True(t, e.IsPaused())

	// Owner unpauses -> normal operations resume
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		urequire.NoError(t, e.Unpause(0, cur))
		dec, err := e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 10_000})
		urequire.NoError(t, err)
		uassert.True(t, dec.Allowed)
	}(cross(cur))
}

func TestTimelockQueueExecuteAndCancel(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	var qid uint64
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		qa, err := e.QueueAction(0, cur, Request{
			Action:    "treasury_rebalance",
			Recipient: recipAddr,
			Amount:    800_000,
			Memo:      "large grant payout",
		})
		urequire.NoError(t, err)
		qid = qa.ID

		// Immediate execute fails before delay (60s)
		_, _, err = e.ExecuteQueued(0, cur, qid)
		uassert.ErrorIs(t, err, ErrQueueNotReady)
	}(cross(cur))

	// Advance 15 blocks (75s > 60s) -> execute succeeds
	testing.SkipHeights(15)
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		qa, dec, err := e.ExecuteQueued(0, cur, qid)
		urequire.NoError(t, err)
		uassert.True(t, qa.Executed)
		uassert.True(t, dec.Allowed)

		// Double execute rejected
		_, _, err = e.ExecuteQueued(0, cur, qid)
		uassert.ErrorIs(t, err, ErrQueueSettled)
	}(cross(cur))

	// Queue another action and have Guardian cancel it before execution
	var qid2 uint64
	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		qa, err := e.QueueAction(0, cur, Request{
			Action:    "suspicious_grant",
			Recipient: recipAddr,
			Amount:    900_000,
			Memo:      "needs review",
		})
		urequire.NoError(t, err)
		qid2 = qa.ID
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(guardianAddr))
	func(cur realm) {
		urequire.NoError(t, e.CancelQueued(0, cur, qid2))
	}(cross(cur))

	got, ok := e.GetQueued(qid2)
	uassert.True(t, ok)
	uassert.True(t, got.Canceled)
}

func TestAuditLogBoundedRingBuffer(cur realm, t *testing.T) {
	p := DefaultAgentPolicy()
	p.MaxCallsPerWindow = 0
	p.MaxPerWindow = 0
	e := NewEngine("RingGuard", ownerAddr, guardianAddr, p)

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	func(cur realm) {
		urequire.NoError(t, e.AllowRecipient(0, cur, recipAddr))
		for i := 0; i < 65; i++ {
			_, err := e.CheckAndRecord(0, cur, Request{
				Action:    "ping",
				Recipient: recipAddr,
				Amount:    100,
			})
			urequire.NoError(t, err)
		}
	}(cross(cur))

	uassert.Equal(t, len(e.RecentDecisions(100)), maxAuditEntries)
	uassert.Equal(t, e.Stats().TotalAllowed, uint64(65))
}

func TestRenderSummaryMarkdown(cur realm, t *testing.T) {
	e := newTestEngine(cur, t)

	testing.SetRealm(testing.NewCodeRealm(agentPkgPath))
	func(cur realm) {
		_, _ = e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: recipAddr, Amount: 50_000, Memo: "ok"})
		_, _ = e.CheckAndRecord(0, cur, Request{Action: "spend", Recipient: attackerAddr, Amount: 50_000, Memo: "blocked"})
	}(cross(cur))

	md := e.RenderSummary(10)
	uassert.True(t, strings.Contains(md, "CROSSGUARD FIREWALL ACTIVE"))
	uassert.True(t, strings.Contains(md, "ERR_RECIPIENT_NOT_ALLOWED"))
	uassert.True(t, strings.Contains(md, agentPkgPath))

	testing.SetRealm(testing.NewUserRealm(guardianAddr))
	func(cur realm) {
		urequire.NoError(t, e.Pause(0, cur, "drill"))
	}(cross(cur))

	pausedMd := e.RenderSummary(10)
	uassert.True(t, strings.Contains(pausedMd, "CIRCUIT BREAKER ENGAGED"))
	uassert.True(t, strings.Contains(pausedMd, "drill"))
}
