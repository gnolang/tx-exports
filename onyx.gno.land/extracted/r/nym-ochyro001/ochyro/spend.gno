package ochyro

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nym-ochyro001/policy"
)

// resolveSessionGrant inspects chain/runtime.GetSessionInfo() first so Ochyro
// natively supports GnoVM protocol-level session keys, while seamlessly falling
// back to delegated disposable agent addresses (cur.Previous().Address()).
func resolveSessionGrant(v *Vault, caller address) (*SessionGrant, policy.SessionContext) {
	pubKeyAddr, nativeExp, _, isNative := runtime.GetSessionInfo()
	ctx := policy.SessionContext{
		IsNativeSession: isNative,
		SessionPubKey:   string(pubKeyAddr),
		NativeExpiresAt: nativeExp,
		CurrentUnixTime: time.Now().Unix(),
	}

	if isNative && pubKeyAddr != "" {
		if raw := v.Sessions.Get(string(pubKeyAddr)); raw != nil {
			return raw.(*SessionGrant), ctx
		}
	}

	if raw := v.Sessions.Get(string(caller)); raw != nil {
		return raw.(*SessionGrant), ctx
	}

	panic("[OCHYRO BLOCKED: ERR_UNAUTHORIZED] caller " + string(caller) + " is not an authorized session key on vault " + v.ID)
}

// Spend executes a policy-enforced ugnot payout from vaultID on behalf of an
// authorized AI agent key or native GnoVM protocol session key.
//
// Returns:
//   - "OK:<eventID>"       when executed immediately (amount <= InstantCap or InstantCap == 0)
//   - "PENDING:<pendingID>" when queued for 2-tier owner co-sign (InstantCap < amount <= MaxPerTx)
//
// Panics with "[OCHYRO BLOCKED: <code>] <reason>" on any policy violation so zero coins move.
func Spend(cur realm, vaultID string, recipient address, amount int64, memo string) string {
	v := mustGetVault(vaultID)
	grant, ctx := resolveSessionGrant(v, cur.Previous().Address())
	height := runtime.ChainHeight()

	verdict := policy.EvaluateSpend(
		grant.Policy,
		grant.Window,
		v.AvailableBalance(),
		v.Frozen,
		height,
		ctx,
		string(recipient),
		amount,
	)

	if !verdict.Allowed {
		panic("[OCHYRO BLOCKED: " + verdict.Code + "] " + verdict.Reason)
	}

	// 2-Tier Co-Sign Path: reserve funds and queue for vault owner approval.
	if verdict.RequiresApproval {
		nextPendingSeq++
		pid := "p" + strconv.FormatInt(nextPendingSeq, 10)
		req := &PendingSpend{
			ID:              pid,
			AgentAddr:       grant.AgentAddr,
			Recipient:       recipient,
			Amount:          amount,
			Memo:            memo,
			CreatedAtHeight: height,
			Status:          pendingStatusPending,
		}
		v.Reserved += amount
		v.Pending.Set(pid, req)
		appendLog(v, "QUEUED", grant.AgentAddr, recipient, amount, policy.CodeNeedsApproval, memo, ctx.IsNativeSession)
		return "PENDING:" + pid
	}

	// Instant Execution Path — Checks-Effects-Interactions:
	// Update vault balance, sliding window, and audit trail BEFORE SendCoins.
	v.Balance -= amount
	v.TotalSpent += amount
	v.ExecutedCount++
	totalProtected -= amount
	totalExecuted++
	policy.ApplySpend(grant.Policy, &grant.Window, height, amount)
	if ctx.IsNativeSession {
		grant.NativeSessionCount++
	}
	evID := appendLog(v, "SPEND", grant.AgentAddr, recipient, amount, policy.CodeOK, memo, ctx.IsNativeSession)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	return "OK:" + evID
}

// ApprovePending lets the vault owner co-sign and release a queued 2-tier spend.
func ApprovePending(cur realm, vaultID string, pendingID string) string {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())

	if v.Frozen {
		panic("[OCHYRO BLOCKED: " + policy.CodeVaultFrozen + "] unfreeze vault before approving pending spends")
	}

	raw := v.Pending.Get(pendingID)
	if raw == nil {
		panic("ochyro: pending request not found: " + pendingID)
	}
	req := raw.(*PendingSpend)
	if req.Status != pendingStatusPending {
		panic("ochyro: pending request already finalized: " + req.Status)
	}

	// Re-check session grant is not revoked before releasing funds.
	rawGrant := v.Sessions.Get(string(req.AgentAddr))
	if rawGrant == nil {
		panic("ochyro: session key no longer exists")
	}
	grant := rawGrant.(*SessionGrant)
	if grant.Policy.Revoked {
		panic("[OCHYRO BLOCKED: " + policy.CodeKeyRevoked + "] session key was revoked; veto this request instead")
	}

	height := runtime.ChainHeight()

	// Checks-Effects-Interactions: finalize state BEFORE sending coins.
	req.Status = pendingStatusApproved
	v.Reserved -= req.Amount
	v.Balance -= req.Amount
	v.TotalSpent += req.Amount
	v.ExecutedCount++
	totalProtected -= req.Amount
	totalExecuted++
	policy.ApplySpend(grant.Policy, &grant.Window, height, req.Amount)

	evID := appendLog(v, "APPROVED", owner, req.Recipient, req.Amount, policy.CodeOK, req.ID+": "+req.Memo, false)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), req.Recipient, chain.NewCoins(chain.NewCoin("ugnot", req.Amount)))
	return "APPROVED:" + evID
}

// VetoPending lets the vault owner cancel a queued 2-tier spend and unlock its reserved ugnot.
func VetoPending(cur realm, vaultID string, pendingID string) {
	v := mustGetVault(vaultID)
	owner := assertOwner(v, cur.Previous().Address())

	raw := v.Pending.Get(pendingID)
	if raw == nil {
		panic("ochyro: pending request not found: " + pendingID)
	}
	req := raw.(*PendingSpend)
	if req.Status != pendingStatusPending {
		panic("ochyro: pending request already finalized: " + req.Status)
	}

	req.Status = pendingStatusVetoed
	v.Reserved -= req.Amount
	v.BlockedCount++
	totalBlocked++

	appendLog(v, "VETOED", owner, req.Recipient, req.Amount, policy.CodeNeedsApproval, req.ID+": "+req.Memo, false)
}
