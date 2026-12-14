package milestonevault

import (
	"strconv"
	"strings"
)

// gnot formats ugnot as a decimal GNOT string, e.g. 1500000 -> "1.5".
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:9] + "..." + s[len(s)-6:]
}

// Render is the gnoweb view. Routes:
//   - ""              contract board + stats
//   - "contract/<id>" one contract with its milestones
//   - "leaderboard"   freelancers by milestones paid
//   - "help"          how the escrow lifecycle works
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "contract/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "contract/"))
		if err != nil || id < 1 || id > len(contracts) {
			return "# MilestoneVault\n\nUnknown contract.\n\n[Back to the board](.)\n"
		}
		return renderContract(contracts[id-1])
	default:
		return "# MilestoneVault\n\nUnknown page.\n\n[Back to the board](.)\n"
	}
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# MilestoneVault\n\n")
	b.WriteString("Multi-milestone escrow for freelance work. Clients fund each milestone up front; ")
	b.WriteString("the freelancer is paid on approval, or automatically if the client goes silent ")
	b.WriteString("past the review window. [How it works](help) - [Leaderboard](leaderboard)\n\n")
	b.WriteString("**Contracts:** " + strconv.Itoa(len(contracts)) +
		" - **In escrow:** " + gnot(totalEscrow) + " GNOT" +
		" - **Paid out:** " + gnot(totalPaid) + " GNOT" +
		" - **Refunded:** " + gnot(totalRefund) + " GNOT\n\n")
	if len(contracts) == 0 {
		b.WriteString("No contracts yet. Open the first one with `CreateContract` from the Actions tab.\n")
		return b.String()
	}
	b.WriteString("| # | Contract | Client | Freelancer | Milestones | Escrowed |\n")
	b.WriteString("|---|----------|--------|------------|------------|----------|\n")
	for _, c := range contracts {
		paid := 0
		var escrowed int64
		for _, m := range c.Milestones {
			if m.Status == StatusPaid {
				paid++
			}
			if m.Status == StatusFunded || m.Status == StatusSubmitted {
				escrowed += m.Amount
			}
		}
		b.WriteString("| " + strconv.Itoa(c.ID) +
			" | [" + c.Title + "](contract/" + strconv.Itoa(c.ID) + ")" +
			" | " + shortAddr(c.Client) +
			" | " + shortAddr(c.Freelancer) +
			" | " + strconv.Itoa(paid) + "/" + strconv.Itoa(len(c.Milestones)) + " paid" +
			" | " + gnot(escrowed) + " GNOT |\n")
	}
	return b.String()
}

func renderContract(c *Contract) string {
	var b strings.Builder
	b.WriteString("# " + c.Title + "\n\n")
	b.WriteString("- **Contract:** #" + strconv.Itoa(c.ID) + "\n")
	b.WriteString("- **Client:** " + c.Client.String() + "\n")
	b.WriteString("- **Freelancer:** " + c.Freelancer.String() + "\n")
	b.WriteString("- **Review window:** " + strconv.Itoa(c.ReviewDays) + " day(s) after each submission\n")
	if c.Tips > 0 {
		b.WriteString("- **Tips to freelancer:** " + gnot(c.Tips) + " GNOT\n")
	}
	b.WriteString("\n| # | Milestone | Amount | Status | Deliverable |\n")
	b.WriteString("|---|-----------|--------|--------|-------------|\n")
	for i, m := range c.Milestones {
		status := m.Status.String()
		if m.Status == StatusPaid && m.AutoPaid {
			status = "paid (auto-release)"
		}
		deliverable := m.Deliverable
		if deliverable == "" {
			deliverable = "-"
		}
		b.WriteString("| " + strconv.Itoa(i) + " | " + m.Label +
			" | " + gnot(m.Amount) + " GNOT | " + status +
			" | " + deliverable + " |\n")
	}
	if len(c.Milestones) == 0 {
		b.WriteString("\nNo milestones funded yet.\n")
	}
	b.WriteString("\n[Back to the board](.)\n")
	return b.String()
}

func renderLeaderboard() string {
	type row struct {
		who    address
		paid   int
		earned int64
	}
	rows := make([]row, 0, len(paidCount))
	for who, paid := range paidCount {
		rows = append(rows, row{who, paid, earnedTotal[who]})
	}
	// Deterministic order: paid desc, earned desc, address asc.
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			a, c := rows[i], rows[j]
			swap := c.paid > a.paid ||
				(c.paid == a.paid && c.earned > a.earned) ||
				(c.paid == a.paid && c.earned == a.earned && c.who.String() < a.who.String())
			if swap {
				rows[i], rows[j] = c, a
			}
		}
	}
	var b strings.Builder
	b.WriteString("# Freelancer leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("No milestones paid yet.\n\n[Back to the board](.)\n")
		return b.String()
	}
	b.WriteString("| Freelancer | Milestones paid | Earned |\n")
	b.WriteString("|------------|-----------------|--------|\n")
	for _, r := range rows {
		b.WriteString("| " + shortAddr(r.who) + " | " + strconv.Itoa(r.paid) +
			" | " + gnot(r.earned) + " GNOT |\n")
	}
	b.WriteString("\n[Back to the board](.)\n")
	return b.String()
}

func renderHelp() string {
	return "# How MilestoneVault works\n\n" +
		"1. **Client** calls `CreateContract(freelancer, title, reviewDays)`.\n" +
		"2. **Client** funds work slice by slice with `AddMilestone(contractID, label, amount)`, " +
		"attaching exactly `amount` ugnot. The coins sit in this realm's escrow.\n" +
		"3. **Freelancer** calls `SubmitMilestone(contractID, idx, deliverable)` with a link or note. " +
		"The review window starts.\n" +
		"4. **Client** calls `ApproveMilestone` to pay, or `RejectMilestone` to send it back for fixes.\n" +
		"5. If the client does neither before the review window lapses, **anyone** can call " +
		"`AutoRelease` and the freelancer is paid anyway.\n" +
		"6. Before any submission, the client can `CancelMilestone` for a full refund.\n" +
		"7. Anyone can `TipFreelancer(contractID, amount)` as a bonus; tips never touch escrow.\n\n" +
		"All amounts are ugnot (1 GNOT = 1,000,000 ugnot). " +
		"Payable calls must be sent directly from your wallet with the exact amount attached.\n\n" +
		"[Back to the board](.)\n"
}
