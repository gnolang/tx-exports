package tavernwall

import (
	"strconv"
	"strings"

	tavernfmt "gno.land/p/nym-tavernwall001/tavernfmt"
)

// maxNotesShown caps how many notes the home page renders.
const maxNotesShown = 20

// Render draws the wall as markdown for gnoweb.
//
// Paths:
//   ""          -> the wall (latest notes first) + tipper leaderboard
//   "top"       -> just the tipper leaderboard
//   "u/<addr>"  -> a single patron's note
func Render(path string) string {
	if path == "top" {
		return renderTop()
	}
	if strings.HasPrefix(path, "u/") {
		return renderUser(address(strings.TrimPrefix(path, "u/")))
	}
	return renderWall()
}

func renderWall() string {
	var b strings.Builder
	b.WriteString("# 🍺 TavernWall\n\n")
	b.WriteString("An on-chain message wall with a tip jar. Pin a note, tip the ones you like.\n\n")
	b.WriteString("**" + strconv.Itoa(len(notes)) + " notes** · **" +
		strconv.Itoa(totalTips) + " tips** · **" +
		tavernfmt.FormatGNOT(totalTipped) + "** tipped in total\n\n")
	b.WriteString("[Post a note](/r/tavernwall$help&func=PostNote) · [Top tippers](/r/tavernwall:top)\n\n")
	b.WriteString("---\n\n")

	if len(notes) == 0 {
		b.WriteString("_The wall is empty. Be the first to pin a note._\n")
		return b.String()
	}

	shown := 0
	for i := len(notes) - 1; i >= 0 && shown < maxNotesShown; i-- {
		n := notes[i]
		b.WriteString("### " + tavernfmt.ShortAddress(n.Author.String()) + "\n\n")
		b.WriteString("> " + n.Text + "\n\n")
		b.WriteString("🍺 " + tavernfmt.FormatGNOT(n.TipsReceived) +
			" in tips (" + strconv.Itoa(n.TipCount) + ") · posted at block " +
			strconv.Itoa(int(n.Height)) +
			" · [Tip this note](/r/tavernwall$help&func=Tip&author=" + n.Author.String() + ")\n\n")
		shown++
	}

	b.WriteString("---\n\n")
	b.WriteString(renderTop())
	return b.String()
}

func renderTop() string {
	var b strings.Builder
	b.WriteString("## 🏆 Top tippers\n\n")
	tops := TopTippers(10)
	if len(tops) == 0 {
		b.WriteString("_No tips yet. Send the first round._\n")
		return b.String()
	}
	for i, addr := range tops {
		b.WriteString(strconv.Itoa(i+1) + ". " + tavernfmt.ShortAddress(addr.String()) +
			" — " + tavernfmt.FormatGNOT(tipperTotals[addr]) + "\n")
	}
	return b.String()
}

func renderUser(addr address) string {
	n, ok := noteIndex[addr]
	if !ok {
		return "# TavernWall\n\n_" + tavernfmt.ShortAddress(addr.String()) + " has no note on the wall yet._\n"
	}
	var b strings.Builder
	b.WriteString("# Note by " + tavernfmt.ShortAddress(n.Author.String()) + "\n\n")
	b.WriteString("> " + n.Text + "\n\n")
	b.WriteString("🍺 " + tavernfmt.FormatGNOT(n.TipsReceived) +
		" in tips (" + strconv.Itoa(n.TipCount) + ") · posted at block " +
		strconv.Itoa(int(n.Height)) + "\n\n")
	b.WriteString("[Back to the wall](/r/tavernwall)\n")
	return b.String()
}
