package colophon

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g13whh0u44ff065ny2j7t2903m2a8gxq7c3ck3n7/conviction"
	"gno.land/p/g13whh0u44ff065ny2j7t2903m2a8gxq7c3ck3n7/diff"
	"gno.land/p/nt/ufmt/v0"
)

// SubmitPatchPR computes an on-chain Eugene Myers O(ND) diff against a Living
// Specification, machine-verifies ParamBinding if a cross-realm ActionSpec is
// attached (defeating "Liar Patch" attacks), and opens a conviction-governed PR.
//
// Pass empty targetPkgPath/paramKey/expectedOldVal/proposedNewVal for a
// TierEditorial prose-only specification patch.
func SubmitPatchPR(
	cur realm,
	charterID, specID int64,
	title, rationale, proposedText string,
	requestedUgnot, proposerWeightUnits int64,
	targetPkgPath, paramKey, expectedOldVal, proposedNewVal string,
) int64 {
	c := mustGetCharter(charterID)
	s := mustGetSpec(specID)
	if s.CharterID != c.ID {
		panic("colophon: spec does not belong to specified charter")
	}

	caller := cur.Previous().Address()
	pr := submitPatchPRInternal(
		c, s, caller,
		title, rationale, proposedText,
		requestedUgnot, proposerWeightUnits,
		targetPkgPath, paramKey, expectedOldVal, proposedNewVal,
	)

	chain.Emit("PatchPRSubmitted",
		"charterID", strconv.FormatInt(c.ID, 10),
		"specID", strconv.FormatInt(s.ID, 10),
		"prID", strconv.FormatInt(pr.ID, 10),
		"tier", pr.Tier.String(),
		"author", caller.String(),
		"requestedUgnot", strconv.FormatInt(requestedUgnot, 10),
	)
	return pr.ID
}

func submitPatchPRInternal(
	c *Charter,
	s *LivingSpec,
	author address,
	title, rationale, proposedText string,
	requestedUgnot, proposerWeightUnits int64,
	targetPkgPath, paramKey, expectedOldVal, proposedNewVal string,
) *PatchPR {
	title = strings.TrimSpace(title)
	rationale = strings.TrimSpace(rationale)
	if title == "" || len(title) > MaxTitleLen {
		panic("colophon: invalid PR title (1..120 chars)")
	}
	if len(rationale) > MaxRationaleLen {
		panic("colophon: PR rationale exceeds MaxRationaleLen (600)")
	}
	if requestedUgnot < 0 {
		panic("colophon: requestedUgnot cannot be negative")
	}
	if proposerWeightUnits < 0 || proposerWeightUnits > MaxProposerWeightUnits {
		panic(ufmt.Sprintf("colophon: proposerWeightUnits must be in [0, %d]", MaxProposerWeightUnits))
	}

	patch, err := diff.CreatePatch(s.Content, proposedText)
	if err != nil {
		panic("colophon: Myers diff failed: " + err.Error())
	}
	if len(patch.Hunks) == 0 {
		panic("colophon: proposed text produces an empty diff")
	}

	targetPkgPath = strings.TrimSpace(targetPkgPath)
	paramKey = strings.TrimSpace(paramKey)
	expectedOldVal = strings.TrimSpace(expectedOldVal)
	proposedNewVal = strings.TrimSpace(proposedNewVal)

	var action ActionSpec
	tier := conviction.TierEditorial

	if targetPkgPath != "" || paramKey != "" || expectedOldVal != "" || proposedNewVal != "" {
		if targetPkgPath == "" || paramKey == "" || expectedOldVal == "" || proposedNewVal == "" {
			panic("colophon: incomplete executable ActionSpec (targetPkgPath, paramKey, expectedOldVal, proposedNewVal are all required)")
		}
		if !ownsParameter(s, targetPkgPath, paramKey) {
			panic("colophon: wrong authoritative charter or spec")
		}
		verifyExecutableAction(s.Content, proposedText, patch, targetPkgPath, paramKey, expectedOldVal, proposedNewVal)
		action = ActionSpec{
			HasAction:      true,
			TargetPkgPath:  targetPkgPath,
			ParamKey:       paramKey,
			ExpectedOldVal: expectedOldVal,
			ProposedNewVal: proposedNewVal,
		}
		tier = conviction.TierExecutable
	}

	if !preservesDirectives(s.Content, proposedText, action) {
		panic("colophon: noncanonical or unauthorized governed directive change")
	}

	// If the charter has a funded treasury and requestedUgnot > 0, check BetaMax cap upfront.
	if requestedUgnot > 0 && c.GovernanceTreasuryUgnot > 0 {
		th := conviction.ComputeThreshold(c.Params, tier, requestedUgnot, c.GovernanceTreasuryUgnot, c.TotalShares)
		if !th.WithinSpendCap {
			panic(ufmt.Sprintf("colophon: requested grant %d ugnot exceeds charter beta_max cap (%d bps)", requestedUgnot, c.Params.BetaMaxBps))
		}
	}

	nowH := runtime.ChainHeight()
	oldLabel := ufmt.Sprintf("%s@v%d", s.Code, s.Version)
	newLabel := ufmt.Sprintf("%s@pr-%d", s.Code, nextPRID)

	pr := &PatchPR{
		ID:                  nextPRID,
		CharterID:           c.ID,
		SpecID:              s.ID,
		BaseVersion:         s.Version,
		Title:               title,
		Rationale:           rationale,
		Author:              author,
		Patch:               patch,
		UnifiedDiff:         diff.FormatUnifiedDiff(patch, oldLabel, newLabel),
		Tier:                tier,
		Action:              action,
		RequestedUgnot:      requestedUgnot,
		ProposerWeightUnits: proposerWeightUnits,
		Status:              StatusAccumulating,
		LastHeight:          nowH,
		CreatedHeight:       nowH,
	}
	nextPRID++
	prs.Set(padID(pr.ID), pr)
	c.PRIDs = append(c.PRIDs, pr.ID)
	return pr
}

// verifyExecutableAction enforces Machine-Verified Spec-to-Callback Clause
// Binding (ParamBinding):
//  1. Target realm is registered as a conviction.GovernedTarget.
//  2. Live target parameter currently holds expectedOldVal.
//  3. Current canonical spec declares `@param[paramKey] = expectedOldVal` exactly once.
//  4. Myers diff literally removes `@param[paramKey] = expectedOldVal` and inserts
//     `@param[paramKey] = proposedNewVal` with zero conflicting mutations.
//  5. Resulting proposed spec declares `@param[paramKey] = proposedNewVal` exactly once.
func verifyExecutableAction(
	baseContent, proposedContent string,
	patch diff.Patch,
	targetPkgPath, paramKey, expectedOldVal, proposedNewVal string,
) {
	target, ok := getTarget(targetPkgPath)
	if !ok {
		panic("colophon: unregistered governed target realm: " + targetPkgPath)
	}
	liveVal, exists := target.GetGovernedParam(paramKey)
	if !exists {
		panic(ufmt.Sprintf("colophon: target %q has no governed param %q", targetPkgPath, paramKey))
	}
	if liveVal != expectedOldVal {
		panic(ufmt.Sprintf("colophon: live target param %q=%q does not match expectedOldVal=%q", paramKey, liveVal, expectedOldVal))
	}

	baseVal, baseCount, baseFound := diff.FindParamValue(baseContent, paramKey)
	if !baseFound || baseCount != 1 || baseVal != expectedOldVal {
		panic(ufmt.Sprintf("colophon: base spec must declare @param[%s] = %s exactly once (found=%v count=%d val=%q)", paramKey, expectedOldVal, baseFound, baseCount, baseVal))
	}

	if err := diff.VerifyParamBinding(patch, paramKey, expectedOldVal, proposedNewVal); err != nil {
		panic("colophon: Liar Patch rejected — " + err.Error())
	}

	newVal, newCount, newFound := diff.FindParamValue(proposedContent, paramKey)
	if !newFound || newCount != 1 || newVal != proposedNewVal {
		panic(ufmt.Sprintf("colophon: proposed spec must declare @param[%s] = %s exactly once (found=%v count=%d val=%q)", paramKey, proposedNewVal, newFound, newCount, newVal))
	}
}

// RebasePR lets the PR author re-diff against the latest canonical spec version
// after an overlapping conflict (StatusNeedsRebase) or while accumulating.
//
// SECURITY (Anti-Trojan Rebase): Because the author supplies modified diff
// hunks, RebasePR ALWAYS resets accumulated conviction (LastConviction -> 0)
// so prior voter consent can never be hijacked onto altered text. Disjoint
// immutable PRs never need RebasePR — they auto-fast-forward via
// diff.ApplyPatchAnchored with 100% of conviction preserved.
func RebasePR(cur realm, prID int64, newProposedText string) {
	pr := mustGetPR(prID)
	caller := cur.Previous().Address()
	if caller != pr.Author {
		panic("colophon: only PR author can rebase")
	}
	if pr.Status != StatusAccumulating && pr.Status != StatusNeedsRebase {
		panic("colophon: PR cannot be rebased in status " + string(pr.Status))
	}

	s := mustGetSpec(pr.SpecID)
	patch, err := diff.CreatePatch(s.Content, newProposedText)
	if err != nil {
		panic("colophon: rebase Myers diff failed: " + err.Error())
	}
	if len(patch.Hunks) == 0 {
		panic("colophon: rebased text produces an empty diff")
	}

	if !preservesDirectives(s.Content, newProposedText, pr.Action) {
		panic("colophon: noncanonical or unauthorized governed directive change")
	}
	if pr.Action.HasAction {
		if !ownsParameter(s, pr.Action.TargetPkgPath, pr.Action.ParamKey) {
			panic("colophon: wrong authoritative charter or spec")
		}
		verifyExecutableAction(
			s.Content, newProposedText, patch,
			pr.Action.TargetPkgPath, pr.Action.ParamKey, pr.Action.ExpectedOldVal, pr.Action.ProposedNewVal,
		)
	}

	nowH := runtime.ChainHeight()
	oldLabel := ufmt.Sprintf("%s@v%d", s.Code, s.Version)
	newLabel := ufmt.Sprintf("%s@pr-%d-rebased", s.Code, pr.ID)

	pr.Patch = patch
	pr.BaseVersion = s.Version
	pr.UnifiedDiff = diff.FormatUnifiedDiff(patch, oldLabel, newLabel)
	pr.Status = StatusAccumulating
	// Mandatory anti-Trojan reset: zero accumulated conviction!
	unwindAllBackers(mustGetCharter(pr.CharterID), pr)
	pr.LastConviction = 0
	pr.LastHeight = nowH
	pr.LastNote = ufmt.Sprintf("Rebased onto v%d at height %d (conviction reset to 0)", s.Version, nowH)

	chain.Emit("PRRebased",
		"prID", strconv.FormatInt(pr.ID, 10),
		"specID", strconv.FormatInt(s.ID, 10),
		"newBaseVersion", strconv.FormatInt(s.Version, 10),
	)
}

// CancelPR allows the PR author to cancel a PR while it is NOT in Timelock
// (forbidding Timelock cancellation prevents Fake-Raid Purge attacks where an
// attacker tricks dissenters into Ragequitting and then cancels the proposal).
func CancelPR(cur realm, prID int64) {
	pr := mustGetPR(prID)
	caller := cur.Previous().Address()
	if caller != pr.Author {
		panic("colophon: only PR author can cancel")
	}
	if pr.Status == StatusTimelocked {
		panic("colophon: cannot cancel a TIMELOCKED PR (Fake-Raid Purge protection)")
	}
	if pr.Status == StatusExecuted || pr.Status == StatusCancelled {
		panic("colophon: PR already finalized")
	}

	c := mustGetCharter(pr.CharterID)
	unwindAllBackers(c, pr)
	pr.Status = StatusCancelled
	pr.LastNote = ufmt.Sprintf("Cancelled by author at height %d", runtime.ChainHeight())

	chain.Emit("PRCancelled",
		"prID", strconv.FormatInt(pr.ID, 10),
		"author", caller.String(),
	)
}
