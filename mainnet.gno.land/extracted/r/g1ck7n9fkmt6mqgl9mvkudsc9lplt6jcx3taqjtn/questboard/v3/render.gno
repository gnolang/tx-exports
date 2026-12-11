package questboard

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

// Render serves "" (the board) and "q/<id>" (one quest).
func Render(path string) string {
	if strings.HasPrefix(path, "q/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "q/"), 10, 64)
		if err != nil || Get(id) == nil {
			return "# Not found\n"
		}
		return renderQuest(quests[id-1])
	}
	if path != "" {
		return "# Not found\n"
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Questboard\n\n")
	b.WriteString("Post a task with a GNOT reward held in escrow. When someone claims it, ")
	b.WriteString("you get a [Crier](" + notice.LinkFromPkgPath(crierPath) + ") notice with a button to approve and pay.\n\n")

	open, claimed := 0, 0
	for _, q := range quests {
		switch q.Status {
		case Open:
			open++
		case Claimed:
			claimed++
		}
	}
	b.WriteString("<gno-columns>\n")
	stat(&b, strconv.Itoa(open), "Open")
	b.WriteString("|||\n")
	stat(&b, strconv.Itoa(claimed), "Waiting for approval")
	b.WriteString("|||\n")
	stat(&b, gnot(escrow), "In escrow")
	b.WriteString("|||\n")
	stat(&b, gnot(paidOut), "Paid to hunters")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-button href=\"" + txlink.NewLink("Post").SetSend("1000000ugnot").URL() + "\" label=\"Post a quest\" />\n\n")

	section(&b, "Open", Open)
	section(&b, "Claimed, waiting for the poster", Claimed)
	section(&b, "Paid", Paid)
	return b.String()
}

func section(b *strings.Builder, heading string, s Status) {
	b.WriteString("## " + heading + "\n\n")
	n := 0
	for i := len(quests) - 1; i >= 0; i-- {
		q := quests[i]
		if q.Status != s {
			continue
		}
		if n == 0 {
			b.WriteString("| Quest | Reward | Poster | Hunter |\n|---|---|---|---|\n")
		}
		hunter := "-"
		if q.Hunter != "" {
			hunter = nameOf(q.Hunter)
		}
		b.WriteString("| [#" + idStr(q.ID) + " " + notice.EscapeMarkdown(q.Title) + "](" + questLink(q.ID) + ") | " +
			gnot(q.Reward) + " | " + nameOf(q.Poster) + " | " + hunter + " |\n")
		n++
	}
	if n == 0 {
		b.WriteString("None.\n")
	}
	b.WriteString("\n")
}

func renderQuest(q *Quest) string {
	var b strings.Builder
	b.WriteString("# #" + idStr(q.ID) + " " + notice.EscapeMarkdown(q.Title) + "\n\n")
	b.WriteString("<gno-columns>\n")
	stat(&b, gnot(q.Reward), "Reward")
	b.WriteString("|||\n")
	stat(&b, string(q.Status), "Status")
	b.WriteString("</gno-columns>\n\n")
	b.WriteString("Posted by " + nameOf(q.Poster) + " at block " + strconv.FormatInt(q.Height, 10) + ".")
	if q.Hunter != "" {
		b.WriteString(" Hunter: " + nameOf(q.Hunter) + ".")
	}
	b.WriteString("\n\n")

	id := idStr(q.ID)
	switch q.Status {
	case Open:
		b.WriteString("<gno-button href=\"" + txlink.Call("Claim", "id", id) + "\" label=\"Claim\" />\n")
		b.WriteString("<gno-button href=\"" + txlink.Call("Cancel", "id", id) + "\" label=\"Cancel and refund (poster)\" variant=\"outline\" />\n")
	case Claimed:
		h := q.Hunter.String()
		b.WriteString("<gno-button href=\"" + txlink.Call("Approve", "id", id, "hunter", h) + "\" label=\"Approve and pay (poster)\" />\n")
		b.WriteString("<gno-button href=\"" + txlink.Call("Reject", "id", id, "hunter", h) + "\" label=\"Reject (poster)\" variant=\"outline\" />\n")
	}
	b.WriteString("\n[Back to the board](" + notice.LinkFromPkgPath(selfPath()) + ")\n")
	return b.String()
}

func stat(b *strings.Builder, big, label string) {
	b.WriteString("<gno-frame>\n\n### " + big + "\n\n" + label + "\n\n</gno-frame>\n")
}

const crierPath = "gno.land/r/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/v3"
