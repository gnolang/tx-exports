package circle

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

// Render serves "" (all circles) and "c/<id>" (one circle, round by round).
func Render(path string) string {
	if strings.HasPrefix(path, "c/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "c/"), 10, 64)
		if err != nil || Get(id) == nil {
			return "# Not found\n"
		}
		return renderCircle(circles[id-1])
	}
	if path != "" {
		return "# Not found\n"
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Circle\n\n")
	b.WriteString("A rotating savings circle. Everyone puts in the same amount each round; ")
	b.WriteString("each round the whole pot goes to the next member in line. ")
	b.WriteString("When a round opens, every member gets a [Crier](" + notice.LinkFromPkgPath(crierPath) + ") notice with a Pay button.\n\n")

	active, paid := 0, int64(0)
	for _, c := range circles {
		if c.Round <= len(c.Members) {
			active++
		}
		paid += c.PaidOut
	}
	b.WriteString("<gno-columns>\n")
	stat(&b, strconv.Itoa(active), "Active circles")
	b.WriteString("|||\n")
	stat(&b, gnot(held), "Held for open rounds")
	b.WriteString("|||\n")
	stat(&b, gnot(paid), "Paid out in pots")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\"" + txlink.Call("Create") + "\" label=\"Start a circle\" />\n\n")

	if len(circles) == 0 {
		b.WriteString("No circles yet.\n")
		return b.String()
	}
	b.WriteString("| Circle | Members | Per round | Progress |\n|---|---|---|---|\n")
	for i := len(circles) - 1; i >= 0; i-- {
		c := circles[i]
		b.WriteString("| [" + notice.EscapeMarkdown(c.Name) + "](" + circleLink(c.ID) + ") | " +
			strconv.Itoa(len(c.Members)) + " | " + gnot(c.Contribution) + " | " + progress(c) + " |\n")
	}
	return b.String()
}

func progress(c *Circle) string {
	n := len(c.Members)
	if c.Round > n {
		return "finished"
	}
	return "round " + strconv.Itoa(c.Round) + " of " + strconv.Itoa(n) + ", " + strconv.Itoa(paidCount(c)) + "/" + strconv.Itoa(n) + " paid"
}

func paidCount(c *Circle) int {
	k := 0
	for _, p := range c.Paid {
		if p {
			k++
		}
	}
	return k
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	n := len(c.Members)
	pot := c.Contribution * int64(n)
	b.WriteString("# " + notice.EscapeMarkdown(c.Name) + "\n\n")

	b.WriteString("<gno-columns>\n")
	if c.Round > n {
		stat(&b, "Done", "All "+strconv.Itoa(n)+" rounds paid")
	} else {
		stat(&b, strconv.Itoa(c.Round)+" / "+strconv.Itoa(n), "Round")
	}
	b.WriteString("|||\n")
	stat(&b, gnot(c.Contribution), "Per member per round")
	b.WriteString("|||\n")
	stat(&b, gnot(pot), "Pot")
	b.WriteString("|||\n")
	stat(&b, gnot(c.PaidOut), "Paid out")
	b.WriteString("</gno-columns>\n\n")

	if c.Round <= n {
		k := paidCount(c)
		b.WriteString("## Round " + strconv.Itoa(c.Round) + ": " + strconv.Itoa(k) + " of " + strconv.Itoa(n) + " paid\n\n")
		b.WriteString("`" + strings.Repeat("#", k) + strings.Repeat(".", n-k) + "` pot goes to " + nameOf(c.Members[c.Round-1]) + "\n\n")
		b.WriteString("<gno-button href=\"" + txlink.NewLink("Contribute").AddArgs("id", idStr(c.ID)).
			SetSend(strconv.FormatInt(c.Contribution, 10)+denom).URL() + "\" label=\"Pay " + gnot(c.Contribution) + "\" />\n\n")
		b.WriteString("| Member | This round |\n|---|---|\n")
		for i, m := range c.Members {
			s := "owes " + gnot(c.Contribution)
			if c.Paid[i] {
				s = "paid"
			}
			b.WriteString("| " + nameOf(m) + " | " + s + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Rounds\n\n| Round | Recipient | Status |\n|---|---|---|\n")
	for i, m := range c.Members {
		r := i + 1
		s := "upcoming"
		switch {
		case r < c.Round:
			s = "paid " + gnot(pot)
		case r == c.Round:
			s = "collecting"
		}
		b.WriteString("| " + strconv.Itoa(r) + " | " + nameOf(m) + " | " + s + " |\n")
	}
	b.WriteString("\nStarted by " + nameOf(c.Creator) + " at block " + strconv.FormatInt(c.Height, 10) + ".\n\n")
	b.WriteString("[All circles](" + notice.LinkFromPkgPath(selfPath()) + ")\n")
	return b.String()
}

func stat(b *strings.Builder, big, label string) {
	b.WriteString("<gno-frame>\n\n### " + big + "\n\n" + label + "\n\n</gno-frame>\n")
}

const crierPath = "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v2"
