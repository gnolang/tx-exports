package iwora

import (
	"strconv"
	"strings"
)

// Render is the realm's public face on gnoweb. Routes:
//
//	""           -> list all circles
//	"circle/N"   -> one circle: members in payout order, who has paid
//	                this round, whose turn it is, and every past payout
//	"notebook/N" -> the Collector's Notebook for circle N: the same
//	                facts as a clean, shareable circle book, ending in a
//	                plain-text block a collector can copy into the
//	                group's WhatsApp chat so members can verify the
//	                state of the circle without a wallet
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "circle" {
		n, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Iwora\n\nBad circle id.\n"
		}
		return renderCircle(n)
	}
	if len(parts) == 2 && parts[0] == "notebook" {
		n, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# Iwora — Collector's Notebook\n\nBad circle id.\n"
		}
		return renderNotebook(n)
	}
	return "# Iwora\n\nUnknown page. [Back to all circles](/r/dev/iwora)\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Iwora — the collector's book for rotating savings circles\n\n")
	b.WriteString("Iwora (from ìwé, Yoruba for *book*) runs an ajo / esusu circle with no ")
	b.WriteString("human collector: the realm holds the pot, the payout order is locked ")
	b.WriteString("when the circle fills, and each round's pot can only go to the member ")
	b.WriteString("whose turn it is. Every circle also gets a **Collector's Notebook** — ")
	b.WriteString("a clean, shareable book a collector can drop into the group's WhatsApp ")
	b.WriteString("chat so every member can verify who paid, who is next, and what has ")
	b.WriteString("been paid out, without needing a wallet.\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one with `CreateCircle`.\n")
		return b.String()
	}
	b.WriteString("## Circles\n\n")
	for _, c := range circles {
		b.WriteString("- [")
		b.WriteString(c.Name)
		b.WriteString("](/r/dev/iwora:circle/")
		b.WriteString(strconv.Itoa(c.ID))
		b.WriteString(") — ")
		b.WriteString(c.Status)
		b.WriteString(", ")
		b.WriteString(strconv.Itoa(len(c.Members)))
		b.WriteString("/")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" members, contribution ")
		b.WriteString(u64(c.Contribution))
		b.WriteString(" ugnot, round ")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" · [Collector's Notebook](/r/dev/iwora:notebook/")
		b.WriteString(strconv.Itoa(c.ID))
		b.WriteString(")\n")
	}
	return b.String()
}

func renderCircle(id int) string {
	if id < 1 || id > len(circles) {
		return "# Iwora\n\nThat circle does not exist.\n"
	}
	c := circles[id-1]
	var b strings.Builder
	b.WriteString("# Circle: ")
	b.WriteString(c.Name)
	b.WriteString("\n\n")
	b.WriteString("- Status: **")
	b.WriteString(c.Status)
	b.WriteString("**\n")
	b.WriteString("- Creator: ")
	b.WriteString(c.Creator.String())
	b.WriteString("\n")
	b.WriteString("- Contribution per member per round: ")
	b.WriteString(u64(c.Contribution))
	b.WriteString(" ugnot\n")
	b.WriteString("- Pot per round: ")
	b.WriteString(u64(c.Contribution * int64(c.Size)))
	b.WriteString(" ugnot\n")
	if c.Status == StatusActive {
		b.WriteString("- Current round: ")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString("\n- This round's payout goes to: **")
		b.WriteString(c.Members[c.Round].String())
		b.WriteString("**\n")
	}
	b.WriteString("- [Open this circle's Collector's Notebook](/r/dev/iwora:notebook/")
	b.WriteString(strconv.Itoa(c.ID))
	b.WriteString(") — the shareable book for the group's WhatsApp chat\n")
	b.WriteString("\n## Members (payout order)\n\n")
	for i, m := range c.Members {
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(". ")
		b.WriteString(m.String())
		if c.Status == StatusActive {
			if c.PaidRound[i] {
				b.WriteString(" — paid this round ✅")
			} else {
				b.WriteString(" — not yet paid this round")
			}
		}
		b.WriteString("\n")
	}
	b.WriteString("\n## Payouts\n\n")
	if len(c.Payouts) == 0 {
		b.WriteString("No payouts yet.\n")
	}
	for _, p := range c.Payouts {
		b.WriteString("- Round ")
		b.WriteString(strconv.Itoa(p.Round + 1))
		b.WriteString(": ")
		b.WriteString(u64(p.Amount))
		b.WriteString(" ugnot → ")
		b.WriteString(p.To.String())
		b.WriteString("\n")
	}
	return b.String()
}

// paidCount is how many members have contributed in the current round.
func paidCount(c *Circle) int {
	n := 0
	for _, paid := range c.PaidRound {
		if paid {
			n++
		}
	}
	return n
}

// totalPaidOut sums every settled payout in the circle's history.
func totalPaidOut(c *Circle) int64 {
	var total int64
	for _, p := range c.Payouts {
		total += p.Amount
	}
	return total
}

// totalContributed is every ugnot ever paid in: settled pots plus the
// contributions already in for the live round.
func totalContributed(c *Circle) int64 {
	total := totalPaidOut(c)
	if c.Status == StatusActive {
		total += int64(paidCount(c)) * c.Contribution
	}
	return total
}

// renderNotebook is the Collector's Notebook: the circle book, kept by
// the realm instead of in a collector's paper notebook or a private
// spreadsheet. It is written to be read by non-crypto members and to
// survive a screenshot.
func renderNotebook(id int) string {
	if id < 1 || id > len(circles) {
		return "# Iwora — Collector's Notebook\n\nThat circle does not exist.\n"
	}
	c := circles[id-1]
	var b strings.Builder
	b.WriteString("# Iwora — Collector's Notebook\n\n")
	b.WriteString("## Circle book: ")
	b.WriteString(c.Name)
	b.WriteString(" (Circle #")
	b.WriteString(strconv.Itoa(c.ID))
	b.WriteString(")\n\n")
	b.WriteString("This book is kept by the Iwora realm on Gno.land. No collector ")
	b.WriteString("holds the pot and nobody can edit this book — it is written by ")
	b.WriteString("the realm itself, from the contributions and payouts on-chain.\n\n")

	// --- Summary -----------------------------------------------------
	b.WriteString("### Summary\n\n")
	b.WriteString("- Status: **")
	b.WriteString(c.Status)
	b.WriteString("**\n")
	b.WriteString("- Contribution: ")
	b.WriteString(u64(c.Contribution))
	b.WriteString(" ugnot per member, per round\n")
	b.WriteString("- Members: ")
	b.WriteString(strconv.Itoa(len(c.Members)))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(c.Size))
	b.WriteString("\n")
	b.WriteString("- Pot per round: ")
	b.WriteString(u64(c.Contribution * int64(c.Size)))
	b.WriteString(" ugnot\n")
	if c.Status == StatusActive {
		b.WriteString("- Current round: ")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" — ")
		b.WriteString(strconv.Itoa(paidCount(c)))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" members have paid this round\n")
	}
	if c.Status == StatusCompleted {
		b.WriteString("- Current round: complete — every member has received the pot\n")
	}

	// --- Season summary ----------------------------------------------
	b.WriteString("\n### Season summary\n\n")
	b.WriteString("- Rounds completed: ")
	b.WriteString(strconv.Itoa(len(c.Payouts)))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(c.Size))
	b.WriteString("\n")
	b.WriteString("- Total contributed: ")
	b.WriteString(u64(totalContributed(c)))
	b.WriteString(" ugnot\n")
	b.WriteString("- Total paid out: ")
	b.WriteString(u64(totalPaidOut(c)))
	b.WriteString(" ugnot\n")

	// --- Members in locked payout order -------------------------------
	b.WriteString("\n### Members — payout order (locked)\n\n")
	for i, m := range c.Members {
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(". ")
		b.WriteString(m.String())
		if c.Status == StatusActive {
			if i == c.Round {
				b.WriteString(" — **receives this round's pot**")
			}
			if c.PaidRound[i] {
				b.WriteString(" — PAID ✅")
			} else {
				b.WriteString(" — awaiting payment")
			}
		}
		if c.Status == StatusCompleted {
			b.WriteString(" — received ✅")
		}
		b.WriteString("\n")
	}

	// --- Who is next ---------------------------------------------------
	b.WriteString("\n### Who is next\n\n")
	if c.Status == StatusActive {
		b.WriteString("Next payout: **")
		b.WriteString(c.Members[c.Round].String())
		b.WriteString("** (member #")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(", round ")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(")\n")
		if c.Round+1 < c.Size {
			b.WriteString("\nAfter that: ")
			b.WriteString(c.Members[c.Round+1].String())
			b.WriteString(" (member #")
			b.WriteString(strconv.Itoa(c.Round + 2))
			b.WriteString(")\n")
		}
	} else if c.Status == StatusCompleted {
		b.WriteString("Nobody — the season is complete. Every member has received the pot.\n")
	} else {
		b.WriteString("The payout order locks when the circle fills. ")
		b.WriteString(strconv.Itoa(c.Size - len(c.Members)))
		b.WriteString(" seat(s) still open.\n")
	}

	// --- Payout history -------------------------------------------------
	b.WriteString("\n### Payout history\n\n")
	if len(c.Payouts) == 0 {
		b.WriteString("No payouts yet.\n")
	}
	for _, p := range c.Payouts {
		b.WriteString("- Round ")
		b.WriteString(strconv.Itoa(p.Round + 1))
		b.WriteString(": ")
		b.WriteString(u64(p.Amount))
		b.WriteString(" ugnot → ")
		b.WriteString(p.To.String())
		b.WriteString("\n")
	}

	// --- WhatsApp copy-paste block --------------------------------------
	b.WriteString("\n### Share this book (copy into WhatsApp)\n\n")
	b.WriteString("```\n")
	b.WriteString(notebookPlainText(c))
	b.WriteString("```\n")
	return b.String()
}

// notebookPlainText is the copy-paste friendly version of the book:
// plain lines, no links, no markdown tables — it reads correctly when
// pasted into a WhatsApp group message.
func notebookPlainText(c *Circle) string {
	var b strings.Builder
	b.WriteString("IWORA CIRCLE BOOK\n")
	b.WriteString("Circle: ")
	b.WriteString(c.Name)
	b.WriteString(" (#")
	b.WriteString(strconv.Itoa(c.ID))
	b.WriteString(")\n")
	b.WriteString("Status: ")
	b.WriteString(c.Status)
	b.WriteString("\n")
	b.WriteString("Contribution: ")
	b.WriteString(u64(c.Contribution))
	b.WriteString(" ugnot per round\n")
	b.WriteString("Members: ")
	b.WriteString(strconv.Itoa(len(c.Members)))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(c.Size))
	b.WriteString("\n")
	if c.Status == StatusActive {
		b.WriteString("Round: ")
		b.WriteString(strconv.Itoa(c.Round + 1))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" (")
		b.WriteString(strconv.Itoa(paidCount(c)))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(c.Size))
		b.WriteString(" paid)\n")
		b.WriteString("Next payout: ")
		b.WriteString(c.Members[c.Round].String())
		b.WriteString("\n")
	}
	if c.Status == StatusCompleted {
		b.WriteString("Round: complete - every member has received the pot\n")
	}
	b.WriteString("Payout order:\n")
	for i, m := range c.Members {
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(". ")
		b.WriteString(m.String())
		if c.Status == StatusActive {
			if c.PaidRound[i] {
				b.WriteString(" - PAID")
			} else {
				b.WriteString(" - awaiting payment")
			}
			if i == c.Round {
				b.WriteString(" - receives this round")
			}
		}
		if c.Status == StatusCompleted {
			b.WriteString(" - received")
		}
		b.WriteString("\n")
	}
	b.WriteString("Rounds completed: ")
	b.WriteString(strconv.Itoa(len(c.Payouts)))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(c.Size))
	b.WriteString("\n")
	b.WriteString("Total contributed: ")
	b.WriteString(u64(totalContributed(c)))
	b.WriteString(" ugnot\n")
	b.WriteString("Total paid out: ")
	b.WriteString(u64(totalPaidOut(c)))
	b.WriteString(" ugnot\n")
	if len(c.Payouts) > 0 {
		b.WriteString("Payouts:\n")
		for _, p := range c.Payouts {
			b.WriteString("- Round ")
			b.WriteString(strconv.Itoa(p.Round + 1))
			b.WriteString(": ")
			b.WriteString(u64(p.Amount))
			b.WriteString(" ugnot to ")
			b.WriteString(p.To.String())
			b.WriteString("\n")
		}
	}
	b.WriteString("This book is kept by the Iwora realm on Gno.land. ")
	b.WriteString("Nobody can edit it - check it any time on gnoweb.\n")
	return b.String()
}
