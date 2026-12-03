package firstfind

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render draws FirstFind on gnoweb. Pages:
//
//	""             home: how it works, programs, hall of fame
//	"program/<id>" one program: tiers, escrow, reputation, reports
//	"report/<id>"  one report: priority proof, status, disclosed text
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 {
		id, err := strconv.Atoi(parts[1])
		if err == nil {
			switch parts[0] {
			case "program":
				if programs.Has(key(id)) {
					return renderProgram(mustProgram(id))
				}
				return "# Program not found\n\n[Back](/r/g1fhafmauxwqyeqj0stfdt6dntdunsttzfw0f9gm/firstfind)\n"
			case "report":
				if reports.Has(key(id)) {
					return renderReport(mustReport(id))
				}
				return "# Report not found\n\n[Back](/r/g1fhafmauxwqyeqj0stfdt6dntdunsttzfw0f9gm/firstfind)\n"
			}
		}
	}
	return renderHome()
}

const self = "/r/g1fhafmauxwqyeqj0stfdt6dntdunsttzfw0f9gm/firstfind"

func renderHome() string {
	var b strings.Builder
	b.WriteString("# FirstFind\n\n")
	b.WriteString("**Bug bounties for Gno.land realms, where the hunter's priority is proven on-chain.**\n\n")
	b.WriteString("In a normal bug bounty a project can answer *duplicate* and the hunter cannot prove who was first. ")
	b.WriteString("Here a hunter seals the report as a sha256 commitment: the block time is public priority proof, ")
	b.WriteString("and the realm refuses a *duplicate* that points to a later report.\n\n")

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Programs | " + strconv.Itoa(programs.Size()) + " |\n")
	b.WriteString("| Sealed reports | " + strconv.Itoa(reports.Size()) + " |\n")
	b.WriteString("| GNOT in escrow | " + gnot(totalEscrow) + " |\n")
	b.WriteString("| Paid to hunters | " + gnot(totalPaid()) + " |\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Project** opens a program with fixed rewards per severity and escrow that covers the critical tier: [`CreateProgram`](" + self + "$help&func=CreateProgram).\n")
	b.WriteString("2. **Hunter** submits only `sha256(salt + \":\" + report)`: [`Submit`](" + self + "$help&func=Submit). The report stays private until the fix.\n")
	b.WriteString("3. **Project** answers within its triage window: [`Accept`](" + self + "$help&func=Accept) pays the tier instantly, [`MarkDuplicate`](" + self + "$help&func=MarkDuplicate) only toward an earlier report, or [`Reject`](" + self + "$help&func=Reject) with a public reason.\n")
	b.WriteString("4. **Hunter** discloses the text once resolved: [`Reveal`](" + self + "$help&func=Reveal). The realm checks it against the commitment.\n")
	b.WriteString("5. Escrow is locked while reports are pending; the owner can [`Withdraw`](" + self + "$help&func=Withdraw) only after closing and one more triage window.\n\n")

	b.WriteString("## Programs\n\n")
	if programs.Size() == 0 {
		b.WriteString("_No program yet._\n\n")
	} else {
		b.WriteString("| # | Program | Status | Critical | Escrow | Paid | Late answers |\n|---|---|---|---|---|---|---|\n")
		programs.ReverseIterate("", "", func(_ string, v any) bool {
			p := v.(*Program)
			b.WriteString("| " + strconv.Itoa(p.ID) + " | [" + sanitize.InlineText(p.Name) + "](" + self + ":program/" + strconv.Itoa(p.ID) + ") | " +
				openLabel(p) + " | " + gnot(p.Tiers[Critical]) + " | " + gnot(p.Escrow) + " | " + gnot(p.PaidTotal) + " | " +
				strconv.Itoa(lateNow(p)) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Hall of fame\n\n")
	if hunterPaid.Size() == 0 {
		b.WriteString("_No reward paid yet._\n")
	} else {
		b.WriteString("| Hunter | Earned |\n|---|---|\n")
		hunterPaid.Iterate("", "", func(k string, v any) bool {
			b.WriteString("| " + short(k) + " | " + gnot(v.(int64)) + " |\n")
			return false
		})
	}
	return b.String()
}

func renderProgram(p *Program) string {
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(p.Name) + "\n\n")
	b.WriteString("[All programs](" + self + ") · Program #" + strconv.Itoa(p.ID) + " · " + openLabel(p) + "\n\n")
	b.WriteString("**Scope**\n\n" + sanitize.Block(p.Scope) + "\n\n")

	b.WriteString("| Severity | Reward |\n|---|---|\n")
	for i, n := range severityNames {
		b.WriteString("| " + n + " | " + gnot(p.Tiers[i]) + " |\n")
	}
	b.WriteString("\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Owner | " + short(p.Owner.String()) + " |\n")
	b.WriteString("| Escrow now | " + gnot(p.Escrow) + " |\n")
	b.WriteString("| Promised triage window | " + hours(p.TriageSecs) + " |\n")
	b.WriteString("| Opened | " + p.CreatedAt.UTC().Format(time.RFC3339) + " |\n\n")

	b.WriteString("## Reputation\n\n")
	b.WriteString("| Reports | Accepted | Duplicates | Rejected | Pending | Late answers | Avg response | Paid |\n|---|---|---|---|---|---|---|---|\n")
	avg := "-"
	if p.Answered > 0 {
		avg = hours(p.ResponseSecs / int64(p.Answered))
	}
	b.WriteString("| " + strconv.Itoa(p.Reports) + " | " + strconv.Itoa(p.Accepted) + " | " + strconv.Itoa(p.Duplicates) + " | " +
		strconv.Itoa(p.Rejected) + " | " + strconv.Itoa(pendingCount(p.ID)) + " | " + strconv.Itoa(lateNow(p)) + " | " + avg + " | " + gnot(p.PaidTotal) + " |\n\n")
	b.WriteString("_Late answers_ counts reports answered after the promised window plus pending reports already past it.\n\n")

	if p.Open {
		b.WriteString("**Found a bug?** Compute your commitment locally, then [submit it](" + self + "$help&func=Submit&programID=" + strconv.Itoa(p.ID) + ").\n\n")
	}

	b.WriteString("## Reports (priority order)\n\n")
	b.WriteString("| # | Hunter | Sealed at (block) | Status |\n|---|---|---|---|\n")
	found := false
	reports.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Report)
		if r.ProgramID != p.ID {
			return false
		}
		found = true
		b.WriteString("| [" + strconv.Itoa(r.ID) + "](" + self + ":report/" + strconv.Itoa(r.ID) + ") | " + short(r.Hunter.String()) + " | " +
			r.SubmittedAt.UTC().Format("2006-01-02 15:04:05") + " (#" + strconv.FormatInt(r.Height, 10) + ") | " + statusLabel(r) + " |\n")
		return false
	})
	if !found {
		b.WriteString("| - | - | - | no report yet |\n")
	}
	return b.String()
}

func renderReport(r *Report) string {
	p := mustProgram(r.ProgramID)
	var b strings.Builder
	b.WriteString("# Report #" + strconv.Itoa(r.ID) + "\n\n")
	b.WriteString("[" + sanitize.InlineText(p.Name) + "](" + self + ":program/" + strconv.Itoa(p.ID) + ")\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Hunter | " + short(r.Hunter.String()) + " |\n")
	b.WriteString("| Commitment | `" + r.Commitment + "` |\n")
	b.WriteString("| Sealed at | " + r.SubmittedAt.UTC().Format(time.RFC3339) + " |\n")
	b.WriteString("| Block height | " + strconv.FormatInt(r.Height, 10) + " |\n")
	b.WriteString("| Answer due by | " + deadline(p, r).UTC().Format(time.RFC3339) + " |\n")
	b.WriteString("| Status | " + statusLabel(r) + " |\n")
	if r.Status != StatusPending {
		b.WriteString("| Answered at | " + r.ResolvedAt.UTC().Format(time.RFC3339) + " |\n")
	}
	if r.Status == StatusRejected {
		b.WriteString("| Reason | " + sanitize.TableCell(r.Reason) + " |\n")
	}
	b.WriteString("\n")
	if r.Revealed {
		b.WriteString("## Disclosed report\n\n" + sanitize.Block(r.Text) + "\n")
	} else {
		b.WriteString("_The report text is sealed. The hunter can disclose it once the report is answered._\n")
	}
	return b.String()
}

func statusLabel(r *Report) string {
	s := r.Status
	switch r.Status {
	case StatusAccepted:
		s = "accepted · " + severityNames[r.Severity] + " · paid " + gnot(r.Paid)
	case StatusDuplicate:
		s = "duplicate of [#" + strconv.Itoa(r.DuplicateOf) + "](" + self + ":report/" + strconv.Itoa(r.DuplicateOf) + ")"
	case StatusPending:
		if IsLate(r.ID) {
			s = "pending · past the triage window"
		}
	}
	if r.Status != StatusPending && r.Late {
		s += " · answered late"
	}
	return s
}

func openLabel(p *Program) string {
	if !p.Open {
		return "closed"
	}
	if p.Escrow < p.Tiers[Critical] {
		return "open · escrow below critical tier"
	}
	return "open"
}

func lateNow(p *Program) int {
	n := p.Late
	reports.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Report)
		if r.ProgramID == p.ID && r.Status == StatusPending && time.Now().After(deadline(p, r)) {
			n++
		}
		return false
	})
	return n
}

func totalPaid() int64 {
	var t int64
	programs.Iterate("", "", func(_ string, v any) bool {
		t += v.(*Program).PaidTotal
		return false
	})
	return t
}

func short(addr string) string {
	if len(addr) < 12 {
		return addr
	}
	return addr[:6] + "…" + addr[len(addr)-4:]
}

func hours(secs int64) string {
	if secs < 3600 {
		return strconv.FormatInt(secs/60, 10) + " min"
	}
	return strconv.FormatInt(secs/3600, 10) + " h"
}
