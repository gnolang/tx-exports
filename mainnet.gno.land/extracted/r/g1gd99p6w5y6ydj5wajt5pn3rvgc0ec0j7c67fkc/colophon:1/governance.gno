package colophon

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"math/bits"
	"strconv"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
	"gno.land/p/nt/ufmt/v0"
)

// effectiveConviction computes a PR's up-to-date conviction at nowHeight in O(log dh).
func effectiveConviction(c *Charter, pr *PatchPR, nowHeight int64) int64 {
	if pr.Status == StatusExecuted || pr.Status == StatusCancelled {
		return pr.LastConviction
	}
	if nowHeight <= pr.LastHeight {
		return pr.LastConviction
	}
	return conviction.ComputeConviction(c.Params, pr.LastConviction, pr.TotalStaked, nowHeight-pr.LastHeight)
}

func checkpointConviction(c *Charter, pr *PatchPR, nowHeight int64) int64 {
	if nowHeight > pr.LastHeight {
		pr.LastConviction = conviction.ComputeConviction(c.Params, pr.LastConviction, pr.TotalStaked, nowHeight-pr.LastHeight)
		pr.LastHeight = nowHeight
	}
	return pr.LastConviction
}

// AllocateStake sets the caller's Charter share allocation on prID.
//
// Invariants enforced:
//   - Member's sum of active allocations across the Charter <= member.Shares.
//   - At most MaxActiveAllocationsPerMember (12) concurrent active PRs per member.
//   - YES-Backer Lock during Timelock: reducing stake on a TIMELOCKED PR is
//     strictly forbidden (defeats Fake-Raid Purge attacks).
func AllocateStake(cur realm, prID, amount int64) {
	if amount < 0 {
		panic("colophon: stake allocation cannot be negative")
	}
	pr := mustGetPR(prID)
	if pr.Status != StatusAccumulating && pr.Status != StatusTimelocked {
		panic("colophon: cannot allocate stake to PR in status " + string(pr.Status))
	}

	c := mustGetCharter(pr.CharterID)
	caller := cur.Previous().Address()
	m := getMember(c, caller)
	if m == nil || m.Shares <= 0 {
		panic("colophon: caller holds no shares in this charter")
	}

	prevAlloc := m.allocationFor(pr.ID)
	if pr.Status == StatusTimelocked && amount < prevAlloc {
		panic("colophon: YES-backers cannot withdraw stake while PR is TIMELOCKED")
	}

	newTotalAlloc := m.totalAllocated() - prevAlloc + amount
	if newTotalAlloc > m.Shares {
		panic(ufmt.Sprintf("colophon: allocation exceeds share balance (%d > %d)", newTotalAlloc, m.Shares))
	}

	nowH := runtime.ChainHeight()
	checkpointConviction(c, pr, nowH)

	m.setAllocation(pr.ID, amount)
	pr.TotalStaked = pr.TotalStaked - prevAlloc + amount
	if amount > 0 {
		pr.addBacker(caller)
	} else {
		pr.removeBacker(caller)
	}

	chain.Emit("StakeAllocated",
		"charterID", strconv.FormatInt(c.ID, 10),
		"prID", strconv.FormatInt(pr.ID, 10),
		"member", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"prTotalStaked", strconv.FormatInt(pr.TotalStaked, 10),
	)
}

// QueueTimelock transitions a conviction-qualified Patch PR into the Charter's
// serial Minority Ragequit Timelock window.
//
// Enforces:
//  1. Permissionless trigger once effective conviction >= T(r, kappa).
//  2. Serial 1-PR timelock queue per Charter (ActiveTimelockPRID == 0).
//  3. Highest-C/T priority ordering among simultaneously ready PRs (blocks
//     queue-squatting filibusters via 128-bit overflow-free cross-multiplication).
//  4. Pre-flight check that the Myers patch currently applies cleanly (exact or
//     anchored disjoint fast-forward) and live target ParamBinding holds.
func QueueTimelock(cur realm, prID int64) {
	pr := mustGetPR(prID)
	if pr.Status != StatusAccumulating {
		panic("colophon: only ACCUMULATING PRs can enter timelock")
	}
	c := mustGetCharter(pr.CharterID)
	if c.ActiveTimelockPRID != 0 {
		panic(ufmt.Sprintf("colophon: charter already has active timelock on PR #%d", c.ActiveTimelockPRID))
	}
	if c.TotalShares <= 0 {
		panic("colophon: charter has zero shares")
	}

	// Pre-flight check: verify patch can apply (exact or anchored) and live ParamBinding holds.
	s := mustGetSpec(pr.SpecID)
	if _, _, err := preflightApplyAndBind(s, pr); err != nil {
		pr.Status = StatusNeedsRebase
		pr.LastNote = "requires rebase: " + err.Error()
		chain.Emit("PRNeedsRebase", "prID", strconv.FormatInt(pr.ID, 10), "reason", err.Error())
		return
	}

	nowH := runtime.ChainHeight()
	curC := checkpointConviction(c, pr, nowH)
	th := conviction.ComputeThreshold(c.Params, pr.Tier, pr.RequestedUgnot, c.GovernanceTreasuryUgnot, c.TotalShares)
	if !th.Passable {
		panic("colophon: PR is unpassable under current treasury solvency / quadratic threshold")
	}
	if curC < th.Threshold {
		panic(ufmt.Sprintf("colophon: conviction %d below threshold %d", curC, th.Threshold))
	}

	// Highest C/T priority check among other ready ACCUMULATING PRs in this Charter.
	for _, otherID := range c.PRIDs {
		if otherID == pr.ID {
			continue
		}
		other, ok := getPR(otherID)
		if !ok || other.Status != StatusAccumulating {
			continue
		}
		otherC := effectiveConviction(c, other, nowH)
		otherTh := conviction.ComputeThreshold(c.Params, other.Tier, other.RequestedUgnot, c.GovernanceTreasuryUgnot, c.TotalShares)
		if !otherTh.Passable || otherC < otherTh.Threshold {
			continue
		}
		// Compare otherC / otherTh.Threshold > curC / th.Threshold using 128-bit mul.
		if ratioGreater(otherC, otherTh.Threshold, curC, th.Threshold) {
			otherSpec := mustGetSpec(other.SpecID)
			if _, _, err := preflightApplyAndBind(otherSpec, other); err == nil {
				panic(ufmt.Sprintf("colophon: higher-priority PR #%d must be queued first (C/T priority)", other.ID))
			}
		}
	}

	pr.QueuedShareSupply = c.TotalShares
	pr.QueuedThreshold = th.Threshold
	pr.Status = StatusTimelocked
	pr.TimelockStartHeight = nowH
	pr.TimelockEndHeight = nowH + c.Params.TimelockBlocks
	pr.LastNote = ufmt.Sprintf("Entered Ragequit Timelock at height %d (unlocks at %d)", nowH, pr.TimelockEndHeight)
	c.ActiveTimelockPRID = pr.ID

	chain.Emit("PRTimelocked",
		"charterID", strconv.FormatInt(c.ID, 10),
		"prID", strconv.FormatInt(pr.ID, 10),
		"conviction", strconv.FormatInt(curC, 10),
		"threshold", strconv.FormatInt(th.Threshold, 10),
		"timelockEnd", strconv.FormatInt(pr.TimelockEndHeight, 10),
	)
}

// ratioGreater returns true iff a/b > c/d using exact 128-bit multiplication (a*d > c*b).
func ratioGreater(a, b, c, d int64) bool {
	lhsHi, lhsLo := bits.Mul64(uint64(a), uint64(d))
	rhsHi, rhsLo := bits.Mul64(uint64(c), uint64(b))
	if lhsHi != rhsHi {
		return lhsHi > rhsHi
	}
	return lhsLo > rhsLo
}

// Ragequit burns burnShares of the caller's CharterShares and atomically pays
// out their pro-rata share of 100% of the Charter's un-executed
// GovernanceTreasuryUgnot via chain/banker.
//
// Security guarantees:
//   - Full-Treasury Minority Exit: pending unexecuted Timelock grants are NEVER
//     subtracted from GovernanceTreasuryUgnot before Ragequit.
//   - Segregated Ledger: ClaimablePatronage is strictly untouched by Ragequit.
//   - YES-Backer Lock: shares allocated to the Charter's active TIMELOCKED PR
//     cannot be burned during Timelock (defeats Fake-Raid Purge attacks).
//   - O(1) Gas Unwind: automatically trims excess allocations across <= 12
//     non-timelocked PRs before burning shares.
func Ragequit(cur realm, charterID, burnShares int64) int64 {
	if burnShares <= 0 {
		panic("colophon: burnShares must be > 0")
	}
	c := mustGetCharter(charterID)
	caller := cur.Previous().Address()
	m := getMember(c, caller)
	if m == nil || m.Shares < burnShares {
		panic("colophon: insufficient charter shares for Ragequit")
	}

	// Enforce YES-Backer Lock on any shares supporting the active TIMELOCKED PR.
	var lockedShares int64
	if c.ActiveTimelockPRID != 0 {
		lockedShares = m.allocationFor(c.ActiveTimelockPRID)
	}
	ragequittableShares := m.Shares - lockedShares
	if burnShares > ragequittableShares {
		panic(ufmt.Sprintf(
			"colophon: shares backing active timelocked PR #%d are locked during timelock (max ragequittable=%d, requested=%d)",
			c.ActiveTimelockPRID, ragequittableShares, burnShares,
		))
	}

	// Compute pro-rata payout against 100% of un-executed GovernanceTreasuryUgnot.
	payout, ok := conviction.ComputeRagequitPayout(burnShares, c.TotalShares, c.GovernanceTreasuryUgnot)
	if !ok {
		panic("colophon: ragequit payout calculation failed")
	}

	nowH := runtime.ChainHeight()
	newShares := m.Shares - burnShares

	// O(1) unwind of non-timelocked PR allocations (<= 12 entries) if needed.
	excess := m.totalAllocated() - newShares
	if excess > 0 {
		for i := len(m.Allocations) - 1; i >= 0 && excess > 0; i-- {
			alloc := m.Allocations[i]
			if alloc.PRID == c.ActiveTimelockPRID {
				continue
			}
			trim := alloc.Amount
			if trim > excess {
				trim = excess
			}
			targetPR, exists := getPR(alloc.PRID)
			if exists {
				checkpointConviction(c, targetPR, nowH)
				targetPR.TotalStaked -= trim
				if trim == alloc.Amount {
					targetPR.removeBacker(caller)
				}
			}
			if trim == alloc.Amount {
				m.Allocations = append(m.Allocations[:i], m.Allocations[i+1:]...)
			} else {
				m.Allocations[i].Amount -= trim
			}
			excess -= trim
		}
	}

	// Checks-Effects-Interactions: update all state BEFORE sending ugnot.
	m.Shares = newShares
	c.TotalShares -= burnShares
	c.GovernanceTreasuryUgnot -= payout
	c.TotalRagequits++

	if payout > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", payout)))
	}

	chain.Emit("MemberRagequit",
		"charterID", strconv.FormatInt(c.ID, 10),
		"member", caller.String(),
		"burnShares", strconv.FormatInt(burnShares, 10),
		"payoutUgnot", strconv.FormatInt(payout, 10),
		"remainingTreasury", strconv.FormatInt(c.GovernanceTreasuryUgnot, 10),
	)
	return payout
}

// ExecutePR permissionlessly resolves a TIMELOCKED Patch PR once its Minority
// Ragequit Timelock window has elapsed (ChainHeight() >= TimelockEndHeight).
//
// Three deterministic outcomes:
//  1. Post-Ragequit Auto-Veto: if dissenting Ragequits shrunk the treasury such
//     that r_post > beta_max OR current conviction < T(r_post, kappa), ExecutePR
//     releases the Timelock, unlocks YES-backers, demotes PR to ACCUMULATING,
//     and returns (false, reason).
//  2. Overlapping Patch / Live Param Conflict: if intervening commits conflicted
//     with the patch context or live target state drifted, ExecutePR releases
//     the Timelock, sets StatusNeedsRebase, and returns (false, reason).
//  3. Atomic Execution: advances canonical spec v -> v+1 (using ApplyPatchAnchored
//     disjoint fast-forward if spec advanced cleanly), updates Co-Author Provenance
//     Ledger (<= 8), invokes target.ApplyGovernedParam(cross(cur), ...) across
//     realms, transfers RequestedUgnot into zero-dust ClaimablePatronage splits,
//     unwinds PR stake allocations, and returns (true, "executed").
func ExecutePR(cur realm, prID int64) (bool, string) {
	pr := mustGetPR(prID)
	if pr.Status != StatusTimelocked {
		panic("colophon: PR is not in TIMELOCKED status")
	}
	c := mustGetCharter(pr.CharterID)
	if c.ActiveTimelockPRID != pr.ID {
		panic("colophon: charter active timelock mismatch")
	}

	nowH := runtime.ChainHeight()
	if nowH < pr.TimelockEndHeight {
		panic(ufmt.Sprintf("colophon: timelock active until block %d (current %d)", pr.TimelockEndHeight, nowH))
	}

	// 1. Re-evaluate post-Ragequit solvency and 2D conviction threshold.
	curC := checkpointConviction(c, pr, nowH)
	th := executionThreshold(c, pr)
	if !th.Passable || curC < th.Threshold || pr.RequestedUgnot > c.GovernanceTreasuryUgnot {
		c.ActiveTimelockPRID = 0
		pr.Status = StatusAccumulating
		pr.TimelockStartHeight = 0
		pr.TimelockEndHeight = 0
		reason := ufmt.Sprintf(
			"auto-vetoed by post-Ragequit solvency/threshold check (C=%d, T_post=%d, passable=%v, treasury=%d)",
			curC, th.Threshold, th.Passable, c.GovernanceTreasuryUgnot,
		)
		pr.LastNote = reason
		chain.Emit("PRAutoVetoed",
			"charterID", strconv.FormatInt(c.ID, 10),
			"prID", strconv.FormatInt(pr.ID, 10),
			"conviction", strconv.FormatInt(curC, 10),
			"postThreshold", strconv.FormatInt(th.Threshold, 10),
		)
		return false, reason
	}

	// 2. Apply Myers diff (exact or context-anchored disjoint fast-forward) & re-verify ParamBinding.
	s := mustGetSpec(pr.SpecID)
	newContent, shifted, err := preflightApplyAndBind(s, pr)
	if err != nil {
		c.ActiveTimelockPRID = 0
		pr.Status = StatusNeedsRebase
		pr.TimelockStartHeight = 0
		pr.TimelockEndHeight = 0
		reason := "conflict: requires rebase (" + err.Error() + ")"
		pr.LastNote = reason
		chain.Emit("PRNeedsRebase",
			"charterID", strconv.FormatInt(c.ID, 10),
			"prID", strconv.FormatInt(pr.ID, 10),
			"reason", err.Error(),
		)
		return false, reason
	}

	// 3. Atomic state transition: advance canonical spec version & Co-Author Provenance.
	newVer := s.Version + 1
	s.Version = newVer
	s.Content = newContent
	s.UpdatedHeight = nowH
	updateCoAuthorProvenance(s, pr.Author, pr.ProposerWeightUnits)

	actionSummary := ""
	if pr.Action.HasAction {
		actionSummary = ufmt.Sprintf("%s :: %s (%s -> %s)",
			pr.Action.TargetPkgPath, pr.Action.ParamKey, pr.Action.ExpectedOldVal, pr.Action.ProposedNewVal)
	}

	s.Revisions = append(s.Revisions, SpecRevision{
		Version:        newVer,
		PRID:           pr.ID,
		Author:         pr.Author,
		BlockHeight:    nowH,
		Content:        newContent,
		UnifiedDiff:    pr.UnifiedDiff,
		FastForwarded:  shifted,
		ExecutedAction: actionSummary,
	})

	// 4. Segregated treasury grant -> zero-dust ClaimablePatronage ledger.
	if pr.RequestedUgnot > 0 {
		c.GovernanceTreasuryUgnot -= pr.RequestedUgnot
		s.TotalGrantsUgnot += pr.RequestedUgnot
		distributePatronage(s, pr.Author, pr.RequestedUgnot)
	}

	// 5. Release timelock & unwind PR stake allocations so backers' shares are freed.
	c.ActiveTimelockPRID = 0
	unwindAllBackers(c, pr)
	pr.Status = StatusExecuted
	pr.ExecutedHeight = nowH
	pr.ExecutedVersion = newVer
	pr.FastForwarded = shifted
	pr.LastNote = ufmt.Sprintf("Executed atomically at block %d -> %s v%d", nowH, s.Code, newVer)

	// 6. Interrealm v2 cross(cur) execution into external GovernedTarget realm!
	// If the target panics (e.g. bounds or CAS check), the entire GnoVM tx rolls back atomically.
	if pr.Action.HasAction {
		target, ok := getTarget(pr.Action.TargetPkgPath)
		if !ok {
			panic("colophon: governed target disappeared before cross(cur) dispatch")
		}
		target.ApplyGovernedParam(
			cross(cur),
			c.ID,
			s.ID,
			pr.ID,
			newVer,
			pr.Action.ParamKey,
			pr.Action.ExpectedOldVal,
			pr.Action.ProposedNewVal,
		)
	}

	chain.Emit("PRExecuted",
		"charterID", strconv.FormatInt(c.ID, 10),
		"specID", strconv.FormatInt(s.ID, 10),
		"prID", strconv.FormatInt(pr.ID, 10),
		"newVersion", strconv.FormatInt(newVer, 10),
		"fastForwarded", strconv.FormatBool(shifted),
		"grantUgnot", strconv.FormatInt(pr.RequestedUgnot, 10),
		"action", actionSummary,
	)
	return true, "executed"
}

// preflightApplyAndBind verifies that pr.Patch cleanly applies to s.Content
// (using exact ApplyPatch when on BaseVersion or ApplyPatchAnchored disjoint
// fast-forward when spec.Version > pr.BaseVersion) and re-checks ParamBinding
// and live external target state if pr.Action.HasAction.
func preflightApplyAndBind(s *LivingSpec, pr *PatchPR) (string, bool, error) {
	var newContent string
	var shifted bool
	var err error

	if s.Version == pr.BaseVersion {
		newContent, err = diff.ApplyPatch(s.Content, pr.Patch)
	} else {
		if !independentRebase(s, pr) {
			return "", false, diff.ErrPatchConflict
		}
		newContent, _, err = diff.ApplyPatchUniquelyAnchored(s.Content, pr.Patch)
		shifted = err == nil
		if err == nil && !sameHunkEdits(s.Content, newContent, pr.Patch) {
			return "", false, diff.ErrPatchConflict
		}
	}
	if err != nil {
		return "", false, err
	}

	if !preservesDirectives(s.Content, newContent, pr.Action) {
		return "", false, diff.ErrParamBindingMismatch
	}
	if pr.Action.HasAction {
		target, ok := getTarget(pr.Action.TargetPkgPath)
		if !ok || !ownsParameter(s, pr.Action.TargetPkgPath, pr.Action.ParamKey) {
			return "", false, diff.ErrPatchConflict
		}
		liveVal, exists := target.GetGovernedParam(pr.Action.ParamKey)
		if !exists || liveVal != pr.Action.ExpectedOldVal {
			return "", false, diff.ErrParamBindingMismatch
		}
		if err := diff.VerifyParamBinding(pr.Patch, pr.Action.ParamKey, pr.Action.ExpectedOldVal, pr.Action.ProposedNewVal); err != nil {
			return "", false, err
		}
		newVal, newCount, newFound := diff.FindParamValue(newContent, pr.Action.ParamKey)
		if !newFound || newCount != 1 || newVal != pr.Action.ProposedNewVal {
			return "", false, diff.ErrParamBindingMismatch
		}
	}
	return newContent, shifted, nil
}

func updateCoAuthorProvenance(s *LivingSpec, author address, units int64) {
	if units <= 0 || !author.IsValid() {
		return
	}
	for i := range s.CoAuthors {
		if s.CoAuthors[i].Author == author {
			s.CoAuthors[i].Units += units
			return
		}
	}
	if len(s.CoAuthors) < MaxCoAuthorsPerSpec {
		s.CoAuthors = append(s.CoAuthors, CoAuthorShare{
			Author: author,
			Units:  units,
		})
	}
}

func unwindAllBackers(c *Charter, pr *PatchPR) {
	for _, addr := range pr.Backers {
		m := getMember(c, addr)
		if m != nil {
			m.removeAllocation(pr.ID)
		}
	}
	pr.Backers = nil
	pr.TotalStaked = 0
}
