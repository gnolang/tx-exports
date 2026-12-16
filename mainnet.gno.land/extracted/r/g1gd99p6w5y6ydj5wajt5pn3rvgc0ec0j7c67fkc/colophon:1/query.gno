package colophon

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
	"gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon_target"
)

// GetOverviewJSON exports protocol-wide live telemetry, all Charters, Specs,
// and Patch PR summaries as deterministic JSON for vm/qeval consumers.
func GetOverviewJSON() string {
	nowH := runtime.ChainHeight()
	realmAddr := runtime.ChainDomain()
	_ = realmAddr
	b := banker.NewReadonlyBanker()
	_ = b

	var sb strings.Builder
	sb.WriteString(`{"pkgPath":`)
	writeJSONStr(&sb, colophonPkgPath)
	sb.WriteString(`,"targetPkgPath":`)
	writeJSONStr(&sb, colophon_target.TargetPkgPath())
	sb.WriteString(`,"chainHeight":`)
	sb.WriteString(strconv.FormatInt(nowH, 10))
	sb.WriteString(`,"totalGovernanceTreasuryUgnot":`)
	sb.WriteString(strconv.FormatInt(TotalGovernanceTreasuryUgnot(), 10))
	sb.WriteString(`,"totalClaimablePatronageUgnot":`)
	sb.WriteString(strconv.FormatInt(totalClaimablePatronage, 10))
	sb.WriteString(`,"charterCount":`)
	sb.WriteString(strconv.Itoa(charters.Size()))
	sb.WriteString(`,"specCount":`)
	sb.WriteString(strconv.Itoa(specs.Size()))
	sb.WriteString(`,"prCount":`)
	sb.WriteString(strconv.Itoa(prs.Size()))

	sb.WriteString(`,"charters":[`)
	first := true
	charters.Iterate("", "", func(_ string, v any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeCharterSummaryJSON(&sb, v.(*Charter))
		return false
	})

	sb.WriteString(`],"specs":[`)
	first = true
	specs.Iterate("", "", func(_ string, v any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writeSpecSummaryJSON(&sb, v.(*LivingSpec))
		return false
	})

	sb.WriteString(`],"prs":[`)
	first = true
	prs.Iterate("", "", func(_ string, v any) bool {
		if !first {
			sb.WriteByte(',')
		}
		first = false
		writePRSummaryJSON(&sb, v.(*PatchPR), nowH)
		return false
	})
	sb.WriteString(`]}`)
	return sb.String()
}

// GetCharterJSON returns full Charter state including conviction params,
// treasury accounting, active timelock, specs, and PRs.
func GetCharterJSON(charterID int64) string {
	c, ok := getCharter(charterID)
	if !ok {
		return `{"error":"charter not found"}`
	}
	nowH := runtime.ChainHeight()
	var sb strings.Builder
	sb.WriteByte('{')
	sb.WriteString(`"id":`)
	sb.WriteString(strconv.FormatInt(c.ID, 10))
	sb.WriteString(`,"slug":`)
	writeJSONStr(&sb, c.Slug)
	sb.WriteString(`,"name":`)
	writeJSONStr(&sb, c.Name)
	sb.WriteString(`,"description":`)
	writeJSONStr(&sb, c.Description)
	sb.WriteString(`,"creator":`)
	writeJSONStr(&sb, c.Creator.String())
	sb.WriteString(`,"chainHeight":`)
	sb.WriteString(strconv.FormatInt(nowH, 10))
	sb.WriteString(`,"governanceTreasuryUgnot":`)
	sb.WriteString(strconv.FormatInt(c.GovernanceTreasuryUgnot, 10))
	sb.WriteString(`,"totalShares":`)
	sb.WriteString(strconv.FormatInt(c.TotalShares, 10))
	sb.WriteString(`,"memberCount":`)
	sb.WriteString(strconv.Itoa(c.Members.Size()))
	sb.WriteString(`,"activeTimelockPrId":`)
	sb.WriteString(strconv.FormatInt(c.ActiveTimelockPRID, 10))
	sb.WriteString(`,"totalRagequits":`)
	sb.WriteString(strconv.FormatInt(c.TotalRagequits, 10))
	sb.WriteString(`,"params":{`)
	sb.WriteString(`"halfLifeBlocks":`)
	sb.WriteString(strconv.FormatInt(c.Params.HalfLifeBlocks, 10))
	sb.WriteString(`,"alpha":`)
	sb.WriteString(strconv.FormatInt(c.Params.Alpha, 10))
	sb.WriteString(`,"timelockBlocks":`)
	sb.WriteString(strconv.FormatInt(c.Params.TimelockBlocks, 10))
	sb.WriteString(`,"betaMaxBps":`)
	sb.WriteString(strconv.FormatInt(c.Params.BetaMaxBps, 10))
	sb.WriteString(`,"editorialFloorBps":`)
	sb.WriteString(strconv.FormatInt(c.Params.EditorialFloorBps, 10))
	sb.WriteString(`,"executableFloorBps":`)
	sb.WriteString(strconv.FormatInt(c.Params.ExecutableFloorBps, 10))
	sb.WriteString(`,"spendRhoBps":`)
	sb.WriteString(strconv.FormatInt(c.Params.SpendRhoBps, 10))
	sb.WriteString(`},"specs":[`)
	for i, sid := range c.SpecIDs {
		if i > 0 {
			sb.WriteByte(',')
		}
		if s, found := getSpec(sid); found {
			writeSpecSummaryJSON(&sb, s)
		}
	}
	sb.WriteString(`],"prs":[`)
	for i, pid := range c.PRIDs {
		if i > 0 {
			sb.WriteByte(',')
		}
		if pr, found := getPR(pid); found {
			writePRSummaryJSON(&sb, pr, nowH)
		}
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetSpecJSON exports full Living Specification state: canonical Markdown,
// 1-hop citations, Co-Author Provenance Ledger, and revision history.
func GetSpecJSON(specID int64) string {
	s, ok := getSpec(specID)
	if !ok {
		return `{"error":"spec not found"}`
	}
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(s.ID, 10))
	sb.WriteString(`,"charterId":`)
	sb.WriteString(strconv.FormatInt(s.CharterID, 10))
	sb.WriteString(`,"code":`)
	writeJSONStr(&sb, s.Code)
	sb.WriteString(`,"title":`)
	writeJSONStr(&sb, s.Title)
	sb.WriteString(`,"author":`)
	writeJSONStr(&sb, s.Author.String())
	sb.WriteString(`,"version":`)
	sb.WriteString(strconv.FormatInt(s.Version, 10))
	sb.WriteString(`,"content":`)
	writeJSONStr(&sb, s.Content)
	sb.WriteString(`,"totalTipsUgnot":`)
	sb.WriteString(strconv.FormatInt(s.TotalTipsUgnot, 10))
	sb.WriteString(`,"totalGrantsUgnot":`)
	sb.WriteString(strconv.FormatInt(s.TotalGrantsUgnot, 10))
	sb.WriteString(`,"createdHeight":`)
	sb.WriteString(strconv.FormatInt(s.CreatedHeight, 10))
	sb.WriteString(`,"updatedHeight":`)
	sb.WriteString(strconv.FormatInt(s.UpdatedHeight, 10))

	sb.WriteString(`,"citations":[`)
	for i, cit := range s.Citations {
		if i > 0 {
			sb.WriteByte(',')
		}
		citedCode := ""
		if cs, found := getSpec(cit.CitedSpecID); found {
			citedCode = cs.Code
		}
		sb.WriteString(`{"citedSpecId":`)
		sb.WriteString(strconv.FormatInt(cit.CitedSpecID, 10))
		sb.WriteString(`,"citedCode":`)
		writeJSONStr(&sb, citedCode)
		sb.WriteString(`,"bps":`)
		sb.WriteString(strconv.FormatInt(cit.Bps, 10))
		sb.WriteByte('}')
	}

	sb.WriteString(`],"coAuthors":[`)
	var totalUnits int64
	for _, ca := range s.CoAuthors {
		totalUnits += ca.Units
	}
	for i, ca := range s.CoAuthors {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"author":`)
		writeJSONStr(&sb, ca.Author.String())
		sb.WriteString(`,"units":`)
		sb.WriteString(strconv.FormatInt(ca.Units, 10))
		sb.WriteString(`,"totalUnits":`)
		sb.WriteString(strconv.FormatInt(totalUnits, 10))
		sb.WriteByte('}')
	}

	sb.WriteString(`],"revisions":[`)
	for i, rev := range s.Revisions {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(`{"version":`)
		sb.WriteString(strconv.FormatInt(rev.Version, 10))
		sb.WriteString(`,"prId":`)
		sb.WriteString(strconv.FormatInt(rev.PRID, 10))
		sb.WriteString(`,"author":`)
		writeJSONStr(&sb, rev.Author.String())
		sb.WriteString(`,"blockHeight":`)
		sb.WriteString(strconv.FormatInt(rev.BlockHeight, 10))
		sb.WriteString(`,"fastForwarded":`)
		sb.WriteString(strconv.FormatBool(rev.FastForwarded))
		sb.WriteString(`,"executedAction":`)
		writeJSONStr(&sb, rev.ExecutedAction)
		sb.WriteString(`,"unifiedDiff":`)
		writeJSONStr(&sb, rev.UnifiedDiff)
		sb.WriteByte('}')
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetPRJSON exports complete live Patch PR telemetry including Myers unified
// diff, ParamBinding status, live effective conviction, 2D threshold, ETA,
// and Timelock countdown.
func GetPRJSON(prID int64) string {
	pr, ok := getPR(prID)
	if !ok {
		return `{"error":"pr not found"}`
	}
	c := mustGetCharter(pr.CharterID)
	s := mustGetSpec(pr.SpecID)
	nowH := runtime.ChainHeight()
	curC := effectiveConviction(c, pr, nowH)
	th := executionThreshold(c, pr)
	eta, reachable := conviction.BlocksToThreshold(c.Params, curC, pr.TotalStaked, th.Threshold)

	var canFastForward bool
	var bindingValid bool
	if pr.Status == StatusAccumulating || pr.Status == StatusTimelocked {
		if _, shifted, err := preflightApplyAndBind(s, pr); err == nil {
			canFastForward = shifted || s.Version == pr.BaseVersion
			bindingValid = true
		}
	} else if pr.Status == StatusExecuted {
		bindingValid = true
	}

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(pr.ID, 10))
	sb.WriteString(`,"charterId":`)
	sb.WriteString(strconv.FormatInt(pr.CharterID, 10))
	sb.WriteString(`,"charterSlug":`)
	writeJSONStr(&sb, c.Slug)
	sb.WriteString(`,"specId":`)
	sb.WriteString(strconv.FormatInt(pr.SpecID, 10))
	sb.WriteString(`,"specCode":`)
	writeJSONStr(&sb, s.Code)
	sb.WriteString(`,"specCurrentVersion":`)
	sb.WriteString(strconv.FormatInt(s.Version, 10))
	sb.WriteString(`,"baseVersion":`)
	sb.WriteString(strconv.FormatInt(pr.BaseVersion, 10))
	sb.WriteString(`,"title":`)
	writeJSONStr(&sb, pr.Title)
	sb.WriteString(`,"rationale":`)
	writeJSONStr(&sb, pr.Rationale)
	sb.WriteString(`,"author":`)
	writeJSONStr(&sb, pr.Author.String())
	sb.WriteString(`,"status":`)
	writeJSONStr(&sb, string(pr.Status))
	sb.WriteString(`,"tier":`)
	writeJSONStr(&sb, pr.Tier.String())
	sb.WriteString(`,"requestedUgnot":`)
	sb.WriteString(strconv.FormatInt(pr.RequestedUgnot, 10))
	sb.WriteString(`,"proposerWeightUnits":`)
	sb.WriteString(strconv.FormatInt(pr.ProposerWeightUnits, 10))
	sb.WriteString(`,"editDistance":`)
	sb.WriteString(strconv.Itoa(pr.Patch.EditDistance))
	sb.WriteString(`,"addedLines":`)
	sb.WriteString(strconv.Itoa(pr.Patch.AddedCount))
	sb.WriteString(`,"deletedLines":`)
	sb.WriteString(strconv.Itoa(pr.Patch.DeletedCount))
	sb.WriteString(`,"unifiedDiff":`)
	writeJSONStr(&sb, pr.UnifiedDiff)
	sb.WriteString(`,"chainHeight":`)
	sb.WriteString(strconv.FormatInt(nowH, 10))
	sb.WriteString(`,"totalStaked":`)
	sb.WriteString(strconv.FormatInt(pr.TotalStaked, 10))
	sb.WriteString(`,"effectiveConviction":`)
	sb.WriteString(strconv.FormatInt(curC, 10))
	sb.WriteString(`,"threshold":`)
	sb.WriteString(strconv.FormatInt(th.Threshold, 10))
	sb.WriteString(`,"requiredBps":`)
	sb.WriteString(strconv.FormatInt(th.RequiredBps, 10))
	sb.WriteString(`,"spendRatioBps":`)
	sb.WriteString(strconv.FormatInt(th.SpendRatioBps, 10))
	sb.WriteString(`,"withinSpendCap":`)
	sb.WriteString(strconv.FormatBool(th.WithinSpendCap))
	sb.WriteString(`,"passable":`)
	sb.WriteString(strconv.FormatBool(th.Passable))
	sb.WriteString(`,"etaBlocks":`)
	sb.WriteString(strconv.FormatInt(eta, 10))
	sb.WriteString(`,"etaReachable":`)
	sb.WriteString(strconv.FormatBool(reachable))
	sb.WriteString(`,"canFastForward":`)
	sb.WriteString(strconv.FormatBool(canFastForward))
	sb.WriteString(`,"paramBindingValid":`)
	sb.WriteString(strconv.FormatBool(bindingValid))
	sb.WriteString(`,"queuedShareSupply":`)
	sb.WriteString(strconv.FormatInt(pr.QueuedShareSupply, 10))
	sb.WriteString(`,"queuedThreshold":`)
	sb.WriteString(strconv.FormatInt(pr.QueuedThreshold, 10))
	sb.WriteString(`,"timelockStartHeight":`)
	sb.WriteString(strconv.FormatInt(pr.TimelockStartHeight, 10))
	sb.WriteString(`,"timelockEndHeight":`)
	sb.WriteString(strconv.FormatInt(pr.TimelockEndHeight, 10))
	sb.WriteString(`,"executedHeight":`)
	sb.WriteString(strconv.FormatInt(pr.ExecutedHeight, 10))
	sb.WriteString(`,"executedVersion":`)
	sb.WriteString(strconv.FormatInt(pr.ExecutedVersion, 10))
	sb.WriteString(`,"fastForwarded":`)
	sb.WriteString(strconv.FormatBool(pr.FastForwarded))
	sb.WriteString(`,"lastNote":`)
	writeJSONStr(&sb, pr.LastNote)
	sb.WriteString(`,"action":{`)
	sb.WriteString(`"hasAction":`)
	sb.WriteString(strconv.FormatBool(pr.Action.HasAction))
	sb.WriteString(`,"targetPkgPath":`)
	writeJSONStr(&sb, pr.Action.TargetPkgPath)
	sb.WriteString(`,"paramKey":`)
	writeJSONStr(&sb, pr.Action.ParamKey)
	sb.WriteString(`,"expectedOldVal":`)
	writeJSONStr(&sb, pr.Action.ExpectedOldVal)
	sb.WriteString(`,"proposedNewVal":`)
	writeJSONStr(&sb, pr.Action.ProposedNewVal)
	sb.WriteString(`}}`)
	return sb.String()
}

// GetMemberJSON returns a member's shares, locked timelock shares, active PR
// allocations, and segregated ClaimablePatronage balance.
func GetMemberJSON(charterID int64, memberAddr string) string {
	c, ok := getCharter(charterID)
	if !ok {
		return `{"error":"charter not found"}`
	}
	addr := address(strings.TrimSpace(memberAddr))
	m := getMember(c, addr)
	var shares, totalAlloc, locked int64
	if m != nil {
		shares = m.Shares
		totalAlloc = m.totalAllocated()
		if c.ActiveTimelockPRID != 0 {
			locked = m.allocationFor(c.ActiveTimelockPRID)
		}
	}
	var sb strings.Builder
	sb.WriteString(`{"charterId":`)
	sb.WriteString(strconv.FormatInt(c.ID, 10))
	sb.WriteString(`,"address":`)
	writeJSONStr(&sb, addr.String())
	sb.WriteString(`,"shares":`)
	sb.WriteString(strconv.FormatInt(shares, 10))
	sb.WriteString(`,"totalAllocated":`)
	sb.WriteString(strconv.FormatInt(totalAlloc, 10))
	sb.WriteString(`,"lockedTimelockShares":`)
	sb.WriteString(strconv.FormatInt(locked, 10))
	sb.WriteString(`,"maxRagequittableShares":`)
	sb.WriteString(strconv.FormatInt(shares-locked, 10))
	sb.WriteString(`,"claimablePatronageUgnot":`)
	sb.WriteString(strconv.FormatInt(getClaimable(addr), 10))
	sb.WriteString(`,"allocations":[`)
	if m != nil {
		for i, a := range m.Allocations {
			if i > 0 {
				sb.WriteByte(',')
			}
			sb.WriteString(`{"prId":`)
			sb.WriteString(strconv.FormatInt(a.PRID, 10))
			sb.WriteString(`,"amount":`)
			sb.WriteString(strconv.FormatInt(a.Amount, 10))
			sb.WriteByte('}')
		}
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// PreviewJoinJSON quotes a deposit against the pre-deposit treasury and supply.
func PreviewJoinJSON(charterID, amountUgnot int64) string {
	c, ok := getCharter(charterID)
	if !ok {
		return `{"error":"charter not found"}`
	}
	minted, reason := quoteJoin(c, amountUgnot)
	var sb strings.Builder
	if reason != "" {
		sb.WriteString(`{"error":`)
		writeJSONStr(&sb, reason)
	} else {
		sb.WriteString(`{"shares":`)
		sb.WriteString(strconv.FormatInt(minted, 10))
		sb.WriteString(`,"amountUgnot":`)
		sb.WriteString(strconv.FormatInt(amountUgnot, 10))
		sb.WriteString(`,"treasuryUgnot":`)
		sb.WriteString(strconv.FormatInt(c.GovernanceTreasuryUgnot, 10))
		sb.WriteString(`,"totalShares":`)
		sb.WriteString(strconv.FormatInt(c.TotalShares, 10))
	}
	sb.WriteByte('}')
	return sb.String()
}

// PreviewConvictionSVG generates the deterministic pure-Gno SVG conviction
// trajectory plot for prID directly from live on-chain state.
func PreviewConvictionSVG(prID int64) string {
	pr, ok := getPR(prID)
	if !ok {
		return `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="80"><text x="20" y="40">PR not found</text></svg>`
	}
	c := mustGetCharter(pr.CharterID)
	nowH := runtime.ChainHeight()
	curC := effectiveConviction(c, pr, nowH)
	th := executionThreshold(c, pr)
	title := "PR #" + strconv.FormatInt(pr.ID, 10) + " Conviction Curve (" + c.Slug + ")"
	return conviction.RenderConvictionSVG(title, c.Params, nowH, curC, pr.TotalStaked, th.Threshold, c.TotalShares, string(pr.Status))
}

// PreviewLineageSVG generates the deterministic pure-Gno SVG lineage &
// 1-hop upstream citation DAG for specID directly from live on-chain state.
func PreviewLineageSVG(specID int64) string {
	s, ok := getSpec(specID)
	if !ok {
		return `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="80"><text x="20" y="40">Spec not found</text></svg>`
	}
	var nodes []diff.LineageNode
	var edges []diff.LineageEdge

	// Column 0: 1-hop upstream normative citations.
	for _, cit := range s.Citations {
		if cs, found := getSpec(cit.CitedSpecID); found {
			cid := "spec-" + strconv.FormatInt(cs.ID, 10)
			nodes = append(nodes, diff.LineageNode{
				ID:       cid,
				Label:    cs.Code + " (v" + strconv.FormatInt(cs.Version, 10) + ")",
				Subtitle: cs.Title,
				Column:   0,
			})
			edges = append(edges, diff.LineageEdge{
				FromID: cid,
				ToID:   "focus",
				Label:  strconv.FormatInt(cit.Bps, 10) + " bps",
			})
		}
	}

	// Column 1: focused Living Spec.
	nodes = append(nodes, diff.LineageNode{
		ID:        "focus",
		Label:     s.Code + " (v" + strconv.FormatInt(s.Version, 10) + ")",
		Subtitle:  strconv.Itoa(len(s.CoAuthors)) + " co-author(s)",
		Column:    1,
		Highlight: true,
	})

	// Column 2: bound @param targets found in spec content.
	lines := diff.SplitLines(s.Content)
	seenParam := make(map[string]bool)
	for _, line := range lines {
		k, v, ok := diff.ParseParamLine(line)
		if !ok || seenParam[k] {
			continue
		}
		seenParam[k] = true
		nid := "param-" + k
		liveVal, exists := colophon_target.GetGovernedParam(k)
		sub := "spec=" + v
		if exists {
			sub = "live=" + liveVal
		}
		nodes = append(nodes, diff.LineageNode{
			ID:       nid,
			Label:    "@param[" + k + "]",
			Subtitle: sub,
			Column:   2,
		})
		edges = append(edges, diff.LineageEdge{
			FromID: "focus",
			ToID:   nid,
			Label:  "cross(cur)",
		})
	}

	title := s.Code + " Acyclic Lineage & ParamBinding DAG"
	return diff.RenderLineageSVG(title, nodes, edges)
}

// PreviewRagequitJSON simulates a Minority Ragequit of burnShares against
// charterID's full un-executed GovernanceTreasuryUgnot and reports whether
// the active TIMELOCKED PR would be auto-vetoed by post-exit solvency/threshold.
func PreviewRagequitJSON(charterID, burnShares int64) string {
	c, ok := getCharter(charterID)
	if !ok {
		return `{"error":"charter not found"}`
	}
	payout, valid := conviction.ComputeRagequitPayout(burnShares, c.TotalShares, c.GovernanceTreasuryUgnot)
	postShares := c.TotalShares - burnShares
	postTreasury := c.GovernanceTreasuryUgnot - payout

	var activePRID int64
	var preTh, postTh conviction.ThresholdResult
	var curC int64
	var wouldAutoVeto bool

	if c.ActiveTimelockPRID != 0 {
		if pr, found := getPR(c.ActiveTimelockPRID); found {
			activePRID = pr.ID
			curC = effectiveConviction(c, pr, runtime.ChainHeight())
			preTh = executionThreshold(c, pr)
			if valid && postShares > 0 {
				postTh = thresholdForTreasury(c, pr, postTreasury)
				wouldAutoVeto = !postTh.Passable || curC < postTh.Threshold || pr.RequestedUgnot > postTreasury
			} else if valid {
				wouldAutoVeto = true
			}
		}
	}

	var sb strings.Builder
	sb.WriteString(`{"charterId":`)
	sb.WriteString(strconv.FormatInt(c.ID, 10))
	sb.WriteString(`,"burnShares":`)
	sb.WriteString(strconv.FormatInt(burnShares, 10))
	sb.WriteString(`,"valid":`)
	sb.WriteString(strconv.FormatBool(valid))
	sb.WriteString(`,"payoutUgnot":`)
	sb.WriteString(strconv.FormatInt(payout, 10))
	sb.WriteString(`,"preTreasuryUgnot":`)
	sb.WriteString(strconv.FormatInt(c.GovernanceTreasuryUgnot, 10))
	sb.WriteString(`,"postTreasuryUgnot":`)
	sb.WriteString(strconv.FormatInt(postTreasury, 10))
	sb.WriteString(`,"preTotalShares":`)
	sb.WriteString(strconv.FormatInt(c.TotalShares, 10))
	sb.WriteString(`,"postTotalShares":`)
	sb.WriteString(strconv.FormatInt(postShares, 10))
	sb.WriteString(`,"activeTimelockPrId":`)
	sb.WriteString(strconv.FormatInt(activePRID, 10))
	sb.WriteString(`,"activeConviction":`)
	sb.WriteString(strconv.FormatInt(curC, 10))
	sb.WriteString(`,"preThreshold":`)
	sb.WriteString(strconv.FormatInt(preTh.Threshold, 10))
	sb.WriteString(`,"postThreshold":`)
	sb.WriteString(strconv.FormatInt(postTh.Threshold, 10))
	sb.WriteString(`,"postPassable":`)
	sb.WriteString(strconv.FormatBool(postTh.Passable))
	sb.WriteString(`,"wouldAutoVeto":`)
	sb.WriteString(strconv.FormatBool(wouldAutoVeto))
	sb.WriteByte('}')
	return sb.String()
}

// PreviewDiffJSON runs the exact on-chain Myers O(ND) diff, ParamBinding check,
// and 2D threshold calculator via read-only vm/qeval before signing SubmitPatchPR.
func PreviewDiffJSON(
	specID int64,
	proposedText, targetPkgPath, paramKey, expectedOldVal, proposedNewVal string,
	requestedUgnot int64,
) string {
	s, ok := getSpec(specID)
	if !ok {
		return `{"ok":false,"error":"spec not found"}`
	}
	c := mustGetCharter(s.CharterID)

	patch, err := diff.CreatePatch(s.Content, proposedText)
	if err != nil {
		var sb strings.Builder
		sb.WriteString(`{"ok":false,"error":`)
		writeJSONStr(&sb, err.Error())
		sb.WriteByte('}')
		return sb.String()
	}

	tier := conviction.TierEditorial
	action := draftAction(targetPkgPath, paramKey, expectedOldVal, proposedNewVal)
	bindingMsg := "editorial (no cross-realm action)"
	if action.HasAction {
		tier = conviction.TierExecutable
		bindingMsg = "verified: @param[" + action.ParamKey + "] " + action.ExpectedOldVal + " -> " + action.ProposedNewVal
	}
	bindingIssue := draftBindingIssue(s, proposedText, patch, action)
	if bindingIssue != "" {
		bindingMsg = bindingIssue
	}

	th := conviction.ComputeThreshold(c.Params, tier, requestedUgnot, c.GovernanceTreasuryUgnot, c.TotalShares)
	udiff := diff.FormatUnifiedDiff(patch, s.Code+"@v"+strconv.FormatInt(s.Version, 10), s.Code+"@draft")

	var sb strings.Builder
	sb.WriteString(`{"ok":true,"editDistance":`)
	sb.WriteString(strconv.Itoa(patch.EditDistance))
	sb.WriteString(`,"addedLines":`)
	sb.WriteString(strconv.Itoa(patch.AddedCount))
	sb.WriteString(`,"deletedLines":`)
	sb.WriteString(strconv.Itoa(patch.DeletedCount))
	sb.WriteString(`,"tier":`)
	writeJSONStr(&sb, tier.String())
	sb.WriteString(`,"paramBindingOk":`)
	sb.WriteString(strconv.FormatBool(bindingIssue == ""))
	sb.WriteString(`,"canonicalBindingChecked":true`)
	sb.WriteString(`,"paramBindingMessage":`)
	writeJSONStr(&sb, bindingMsg)
	sb.WriteString(`,"threshold":`)
	sb.WriteString(strconv.FormatInt(th.Threshold, 10))
	sb.WriteString(`,"requiredBps":`)
	sb.WriteString(strconv.FormatInt(th.RequiredBps, 10))
	sb.WriteString(`,"withinSpendCap":`)
	sb.WriteString(strconv.FormatBool(th.WithinSpendCap))
	sb.WriteString(`,"passable":`)
	sb.WriteString(strconv.FormatBool(th.Passable))
	sb.WriteString(`,"unifiedDiff":`)
	writeJSONStr(&sb, udiff)
	sb.WriteByte('}')
	return sb.String()
}

func writeCharterSummaryJSON(sb *strings.Builder, c *Charter) {
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(c.ID, 10))
	sb.WriteString(`,"slug":`)
	writeJSONStr(sb, c.Slug)
	sb.WriteString(`,"name":`)
	writeJSONStr(sb, c.Name)
	sb.WriteString(`,"governanceTreasuryUgnot":`)
	sb.WriteString(strconv.FormatInt(c.GovernanceTreasuryUgnot, 10))
	sb.WriteString(`,"totalShares":`)
	sb.WriteString(strconv.FormatInt(c.TotalShares, 10))
	sb.WriteString(`,"halfLifeBlocks":`)
	sb.WriteString(strconv.FormatInt(c.Params.HalfLifeBlocks, 10))
	sb.WriteString(`,"timelockBlocks":`)
	sb.WriteString(strconv.FormatInt(c.Params.TimelockBlocks, 10))
	sb.WriteString(`,"betaMaxBps":`)
	sb.WriteString(strconv.FormatInt(c.Params.BetaMaxBps, 10))
	sb.WriteString(`,"activeTimelockPrId":`)
	sb.WriteString(strconv.FormatInt(c.ActiveTimelockPRID, 10))
	sb.WriteString(`,"specCount":`)
	sb.WriteString(strconv.Itoa(len(c.SpecIDs)))
	sb.WriteString(`,"prCount":`)
	sb.WriteString(strconv.Itoa(len(c.PRIDs)))
	sb.WriteByte('}')
}

func writeSpecSummaryJSON(sb *strings.Builder, s *LivingSpec) {
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(s.ID, 10))
	sb.WriteString(`,"charterId":`)
	sb.WriteString(strconv.FormatInt(s.CharterID, 10))
	sb.WriteString(`,"code":`)
	writeJSONStr(sb, s.Code)
	sb.WriteString(`,"title":`)
	writeJSONStr(sb, s.Title)
	sb.WriteString(`,"version":`)
	sb.WriteString(strconv.FormatInt(s.Version, 10))
	sb.WriteString(`,"author":`)
	writeJSONStr(sb, s.Author.String())
	sb.WriteString(`,"citationCount":`)
	sb.WriteString(strconv.Itoa(len(s.Citations)))
	sb.WriteString(`,"coAuthorCount":`)
	sb.WriteString(strconv.Itoa(len(s.CoAuthors)))
	sb.WriteString(`,"totalTipsUgnot":`)
	sb.WriteString(strconv.FormatInt(s.TotalTipsUgnot, 10))
	sb.WriteString(`,"totalGrantsUgnot":`)
	sb.WriteString(strconv.FormatInt(s.TotalGrantsUgnot, 10))
	sb.WriteByte('}')
}

func writePRSummaryJSON(sb *strings.Builder, pr *PatchPR, nowH int64) {
	c := mustGetCharter(pr.CharterID)
	curC := effectiveConviction(c, pr, nowH)
	th := executionThreshold(c, pr)
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatInt(pr.ID, 10))
	sb.WriteString(`,"charterId":`)
	sb.WriteString(strconv.FormatInt(pr.CharterID, 10))
	sb.WriteString(`,"specId":`)
	sb.WriteString(strconv.FormatInt(pr.SpecID, 10))
	sb.WriteString(`,"title":`)
	writeJSONStr(sb, pr.Title)
	sb.WriteString(`,"status":`)
	writeJSONStr(sb, string(pr.Status))
	sb.WriteString(`,"tier":`)
	writeJSONStr(sb, pr.Tier.String())
	sb.WriteString(`,"hasAction":`)
	sb.WriteString(strconv.FormatBool(pr.Action.HasAction))
	sb.WriteString(`,"paramKey":`)
	writeJSONStr(sb, pr.Action.ParamKey)
	sb.WriteString(`,"expectedOldVal":`)
	writeJSONStr(sb, pr.Action.ExpectedOldVal)
	sb.WriteString(`,"proposedNewVal":`)
	writeJSONStr(sb, pr.Action.ProposedNewVal)
	sb.WriteString(`,"requestedUgnot":`)
	sb.WriteString(strconv.FormatInt(pr.RequestedUgnot, 10))
	sb.WriteString(`,"totalStaked":`)
	sb.WriteString(strconv.FormatInt(pr.TotalStaked, 10))
	sb.WriteString(`,"effectiveConviction":`)
	sb.WriteString(strconv.FormatInt(curC, 10))
	sb.WriteString(`,"threshold":`)
	sb.WriteString(strconv.FormatInt(th.Threshold, 10))
	sb.WriteString(`,"timelockEndHeight":`)
	sb.WriteString(strconv.FormatInt(pr.TimelockEndHeight, 10))
	sb.WriteByte('}')
}

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}
