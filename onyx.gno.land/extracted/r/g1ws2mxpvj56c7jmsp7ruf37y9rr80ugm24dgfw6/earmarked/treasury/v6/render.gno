package treasury

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

func Render(path string) string {
	path = strings.TrimPrefix(path, ":")
	height := runtime.ChainHeight()
	if path == "" {
		return renderDirectory(height, 1)
	}
	parts := strings.SplitN(path, "/", 5)
	if len(parts) == 2 && parts[0] == "page" {
		page, err := strconv.Atoi(parts[1])
		if err == nil && page > 0 {
			return renderDirectory(height, page)
		}
		return "# Earmarked\n\nDirectory page not found."
	}
	id, err := strconv.ParseInt(parts[0], 10, 64)
	p := findProgram(id)
	if err != nil || p == nil {
		return "# Earmarked\n\nProgram not found."
	}
	switch len(parts) {
	case 1:
		return renderProgram(p, height)
	case 3:
		switch parts[1] {
		case "period":
			return renderPeriod(p, parts[2], height)
		case "donor":
			return renderDonor(p, parts[2], height)
		case "earmark":
			return renderEarmark(p, parts[2], 1, height)
		case budget.RefundLane:
			if parts[2] == "0" {
				return renderRefund(p)
			}
		default:
			return renderItem(p, parts[1], parts[2], height)
		}
	case 4:
		switch parts[1] {
		case "check":
			return renderCheck(p, parts[2], parts[3], height)
		case "earmark":
			page, err := strconv.Atoi(parts[3])
			if err != nil || page <= 0 {
				return "# Earmarked\n\nEarmark donor page not found."
			}
			return renderEarmark(p, parts[2], page, height)
		}
	}
	return "# Earmarked\n\nUse a program, item, period, donor, earmark, or spending check link."
}

func renderDirectory(height int64, page int) string {
	header := "# Earmarked\n\n**Total value locked (ugnot)** " + budget.FormatUGNOT(assetOutstanding(budget.Denom)) +
		" · **Programs** " + budget.FormatInt(latestProgramID) +
		"\n\n" + txLink("Create a program", "CreateProgram") + "\n\n## Program Directory\n\n"
	if latestProgramID == 0 {
		return header + "No programs yet.\n"
	}
	pageCount := (programs.Size()-1)/MaxPageSize + 1
	if page > pageCount {
		return header + "Directory page not found."
	}
	var table strings.Builder
	programs.ReverseIterateByOffset((page-1)*MaxPageSize, MaxPageSize, func(_ string, value any) bool {
		p := value.(*program)
		agg := p.aggregateLedger()
		locked := agg.Funded - agg.Paid
		table.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %d | %s |\n",
			programTitle(p), programURL(p.id), p.statusAt(height), len(p.policies), p.renderAmount(locked)))
		return false
	})
	nav := "\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pageCount)
	if page > 1 {
		nav += " · [Previous](" + directoryURL(page-1) + ")"
	}
	if page < pageCount {
		nav += " · [Next](" + directoryURL(page+1) + ")"
	}
	return header + "| Program | Status | Policies | Locked |\n| --- | --- | ---: | ---: |\n" + table.String() + nav + "\n"
}

func renderProgram(p *program, height int64) string {
	view := p.view(height)
	id := number(p.id)
	var page strings.Builder
	page.WriteString("# " + programTitle(p) + "\n\n")
	page.WriteString(programStatus(view) + "\n")
	page.WriteString("**Sponsor** " + renderAddress(p.sponsor) + " · **Asset** " + budget.MarkdownText(p.asset) + "\n\n")
	if view.PendingSponsor != "" {
		page.WriteString("**Pending sponsor** " + renderAddress(view.PendingSponsor) + " · " +
			txLink("Accept sponsorship", "AcceptSponsorTransfer", "programID", id) + "\n\n")
	}
	if view.Status != Draft && view.Status != Canceled {
		page.WriteString(ufmt.Sprintf("**Period** [%d](%s/period/%d) · **Issuance ends at block** %d · **Pending holds** %d\n\n",
			view.CurrentPeriod, programURL(p.id), view.CurrentPeriod, p.issueEnd, p.activeCount))
	}
	page.WriteString("## Fund allocation\n\n" + budget.AllocationBarSVG(view.Balance, p.reserveFloor, view.AssetSymbol) + "\n\n")
	page.WriteString("| Ledger state | Amount |\n| --- | ---: |\n")
	entries := []struct {
		label  string
		amount int64
	}{
		{"Funded", view.Balance.Funded}, {"Available", view.Balance.Available},
		{"Protected reserve floor", p.reserveFloor}, {"Reserved", view.Balance.Reserved},
		{"Claimable", view.Balance.Claimable}, {"Paid", view.Balance.Paid},
	}
	for _, entry := range entries {
		page.WriteString("| " + entry.label + " | " + p.renderAmount(entry.amount) + " |\n")
	}
	renderEarmarksSection(&page, p, view, height)
	if view.PendingFloorETA > 0 && view.Status == Active {
		page.WriteString("\n**Pending reserve floor** " + p.renderAmount(view.PendingFloor) +
			" · **Executable at block** " + number(view.PendingFloorETA) + " · " +
			txLink("Execute floor change", "ExecuteReserveFloor", "programID", id) + " · " +
			txLink("Cancel floor change", "CancelPendingReserveFloor", "programID", id) + "\n")
	}
	if len(view.PendingPolicies) > 0 && view.Status == Active {
		page.WriteString("\n## Pending policy lanes\n\n| Lane | Item cap | Period cap | Executable at | Actions |\n| --- | ---: | ---: | ---: | --- |\n")
		for _, pp := range view.PendingPolicies {
			args := []string{"programID", id, "lane", pp.Lane}
			page.WriteString(ufmt.Sprintf("| %s | %s | %s | %d | %s · %s |\n",
				budget.MarkdownText(pp.Lane), p.renderAmount(pp.ItemCap), p.renderAmount(pp.PeriodCap), pp.ETA,
				txLink("Execute", "ExecuteAddPolicy", args...), txLink("Cancel", "CancelPendingPolicy", args...)))
		}
	}
	if len(view.Policies) == 0 && view.Status == Draft {
		page.WriteString("\nAdd a policy lane to prepare this draft for funding.\n")
	}
	if view.Pruned {
		page.WriteString("\nReservation and period records were pruned. The final ledger, buckets, and policy settings are available here.\n")
	}
	for _, rule := range view.Policies {
		renderPolicy(&page, p, rule, view.Status, height)
	}
	return page.String() + renderProgramActions(p, view.Status)
}

func renderEarmarksSection(page *strings.Builder, p *program, view ProgramView, height int64) {
	named := make([]budget.NamedLedger, 0, len(view.Policies))
	for _, rule := range view.Policies {
		named = append(named, budget.NamedLedger{Name: rule.Lane, Ledger: rule.Earmark.Balance})
	}
	page.WriteString("\n## Earmarks\n\n" + budget.EarmarkBarSVG(view.General.Balance, named, p.reserveFloor, view.AssetSymbol) + "\n\n")
	page.WriteString("| Bucket | Free | Reserved | Paid | Live contributions | Donors | Status | Actions |\n| --- | ---: | ---: | ---: | ---: | ---: | --- | --- |\n")
	id := number(p.id)
	fundFn := "Fund"
	if isTokenAsset(p.asset) {
		fundFn = "FundToken"
	}
	writeRow := func(label, slug, earmark string, b BucketView, tags []string, canFund bool) {
		statusText := "—"
		if len(tags) > 0 {
			statusText = strings.Join(tags, ", ")
		}
		var actions []string
		if canFund {
			actions = append(actions, txLink("Fund", fundFn, "programID", id, "earmark", earmark))
		}
		if b.Redeemable {
			actions = append(actions, txLink("Redeem", "Redeem", "programID", id, "earmark", earmark))
		}
		actionText := "—"
		if len(actions) > 0 {
			actionText = strings.Join(actions, " · ")
		}
		page.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s | %s | %s | %d | %s | %s |\n",
			label, earmarkURL(p.id, slug, 1),
			p.renderAmount(b.Balance.Available), p.renderAmount(b.Balance.Reserved), p.renderAmount(b.Balance.Paid),
			p.renderAmount(b.Contributed), b.Donors, statusText, actionText))
	}
	var generalTags []string
	if view.General.Redeemable {
		generalTags = append(generalTags, "redeemable")
	}
	writeRow("General", "general", "", view.General, generalTags, view.Status == Active)
	for _, rule := range view.Policies {
		tags := laneBucketTags(rule, view.Status, height)
		writeRow(budget.MarkdownText(rule.Lane), rule.Lane, rule.Lane, rule.Earmark, tags, view.Status == Active && !rule.Retired && rule.PendingCapsETA == 0)
	}
}

func laneBucketTags(rule PolicyView, status string, height int64) []string {
	var tags []string
	if rule.Frozen {
		tags = append(tags, "frozen")
	}
	if rule.Retired {
		tags = append(tags, "retired")
	}
	if status == Active && rule.PendingCapsETA > 0 {
		if height < rule.PendingCapsETA {
			tags = append(tags, "exit window open, limit change from block "+number(rule.PendingCapsETA))
		} else {
			tags = append(tags, "exit window open until the ready limit change runs")
		}
	}
	if rule.Earmark.Redeemable {
		tags = append(tags, "redeemable")
	}
	return tags
}

func programStatus(view ProgramView) string {
	switch view.Status {
	case Draft:
		return mdalert.Note("Draft", "The sponsor can add policies. Each policy must register before funding opens the program.")
	case Active:
		return mdalert.Success("Active", "Registered policies can reserve funds under their spending limits.")
	case IssuanceClosed:
		return mdalert.Warning("Issuance closed", "Pending reservations can still be resolved, and approved claims can be withdrawn.")
	case Canceled:
		return mdalert.Info("Canceled", "The sponsor canceled this draft.")
	default:
		return mdalert.Info("Closed", "Closed at block "+number(view.ClosedHeight)+" in period "+number(view.ClosedPeriod)+". Donors can redeem unspent shares per bucket.")
	}
}

func renderProgramActions(p *program, status string) string {
	id := number(p.id)
	handoff := txLink("Propose sponsor transfer", "ProposeSponsorTransfer", "programID", id)
	switch status {
	case Draft:
		actions := "\n" + txLink("Add a policy", "AddPolicy", "programID", id) + " · " +
			txLink("Cancel draft", "CancelDraft", "programID", id) + " · " + handoff
		if len(p.policies) > 0 {
			for _, rule := range p.policies {
				if !rule.registered {
					return actions + "\n"
				}
			}
			open := "Open"
			if isTokenAsset(p.asset) {
				open = "OpenToken"
			}
			actions += " · " + txLink("Open and fund", open, "programID", id)
		}
		return actions + "\n"
	case Active:
		fund := "Fund"
		if isTokenAsset(p.asset) {
			fund = "FundToken"
		}
		floor := txLink("Update reserve floor", "UpdateReserveFloor", "programID", id)
		if p.govDelay > 0 {
			floor = txLink("Queue reserve floor", "QueueReserveFloor", "programID", id)
		}
		return "\n" + txLink("Top up general fund", fund, "programID", id, "earmark", "") + " · " +
			txLink("Queue policy lane", "QueueAddPolicy", "programID", id) + " · " + floor + " · " +
			handoff + " · " + txLink("Close issuance", "CloseIssuance", "programID", id) + "\n"
	case IssuanceClosed:
		if p.activeCount == 0 {
			return "\n" + txLink("Finalize closure", "FinalizeClose", "programID", id) + "\n"
		}
	case Closed:
		if p.canPrune() {
			return "\n" + txLink("Prune closed records", "PruneClosed", "programID", id) + "\n"
		}
	}
	return ""
}

func renderPolicy(page *strings.Builder, p *program, policy PolicyView, status string, height int64) {
	lane := policy.Lane
	page.WriteString("\n## " + budget.MarkdownText(lane) + "\n\n")
	page.WriteString("[Policy and roles](" + budget.PolicyLaneURL(policy.Path, p.id, lane) + ") · " +
		"[Earmark bucket](" + earmarkURL(p.id, lane, 1) + ")\n\n")
	if !policy.Registered {
		page.WriteString("Awaiting policy registration.\n\n")
	}
	if policy.Retired {
		page.WriteString("**Retired** — accepts no new reservations or earmarked funding.\n\n")
	}
	if policy.Frozen {
		line := "**Frozen** — reservations and approvals are paused."
		if policy.PendingUnfreezeETA > 0 {
			line += " Unfreeze queued for block " + number(policy.PendingUnfreezeETA) + "."
		}
		page.WriteString(line + "\n\n")
	}
	floor := "protected reserve applies"
	color := "#2563eb"
	if policy.CanBreachFloor {
		floor = "can spend from protected reserve"
		color = "#b45309"
	}
	if !p.pruned {
		symbol, decimals := p.assetDisplay()
		if p.asset == budget.Denom {
			decimals = 0
		}
		page.WriteString(budget.CapMeterSVG("Period budget", policy.Used, policy.PeriodCap, color, symbol, decimals) + "\n\n")
	}
	page.WriteString("**Item cap** " + p.renderAmount(policy.ItemCap) +
		" · **Period cap** " + p.renderAmount(policy.PeriodCap) + " · " + floor + "\n\n")
	rule := p.rule(lane)
	page.WriteString("**Spending check** " + comparisonLinks(p, rule) + "\n")
	args := []string{"programID", number(p.id), "lane", lane}
	switch status {
	case Draft:
		page.WriteString("\n" + txLink("Remove lane", "RemovePolicy", args...) + "\n")
	case Active, IssuanceClosed:
		var actions []string
		if status == Active && !policy.Retired {
			actions = append(actions, txLink("Change lane caps", "QueuePolicyCaps", args...))
		}
		if policy.Frozen {
			actions = append(actions, txLink("Queue unfreeze", "QueueUnfreezeLane", args...))
			if policy.PendingUnfreezeETA > 0 {
				actions = append(actions, txLink("Execute unfreeze", "ExecuteUnfreezeLane", args...))
			}
		} else {
			actions = append(actions, txLink("Freeze lane", "FreezeLane", args...))
		}
		if !policy.Retired {
			actions = append(actions, txLink("Retire lane", "RetirePolicy", args...))
		}
		if policy.Earmark.Redeemable {
			actions = append(actions, txLink("Redeem earmark", "Redeem", "programID", number(p.id), "earmark", lane))
		}
		if len(actions) > 0 {
			page.WriteString("\n" + strings.Join(actions, " · ") + "\n")
		}
		if status == Active && policy.PendingCapsETA > 0 {
			exitNote := " · exit window open until the change is executed or canceled"
			if height >= policy.PendingCapsETA {
				exitNote = " · ready: deposits and new holds wait until it runs"
			}
			page.WriteString("\n**Pending item cap** " + p.renderAmount(policy.PendingItemCap) +
				" · **Pending period cap** " + p.renderAmount(policy.PendingPeriodCap) +
				" · **Executable at block** " + number(policy.PendingCapsETA) + exitNote + " · " +
				txLink("Execute cap change", "ExecutePolicyCaps", args...) + " · " +
				txLink("Cancel cap change", "CancelPendingPolicyCaps", args...) + "\n")
		}
	}
	if rule.items == nil || rule.items.Size() == 0 {
		return
	}
	offset := rule.items.Size() - 4
	if offset < 0 {
		offset = 0
	}
	recent := ListReservations(p.id, lane, offset, 4)
	page.WriteString("\n| Recent item | Amount | Status | Memo | Action |\n| --- | ---: | --- | --- | --- |\n")
	for _, item := range recent {
		memo := "—"
		if item.Memo != "" {
			memo = budget.MarkdownText(item.Memo)
		}
		page.WriteString(ufmt.Sprintf("| [%d](%s) | %s | %s | %s | %s |\n", item.ID, itemURL(p.id, lane, item.ID),
			p.renderAmount(item.Amount), item.Status, memo, itemAction(p.id, item)))
	}
}

func renderDonor(p *program, rawAddr string, height int64) string {
	header := "# Donor Receipt\n\n[Back to program](" + programURL(p.id) + ")\n\n"
	addr := address(rawAddr)
	if !isValidAddress(addr) {
		return header + "Invalid Gno address."
	}
	donor := GetDonor(p.id, addr)
	var page strings.Builder
	page.WriteString(header)
	page.WriteString("**Donor** " + renderAddress(addr) + "\n\n")
	if len(donor.Stakes) == 0 {
		return page.String() + "This address has no recorded contributions in this program.\n"
	}
	page.WriteString("| Bucket | Contributed | Share | Bucket paid out | Redeemable estimate | Redeemed | Action |\n" +
		"| --- | ---: | ---: | ---: | ---: | ---: | --- |\n")
	id := number(p.id)
	for _, stake := range donor.Stakes {
		label, slug := "General", "general"
		if stake.Earmark != "" {
			label, slug = budget.MarkdownText(stake.Earmark), stake.Earmark
		}
		b := p.bucket(stake.Earmark)
		bucketSpent := budget.Subtract(b.ledger.Paid, b.refunded)
		action := "—"
		if stake.Redeemable {
			action = txLink("Redeem", "Redeem", "programID", id, "earmark", stake.Earmark)
		}
		page.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s | %s | %s | %s | %s |\n",
			label, earmarkURL(p.id, slug, 1),
			p.renderAmount(stake.Contributed), formatBps(stake.ShareBps),
			p.renderAmount(bucketSpent),
			p.renderAmount(stake.Estimate), p.renderAmount(stake.Redeemed), action))
	}
	return page.String()
}

func renderEarmark(p *program, slug string, page int, height int64) string {
	header := "# Earmark Bucket\n\n[Back to program](" + programURL(p.id) + ")\n\n"
	var earmark, label string
	var rule *policy
	if slug == "general" {
		earmark = ""
		label = "General fund"
	} else {
		rule = p.findRule(slug)
		if rule == nil {
			return header + "Bucket not found."
		}
		earmark = slug
		label = "Earmark · " + budget.MarkdownText(slug)
	}
	b := p.bucket(earmark)
	bv := p.bucketView(earmark, b, height)
	status := p.statusAt(height)
	var out strings.Builder
	out.WriteString("# " + label + "\n\n[Back to program](" + programURL(p.id) + ")\n\n")
	out.WriteString("| Bucket metric | Value |\n| --- | ---: |\n")
	out.WriteString("| Free | " + p.renderAmount(bv.Balance.Available) + " |\n")
	out.WriteString("| Reserved | " + p.renderAmount(bv.Balance.Reserved) + " |\n")
	out.WriteString("| Claimable | " + p.renderAmount(bv.Balance.Claimable) + " |\n")
	out.WriteString("| Paid | " + p.renderAmount(bv.Balance.Paid) + " |\n")
	out.WriteString("| Live contributions | " + p.renderAmount(bv.Contributed) + " |\n")
	out.WriteString("| Active donors | " + strconv.Itoa(bv.Donors) + " |\n")
	out.WriteString("| Refunded | " + p.renderAmount(bv.Refunded) + " |\n")
	if earmark != "" {
		out.WriteString("| Lapsed to general | " + p.renderAmount(bv.Lapsed) + " |\n")
	}
	var actions []string
	id := number(p.id)
	fundFn := "Fund"
	if isTokenAsset(p.asset) {
		fundFn = "FundToken"
	}
	capsQueued := rule != nil && rule.pendingCaps.eta > 0
	if status == Active && (rule == nil || (!rule.retired && !capsQueued)) {
		actions = append(actions, txLink("Fund bucket", fundFn, "programID", id, "earmark", earmark))
	}
	if bv.Redeemable {
		actions = append(actions, txLink("Redeem share", "Redeem", "programID", id, "earmark", earmark))
	}
	if len(actions) > 0 {
		out.WriteString("\n" + strings.Join(actions, " · ") + "\n")
	}
	if status == Active && capsQueued {
		out.WriteString("\nA limit change is queued for this team (item cap " + p.renderAmount(rule.pendingCaps.itemCap) +
			", period cap " + p.renderAmount(rule.pendingCaps.periodCap) + ", executable from block " +
			number(rule.pendingCaps.eta) + "). Until it is executed or canceled, the team takes no new holds or " +
			"earmarked deposits, and its donors may redeem their share.\n")
	}
	out.WriteString("\n## Donors\n\n")
	totalDonors := b.donors.Size()
	if totalDonors == 0 {
		return out.String() + "No donors yet.\n"
	}
	pageCount := (totalDonors-1)/MaxPageSize + 1
	if page > pageCount {
		return out.String() + "Donor page not found.\n"
	}
	entries := ListDonors(p.id, earmark, (page-1)*MaxPageSize, MaxPageSize)
	out.WriteString("| Donor | Contributed | Redeemed |\n| --- | ---: | ---: |\n")
	for _, entry := range entries {
		out.WriteString(ufmt.Sprintf("| [%s](%s) | %s | %s |\n",
			renderAddress(entry.Donor), donorURL(p.id, entry.Donor),
			p.renderAmount(entry.Contributed), p.renderAmount(entry.Redeemed)))
	}
	out.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pageCount))
	if page > 1 {
		out.WriteString(" · [Previous](" + earmarkURL(p.id, slug, page-1) + ")")
	}
	if page < pageCount {
		out.WriteString(" · [Next](" + earmarkURL(p.id, slug, page+1) + ")")
	}
	return out.String() + "\n"
}

func renderCheck(p *program, lane, rawAmount string, height int64) string {
	rule := p.findRule(lane)
	amount, err := strconv.ParseInt(rawAmount, 10, 64)
	header := "# Spending Check\n\n[Back to program](" + programURL(p.id) + ")\n\n"
	if rule == nil || err != nil || amount <= 0 {
		return header + "Choose a registered lane and enter a positive amount in the program asset's base units."
	}
	period := p.periodAt(height)
	result := p.evaluate(rule, period, amount)
	maxAllowed := result.MaxAllowed
	shortfall := result.Shortfall
	alert := mdalert.Success("PASS", "The amount fits the lane and shared treasury limits.")
	switch {
	case p.statusAt(height) != Active || !rule.registered:
		alert = mdalert.Caution("FAIL", "The program is not accepting reservations in this lane.")
		maxAllowed, shortfall = 0, amount
	case rule.retired:
		alert = mdalert.Caution("FAIL", "This lane is retired and accepts no new reservations.")
		maxAllowed, shortfall = 0, amount
	case rule.frozen:
		alert = mdalert.Caution("FAIL", "This lane is frozen.")
		maxAllowed, shortfall = 0, amount
	case rule.pendingCaps.eta > 0 && height < rule.pendingCaps.eta:
		alert = mdalert.Caution("FAIL", "This lane is in its exit window and accepts no new reservations until its limit change is applied, from block "+number(rule.pendingCaps.eta)+".")
		maxAllowed, shortfall = 0, amount
	case rule.pendingCaps.eta > 0:
		alert = mdalert.Caution("FAIL", "This lane's limit change is ready. It accepts no new reservations until someone executes or the sponsor cancels it.")
		maxAllowed, shortfall = 0, amount
	case !result.Allowed:
		if result.BindingConstraint == "earmarked_elsewhere" {
			alert = mdalert.Caution("FAIL", "Money exists, but it is earmarked for other lanes.")
		} else {
			alert = mdalert.Caution("FAIL", constraintLabel(result.BindingConstraint)+" limits this reservation.")
		}
	}
	floorAvailable := p.renderAmount(result.PoolRoom)
	floorResult := guardResult(amount, result.PoolRoom)
	if rule.canBreachFloor {
		floorAvailable, floorResult = "Priority lane", "Bypassed"
	}
	return header + alert + "\n" +
		"**Lane** " + budget.MarkdownText(lane) + " · **Period** [" + number(period) + "](" +
		programURL(p.id) + "/period/" + number(period) + ")\n\n" +
		"**Requested** " + p.renderAmount(amount) + "\n\n" +
		"| Guardrail | Remaining room | Result |\n| --- | ---: | --- |\n" +
		p.guardRow("Item cap", result.ItemRoom, amount) +
		p.guardRow("Period budget", result.PeriodRoom, amount) +
		"| Lane earmark | " + p.renderAmount(result.EarmarkRoom) + " | " + guardResult(amount, result.PoolRoom) + " |\n" +
		"| General room | " + p.renderAmount(result.GeneralRoom) + " | " + guardResult(amount, result.PoolRoom) + " |\n" +
		"| Reserve floor | " + floorAvailable + " | " + floorResult + " |\n" +
		p.guardRow("Shared available", result.Available, amount) +
		"| Earmarked elsewhere | " + p.renderAmount(result.ElsewhereEarmarked) + " | — |\n\n" +
		"**Maximum reservable** " + p.renderAmount(maxAllowed) +
		" · **Shortfall** " + p.renderAmount(shortfall) + "\n\n" +
		"**Compare amounts** " + comparisonLinks(p, rule) + "\n"
}

func constraintLabel(constraint string) string {
	switch constraint {
	case "item_cap":
		return "Item cap"
	case "period_cap":
		return "Period budget"
	case "reserve_floor":
		return "Reserve floor"
	case "earmarked_elsewhere":
		return "Earmarks for other lanes"
	case "lane_frozen":
		return "Lane freeze"
	case "lane_retired":
		return "Lane retirement"
	case "exit_window":
		return "Exit window"
	default:
		return "Shared available balance"
	}
}

func (p *program) guardRow(label string, room, amount int64) string {
	return "| " + label + " | " + p.renderAmount(room) + " | " + guardResult(amount, room) + " |\n"
}

func guardResult(amount, room int64) string {
	if amount > room {
		return "Fail"
	}
	return "Pass"
}

func renderPeriod(p *program, rawPeriod string, height int64) string {
	period, err := strconv.ParseInt(rawPeriod, 10, 64)
	if err != nil || period < 0 || period > p.periodAt(height) || p.status == Draft || p.status == Canceled {
		return "# Earmarked\n\nPeriod not found."
	}
	header := "# Period " + number(period) + "\n\n[Back to program](" + programURL(p.id) + ")\n\n"
	if p.pruned {
		return header + "Period records were pruned."
	}
	var page strings.Builder
	page.WriteString(header + "| Lane | Used | Cap | Check |\n| --- | ---: | ---: | --- |\n")
	for _, row := range GetPeriodUsage(p.id, period) {
		page.WriteString(ufmt.Sprintf("| %s | %s | %s | %s |\n", budget.MarkdownText(row.Lane),
			p.renderAmount(row.Used), p.renderAmount(row.PeriodCap), comparisonLinks(p, p.rule(row.Lane))))
	}
	return page.String() + renderProgramActions(p, p.statusAt(height))
}

func renderItem(p *program, lane, rawID string, height int64) string {
	rule := p.findRule(lane)
	if rule == nil {
		return "# Earmarked\n\nPolicy lane not found."
	}
	if p.pruned {
		return "# Earmarked\n\nReservation records were pruned. [View program summary](" + programURL(p.id) + ")."
	}
	id, err := strconv.ParseInt(rawID, 10, 64)
	item := rule.item(id)
	if err != nil || item == nil {
		return "# Earmarked\n\nReservation not found."
	}
	view := item.view(lane, height)
	policyURL := budget.PolicyLaneURL(rule.path, p.id, lane) + "/" + number(id)
	var page strings.Builder
	page.WriteString("# " + budget.MarkdownText(lane) + " · Item " + number(id) + "\n\n" +
		"[Program](" + programURL(p.id) + ") · [Policy record](" + policyURL + ")\n\n" +
		"| Reservation | Details |\n| --- | --- |\n" +
		"| Status | " + view.Status + " |\n| Recipient | " + renderAddress(view.Recipient) +
		" |\n| Amount | " + p.renderAmount(view.Amount) + " |\n")
	if view.Requested != view.Amount {
		page.WriteString("| Requested | " + p.renderAmount(view.Requested) + " |\n")
	}
	page.WriteString("| From earmark | " + p.renderAmount(view.FromEarmark) + " |\n" +
		"| From general | " + p.renderAmount(view.FromGeneral) + " |\n" +
		"| Period | [" + number(view.Period) + "](" + programURL(p.id) + "/period/" + number(view.Period) +
		") |\n| Deadline | " + number(view.Deadline) +
		" |\n| Memo | " + budget.MarkdownText(view.Memo) + " |\n")
	if view.Note != "" {
		page.WriteString("| Note | " + budget.MarkdownText(view.Note) + " |\n")
	}
	page.WriteString("| Paid | " + strconv.FormatBool(view.Paid) + " |\n\n" + itemAction(p.id, view) + "\n")
	return page.String()
}

func renderRefund(p *program) string {
	return "# Refunds\n\n[Back to program](" + programURL(p.id) + ")\n\n" +
		"Each donor redeems a pro-rata share of every bucket they funded with `Redeem`.\n"
}

func itemAction(programID int64, item ReservationView) string {
	args := []string{"programID", number(programID), "lane", item.Lane, "itemID", number(item.ID)}
	switch {
	case item.ExpiredAtHeight:
		return txLink("Expire", "Expire", args...)
	case item.Status == Approved && !item.Paid:
		return txLink("Withdraw", "Withdraw", args...)
	default:
		return "—"
	}
}

func formatBps(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac < 10 {
		return number(whole) + ".0" + number(frac) + "%"
	}
	return number(whole) + "." + number(frac) + "%"
}

// isValidAddress accepts what budget.RequireAddress accepts without panicking:
// a 40-byte lowercase bech32 "g1" address. Render must never call revive(),
// which gno.land only enables inside tests.
func isValidAddress(addr address) bool {
	s := string(addr)
	return len(s) == 40 && strings.HasPrefix(s, "g1") && strings.ToLower(s) == s && addr.IsValid()
}

func programTitle(p *program) string {
	if p.title == "" {
		return "Program " + number(p.id)
	}
	return budget.MarkdownText(p.title)
}

func programURL(id int64) string {
	return strings.TrimPrefix(realmPath, "gno.land") + ":" + number(id)
}

func directoryURL(page int) string {
	return strings.TrimPrefix(realmPath, "gno.land") + ":page/" + strconv.Itoa(page)
}

func itemURL(programID int64, lane string, itemID int64) string {
	return programURL(programID) + "/" + lane + "/" + number(itemID)
}

func donorURL(programID int64, donor address) string {
	return programURL(programID) + "/donor/" + string(donor)
}

func earmarkURL(programID int64, slug string, page int) string {
	base := programURL(programID) + "/earmark/" + slug
	if page <= 1 {
		return base
	}
	return base + "/" + strconv.Itoa(page)
}

func comparisonLinks(p *program, rule *policy) string {
	path := programURL(p.id) + "/check/" + rule.lane
	limit := p.evaluate(rule, p.periodAt(runtime.ChainHeight()), 1).MaxAllowed
	link := func(amount int64) string {
		return "[" + p.renderAmount(amount) + "](" + path + "/" + number(amount) + ")"
	}
	switch limit {
	case 0:
		return link(1)
	case 1<<63 - 1:
		return link(limit)
	default:
		return link(limit) + " · " + link(limit+1)
	}
}

func (p *program) renderAmount(amount int64) string {
	if p.asset == budget.Denom {
		return budget.FormatUGNOT(amount)
	}
	symbol, decimals := p.assetDisplay()
	return budget.MarkdownText(budget.FormatAsset(amount, symbol, decimals))
}

func renderAddress(addr address) string {
	if user := users.ResolveAddress(addr); user != nil {
		return "@" + budget.MarkdownText(user.Name()) + " (" + string(addr) + ")"
	}
	return string(addr)
}

func txLink(label, function string, args ...string) string {
	return "[" + label + "](" + txlink.Realm(realmPath).Call(function, args...) + ")"
}
