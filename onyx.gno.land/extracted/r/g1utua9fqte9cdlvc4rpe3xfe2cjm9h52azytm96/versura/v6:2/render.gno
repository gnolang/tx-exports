package versura

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const demoBanner = "> **Demo round seeded by the project author. Not organic usage.**\n\n"

// maxListed bounds table sizes so Render stays cheap.
const maxListed = 50

func gnot(u uint64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := strconv.FormatUint(whole, 10)
	if frac == 0 {
		return s + " GNOT"
	}
	f := strconv.FormatUint(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return s + "." + f + " GNOT"
}

func num(i int) string { return strconv.Itoa(i) }

// Render serves markdown pages for gnoweb.
//
//	""                              list of rounds
//	round/<id>                      one round
//	round/<id>/project/<pid>        one project with donor audit trail
//	round/<id>/results              donations + match = payout
//	round/<id>/json                 machine-readable view
//	how                             plain-language explanation
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case parts[0] == "how":
		return renderHow()
	case parts[0] == "round" && len(parts) >= 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil || rounds.Get(key(id)) == nil {
			return "# Not found\n\nNo such round. [All rounds](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6)\n"
		}
		r := getRound(id)
		if len(parts) == 2 {
			return renderRound(r)
		}
		switch parts[2] {
		case "results":
			return renderResults(r)
		case "json":
			return RoundJSON(id)
		case "project":
			if len(parts) == 4 {
				if pid, e := strconv.Atoi(parts[3]); e == nil && r.Projects.Get(key(pid)) != nil {
					return renderProject(r, r.project(pid))
				}
			}
			return "# Not found\n\nNo such project. [Round " + num(id) + "](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(id) + ")\n"
		}
	}
	return "# Not found\n\n[All rounds](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6)\n"
}

func renderHome() string {
	out := "# Versura\n\nQuadratic funding for Gno public goods. Many small donors beat one big one: " +
		"the matching pool is split by how many different people backed each project. " +
		"[How it works](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:how)\n\n"
	if rounds.Size() == 0 {
		return out + "No rounds yet.\n"
	}
	out += "| Round | Status | Pool | Projects | Donors | Ends at block |\n|---|---|---|---|---|---|\n"
	rounds.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Round)
		label := sanitize.TableCell(r.Name)
		if r.Demo {
			label += " (demo)"
		}
		out += "| [" + label + "](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + ") | " + r.Status.String() + " | " +
			gnot(r.Pool) + " | " + num(r.Projects.Size()) + " | " + num(r.Donors.Size()) + " | " +
			strconv.FormatInt(r.EndHeight, 10) + " |\n"
		return false
	})
	return out
}

func endsText(r *Round) string {
	if r.EndHeight == 0 {
		return "Not open yet: giving will last " + strconv.FormatInt(r.DurationBlocks, 10) + " blocks"
	}
	return "Ends at block " + strconv.FormatInt(r.EndHeight, 10) + " (now " + strconv.FormatInt(runtime.ChainHeight(), 10) + ")"
}

func renderRound(r *Round) string {
	out := "# " + sanitize.InlineText(r.Name) + "\n\n"
	if r.Demo {
		out += demoBanner
	}
	if r.Description != "" {
		out += sanitize.Block(r.Description) + "\n\n"
	}
	out += "Created by **" + sanitize.InlineText(r.OrganizerName) + "**"
	if r.Link != "" {
		out += " · [More about this round](" + sanitize.URL(r.Link) + ")"
	}
	if r.ToppedUp > 0 {
		out += " · sponsors added " + gnot(r.ToppedUp)
	}
	out += "\n\n"
	out += "Status: **" + r.Status.String() + "** · Pool: **" + gnot(r.Pool) + "** · Donors: **" +
		num(r.Donors.Size()) + "** · " + endsText(r) + "\n\n"
	out += "Minimum donation " + gnot(r.MinDonation) + " · cap per donor per project " + gnot(r.PerDonorCap)
	if r.MaxMatchBps > 0 {
		out += " · one project gets at most " + strconv.FormatUint(r.MaxMatchBps/100, 10) + "% of the pool"
	}
	out += "\n\n"
	if r.UnlistedBps < 10000 {
		out += "**Allowlist round:** wallets the organizer has not listed (" + num(r.Listed.Size()) + " are listed) count at " +
			strconv.FormatUint(r.UnlistedBps/100, 10) + "% for matching. Their gifts still reach the project in full.\n\n"
	}
	if r.ParticipantsOnly {
		out += "**Participants-only round:** a project needs " + strconv.FormatUint(r.ApprovalsNeeded, 10) + " approval(s) from the organizer or its " +
			num(r.Curators.Size()) + " co-curator(s) before it can receive gifts. Participants whose project is approved count fully for matching and cannot fund their own project; other wallets count at " +
			strconv.FormatUint(r.UnlistedBps/100, 10) + "%.\n\n"
	}
	ps := r.projectList()
	var ex, matches []uint64
	var estimate bool
	if r.Status == Open {
		ex = r.excesses()
		matches, _ = qf.Allocate(r.Pool, ex, r.MaxMatchBps)
		estimate = true
	}
	head := "| Project | Donors | Donated | Match |\n|---|---|---|---|\n"
	if estimate {
		head = "| Project | Donors | Donated | Estimated match |\n|---|---|---|---|\n"
	}
	out += head
	for i, p := range ps {
		m := p.Match
		if estimate {
			m = matches[i]
		}
		pending := ""
		if p.Rejected {
			pending = " (rejected)"
		} else if !p.Approved {
			pending = " (pending " + num(p.Approvals.Size()) + "/" + strconv.FormatUint(r.ApprovalsNeeded, 10) + " approvals)"
		}
		out += "| [" + sanitize.TableCell(p.Name) + "](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + "/project/" + num(p.ID) + ")" + pending + " | " +
			num(p.Donors.Size()) + " | " + gnot(p.Donations) + " | " + gnot(m) + " |\n"
	}
	if estimate {
		out += "\nThe match is an **estimate** that changes as donors join.\n"
	}
	if r.ReviewBlocks > 0 {
		out += "\n**Review window:** for " + strconv.FormatInt(r.ReviewBlocks, 10) + " blocks after the end, curators (at least two together) can lower a wallet's matching weight. Gifts are not affected.\n"
	}
	if r.Cuts.Size() > 0 {
		out += "\n## Reduced weights\n\n| Wallet | Weight | Reason | Reply |\n|---|---|---|---|\n"
		shown := 0
		r.Cuts.Iterate("", "", func(addr string, v any) bool {
			c := v.(*Cut)
			out += "| `" + addr + "` | " + strconv.FormatUint(c.From, 10) + " → " + strconv.FormatUint(c.To, 10) + " | " + sanitize.TableCell(c.Reason) + " | " + sanitize.TableCell(c.Reply) + " |\n"
			shown++
			return shown >= maxListed
		})
	}
	if r.Status == Cancelled {
		out += "\n**This round was cancelled.** Donors can take their gifts back with `ClaimDonation`, contributors with `RefundRemainder`.\n"
	}
	if r.Status == Finalized || r.Status == Distributed {
		out += "\n[Results](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + "/results)\n"
	}
	if r.Status == Open {
		out += "\n## Donate\n\nNo UI? Use `gnokey`:\n\n```\n" +
			"gnokey maketx call -pkgpath gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6 -func Donate \\\n" +
			"  -args " + num(r.ID) + " -args <PROJECT_ID> \\\n" +
			"  -send <AMOUNT>ugnot -gas-fee 1000000ugnot -gas-wanted 20000000 \\\n" +
			"  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <YOUR_KEY>\n```\n\n" +
			"You need a name registered in `r/sys/users`. Only ugnot is accepted.\n"
	}
	return out + "\n[All rounds](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6)\n"
}

func renderProject(r *Round, p *Project) string {
	out := "# " + sanitize.InlineText(p.Name) + "\n\n"
	if r.Demo {
		out += demoBanner
	}
	out += sanitize.Block(p.Description) + "\n\nPayout address: `" + p.Payout.String() + "`\n\n" +
		"Donors: **" + num(p.Donors.Size()) + "** · Donated: **" + gnot(p.Donations) + "**\n\n" +
		"## Donor audit trail\n\nEach donor's total for this project and their matching weight in basis points (10000 = full power, frozen at their first gift to the round). These are the inputs to the matching math.\n\n" +
		"| Donor | Total | Weight |\n|---|---|---|\n"
	shown := 0
	p.Donors.Iterate("", "", func(addr string, v any) bool {
		if shown >= maxListed {
			return true
		}
		out += "| `" + addr + "` | " + gnot(v.(uint64)) + " | " + strconv.FormatUint(r.weightOf(address(addr)), 10) + " |\n"
		shown++
		return false
	})
	if p.Donors.Size() > shown {
		out += "\n…and " + num(p.Donors.Size()-shown) + " more donors.\n"
	}
	return out + "\n[Round " + num(r.ID) + "](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + ")\n"
}

func renderResults(r *Round) string {
	out := "# Results: " + sanitize.InlineText(r.Name) + "\n\n"
	if r.Demo {
		out += demoBanner
	}
	if r.Status == Open || r.Status == Setup || r.Status == Cancelled {
		return out + "The round has not been finalized yet. [Round page](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + ")\n"
	}
	out += "| Project | Donations | Match | Payout |\n|---|---|---|---|\n"
	var totalPaid uint64
	for _, p := range r.projectList() {
		payout := p.Donations + p.Match
		totalPaid += payout
		out += "| " + sanitize.TableCell(p.Name) + " | " + gnot(p.Donations) + " | " + gnot(p.Match) + " | " + gnot(payout) + " |\n"
	}
	out += "\nReturned to contributors in proportion (unallocated pool: cap excess and rounding dust): **" + gnot(r.Refund) + "**\n\n" +
		"Check: pool " + gnot(r.Pool) + " + donations " + gnot(r.TotalDonated) + " = payouts " + gnot(totalPaid) +
		" + refund " + gnot(r.Refund) + "\n\n"
	out += "## How this was calculated\n\nFor each project, S is the sum over donors of floor(1000000 × √(donor total in ugnot)) " +
		"and D is the sum of donations. Weight E = max(0, S² / 1000000² − D). " +
		"If the round gives wallets different matching power, each donor's term is scaled by their weight in basis points (and D by the weight squared); see `p/versura/qfw`. " +
		"Match = pool × E / sum(E), rounded down. All integer math; the code is in `p/versura/qf`.\n"
	return out + "\n[Round " + num(r.ID) + "](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v6:round/" + num(r.ID) + ")\n"
}

func renderHow() string {
	return "# How Versura works\n\n" +
		"1. An organizer creates a round with a matching pool, sets its rules, adds projects and opens it. The rules are then fixed.\n" +
		"2. People donate small amounts to projects they like.\n" +
		"3. After the round ends, the pool is split by **how many different people** backed each project, not by how much money each gave.\n\n" +
		"Example: Project A gets 1 GNOT from each of 10 donors. Project B gets 10 GNOT from one donor. " +
		"Both raised 10 GNOT, but A gets the whole matching pool and B gets none.\n\n" +
		"## Guards\n\n- A name registered in `r/sys/users` is required to donate.\n- A minimum donation and a per-donor cap per project.\n" +
		"- A donor's gifts to one project are added together before the math.\n\n" +
		"## Limits\n\nThese guards are Sybil mitigation: they raise the cost of fake accounts, they do not stop a determined attacker. " +
		"A registered name is not proof of one human, and collusion between real donors is not detected. " +
		"Anyone can recompute the matching from on-chain state.\n"
}

func cutsJSON(r *Round) string {
	b := "["
	r.Cuts.Iterate("", "", func(addr string, v any) bool {
		c := v.(*Cut)
		if len(b) > 1 {
			b += ","
		}
		b += "{\"donor\":" + strconv.Quote(addr) + ",\"from\":" + strconv.FormatUint(c.From, 10) + ",\"to\":" + strconv.FormatUint(c.To, 10) +
			",\"reason\":" + strconv.Quote(c.Reason) + ",\"reply\":" + strconv.Quote(c.Reply) + "}"
		return false
	})
	return b + "]"
}

// RoundJSON returns a machine-readable view of one round, built from on-chain state.
// Amounts are ugnot. Before Finalize, "match" is the current estimate.
func RoundJSON(id int) string {
	r := getRound(id)
	ps := r.projectList()
	matches := make([]uint64, len(ps))
	if r.Status == Open {
		matches, _ = qf.Allocate(r.Pool, r.excesses(), r.MaxMatchBps)
	} else {
		for i, p := range ps {
			matches[i] = p.Match
		}
	}
	u := func(v uint64) string { return strconv.FormatUint(v, 10) }
	b := "{\"id\":" + num(r.ID) + ",\"name\":" + strconv.Quote(r.Name) +
		",\"status\":" + strconv.Quote(r.Status.String()) +
		",\"organizer\":" + strconv.Quote(r.Organizer.String()) +
		",\"organizerName\":" + strconv.Quote(r.OrganizerName) + ",\"description\":" + strconv.Quote(r.Description) +
		",\"link\":" + strconv.Quote(r.Link) + ",\"toppedUp\":" + strconv.FormatUint(r.ToppedUp, 10) +
		",\"endHeight\":" + strconv.FormatInt(r.EndHeight, 10) +
		",\"durationBlocks\":" + strconv.FormatInt(r.DurationBlocks, 10) +
		",\"pool\":" + u(r.Pool) + ",\"minDonation\":" + u(r.MinDonation) +
		",\"perDonorCap\":" + u(r.PerDonorCap) + ",\"maxMatchBps\":" + u(r.MaxMatchBps) +
		",\"demo\":" + strconv.FormatBool(r.Demo) + ",\"openSubmissions\":" + strconv.FormatBool(r.OpenSubmissions) + ",\"unlistedBps\":" + strconv.FormatUint(r.UnlistedBps, 10) + ",\"listedCount\":" + num(r.Listed.Size()) + ",\"participantsOnly\":" + strconv.FormatBool(r.ParticipantsOnly) + ",\"approvalsNeeded\":" + u(r.ApprovalsNeeded) + ",\"curators\":" + num(r.Curators.Size()) + ",\"donors\":" + num(r.Donors.Size()) +
		",\"totalDonated\":" + u(r.TotalDonated) + ",\"refund\":" + u(r.Refund) +
		",\"estimate\":" + strconv.FormatBool(r.Status == Open) + ",\"refundPaid\":" + strconv.FormatBool(r.Claimed.Has(r.Organizer.String())) +
		",\"paidProjects\":" + num(r.Cursor) + ",\"submissionBond\":" + u(r.SubmissionBond) + ",\"reviewBlocks\":" + strconv.FormatInt(r.ReviewBlocks, 10) + ",\"cuts\":" + cutsJSON(r) + ",\"projects\":["
	for i, p := range ps {
		if i > 0 {
			b += ","
		}
		b += "{\"id\":" + num(p.ID) + ",\"name\":" + strconv.Quote(p.Name) +
			",\"description\":" + strconv.Quote(p.Description) +
			",\"payout\":" + strconv.Quote(p.Payout.String()) + ",\"submitter\":" + strconv.Quote(p.Submitter.String()) +
			",\"approved\":" + strconv.FormatBool(p.Approved) + ",\"approvals\":" + num(p.Approvals.Size()) + ",\"rejected\":" + strconv.FormatBool(p.Rejected) +
			",\"donors\":" + num(p.Donors.Size()) + ",\"donations\":" + u(p.Donations) + ",\"wmoney\":" + u(p.WMoney) +
			",\"score\":" + u(p.Score) + ",\"match\":" + u(matches[i]) + "}"
	}
	return b + "]}"
}
