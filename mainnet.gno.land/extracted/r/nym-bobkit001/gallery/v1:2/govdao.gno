package gallery

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
	pvals "gno.land/p/sys/validators/v0"
	"gno.land/r/gov/dao"
	"gno.land/r/gov/dao/memberstore/v0"
	"gno.land/r/sys/users"
	valset "gno.land/r/sys/validators/v0"
)

// The GovDAO example reads the real GovDAO, user names and validator set of
// the chain this realm runs on. Nothing on it is made up. GovDAO's own page
// already lists proposals with their status, so this one adds what it does
// not show: what each proposal did to the validator set, beside the set as
// it is now. Tallies, results and members stay inside GovDAO, out of reach
// of another realm's Render, so those are links.

const govPerPage = 5

// proposalCount finds how many proposals exist. IDs start at 0 with no
// gaps, so it doubles until a lookup fails, then halves back.
func proposalCount() int {
	exists := func(id int) bool {
		_, err := dao.GetProposal(dao.ProposalID(id))
		return err == nil
	}
	if !exists(0) {
		return 0
	}
	hi := 1
	for exists(hi) {
		hi *= 2
		if hi > 1<<20 {
			return hi
		}
	}
	lo := hi / 2 // exists(lo), !exists(hi)
	for hi-lo > 1 {
		mid := (lo + hi) / 2
		if exists(mid) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo + 1
}

// proposalKind names what a proposal does, from pkg, the path of the realm
// that built its executor.
func proposalKind(pkg string) (string, ui.Kind) {
	switch {
	case strings.HasPrefix(pkg, "gno.land/r/sys/validators"):
		return "Validators", ui.Warning
	case strings.Contains(pkg, "memberstore"):
		return "Members", ui.Info
	case strings.Contains(pkg, "treasury"):
		return "Treasury", ui.Caution
	case strings.HasPrefix(pkg, "gno.land/r/gov/dao"):
		return "GovDAO", ui.Info
	case pkg == "":
		return "Text only", ui.Note
	}
	return "Other", ui.Note
}

func govPageURL(id int) string { return "/r/gov/dao:" + strconv.Itoa(id) }

// govName is a GovDAO member's registered name, or the short address.
func govName(addr address) string {
	if u := users.ResolveAddress(addr); u != nil && u.Name() != "" {
		return "@" + u.Name()
	}
	return ui.ShortAddress(addr.String())
}

// valUpdate is one line of a proposal's "## Validator Updates" list, the
// format r/sys/validators writes into the description.
type valUpdate struct {
	addr   address
	remove bool
	power  string
}

func validatorUpdates(desc string) []valUpdate {
	i := strings.Index(desc, "## Validator Updates")
	if i < 0 {
		return nil
	}
	var out []valUpdate
	for _, line := range strings.Split(desc[i:], "\n")[1:] {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "#") {
			break
		}
		if !strings.HasPrefix(line, "- ") {
			continue
		}
		addr, change, ok := strings.Cut(line[2:], ": ")
		if !ok || !address(addr).IsValid() {
			continue
		}
		u := valUpdate{addr: address(addr)}
		switch {
		case change == "remove":
			u.remove = true
		case strings.HasPrefix(change, "add (power ") && strings.HasSuffix(change, ")"):
			u.power = strings.TrimSuffix(strings.TrimPrefix(change, "add (power "), ")")
		default:
			continue
		}
		out = append(out, u)
		if len(out) == 50 {
			break
		}
	}
	return out
}

// updatesTable shows the first few updates; long batches end with a count.
func updatesTable(ups []valUpdate) string {
	const shown = 8
	more := ""
	if len(ups) > shown {
		more = ui.Paragraph("And " + strconv.Itoa(len(ups)-shown) + " more, listed in the proposal's description.")
		ups = ups[:shown]
	}
	var cs []ui.Change
	for _, u := range ups {
		c := ui.Change{Field: govName(u.addr)}
		if u.remove {
			c.Before = "in the set"
		} else {
			c.After = "power " + u.power
		}
		cs = append(cs, c)
	}
	return ui.Changes(cs...) + more
}

func updatesSummary(ups []valUpdate) string {
	add, rm := 0, 0
	for _, u := range ups {
		if u.remove {
			rm++
		} else {
			add++
		}
	}
	var parts []string
	if add > 0 {
		parts = append(parts, strconv.Itoa(add)+" added or set")
	}
	if rm > 0 {
		parts = append(parts, strconv.Itoa(rm)+" removed")
	}
	return strings.Join(parts, ", ")
}

// govScan is how many of the newest proposals the totals look at, so a page
// load costs the same however long GovDAO's history grows.
const govScan = 50

func govdaoExample(req ui.Request) (out string) {
	// If GovDAO changes in a way this page cannot read, say so instead of
	// failing the whole page.
	defer func() {
		if r := recover(); r != nil {
			out = ui.Page(
				ui.Title("GovDAO, live", ""),
				ui.Alert(ui.Warning, "GovDAO changed in a way this page cannot read", "Open "+ui.Link("GovDAO's own page", "/r/gov/dao")+" instead."),
			)
		}
	}()

	n := proposalCount()

	// Totals from the newest proposals only: author and the realm that built
	// each one, both cheap reads.
	kinds := map[string]int{}
	var kindOrder []string
	authors := map[address]bool{}
	scanned := 0
	for id := n - 1; id >= 0 && scanned < govScan; id-- {
		p, err := dao.GetProposal(dao.ProposalID(id))
		if err != nil {
			continue
		}
		scanned++
		kind, _ := proposalKind(p.ExecutorCreationRealm())
		if kinds[kind] == 0 {
			kindOrder = append(kindOrder, kind)
		}
		kinds[kind]++
		authors[p.Author()] = true
	}
	scope := "across all proposals"
	if scanned < n {
		scope = "in the latest " + strconv.Itoa(scanned) + " proposals"
	}

	var tierNames, tierNotes []string
	var tierRows [][]string
	memberstore.IterateTiers(func(name string, t memberstore.Tier) bool {
		tierNames = append(tierNames, name)
		tierNotes = append(tierNotes, name+" "+ui.Decimal(t.BasePower, 0))
		tierRows = append(tierRows, []string{ui.Bold(name), ui.Decimal(t.BasePower, 1), ui.Number(int64(t.InvitationPoints))})
		return len(tierRows) >= 10
	})
	impl := "none"
	if ds := dao.AllowedDAOs(); len(ds) > 0 {
		impl = strings.TrimPrefix(ds[0], "gno.land/r/gov/dao/")
	}

	out = ui.Page(
		ui.Title("GovDAO, live", "The real GovDAO of this chain, read by this realm's Render as you load the page. Nothing here is made up."),
		ui.FoldedAlert(ui.Note, "What this page adds, and what stays on GovDAO's page", "GovDAO's own page lists every proposal with its status. This page reads the same proposals and adds the validator changes each one proposes, as written in its description, and how voting is set up. Whether a change was carried out shows on GovDAO's page and in the validator set below. Vote tallies, results and members are kept inside GovDAO, out of reach of another realm, so those link to "+ui.Link("GovDAO", "/r/gov/dao")+" and its "+ui.Link("memberstore", "/r/gov/dao/memberstore/v0")+"."),
		ui.Stats(
			ui.Stat{Label: "Proposals", Icon: "document", Value: ui.Number(int64(n)), Note: "since genesis"},
			ui.Stat{Label: "Authors", Icon: "users", Value: ui.Number(int64(len(authors))), Note: scope},
			ui.Stat{Label: "Voting tiers", Icon: "chart-bar", Value: ui.Number(int64(len(tierNames))), Note: strings.Join(tierNotes, " · ") + " votes each"},
			ui.Stat{Label: "Runs on", Icon: "code", Value: impl, Note: "the realm that counts votes"},
		),
	)
	if n == 0 {
		out += ui.Empty("document", "No GovDAO proposals on this chain yet", "On a local chain GovDAO starts empty. On onyx-1 or gnoland-1 this page lists the real proposals.", ui.Button("Open GovDAO", "/r/gov/dao", ui.Outline))
	} else {
		var pts []chart.Point
		for _, k := range kindOrder {
			pts = append(pts, chart.Point{Label: k, Value: float64(kinds[k])})
		}
		title := "What the proposals were about"
		if scanned < n {
			title += ", latest " + strconv.Itoa(scanned)
		}
		out += ui.Section(title, chart.Segments("", pts, chart.Options{})) + govProposals(req, n)
	}
	if len(tierRows) > 0 {
		out += ui.Section("How voting is weighted",
			ui.Paragraph("Each member sits in a tier. A vote counts for the tier's power, and members invite others with their points."),
			ui.Table{Columns: []ui.Column{{Title: "Tier"}, {Title: "Votes each", Align: ui.Right}, {Title: "Invite points", Align: ui.Right}}, Rows: tierRows}.String(),
			ui.Link("Members by tier, on the memberstore", "/r/gov/dao/memberstore/v0"),
		)
	}
	set := valset.GetValidators()
	var power uint64
	for _, v := range set {
		power += v.VotingPower
	}
	return out + govValidators(set, power)
}

func govProposals(req ui.Request, n int) string {
	// Page one shows the latest proposal as a card, then every page lists
	// govPerPage of the earlier ones, newest first, with no overlap.
	earlier := n - 1
	pages := (earlier + govPerPage - 1) / govPerPage
	if pages < 1 {
		pages = 1
	}
	page := req.Int("page", 1, 1, pages)
	top := n - 2 - (page-1)*govPerPage

	var b strings.Builder
	if page == 1 {
		id := n - 1
		p := dao.MustGetProposal(dao.ProposalID(id))
		kind, k := proposalKind(p.ExecutorCreationRealm())
		ups := validatorUpdates(p.Description())
		if len(ups) > 0 {
			kind, k = "Validators", ui.Warning
		}
		card := ui.Proposal{
			ID:     strconv.Itoa(id),
			Title:  p.Title(),
			Status: kind,
			Kind:   k,
			By:     govName(p.Author()),
			Text:   firstParagraph(p.Description(), 400),
			Actions: []string{ui.Buttons(
				ui.Button("Status and vote", govPageURL(id)),
				ui.Button("Who voted", govPageURL(id)+"/votes", ui.Outline),
			)},
		}
		if len(ups) > 0 {
			card.Details = updatesTable(ups)
			card.DetailsTitle = "Proposed validator changes: " + updatesSummary(ups)
		}
		b.WriteString(ui.Section("Latest proposal", card.String()))
	}

	var recs []ui.Record
	for id := top; id >= 0 && id > top-govPerPage; id-- {
		p, err := dao.GetProposal(dao.ProposalID(id))
		if err != nil {
			continue
		}
		kind, k := proposalKind(p.ExecutorCreationRealm())
		fields := []string{"Author", govName(p.Author()), "Built by", ui.Code(p.ExecutorCreationRealm())}
		links := ui.Paragraph(firstParagraph(p.Description(), 600))
		if ups := validatorUpdates(p.Description()); len(ups) > 0 {
			kind, k = "Validators", ui.Warning
			fields = append(fields, "Proposed validator changes", ui.Text(updatesSummary(ups)))
			links += updatesTable(ups)
		}
		recs = append(recs, ui.Record{
			Summary: "#" + strconv.Itoa(id) + " " + p.Title(),
			When:    kind,
			Kind:    k,
			Fields:  fields,
			Links:   links + ui.Link("Status and votes on GovDAO", govPageURL(id)),
		})
	}
	b.WriteString(ui.Section("Earlier proposals",
		ui.Records(recs...),
		ui.Pager(page, pages, func(p int) string { return req.Path("examples/govdao", "page", strconv.Itoa(p)) }),
	))
	return b.String()
}

func govValidators(set []pvals.Validator, power uint64) string {
	if len(set) == 0 {
		return ui.Section("Validator set", ui.Paragraph("This chain reports no validators to realms."))
	}
	// Largest first, so the chart and table read top down.
	sorted := append([]pvals.Validator(nil), set...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].VotingPower > sorted[j-1].VotingPower; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	var pts []chart.Point
	var rows [][]string
	for i, v := range sorted {
		addr := v.Address.String()
		pts = append(pts, chart.Point{Label: ui.ShortAddress(addr), Value: float64(v.VotingPower)})
		if i < 25 {
			rows = append(rows, []string{ui.User(addr, ""), ui.Number(int64(v.VotingPower)), ui.Percent(float64(v.VotingPower)/float64(power), 1)})
		}
	}
	table := ui.Table{Columns: []ui.Column{{Title: "Validator"}, {Title: "Power", Align: ui.Right}, {Title: "Share", Align: ui.Right}}, Rows: rows}.String()
	if len(sorted) > 25 {
		table += ui.Paragraph("Showing the 25 largest of " + strconv.Itoa(len(sorted)) + ".")
	}
	return ui.Section("Validator set",
		ui.Paragraph("Who signs blocks now. Most GovDAO proposals so far propose adding or removing validators; this is the set as it stands."),
		chart.Segments("Voting power", pts, chart.Options{}),
		table,
	)
}

// firstParagraph is the start of a proposal description, as plain text.
func firstParagraph(s string, max int) string {
	s = strings.TrimSpace(s)
	if i := strings.Index(s, "\n\n"); i > 0 {
		s = s[:i]
	}
	s = strings.ReplaceAll(s, "\n", " ")
	if len(s) > max {
		s = s[:max] + "…"
	}
	return s
}
