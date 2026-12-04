package colophon

import (
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/conviction"
	"gno.land/p/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/diff"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1gd99p6w5y6ydj5wajt5pn3rvgc0ec0j7c67fkc/colophon_target"
)

const renderPageSize = 15

func selfRoute(suffix string) string {
	rel := strings.TrimPrefix(colophonPkgPath, runtime.ChainDomain())
	if suffix == "" {
		return rel
	}
	return rel + ":" + suffix
}

func targetRoute() string {
	return strings.TrimPrefix(colophon_target.TargetPkgPath(), runtime.ChainDomain())
}

func svgMarkdownImage(alt, svg string) string {
	encoded := base64.StdEncoding.EncodeToString([]byte(svg))
	return ufmt.Sprintf("![%s](data:image/svg+xml;base64,%s)", sanitize.InlineText(alt), encoded)
}

func topNav() string {
	return ufmt.Sprintf(
		"[Colophon Home](%s) · [Onyx Core Charter](%s) · [Tavern Sandbox (Fast-Cycle)](%s) · [Governed Target Realm](%s)\n\n---\n\n",
		selfRoute(""),
		selfRoute("charter/1"),
		selfRoute("charter/2"),
		targetRoute(),
	)
}

// Render serves the native paginated gnoweb editorial & governance UI across:
//   - ""                     : Protocol Masthead, Charters, Living Specs, Active PRs
//   - "charter/<id>"         : Charter parameters, Treasury, Specs, and PR queue
//   - "spec/<id>"            : Canonical Living Spec, @param live binding, Lineage SVG, Provenance
//   - "spec/<id>/v/<ver>"    : Historical revision snapshot & Myers unified diff
//   - "pr/<id>"              : Patch PR Myers diff, ParamBinding receipt, Conviction Curve SVG, Ragequit telemetry
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome(1)
	}

	parts := strings.Split(path, "/")
	switch {
	case len(parts) == 2 && parts[0] == "page":
		return renderHome(nativePage(parts[1]))
	case (len(parts) == 2 || (len(parts) == 4 && parts[2] == "page")) && parts[0] == "charter":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Invalid Charter ID\n\n" + topNav()
		}
		page := 1
		if len(parts) == 4 {
			page = nativePage(parts[3])
		}
		return renderCharter(id, page)

	case len(parts) == 2 && parts[0] == "spec":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Invalid Spec ID\n\n" + topNav()
		}
		return renderSpec(id)

	case len(parts) == 4 && parts[0] == "spec" && parts[2] == "v":
		id, err1 := strconv.ParseInt(parts[1], 10, 64)
		ver, err2 := strconv.ParseInt(parts[3], 10, 64)
		if err1 != nil || err2 != nil {
			return "# Invalid Spec Revision Route\n\n" + topNav()
		}
		return renderSpecVersion(id, ver)

	case len(parts) == 2 && parts[0] == "pr":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Invalid PR ID\n\n" + topNav()
		}
		return renderPR(id)

	default:
		return "# Colophon — Route Not Found\n\n" + topNav() + "Valid routes: `charter/<id>`, `spec/<id>`, `spec/<id>/v/<ver>`, `pr/<id>`.\n"
	}
}

func nativePage(segment string) int {
	page, err := strconv.Atoi(segment)
	if err != nil || page < 1 {
		return 1
	}
	return page
}

func pageInfo(page, count int, prefix string) (int, string) {
	lastPage := 1
	if count > 0 {
		lastPage += (count - 1) / renderPageSize
	}
	if page > lastPage {
		page = lastPage
	}
	nav := ufmt.Sprintf("**Page %d of %d**", page, lastPage)
	if page > 1 {
		nav += ufmt.Sprintf(" · [Previous page](%s)", selfRoute(prefix+strconv.Itoa(page-1)))
	}
	if page < lastPage {
		nav += ufmt.Sprintf(" · [Next page](%s)", selfRoute(prefix+strconv.Itoa(page+1)))
	}
	return (page - 1) * renderPageSize, nav + "\n\n"
}

func joinLink(c *Charter) string {
	const deposit = 100000
	shares, reason := quoteJoin(c, deposit)
	if reason != "" {
		return "Join unavailable"
	}
	url := txlink.NewLink("JoinCharterWithMinimum").AddArgs("charterID", strconv.FormatInt(c.ID, 10),
		"minShares", strconv.FormatInt(shares, 10)).SetSend("100000ugnot").URL()
	return ufmt.Sprintf("[Join for at least %d shares (+100k ugnot)](%s)", shares, url)
}

func renderHome(page int) string {
	nowH := runtime.ChainHeight()
	liveFee, _ := colophon_target.GetGovernedParam("FeeBps")

	var b strings.Builder
	b.WriteString("# Colophon — Executable Specifications & Conviction Governance\n\n")
	b.WriteString("> On Colophon, the canonical `gnoweb` Markdown specification **is** the governing state machine of the protocol. Ratifying an on-chain Eugene Myers O(ND) diff atomically verifies its `@param` directive, survives a Minority Ragequit Timelock, and executes the live Interrealm v2 `cross(cur)` state transition.\n\n")
	b.WriteString(topNav())
	count := charters.Size()
	if specs.Size() > count {
		count = specs.Size()
	}
	if prs.Size() > count {
		count = prs.Size()
	}
	offset, navigation := pageInfo(page, count, "page/")
	b.WriteString(navigation)

	b.WriteString(ufmt.Sprintf(
		"**Block Height:** `%d` · **Governance Treasury:** `%d ugnot` · **Claimable Patronage (Segregated):** `%d ugnot` · **Live Target `FeeBps`:** `%s`\n\n",
		nowH,
		TotalGovernanceTreasuryUgnot(),
		totalClaimablePatronage,
		sanitize.InlineText(liveFee),
	))

	b.WriteString("## Active Charters\n\n")
	b.WriteString("| Charter | Slug | Cadence (`H / T`) | Max Spend | Treasury (`ugnot`) | Total Shares | Active Timelock | Action |\n")
	b.WriteString("|---|---|---|---|---|---|---|---|\n")
	charters.IterateByOffset(offset, renderPageSize, func(_ string, v any) bool {
		c := v.(*Charter)
		tl := "Idle"
		if c.ActiveTimelockPRID != 0 {
			tl = ufmt.Sprintf("[PR #%d](%s)", c.ActiveTimelockPRID, selfRoute("pr/"+strconv.FormatInt(c.ActiveTimelockPRID, 10)))
		}
		b.WriteString(ufmt.Sprintf(
			"| [%s](%s) | `%s` | `%d / %d blk` | `%d bps` | `%d` | `%d` | %s | %s |\n",
			sanitize.TableCell(c.Name),
			selfRoute("charter/"+strconv.FormatInt(c.ID, 10)),
			sanitize.TableCell(c.Slug),
			c.Params.HalfLifeBlocks,
			c.Params.TimelockBlocks,
			c.Params.BetaMaxBps,
			c.GovernanceTreasuryUgnot,
			c.TotalShares,
			tl,
			joinLink(c),
		))
		return false
	})

	b.WriteString("\n## Canonical Living Specifications\n\n")
	b.WriteString("| Spec | Title | Charter | Version | Citations | Co-Authors | Tips + Grants (`ugnot`) |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	specs.IterateByOffset(offset, renderPageSize, func(_ string, v any) bool {
		s := v.(*LivingSpec)
		c := mustGetCharter(s.CharterID)
		b.WriteString(ufmt.Sprintf(
			"| [%s](%s) | %s | [`%s`](%s) | `v%d` | `%d` | `%d` | `%d` |\n",
			sanitize.TableCell(s.Code),
			selfRoute("spec/"+strconv.FormatInt(s.ID, 10)),
			sanitize.TableCell(s.Title),
			sanitize.TableCell(c.Slug),
			selfRoute("charter/"+strconv.FormatInt(c.ID, 10)),
			s.Version,
			len(s.Citations),
			len(s.CoAuthors),
			s.TotalTipsUgnot+s.TotalGrantsUgnot,
		))
		return false
	})

	b.WriteString("\n## Patch Pull Requests\n\n")
	b.WriteString("| PR | Spec | Tier | Binding | Status | Conviction / Threshold | Grant (`ugnot`) |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	prs.ReverseIterateByOffset(offset, renderPageSize, func(_ string, v any) bool {
		pr := v.(*PatchPR)
		c := mustGetCharter(pr.CharterID)
		s := mustGetSpec(pr.SpecID)
		curC := effectiveConviction(c, pr, nowH)
		th := executionThreshold(c, pr)
		binding := "Prose only"
		if pr.Action.HasAction {
			binding = ufmt.Sprintf("`%s: %s -> %s`", sanitize.TableCell(pr.Action.ParamKey), sanitize.TableCell(pr.Action.ExpectedOldVal), sanitize.TableCell(pr.Action.ProposedNewVal))
		}
		b.WriteString(ufmt.Sprintf(
			"| [PR #%d — %s](%s) | [%s](%s) | `%s` | %s | **`%s`** | `%d / %d` | `%d` |\n",
			pr.ID,
			sanitize.TableCell(pr.Title),
			selfRoute("pr/"+strconv.FormatInt(pr.ID, 10)),
			sanitize.TableCell(s.Code),
			selfRoute("spec/"+strconv.FormatInt(s.ID, 10)),
			pr.Tier.String(),
			binding,
			string(pr.Status),
			curC,
			th.Threshold,
			pr.RequestedUgnot,
		))
		return false
	})

	seedURL := txlink.NewLink("SeedFreshDemoCycle").URL()
	claimURL := txlink.NewLink("ClaimPatronage").URL()
	b.WriteString("\n## Quick Actions\n\n")
	b.WriteString(ufmt.Sprintf("- [Seed Fresh Sandbox Demo Cycle](%s) · [Claim Accrued Patronage](%s) · [Inspect Governed Target Realm](%s)\n", seedURL, claimURL, targetRoute()))
	return b.String()
}

func renderCharter(charterID int64, page int) string {
	c, ok := getCharter(charterID)
	if !ok {
		return "# Charter Not Found\n\n" + topNav()
	}
	nowH := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s (`%s`)\n\n", sanitize.InlineText(c.Name), sanitize.InlineText(c.Slug)))
	b.WriteString("> " + sanitize.InlineText(c.Description) + "\n\n")
	b.WriteString(topNav())

	count := len(c.SpecIDs)
	if len(c.PRIDs) > count {
		count = len(c.PRIDs)
	}
	offset, navigation := pageInfo(page, count, "charter/"+strconv.FormatInt(charterID, 10)+"/page/")
	rqURL := txlink.NewLink("Ragequit").AddArgs("charterID", strconv.FormatInt(c.ID, 10), "burnShares", "50000").URL()

	b.WriteString("| Metric | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Governance Treasury (100%% Ragequittable) | `%d ugnot` |\n", c.GovernanceTreasuryUgnot))
	b.WriteString(ufmt.Sprintf("| Total Charter Shares | `%d` (`%d` members) |\n", c.TotalShares, c.Members.Size()))
	b.WriteString(ufmt.Sprintf("| Conviction Half-Life / Alpha | `%d blocks` (`alpha = %d / 1e9`) |\n", c.Params.HalfLifeBlocks, c.Params.Alpha))
	b.WriteString(ufmt.Sprintf("| Serial Ragequit Timelock | `%d blocks` |\n", c.Params.TimelockBlocks))
	b.WriteString(ufmt.Sprintf("| 2D Threshold Floors (Editorial / Executable) | `%d bps` / `%d bps` |\n", c.Params.EditorialFloorBps, c.Params.ExecutableFloorBps))
	b.WriteString(ufmt.Sprintf("| Max Single-PR Spend Cap (`beta_max`) | `%d bps` |\n", c.Params.BetaMaxBps))
	b.WriteString(ufmt.Sprintf("| Completed Ragequits | `%d` |\n\n", c.TotalRagequits))

	b.WriteString(ufmt.Sprintf("**Actions:** %s · [Ragequit Shares](%s)\n\n", joinLink(c), rqURL))

	if c.ActiveTimelockPRID != 0 {
		if tlPR, found := getPR(c.ActiveTimelockPRID); found {
			rem := tlPR.TimelockEndHeight - nowH
			if rem < 0 {
				rem = 0
			}
			b.WriteString(ufmt.Sprintf(
				"> **ACTIVE RAGEQUIT TIMELOCK:** [PR #%d — %s](%s) unlocks at block `%d` (`%d` blocks remaining). Dissenting non-backers may invoke `Ragequit` against 100%% of un-executed `GovernanceTreasuryUgnot`.\n\n",
				tlPR.ID, sanitize.InlineText(tlPR.Title), selfRoute("pr/"+strconv.FormatInt(tlPR.ID, 10)), tlPR.TimelockEndHeight, rem,
			))
		}
	}

	b.WriteString(navigation)
	b.WriteString("## Specifications in Charter\n\n")
	b.WriteString("| Spec | Title | Version | Co-Authors | Tips+Grants |\n|---|---|---|---|---|\n")
	for i := offset; i < len(c.SpecIDs) && i-offset < renderPageSize; i++ {
		s := mustGetSpec(c.SpecIDs[i])
		b.WriteString(ufmt.Sprintf(
			"| [%s](%s) | %s | `v%d` | `%d` | `%d ugnot` |\n",
			sanitize.TableCell(s.Code),
			selfRoute("spec/"+strconv.FormatInt(s.ID, 10)),
			sanitize.TableCell(s.Title),
			s.Version,
			len(s.CoAuthors),
			s.TotalTipsUgnot+s.TotalGrantsUgnot,
		))
	}

	b.WriteString("\n## Patch PR Queue\n\n")
	b.WriteString("| PR | Spec | Tier | Status | Staked | Conviction / Threshold |\n|---|---|---|---|---|---|\n")
	for i := len(c.PRIDs) - 1 - offset; i >= 0 && len(c.PRIDs)-1-offset-i < renderPageSize; i-- {
		pr := mustGetPR(c.PRIDs[i])
		s := mustGetSpec(pr.SpecID)
		curC := effectiveConviction(c, pr, nowH)
		th := executionThreshold(c, pr)
		b.WriteString(ufmt.Sprintf(
			"| [PR #%d — %s](%s) | [%s](%s) | `%s` | **`%s`** | `%d` | `%d / %d` |\n",
			pr.ID,
			sanitize.TableCell(pr.Title),
			selfRoute("pr/"+strconv.FormatInt(pr.ID, 10)),
			sanitize.TableCell(s.Code),
			selfRoute("spec/"+strconv.FormatInt(s.ID, 10)),
			pr.Tier.String(),
			string(pr.Status),
			pr.TotalStaked,
			curC,
			th.Threshold,
		))
	}
	return b.String()
}

func renderSpec(specID int64) string {
	s, ok := getSpec(specID)
	if !ok {
		return "# Specification Not Found\n\n" + topNav()
	}
	c := mustGetCharter(s.CharterID)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s: %s (`v%d`)\n\n", sanitize.InlineText(s.Code), sanitize.InlineText(s.Title), s.Version))
	b.WriteString(topNav())
	b.WriteString(ufmt.Sprintf(
		"**Charter:** [%s](%s) · **Primary Author:** `%s` · **Updated Block:** `%d` · **Patronage:** `%d ugnot` tips / `%d ugnot` grants\n\n",
		sanitize.InlineText(c.Slug),
		selfRoute("charter/"+strconv.FormatInt(c.ID, 10)),
		s.Author.String(),
		s.UpdatedHeight,
		s.TotalTipsUgnot,
		s.TotalGrantsUgnot,
	))

	tipURL := txlink.NewLink("TipSpec").AddArgs("specID", strconv.FormatInt(s.ID, 10)).SetSend("10000ugnot").URL()
	b.WriteString(ufmt.Sprintf("**Actions:** [Tip Specification (+10k ugnot)](%s) · [Inspect Governed Target](%s)\n\n", tipURL, targetRoute()))

	b.WriteString("## Canonical Specification Text\n\n")
	b.WriteString(sanitize.LanguageCodeBlock("markdown", s.Content))
	b.WriteString("\n\n")

	// Show live @param binding comparison table.
	b.WriteString("## Machine-Bound `@param` Directives\n\n")
	lines := diff.SplitLines(s.Content)
	paramFound := false
	for _, line := range lines {
		k, v, ok := diff.ParseParamLine(line)
		if !ok {
			continue
		}
		if !paramFound {
			b.WriteString("| Directive Key | Spec Value (`v" + strconv.FormatInt(s.Version, 10) + "`) | Live Target (`colophon_target`) | Sync Status |\n|---|---|---|---|\n")
			paramFound = true
		}
		liveVal, exists := colophon_target.GetGovernedParam(k)
		syncStatus := "UNBOUND"
		if exists && liveVal == v {
			syncStatus = "SYNCHRONIZED"
		} else if exists {
			syncStatus = "DIVERGED"
		}
		b.WriteString(ufmt.Sprintf("| `%s` | `%s` | `%s` | **`%s`** |\n",
			sanitize.TableCell(k), sanitize.TableCell(v), sanitize.TableCell(liveVal), syncStatus))
	}
	if !paramFound {
		b.WriteString("_No `@param[key] = value` directives declared in this specification._\n")
	}

	b.WriteString("\n## Lineage & Citation Provenance Graph\n\n")
	b.WriteString(svgMarkdownImage(s.Code+" Lineage DAG", PreviewLineageSVG(s.ID)))
	b.WriteString("\n\n")

	b.WriteString("## Co-Author Provenance Ledger (`<= 8`)\n\n")
	var totalUnits int64
	for _, ca := range s.CoAuthors {
		totalUnits += ca.Units
	}
	b.WriteString("| Co-Author | Provenance Units | Share Weight |\n|---|---|---|\n")
	for _, ca := range s.CoAuthors {
		bps, _ := conviction.MulDiv(ca.Units, conviction.BpsScale, totalUnits)
		b.WriteString(ufmt.Sprintf("| `%s` | `%d` | `%d bps` |\n", ca.Author.String(), ca.Units, bps))
	}

	b.WriteString("\n## 1-Hop Upstream Normative Citations (`citedID < specID`)\n\n")
	if len(s.Citations) == 0 {
		b.WriteString("_Foundational specification (no upstream citations)._\n")
	} else {
		b.WriteString("| Cited Spec | Royalty Split |\n|---|---|\n")
		for _, cit := range s.Citations {
			cs := mustGetSpec(cit.CitedSpecID)
			b.WriteString(ufmt.Sprintf("| [%s — %s](%s) | `%d bps` |\n",
				sanitize.TableCell(cs.Code), sanitize.TableCell(cs.Title),
				selfRoute("spec/"+strconv.FormatInt(cs.ID, 10)), cit.Bps))
		}
	}

	b.WriteString("\n## Revision History\n\n")
	b.WriteString("| Version | Block | Author | Source PR | Fast-Forward | Cross-Realm Execution |\n|---|---|---|---|---|---|\n")
	for i := len(s.Revisions) - 1; i >= 0; i-- {
		rev := s.Revisions[i]
		prLink := "Genesis v1"
		if rev.PRID > 0 {
			prLink = ufmt.Sprintf("[PR #%d](%s)", rev.PRID, selfRoute("pr/"+strconv.FormatInt(rev.PRID, 10)))
		}
		act := "-"
		if rev.ExecutedAction != "" {
			act = "`" + sanitize.TableCell(rev.ExecutedAction) + "`"
		}
		b.WriteString(ufmt.Sprintf("| [v%d](%s) | `%d` | `%s` | %s | `%v` | %s |\n",
			rev.Version,
			selfRoute("spec/"+strconv.FormatInt(s.ID, 10)+"/v/"+strconv.FormatInt(rev.Version, 10)),
			rev.BlockHeight,
			rev.Author.String(),
			prLink,
			rev.FastForwarded,
			act,
		))
	}
	return b.String()
}

func renderSpecVersion(specID, ver int64) string {
	s, ok := getSpec(specID)
	if !ok {
		return "# Specification Not Found\n\n" + topNav()
	}
	for _, rev := range s.Revisions {
		if rev.Version == ver {
			var b strings.Builder
			b.WriteString(ufmt.Sprintf("# %s — Revision `v%d`\n\n", sanitize.InlineText(s.Code), rev.Version))
			b.WriteString(topNav())
			b.WriteString(ufmt.Sprintf("[Back to %s (Latest v%d)](%s) · **Block:** `%d` · **Author:** `%s`\n\n",
				sanitize.InlineText(s.Code), s.Version, selfRoute("spec/"+strconv.FormatInt(s.ID, 10)), rev.BlockHeight, rev.Author.String()))
			if rev.UnifiedDiff != "" {
				b.WriteString("## Myers O(ND) Unified Diff\n\n")
				b.WriteString(sanitize.LanguageCodeBlock("diff", rev.UnifiedDiff))
				b.WriteString("\n\n")
			}
			b.WriteString("## Snapshot Text (`v" + strconv.FormatInt(rev.Version, 10) + "`)\n\n")
			b.WriteString(sanitize.LanguageCodeBlock("markdown", rev.Content))
			b.WriteString("\n")
			return b.String()
		}
	}
	return "# Revision Not Found\n\n" + topNav()
}

func renderPR(prID int64) string {
	pr, ok := getPR(prID)
	if !ok {
		return "# Patch PR Not Found\n\n" + topNav()
	}
	c := mustGetCharter(pr.CharterID)
	s := mustGetSpec(pr.SpecID)
	nowH := runtime.ChainHeight()
	curC := effectiveConviction(c, pr, nowH)
	th := executionThreshold(c, pr)
	eta, reachable := conviction.BlocksToThreshold(c.Params, curC, pr.TotalStaked, th.Threshold)

	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Patch PR #%d — %s\n\n", pr.ID, sanitize.InlineText(pr.Title)))
	b.WriteString(topNav())

	b.WriteString(ufmt.Sprintf(
		"**Status:** **`%s`** · **Tier:** `%s` · **Charter:** [%s](%s) · **Target Spec:** [%s (`v%d`, base `v%d`)](%s)\n\n",
		string(pr.Status),
		pr.Tier.String(),
		sanitize.InlineText(c.Slug),
		selfRoute("charter/"+strconv.FormatInt(c.ID, 10)),
		sanitize.InlineText(s.Code),
		s.Version,
		pr.BaseVersion,
		selfRoute("spec/"+strconv.FormatInt(s.ID, 10)),
	))

	if pr.Rationale != "" {
		b.WriteString("> " + sanitize.InlineText(pr.Rationale) + "\n\n")
	}
	if pr.LastNote != "" {
		b.WriteString("**Latest State Note:** " + sanitize.InlineText(pr.LastNote) + "\n\n")
	}

	// Machine-Verified ParamBinding Receipt.
	b.WriteString("## Machine-Verified `ParamBinding` Manifest\n\n")
	if pr.Action.HasAction {
		b.WriteString("| Target Realm | Parameter Key | Expected Old Value | Proposed New Value | Bound Directive |\n|---|---|---|---|---|\n")
		b.WriteString(ufmt.Sprintf("| [%s](%s) | `%s` | `%s` | **`%s`** | `- @param[%s] = %s` / `+ @param[%s] = %s` |\n\n",
			sanitize.TableCell(pr.Action.TargetPkgPath),
			targetRoute(),
			sanitize.TableCell(pr.Action.ParamKey),
			sanitize.TableCell(pr.Action.ExpectedOldVal),
			sanitize.TableCell(pr.Action.ProposedNewVal),
			sanitize.TableCell(pr.Action.ParamKey),
			sanitize.TableCell(pr.Action.ExpectedOldVal),
			sanitize.TableCell(pr.Action.ParamKey),
			sanitize.TableCell(pr.Action.ProposedNewVal),
		))
	} else {
		b.WriteString("_Editorial specification patch (no cross-realm parameter mutation)._\n\n")
	}

	b.WriteString("## Myers O(ND) Unified Diff (`D=" + strconv.Itoa(pr.Patch.EditDistance) + "`, `+" + strconv.Itoa(pr.Patch.AddedCount) + "/-" + strconv.Itoa(pr.Patch.DeletedCount) + "`)\n\n")
	b.WriteString(sanitize.LanguageCodeBlock("diff", pr.UnifiedDiff))
	b.WriteString("\n\n")

	b.WriteString("## Continuous Conviction & Threshold Telemetry\n\n")
	b.WriteString(svgMarkdownImage("PR #"+strconv.FormatInt(pr.ID, 10)+" Conviction Curve", PreviewConvictionSVG(pr.ID)))
	b.WriteString("\n\n")

	etaText := "Unreachable (increase stake)"
	if curC >= th.Threshold && th.Passable {
		etaText = "Threshold Met — Ready for QueueTimelock"
	} else if reachable {
		etaText = ufmt.Sprintf("+%d blocks", eta)
	}

	b.WriteString("| Telemetry Metric | Value |\n|---|---|\n")
	b.WriteString(ufmt.Sprintf("| Current Block Height | `%d` |\n", nowH))
	b.WriteString(ufmt.Sprintf("| Total Staked Shares | `%d / %d` |\n", pr.TotalStaked, c.TotalShares))
	b.WriteString(ufmt.Sprintf("| Effective Conviction `C(now)` | **`%d`** |\n", curC))
	b.WriteString(ufmt.Sprintf("| Required 2D Threshold `T(r, kappa)` | **`%d`** (`%d bps`, passable=`%v`) |\n", th.Threshold, th.RequiredBps, th.Passable))
	b.WriteString(ufmt.Sprintf("| Requested Treasury Grant | `%d ugnot` (`%d bps` of `%d ugnot`) |\n", pr.RequestedUgnot, th.SpendRatioBps, c.GovernanceTreasuryUgnot))
	b.WriteString(ufmt.Sprintf("| Threshold ETA | `%s` |\n", etaText))
	if pr.Status == StatusTimelocked {
		rem := pr.TimelockEndHeight - nowH
		if rem < 0 {
			rem = 0
		}
		b.WriteString(ufmt.Sprintf("| Minority Ragequit Timelock | Blocks `%d -> %d` (`%d` blocks remaining) |\n", pr.TimelockStartHeight, pr.TimelockEndHeight, rem))
	}
	b.WriteString("\n")

	// Contextual txlink action bar.
	b.WriteString("## Actions\n\n")
	prIDStr := strconv.FormatInt(pr.ID, 10)
	chIDStr := strconv.FormatInt(c.ID, 10)
	allocURL := txlink.NewLink("AllocateStake").AddArgs("prID", prIDStr, "amount", "100000").URL()
	queueURL := txlink.NewLink("QueueTimelock").AddArgs("prID", prIDStr).URL()
	rqURL := txlink.NewLink("Ragequit").AddArgs("charterID", chIDStr, "burnShares", "50000").URL()
	execURL := txlink.NewLink("ExecutePR").AddArgs("prID", prIDStr).URL()
	b.WriteString(ufmt.Sprintf("- [Allocate Conviction Stake](%s) · [Queue Timelock](%s) · [Minority Ragequit](%s) · [Execute PR (`cross(cur)`)](%s)\n",
		allocURL, queueURL, rqURL, execURL))
	return b.String()
}
