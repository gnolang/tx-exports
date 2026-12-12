package hearthboard

import (
	"strconv"
	"strings"
)

func link(label, path string) string {
	return "[" + label + "](" + linkBase + path + ")"
}

// Render serves the board and the detail pages in gnoweb.
//
//	""                                  board, newest first
//	"?page=2&tag=docs&status=open"      filtered board
//	"<id>"                              one bounty
//	"profile/<g1addr>"                  reputation of an address
//	"tags"                              tag index
//	"about"                             how it works
func Render(full string) string {
	path, q := splitQuery(full)
	switch {
	case path == "":
		return renderBoard(q)
	case path == "about":
		return renderAbout()
	case path == "tags":
		return renderTags()
	case strings.HasPrefix(path, "profile/"):
		return renderProfile(strings.TrimPrefix(path, "profile/"))
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(bounties) {
		return "# Not found\n\nNo page `" + escape(path) + "`. " + link("Back to the board", "") + "\n"
	}
	return renderOne(bounties[id-1])
}

func nav() string {
	return link("Board", "") + " | " + link("Open only", "?status=open") + " | " +
		link("Tags", ":tags") + " | " + link("About", ":about") + "\n\n"
}

func renderBoard(q map[string]string) string {
	statusFilter := q["status"]
	tagFilter := strings.ToLower(q["tag"])
	page, _ := strconv.Atoi(q["page"])
	if page < 1 {
		page = 1
	}

	open, paid := 0, 0
	for _, b := range bounties {
		if b.Status == Open {
			open++
		}
		if b.Status == Paid {
			paid++
		}
	}

	out := "# Hearthboard\n\n" + nav()
	out += "Escrow bounty board. **" + strconv.Itoa(len(bounties)) + "** bounties, **" +
		strconv.Itoa(open) + "** open, **" + strconv.Itoa(paid) + "** paid, **" +
		gnot(totalEscrow) + "** held in escrow.\n\n"
	if statusFilter != "" || tagFilter != "" {
		out += "Filter: "
		if statusFilter != "" {
			out += "status `" + escape(statusFilter) + "` "
		}
		if tagFilter != "" {
			out += "tag `" + escape(tagFilter) + "` "
		}
		out += "(" + link("clear", "") + ")\n\n"
	}

	// Collect matches newest first.
	var matches []*Bounty
	for i := len(bounties) - 1; i >= 0; i-- {
		b := bounties[i]
		if statusFilter != "" && b.Status.String() != statusFilter {
			continue
		}
		if tagFilter != "" && !hasTag(b, tagFilter) {
			continue
		}
		matches = append(matches, b)
	}
	if len(matches) == 0 {
		return out + "_No bounties match._\n"
	}

	pages := (len(matches) + PageSize - 1) / PageSize
	if page > pages {
		page = pages
	}
	start := (page - 1) * PageSize
	end := start + PageSize
	if end > len(matches) {
		end = len(matches)
	}

	out += "| # | Title | Reward | Tags | Status | Deadline (block) |\n|---|---|---|---|---|---|\n"
	for _, b := range matches[start:end] {
		tags := ""
		for _, t := range b.Tags {
			tags += link("#"+t, "?tag="+t) + " "
		}
		out += "| " + link(strconv.Itoa(b.ID), ":"+strconv.Itoa(b.ID)) + " | " + escape(b.Title) +
			" | " + gnot(b.Amount) + " | " + tags + "| " + b.Status.String() +
			" | " + strconv.FormatInt(b.Deadline, 10) + " |\n"
	}

	out += "\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages)
	extra := ""
	if statusFilter != "" {
		extra += "&status=" + statusFilter
	}
	if tagFilter != "" {
		extra += "&tag=" + tagFilter
	}
	if page > 1 {
		out += " | " + link("Newer", "?page="+strconv.Itoa(page-1)+extra)
	}
	if page < pages {
		out += " | " + link("Older", "?page="+strconv.Itoa(page+1)+extra)
	}
	return out + "\n"
}

func renderOne(b *Bounty) string {
	out := "# #" + strconv.Itoa(b.ID) + " " + escape(b.Title) + "\n\n" + nav()
	out += "- Status: **" + b.Status.String() + "**\n"
	out += "- Reward: " + gnot(b.Amount) + " (escrowed now: " + gnot(b.Reward) + ")\n"
	out += "- Poster: " + link(shortAddr(b.Poster), ":profile/"+b.Poster.String()) + "\n"
	if b.Worker != "" {
		out += "- Worker: " + link(shortAddr(b.Worker), ":profile/"+b.Worker.String()) + "\n"
	}
	if b.Arbiter != "" {
		out += "- Arbiter: " + link(shortAddr(b.Arbiter), ":profile/"+b.Arbiter.String()) + "\n"
	}
	if len(b.Tags) > 0 {
		out += "- Tags: "
		for _, t := range b.Tags {
			out += link("#"+t, "?tag="+t) + " "
		}
		out += "\n"
	}
	out += "- Posted at block " + strconv.FormatInt(b.Created, 10) + ", deadline block " + strconv.FormatInt(b.Deadline, 10) + "\n"
	if b.Status == Submitted {
		out += "- Review window ends at block " + strconv.FormatInt(b.SubmittedAt+ReviewBlocks, 10) +
			" (then the worker may finalize)\n"
	}
	if b.Rejections > 0 {
		out += "- Rejections: " + strconv.Itoa(b.Rejections) + " of " + strconv.Itoa(MaxRejections) +
			", last reason: " + escape(b.RejectReason) + "\n"
	}
	out += "\n> " + escape(b.Details) + "\n"
	if b.Link != "" {
		out += "\nDelivery: `" + escape(b.Link) + "`\n"
	}
	out += "\n## History\n\n"
	for _, l := range b.Log {
		out += "- " + escape(l) + "\n"
	}
	out += "\n" + actions(b)
	return out
}

// actions tells a visitor what can be done next, as gnokey commands.
func actions(b *Bounty) string {
	id := strconv.Itoa(b.ID)
	item := func(role, fn, args string) string {
		return "- " + role + ": `" + fn + " " + args + "`\n"
	}
	out := "## Next step\n\nCall these with `gnokey maketx call -pkgpath \"gno.land" + linkBase + "\" -func <Func> -args <arg>`:\n\n"
	switch b.Status {
	case Open:
		out += item("Anyone but the poster", "Claim", id)
		out += item("Poster", "Cancel", id)
	case Claimed:
		out += item("Worker", "Submit", id+" <link>")
		out += item("Worker", "Abandon", id)
		out += item("Poster, after the deadline", "Cancel", id)
		if b.Rejections > 0 && b.Arbiter != "" {
			out += item("Either side", "Dispute", id)
		}
	case Submitted:
		out += item("Poster", "Approve", id)
		out += item("Poster", "Reject", id+" <reason>")
		out += item("Worker, after the review window", "Finalize", id)
		if b.Arbiter != "" {
			out += item("Either side", "Dispute", id)
		}
	case Disputed:
		out += item("Arbiter", "Resolve", id+" true|false")
	default:
		return "## Closed\n\nThis bounty is " + b.Status.String() + ". The escrow is settled.\n"
	}
	return out
}

func renderProfile(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "# Not found\n\nNot a valid address. " + link("Back", "") + "\n"
	}
	p := peek(a)
	out := "# Profile " + shortAddr(a) + "\n\n" + nav()
	out += "`" + a.String() + "`\n\n"
	out += "| As worker | |\n|---|---|\n"
	out += "| Completed | " + strconv.Itoa(p.Completed) + " |\n"
	out += "| Earned | " + gnot(p.Earned) + " |\n"
	out += "| Rejections received | " + strconv.Itoa(p.Rejected) + " |\n"
	out += "| Claims abandoned | " + strconv.Itoa(p.Abandoned) + " |\n\n"
	out += "| As poster | |\n|---|---|\n"
	out += "| Bounties posted | " + strconv.Itoa(p.Posted) + " |\n"
	out += "| Paid out | " + gnot(p.PaidOut) + " |\n\n"
	out += "Disputes involved in: " + strconv.Itoa(p.Disputed) + "\n"
	return out
}

func renderTags() string {
	counts := map[string]int{}
	var order []string
	for _, b := range bounties {
		for _, t := range b.Tags {
			if counts[t] == 0 {
				order = append(order, t)
			}
			counts[t]++
		}
	}
	out := "# Tags\n\n" + nav()
	if len(order) == 0 {
		return out + "_No tags yet._\n"
	}
	for _, t := range order {
		out += "- " + link("#"+t, "?tag="+t) + " (" + strconv.Itoa(counts[t]) + ")\n"
	}
	return out
}

func renderAbout() string {
	return "# About Hearthboard\n\n" + nav() +
		"Hearthboard is a small escrow bounty board. A poster locks GNOT in the realm, a worker delivers, " +
		"and the realm pays out. No middleman holds the money.\n\n" +
		"## Lifecycle\n\n" +
		"1. **Post** locks the reward. Tags and an optional arbiter are set here.\n" +
		"2. **Claim** by a worker, then **Submit** a link before the deadline.\n" +
		"3. The poster **Approve**s (worker is paid) or **Reject**s with a reason (worker may resubmit, up to " +
		strconv.Itoa(MaxRejections) + " times).\n" +
		"4. If the poster goes silent for " + strconv.FormatInt(ReviewBlocks, 10) + " blocks, the worker can **Finalize**.\n" +
		"5. If nobody claims, or a claim misses its deadline, the poster can **Cancel** and is refunded.\n" +
		"6. With an arbiter, either side can **Dispute** and the arbiter **Resolve**s it.\n\n" +
		"## Guarantees\n\n" +
		"- Funds can only leave escrow once per bounty, to the worker or back to the poster.\n" +
		"- Submitted and disputed bounties cannot be cancelled away from the worker.\n" +
		"- The realm's balance always covers the sum of open escrows.\n"
}
