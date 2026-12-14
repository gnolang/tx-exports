package pqcouncil

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const pageSize = 20 // rows per page; there is no size parameter

const consent = "**Listing is not consent.** Anyone may create a council naming any identities. A member is " +
	"*confirmed* only after its first valid signature for that council (a proposal or an approval); until every " +
	"member is confirmed the council is shown as *unconfirmed*. There is no recovery: if members lose or revoke " +
	"their keys so that fewer active members remain than the threshold, the council can never pass anything again.\n\n"

// Render serves "" or "?page=N" (proposals, newest first), "councils" or
// "councils?page=N" (councils), "council/<n>" with "?page=N" (one council
// and its proposals) and "<n>" (one proposal with its approvals). Every list
// has 20 rows per page.
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i:]
	}
	switch {
	case route == "":
		return renderHome(query)
	case route == "councils":
		return renderCouncils(query)
	case strings.HasPrefix(route, "council/"):
		return renderCouncil(route[len("council/"):], query)
	}
	return renderProposal(route)
}

func renderHome(query string) string {
	var b strings.Builder
	b.WriteString("# pqcouncil: M-of-N approval with post-quantum keys\n\n")
	b.WriteString("Only a member may propose, with its pqid signature over the council and the exact text; proposing ")
	b.WriteString("counts as its approval. Each approval is a member's pqid signature over the council, the proposal ")
	b.WriteString("number and the exact text. See [all councils](" + link("councils") + ").\n\n")
	b.WriteString(consent)
	b.WriteString("## Proposals\n\n")
	writeProposals(&b, proposals, query)
	return b.String()
}

func renderCouncils(query string) string {
	var b strings.Builder
	b.WriteString("# pqcouncil: councils\n\n")
	b.WriteString(consent)
	p := pager.NewPager(councils, pageSize, true)
	p.SizeQueryParam = ""
	page, err := p.GetPageByPath(query)
	if err != nil {
		page = p.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("No councils here.\n")
		return b.String()
	}
	b.WriteString("| council | members | threshold | status | proposals |\n|---|---|---|---|---|\n")
	for _, it := range page.Items {
		cl := it.Value.(*council)
		n := strconv.Itoa(cl.n)
		b.WriteString("| [" + n + "](" + link("council/"+n) + ") | " + strconv.Itoa(len(cl.members)) + " | " +
			strconv.Itoa(cl.threshold) + " | " + councilState(cl) + " | " + strconv.Itoa(cl.proposals.Size()) + " |\n")
	}
	b.WriteString("\n" + page.Picker(query) + "\n")
	return b.String()
}

func renderCouncil(arg, query string) string {
	c, err := strconv.Atoi(arg)
	cl, ok := councils.Get(seqKey(c)).(*council)
	if err != nil || !ok {
		return "# pqcouncil\n\nNo such council.\n" // the path is not echoed
	}
	var b strings.Builder
	b.WriteString("# Council " + strconv.Itoa(c) + "\n\n")
	b.WriteString("Threshold " + strconv.Itoa(cl.threshold) + " of " + strconv.Itoa(len(cl.members)) +
		". Created at height " + strconv.FormatInt(cl.createdAt, 10) + ". Status: **" + councilState(cl) + "**.\n\n")
	b.WriteString(consent)
	b.WriteString("## Members\n\n| member | pqid status | confirmed |\n|---|---|---|\n")
	for _, m := range cl.members {
		conf := "no: listed, has not signed for this council"
		if h, ok := cl.confirmed.Get(m).(int64); ok {
			conf = "yes, at height " + strconv.FormatInt(h, 10)
		}
		b.WriteString("| " + memberLink(m) + " | " + pqid.Status(m) + " | " + conf + " |\n")
	}
	b.WriteString("\n## Proposals\n\n")
	writeProposals(&b, cl.proposals, query)
	return b.String()
}

func writeProposals(b *strings.Builder, t *avl.Tree, query string) {
	pg := pager.NewPager(t, pageSize, true)
	pg.SizeQueryParam = ""
	page, err := pg.GetPageByPath(query)
	if err != nil {
		page = pg.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("No proposals here.\n")
		return
	}
	b.WriteString("| # | council | approvals | text |\n|---|---|---|---|\n")
	for _, it := range page.Items {
		pr := it.Value.(*proposal)
		n, c := strconv.Itoa(pr.n), strconv.Itoa(pr.council)
		b.WriteString("| [" + n + "](" + link(n) + ") | [" + c + "](" + link("council/"+c) + ") | " + state(pr) + " | " +
			sanitize.TableCell(pr.text) + " |\n")
	}
	b.WriteString("\n" + page.Picker(query) + "\n")
}

func renderProposal(path string) string {
	p, err := strconv.Atoi(path)
	pr, ok := proposals.Get(seqKey(p)).(*proposal)
	if err != nil || !ok {
		return "# pqcouncil\n\nNo such proposal.\n"
	}
	cl := councilOf(pr)
	c := strconv.Itoa(pr.council)
	var b strings.Builder
	b.WriteString("# Proposal " + strconv.Itoa(p) + " (council [" + c + "](" + link("council/"+c) + "), " +
		councilState(cl) + ")\n\n")
	b.WriteString(sanitize.InlineText(pr.text) + "\n\n")
	b.WriteString("Approvals: **" + state(pr) + "**. Proposed by " + memberLink(pr.proposer) + " at height " +
		strconv.FormatInt(pr.createdAt, 10) + "; proposing counts as its approval.\n\n")
	b.WriteString("| member | approved with key |\n|---|---|\n")
	for _, m := range cl.members {
		key, _ := pr.approvals.Get(m).(string)
		if key != "" {
			key = "`" + key + "`"
		}
		b.WriteString("| " + memberLink(m) + " | " + key + " |\n")
	}
	return b.String()
}

// state is "<approvals> of <threshold>", then "passed at height <h>" or "open".
func state(pr *proposal) string {
	s := strconv.Itoa(pr.approvals.Size()) + " of " + strconv.Itoa(councilOf(pr).threshold)
	if pr.passedAt != 0 {
		return s + ", passed at height " + strconv.FormatInt(pr.passedAt, 10)
	}
	return s + ", open"
}

// councilState is "confirmed" once every member has signed for the council,
// else "unconfirmed (k of N members confirmed)".
func councilState(cl *council) string {
	if cl.confirmed.Size() == len(cl.members) {
		return "confirmed"
	}
	return "unconfirmed (" + strconv.Itoa(cl.confirmed.Size()) + " of " + strconv.Itoa(len(cl.members)) +
		" members confirmed)"
}

// memberLink is the full ID, linking to the identity's pqid page. Members
// hold authority, so their IDs are never abbreviated (an abbreviation can be
// ground to look like another).
func memberLink(id string) string {
	return "[" + id + "](" + gnoweb(pqid.RealmPath()) + ":" + id + ")"
}

func link(arg string) string { return gnoweb(selfPath) + ":" + arg }

func gnoweb(pkgPath string) string { return pkgPath[strings.Index(pkgPath, "/"):] }
