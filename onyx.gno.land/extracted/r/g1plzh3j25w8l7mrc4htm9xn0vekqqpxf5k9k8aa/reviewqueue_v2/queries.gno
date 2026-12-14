package reviewqueue_v2

import (
	"strconv"
	"strings"
)

func q(s string) string { return strconv.Quote(s) }
func n(i int) string    { return strconv.Itoa(i) }
func reviewCount(p *Proposal) int {
	c := 0
	for _, r := range p.Reviews[p.ReviewStart:] {
		if r.Round == p.Round {
			c++
		}
	}
	return c
}
func spaceJSON(s *Workspace) string {
	return "{\"id\":" + n(s.ID) + ",\"name\":" + q(s.Name) + ",\"purpose\":" + q(s.Purpose) + ",\"chair\":" + q(string(s.Chair)) + "}"
}
func WorkspaceJSON(id int) string { return spaceJSON(space(id)) }
func card(p *Proposal) string {
	return "{\"id\":" + n(p.ID) + ",\"workspaceID\":" + n(p.WorkspaceID) + ",\"author\":" + q(string(p.Author)) + ",\"title\":" + q(p.Title) + ",\"status\":" + q(p.Status) + ",\"round\":" + n(p.Round) + ",\"reviewCount\":" + n(reviewCount(p)) + "}"
}

// Cursors scan descending stable IDs. At most 100 candidates scanned per call, 20 results returned.
func PageJSON(before, limit, workspaceID int, assignee string) string {
	if limit < 1 || limit > 20 {
		return "{\"error\":\"limit must be 1 to 20\"}"
	}
	if before < 0 {
		return "{\"error\":\"invalid cursor\"}"
	}
	if workspaceID < 0 {
		return "{\"error\":\"invalid workspace filter\"}"
	}
	if assignee != "" && !address(assignee).IsValid() {
		return "{\"error\":\"invalid assignee\"}"
	}
	pos := before - 1
	if before == 0 || before > len(proposals)+1 {
		pos = len(proposals)
	}
	out := "{\"items\":["
	found := 0
	scanned := 0
	for pos > 0 && found < limit && scanned < 100 {
		p := proposal(pos)
		pos--
		scanned++
		if workspaceID > 0 && p.WorkspaceID != workspaceID {
			continue
		}
		if assignee != "" {
			if p.Status != "reviewing" {
				continue
			}
			assigned := false
			for _, a := range p.Reviewers {
				if string(a) == assignee {
					assigned = true
				}
			}
			for _, r := range p.Reviews[p.ReviewStart:] {
				if r.Round == p.Round && string(r.Reviewer) == assignee {
					assigned = false
				}
			}
			if !assigned {
				continue
			}
		}
		if found > 0 {
			out += ","
		}
		out += card(p)
		found++
	}
	next := 0
	if pos > 0 {
		next = pos + 1
	}
	return out + "],\"next\":" + n(next) + ",\"total\":" + n(len(proposals)) + ",\"scanned\":" + n(scanned) + "}"
}
func ProposalJSON(id int) string {
	p := proposal(id)
	s := space(p.WorkspaceID)
	out := strings.TrimSuffix(card(p), "}") + ",\"summary\":" + q(p.Summary) + ",\"category\":" + q(p.Category) + ",\"workspace\":" + spaceJSON(s) + ",\"reviewers\":["
	for i, a := range p.Reviewers {
		if i > 0 {
			out += ","
		}
		out += q(string(a))
	}
	out += "],\"currentReviews\":["
	c := 0
	for _, r := range p.Reviews[p.ReviewStart:] {
		if r.Round == p.Round {
			if c > 0 {
				out += ","
			}
			out += "{\"reviewer\":" + q(string(r.Reviewer)) + ",\"verdict\":" + q(r.Verdict) + ",\"reason\":" + q(r.Reason) + ",\"round\":" + n(r.Round) + "}"
			c++
		}
	}
	return out + "],\"historyTotal\":" + n(len(p.History)) + ",\"versionTotal\":" + n(len(p.Versions)) + "}"
}
func VersionJSON(id, round int) string {
	p := proposal(id)
	if round < 1 || round > len(p.Versions) {
		return "{\"error\":\"version not found\"}"
	}
	v := p.Versions[round-1]
	out := "{\"round\":" + n(v.Round) + ",\"summary\":" + q(v.Summary) + ",\"kind\":" + q(v.Kind) + ",\"reason\":" + q(v.Reason) + ",\"reviews\":["
	c := 0
	for _, r := range p.Reviews {
		if r.Round == round {
			if c > 0 {
				out += ","
			}
			out += "{\"reviewer\":" + q(string(r.Reviewer)) + ",\"verdict\":" + q(r.Verdict) + ",\"reason\":" + q(r.Reason) + "}"
			c++
		}
	}
	return out + "]}"
}
func HistoryJSON(id, offset, limit int) string {
	p := proposal(id)
	if offset < 0 || limit < 1 || limit > 20 {
		return "{\"error\":\"invalid history page\"}"
	}
	out := "{\"items\":["
	end := offset + limit
	if end > len(p.History) {
		end = len(p.History)
	}
	for i := offset; i < end; i++ {
		e := p.History[i]
		if i > offset {
			out += ","
		}
		out += "{\"sequence\":" + n(e.Sequence) + ",\"actor\":" + q(string(e.Actor)) + ",\"action\":" + q(e.Action) + ",\"detail\":" + q(e.Detail) + ",\"round\":" + n(e.Round) + "}"
	}
	next := 0
	if end < len(p.History) {
		next = end
	}
	return out + "],\"next\":" + n(next) + ",\"total\":" + n(len(p.History)) + "}"
}
func safe(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	for _, x := range []string{"\\", "*", "_", "[", "]", "#", "`", "|"} {
		s = strings.ReplaceAll(s, x, "\\"+x)
	}
	return s
}
func Render(path string) string {
	out := "# ReviewQueue — workshop review records\n\nLocal v2 candidate architecture: exact reviewed versions, fresh votes after restarts, public recovery reasons.\n\n**Unaudited. All content public. Addresses do not prove independent people.**\n\n"
	if strings.HasPrefix(path, "proposal/") {
		parts := strings.Split(strings.TrimPrefix(path, "proposal/"), "/")
		id, err := strconv.Atoi(parts[0])
		if err != nil || id < 1 || id > len(proposals) {
			return out + "Proposal not found."
		}
		p := proposal(id)
		round := p.Round
		if len(parts) > 1 {
			round, err = strconv.Atoi(parts[1])
			if err != nil || round < 1 || round > p.Round {
				return out + "Version not found."
			}
		}
		v := p.Versions[round-1]
		out += "## " + safe(p.Title) + "\n\nCurrent status: **" + p.Status + "**, current round " + n(p.Round) + ". Viewing exact round **" + n(round) + "** · " + v.Kind + "\n\n" + safe(v.Summary) + "\n\nReason: " + safe(v.Reason) + "\n\n### Reviews of this round\n"
		for _, r := range p.Reviews {
			if r.Round == round {
				out += "\n- " + safe(string(r.Reviewer)) + ": **" + r.Verdict + "** — " + safe(r.Reason) + "\n"
			}
		}
		out += "\n### Version links\n"
		for _, x := range p.Versions {
			out += "\n- [Round " + n(x.Round) + "](:proposal/" + n(id) + "/" + n(x.Round) + ")"
		}
		return out + "\n\nFor full event pages use HistoryJSON. Finalize is permissionless after two reviews; decision remains rule-based."
	}
	before := len(proposals) + 1
	if strings.HasPrefix(path, "page/") {
		v, e := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if e != nil || v < 1 {
			return out + "Invalid page."
		}
		if v < before {
			before = v
		}
	}
	pos := before - 1
	count := 0
	out += "## Recent proposals\n"
	for pos > 0 && count < 20 {
		p := proposal(pos)
		out += "\n- [#" + n(p.ID) + " " + safe(p.Title) + "](:proposal/" + n(p.ID) + ") · " + p.Status + " · round " + n(p.Round)
		pos--
		count++
	}
	if pos > 0 {
		out += "\n\n[Older proposals](:page/" + n(pos+1) + ")"
	}
	return out + "\n\nCreate a workspace, submit a workshop proposal, assign two reviewers. Two approvals approve; two rejections reject; all other pairs request changes. The chair may restart an incomplete round with a public reason; old votes never carry forward. The author may withdraw until both reviews exist. A chair may still stall assignments. 100-round maximum."
}
