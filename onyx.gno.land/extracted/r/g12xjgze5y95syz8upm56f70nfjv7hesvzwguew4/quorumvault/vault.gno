package quorumvault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// CreateVault deploys a new isolated M-of-N multisig vault and credits any attached ugnot deposit.
func CreateVault(
	cur realm,
	name string,
	description string,
	membersCsv string,
	threshold int,
	dailyLimitUgnot int64,
) uint64 {
	assertDirectUserCall(cur)
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller address")

	cleanName := strings.TrimSpace(name)
	require(cleanName != "", "vault name cannot be empty")
	require(len(cleanName) <= 80, "vault name too long")
	require(dailyLimitUgnot >= 0, "daily limit cannot be negative")

	members := parseMembersCSV(membersCsv, caller)
	require(threshold >= 1 && threshold <= len(members), "threshold must be between 1 and member count")

	sent := unsafe.OriginSend()
	initialDeposit := int64(sent.AmountOf("ugnot"))

	nowUnix := time.Now().Unix()
	nextVaultID++
	vaultID := nextVaultID

	v := &Vault{
		ID:                vaultID,
		Name:              cleanName,
		Description:       strings.TrimSpace(description),
		Creator:           caller,
		Members:           members,
		Threshold:         threshold,
		BalanceUgnot:      initialDeposit,
		LockedStreamUgnot: 0,
		DailyLimitUgnot:   dailyLimitUgnot,
		DailySpentUgnot:   0,
		LastSpendDay:      nowUnix / 86400,
		ProposalCount:     0,
		StreamCount:       0,
		CreatedAt:         nowUnix,
	}

	vaults.Set(padID(vaultID), v)

	recordEvent(
		vaultID,
		"VAULT_CREATED",
		caller,
		"Created "+strconv.Itoa(threshold)+"-of-"+strconv.Itoa(len(members))+" vault \""+cleanName+"\"",
		initialDeposit,
		nowUnix,
	)

	return vaultID
}

// Deposit credits attached ugnot into a specific vault's isolated liquid balance.
func Deposit(cur realm, vaultID uint64) {
	assertDirectUserCall(cur)
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)

	sent := unsafe.OriginSend()
	amount := int64(sent.AmountOf("ugnot"))
	require(amount > 0, "must attach positive ugnot to deposit")

	v.BalanceUgnot += amount

	recordEvent(
		v.ID,
		"VAULT_FUNDED",
		caller,
		"Deposited "+strconv.FormatInt(amount, 10)+" ugnot into \""+v.Name+"\"",
		amount,
		time.Now().Unix(),
	)
}

// InstantSpend allows an authorized vault signer to spend within the vault's daily allowance without quorum delay.
func InstantSpend(cur realm, vaultID uint64, recipient address, amountUgnot int64, memo string) {
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)
	require(hasAddress(v.Members, caller), "caller is not a vault member")
	require(recipient.IsValid(), "invalid recipient address")
	require(amountUgnot > 0, "spend amount must be positive")
	require(amountUgnot <= v.BalanceUgnot, "insufficient liquid vault balance")

	nowUnix := time.Now().Unix()
	today := nowUnix / 86400
	spentToday := v.DailySpentUgnot
	if v.LastSpendDay != today {
		spentToday = 0
	}

	require(spentToday+amountUgnot <= v.DailyLimitUgnot, "exceeds remaining daily fast-spend allowance")

	// Effects before Interactions
	v.BalanceUgnot -= amountUgnot
	v.DailySpentUgnot = spentToday + amountUgnot
	v.LastSpendDay = today

	cleanMemo := strings.TrimSpace(memo)
	if cleanMemo == "" {
		cleanMemo = "Daily allowance"
	}
	recordEvent(
		v.ID,
		"DAILY_ALLOWANCE_SPENT",
		caller,
		"Fast-spent "+strconv.FormatInt(amountUgnot, 10)+" ugnot to "+recipient.String()+" ("+cleanMemo+")",
		amountUgnot,
		nowUnix,
	)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{"ugnot", amountUgnot}})
}

// ProposeTransfer submits a multisig lump-sum payout proposal and records the proposer's approval.
func ProposeTransfer(
	cur realm,
	vaultID uint64,
	title string,
	description string,
	recipient address,
	amountUgnot int64,
) uint64 {
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)
	require(hasAddress(v.Members, caller), "only vault members can propose")
	require(recipient.IsValid(), "invalid recipient address")
	require(amountUgnot > 0, "transfer amount must be positive")

	cleanTitle := strings.TrimSpace(title)
	require(cleanTitle != "", "proposal title required")

	return insertProposal(v, caller, &Proposal{
		VaultID:           v.ID,
		VaultName:         v.Name,
		PropType:          PropTypeTransfer,
		Status:            PropStatusPending,
		Proposer:          caller,
		Title:             cleanTitle,
		Description:       strings.TrimSpace(description),
		Recipient:         recipient,
		AmountUgnot:       amountUgnot,
		Approvals:         []address{caller},
		ThresholdSnapshot: v.Threshold,
	})
}

// ProposeStream submits a multisig linear per-second payroll stream proposal.
// If startUnix == 0, streaming starts at execution block timestamp.
func ProposeStream(
	cur realm,
	vaultID uint64,
	title string,
	description string,
	recipient address,
	totalUgnot int64,
	startUnix int64,
	cliffSeconds int64,
	durationSeconds int64,
	cancelable bool,
) uint64 {
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)
	require(hasAddress(v.Members, caller), "only vault members can propose")
	require(recipient.IsValid(), "invalid recipient address")
	require(totalUgnot > 0, "stream total must be positive")
	require(durationSeconds > 0, "stream duration must be positive")
	require(cliffSeconds >= 0 && cliffSeconds <= durationSeconds, "cliff must be between 0 and duration")
	require(startUnix >= 0, "start timestamp cannot be negative")

	cleanTitle := strings.TrimSpace(title)
	require(cleanTitle != "", "proposal title required")

	return insertProposal(v, caller, &Proposal{
		VaultID:           v.ID,
		VaultName:         v.Name,
		PropType:          PropTypeStream,
		Status:            PropStatusPending,
		Proposer:          caller,
		Title:             cleanTitle,
		Description:       strings.TrimSpace(description),
		Recipient:         recipient,
		AmountUgnot:       totalUgnot,
		StartUnix:         startUnix,
		CliffSeconds:      cliffSeconds,
		DurationSeconds:   durationSeconds,
		Cancelable:        cancelable,
		Approvals:         []address{caller},
		ThresholdSnapshot: v.Threshold,
	})
}

// ProposePolicyUpdate submits a governance proposal to update vault members, quorum threshold, and daily limit.
func ProposePolicyUpdate(
	cur realm,
	vaultID uint64,
	title string,
	description string,
	newMembersCsv string,
	newThreshold int,
	newDailyLimitUgnot int64,
) uint64 {
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)
	require(hasAddress(v.Members, caller), "only vault members can propose")
	require(newDailyLimitUgnot >= 0, "daily limit cannot be negative")

	newMembers := parseStrictMembersCSV(newMembersCsv)
	require(newThreshold >= 1 && newThreshold <= len(newMembers), "invalid new threshold for member set")

	cleanTitle := strings.TrimSpace(title)
	require(cleanTitle != "", "proposal title required")

	return insertProposal(v, caller, &Proposal{
		VaultID:            v.ID,
		VaultName:          v.Name,
		PropType:           PropTypeGovernance,
		Status:             PropStatusPending,
		Proposer:           caller,
		Title:              cleanTitle,
		Description:        strings.TrimSpace(description),
		NewMembers:         newMembers,
		NewThreshold:       newThreshold,
		NewDailyLimitUgnot: newDailyLimitUgnot,
		Approvals:          []address{caller},
		ThresholdSnapshot:  v.Threshold,
	})
}

// ProposeCancelStream submits a multisig proposal to cancel an active cancelable stream and settle balances.
func ProposeCancelStream(cur realm, vaultID uint64, streamID uint64, reason string) uint64 {
	caller := cur.Previous().Address()
	v := mustGetVault(vaultID)
	require(hasAddress(v.Members, caller), "only vault members can propose")

	s := mustGetStream(streamID)
	require(s.VaultID == v.ID, "stream does not belong to this vault")
	require(s.Cancelable, "stream is non-cancelable")
	require(!s.Cancelled, "stream already cancelled")

	title := "Cancel Stream #" + strconv.FormatUint(streamID, 10) + ": " + s.Title
	return insertProposal(v, caller, &Proposal{
		VaultID:           v.ID,
		VaultName:         v.Name,
		PropType:          PropTypeCancelStream,
		Status:            PropStatusPending,
		Proposer:          caller,
		Title:             title,
		Description:       strings.TrimSpace(reason),
		Recipient:         s.Recipient,
		TargetStreamID:    streamID,
		Approvals:         []address{caller},
		ThresholdSnapshot: v.Threshold,
	})
}

func insertProposal(v *Vault, caller address, p *Proposal) uint64 {
	nowUnix := time.Now().Unix()
	nextProposalID++
	p.ID = nextProposalID
	p.CreatedAt = nowUnix

	proposals.Set(padID(p.ID), p)
	v.ProposalCount++

	recordEvent(
		v.ID,
		"PROPOSAL_CREATED",
		caller,
		"Created "+p.PropType+" proposal #"+strconv.FormatUint(p.ID, 10)+": \""+p.Title+"\"",
		p.AmountUgnot,
		nowUnix,
	)
	return p.ID
}

// ApproveProposal records the caller's signature on a pending proposal.
func ApproveProposal(cur realm, proposalID uint64) {
	caller := cur.Previous().Address()
	p := mustGetProposal(proposalID)
	require(p.Status == PropStatusPending, "proposal is not pending")

	v := mustGetVault(p.VaultID)
	require(hasAddress(v.Members, caller), "caller is not an active vault member")
	require(!hasAddress(p.Approvals, caller), "already approved this proposal")

	p.Approvals = append(p.Approvals, caller)

	recordEvent(
		v.ID,
		"PROPOSAL_APPROVED",
		caller,
		"Approved proposal #"+strconv.FormatUint(p.ID, 10),
		p.AmountUgnot,
		time.Now().Unix(),
	)
}

// RevokeApproval removes the caller's approval prior to proposal execution.
func RevokeApproval(cur realm, proposalID uint64) {
	caller := cur.Previous().Address()
	p := mustGetProposal(proposalID)
	require(p.Status == PropStatusPending, "proposal is not pending")
	require(hasAddress(p.Approvals, caller), "caller has not approved this proposal")

	filtered := make([]address, 0, len(p.Approvals)-1)
	for _, a := range p.Approvals {
		if a != caller {
			filtered = append(filtered, a)
		}
	}
	p.Approvals = filtered

	recordEvent(
		p.VaultID,
		"APPROVAL_REVOKED",
		caller,
		"Revoked approval on proposal #"+strconv.FormatUint(p.ID, 10),
		0,
		time.Now().Unix(),
	)
}

// validActiveApprovalCount counts only approvals belonging to CURRENT vault members,
// preventing removed signers' stale signatures from satisfying quorum.
func validActiveApprovalCount(v *Vault, approvals []address) int {
	count := 0
	for _, a := range approvals {
		if hasAddress(v.Members, a) {
			count++
		}
	}
	return count
}

// ExecuteProposal executes a pending proposal once active member approvals meet or exceed vault threshold.
func ExecuteProposal(cur realm, proposalID uint64) {
	caller := cur.Previous().Address()
	p := mustGetProposal(proposalID)
	require(p.Status == PropStatusPending, "proposal already executed")

	v := mustGetVault(p.VaultID)
	require(hasAddress(v.Members, caller), "only active vault members can execute")

	activeApprovals := validActiveApprovalCount(v, p.Approvals)
	require(activeApprovals >= v.Threshold, "quorum not reached")

	nowUnix := time.Now().Unix()

	// Mark executed first (re-entrancy / double-execution guard)
	p.Status = PropStatusExecuted
	p.ExecutedAt = nowUnix

	switch p.PropType {
	case PropTypeTransfer:
		require(v.BalanceUgnot >= p.AmountUgnot, "insufficient liquid vault balance")
		v.BalanceUgnot -= p.AmountUgnot

		recordEvent(
			v.ID,
			"TRANSFER_EXECUTED",
			caller,
			"Executed Proposal #"+strconv.FormatUint(p.ID, 10)+" -> Sent "+strconv.FormatInt(p.AmountUgnot, 10)+" ugnot to "+p.Recipient.String(),
			p.AmountUgnot,
			nowUnix,
		)

		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), p.Recipient, chain.Coins{{"ugnot", p.AmountUgnot}})

	case PropTypeStream:
		require(v.BalanceUgnot >= p.AmountUgnot, "insufficient liquid vault balance for stream escrow")
		v.BalanceUgnot -= p.AmountUgnot
		v.LockedStreamUgnot += p.AmountUgnot
		v.StreamCount++

		start := p.StartUnix
		if start == 0 {
			start = nowUnix
		}
		nextStreamID++
		streamID := nextStreamID
		s := &PaymentStream{
			ID:            streamID,
			VaultID:       v.ID,
			VaultName:     v.Name,
			Recipient:     p.Recipient,
			Title:         p.Title,
			TotalUgnot:    p.AmountUgnot,
			ClaimedUgnot:  0,
			RefundedUgnot: 0,
			StartUnix:     start,
			CliffUnix:     start + p.CliffSeconds,
			EndUnix:       start + p.DurationSeconds,
			Cancelable:    p.Cancelable,
			Cancelled:     false,
			CancelledAt:   0,
			CreatedAt:     nowUnix,
		}
		streams.Set(padID(streamID), s)
		totalStreamedUgnot += p.AmountUgnot

		recordEvent(
			v.ID,
			"STREAM_STARTED",
			caller,
			"Executed Proposal #"+strconv.FormatUint(p.ID, 10)+" -> Started Stream #"+strconv.FormatUint(streamID, 10),
			p.AmountUgnot,
			nowUnix,
		)

	case PropTypeGovernance:
		v.Members = p.NewMembers
		v.Threshold = p.NewThreshold
		v.DailyLimitUgnot = p.NewDailyLimitUgnot

		recordEvent(
			v.ID,
			"POLICY_UPDATED",
			caller,
			"Updated vault quorum policy to "+strconv.Itoa(v.Threshold)+"-of-"+strconv.Itoa(len(v.Members)),
			0,
			nowUnix,
		)

	case PropTypeCancelStream:
		s := mustGetStream(p.TargetStreamID)
		executeCancelStream(cur, v, s, caller, nowUnix)

	default:
		panic("unsupported proposal type")
	}
}
