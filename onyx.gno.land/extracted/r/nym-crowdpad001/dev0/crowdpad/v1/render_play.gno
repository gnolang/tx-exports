package crowdpad

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"

	chip8 "gno.land/p/nym-crowdpad001/dev0/chip8/v0"
)

// sharedRules is the one-paragraph contract of the shared arcade.
func sharedRules() string {
	return "Anyone can press this machine; nobody owns it. Each address waits " + plural(int(cooldown), "block") +
		" between presses, a press runs at most " + strconv.Itoa(defaultCycles) +
		" cycles, and there is no Run. When it is HALTED or TRAPPED, anyone can reset it to the ROM it runs."
}

// finishLine explains a Halted machine: a finish (V0 = 1, score V1) or a plain halt.
func finishLine(bx *Box, m *chip8.Machine) string {
	if m.State != chip8.Halted {
		return ""
	}
	if m.V[0] == 1 {
		s := "It finished: V0 = 1, score (V1) " + strconv.Itoa(int(m.V[1])) + ". "
		r := romOf(bx)
		switch {
		case !bx.Scored:
		case !boardVisible(r):
			s += "The score is recorded; the ROM's board shows once the admin reviews the ROM. "
		case onBoard(r.ID, bx.ID):
			s += "That score is on the ROM's board. "
		default:
			s += "The score is recorded but is not in the board's top " + strconv.Itoa(maxScores) + " (one entry per address, the best one). "
		}
		return s
	}
	return "The program jumped to itself with V0 = " + strconv.Itoa(int(m.V[0])) + ", which does not count as a finish (a finish needs V0 = 1). "
}

// writeExhibit follows the hero: the exhibit's rules, its share line and the
// board of the ROM it runs (the hero above already shows its frame, with the
// afterglow of its last move, and the Fork button).
func writeExhibit(b *strings.Builder, warned *bool) {
	if exhibit == "" {
		return
	}
	v := machines.Get(key(exhibit))
	if v == nil {
		return
	}
	bx := v.(*Box)
	r := romOf(bx)
	if r == nil || r.Hidden || !r.Reviewed {
		return // the admin hid its ROM: the exhibit waits for a new SetExhibit
	}
	m := bx.machine()
	b.WriteString("## The exhibit: " + romName(r) + " mid-game\n\n")
	b.WriteString("Machine [" + bx.ID + "](" + link("m/"+bx.ID) + ") · " + plural(bx.Moves, "move") + " · " + plural(bx.Forks, "fork") + " · " + stateWord(bx, m) + "\n\n")
	b.WriteString("This position is fork-only: only the admin can press it. Fork it, press on your fork, and finish to get on the board, where outside players rank above the team " +
		"(own " + strconv.Itoa(MaxMachinesPerAddress) + " machines already? the exhibit's page can fork it over one of yours). ")
	if shared != "" {
		b.WriteString("The keypad below is the shared arcade. ")
	}
	b.WriteString(depositNote() + "\n\n")
	warnOnce(b, warned)
	b.WriteString("Share this position (triple-click the quote to select it):\n\n" + shareLine(bx, m))
	writeBoard(b, r, 3)
}

// writeSharedBlock is the shared arcade on the home page: screen, status, keypad.
func writeSharedBlock(b *strings.Builder, warned *bool) {
	if shared == "" {
		return
	}
	v := machines.Get(key(shared))
	if v == nil {
		return
	}
	bx := v.(*Box)
	r := romOf(bx)
	if r == nil || r.Hidden {
		b.WriteString("## The shared arcade\n\nThe admin hid its ROM: it waits for a new `SetShared`.\n\n")
		return
	}
	m := bx.machine()
	b.WriteString("## The shared arcade: press it yourself\n\n")
	b.WriteString(screen(bx, m, "shared arcade") + "\n\n")
	b.WriteString(statusLine(bx, m) + "\n\n")
	b.WriteString(sharedRules() + " [Open it](" + link("m/"+bx.ID) + ").\n\n")
	warnOnce(b, warned)
	if stopped(m) {
		b.WriteString("It is **" + stateWord(bx, m) + "**. " + finishLine(bx, m) + "\n\n" +
			`<gno-button href="` + tx("Reset", "id", bx.ID, "romID", "") + `" label="Reset the arcade" variant="outline caution" />` + "\n\n")
		return
	}
	writeKeypad(b, bx, r)
}

// writeBoard prints the top n scores of ROM r (best first). Entries by the
// admin or an address marked with SetTeam are labelled "team" and are not
// outside players.
func writeBoard(b *strings.Builder, r *Rom, n int) {
	b.WriteString("### Score board: " + romName(r) + "\n\n")
	if !boardVisible(r) {
		b.WriteString("Finishes on this ROM are recorded; the board shows once the admin reviews the ROM.\n\n")
		return
	}
	outside, teamRows := boardRows(r.ID)
	if len(outside)+len(teamRows) == 0 {
		b.WriteString("No finisher yet: fork this position and be the first. A run finishes when the ROM jumps to itself with V0 = 1; its score is V1.\n\n")
		return
	}
	b.WriteString("| # | Player | Score | Moves | Machine |\n|--:|---|--:|--:|---|\n")
	shown := 0
	row := func(rank string, s *Score) {
		who := short(s.Addr)
		if IsTeam(s.Addr) {
			who += " (team)"
		}
		mach := "[" + s.Machine + "](" + link("m/"+s.Machine) + ")"
		if !scoreLive(r.ID, s) {
			mach = s.Machine + " (replayed)"
		}
		b.WriteString("| " + rank + " | " + who + " | " + strconv.Itoa(s.Value) + " | " + strconv.Itoa(s.Moves) + " | " + mach + " |\n")
		shown++
	}
	for i, s := range outside {
		if shown >= n {
			break
		}
		row(strconv.Itoa(i+1), s)
	}
	for _, s := range teamRows {
		if shown >= n {
			break
		}
		row("–", s)
	}
	b.WriteString("\nHigher score wins, ties by fewer moves; one entry per address. A machine marked (replayed) was reset or forked over since; its row keeps the finish. Entries by the team's own keys (the admin and the addresses it marks with SetTeam) are labelled (team), listed after every outside player and not ranked.\n\n")
}

// scoreLive reports whether machine s.Machine still shows this finish (not
// reset, re-pointed or forked over since): same ROM and moves, halted with
// V0 = 1 and V1 = the score.
func scoreLive(romID string, s *Score) bool {
	v := findBox(s.Machine)
	if v == nil {
		return false
	}
	bx := v.(*Box)
	if !bx.Scored || bx.RomID != romID || bx.Moves != s.Moves {
		return false
	}
	m := bx.machine()
	return m.State == chip8.Halted && m.V[0] == 1 && int(m.V[1]) == s.Value
}

// svgImg is a frame as a base64 SVG image (afterglow against prev).
func svgImg(fb, prev [chip8.Height]uint64, alt string) string {
	return "![" + sanitize.InlineText(alt) + "](data:image/svg+xml;base64," + b64(chip8.SVG(fb, prev)) + ")"
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

// writeWall is the positions wall (A23): the last maxWall machines touched
// (New, Fork, Press, Run, Reset, SetShared), most recent first, one entry per
// machine, only those whose ROM is reviewed and not hidden (checked when the
// machine enters the list and again here, after a Hide). A machine touched
// while its ROM was unreviewed joins the wall on its first touch after review. Each has a thumbnail, its
// ROM, moves, forks and a Fork button.
func writeWall(b *strings.Builder, warned *bool) {
	var shown []*Box
	for _, id := range recent {
		v := machines.Get(key(id))
		if v == nil {
			continue
		}
		bx := v.(*Box)
		if r := romOf(bx); r == nil || !r.Reviewed || r.Hidden {
			continue
		}
		shown = append(shown, bx)
		if len(shown) == maxWall {
			break
		}
	}
	b.WriteString("## Positions wall: the last moves\n\n")
	if len(shown) == 0 {
		b.WriteString("No machine yet. Start the first one below.\n\n")
		return
	}
	var heads, rule, info, forks string
	for _, bx := range shown {
		m := bx.machine()
		heads += " " + svgImg(m.FB, bx.prevFB(), "machine "+bx.ID) + " |"
		rule += ":-:|"
		info += " [" + bx.ID + "](" + link("m/"+bx.ID) + ") " + romName(romOf(bx)) + " · " + plural(bx.Moves, "move") + " · " + plural(bx.Forks, "fork") + " |"
		forks += ` <gno-button href="` + tx("Fork", "id", bx.ID, "into", "") + `" label="Fork" /> |`
	}
	b.WriteString("|" + heads + "\n|" + rule + "\n|" + info + "\n|" + forks + "\n\n")
	warnOnce(b, warned)
}

// writePreview is the free read-only key preview (A25): a preview keypad of
// plain links, and, when ?preview=k1,k2,... is set (up to maxPreviewKeys
// keys, each 0-15), the frame those presses (DefaultCycles each) would
// produce, computed here on a copy of the machine, beside the committed
// frame. Each preview link adds one key to the sequence, so a visitor can play
// ahead without signing. Nothing is written; no wallet, no funds.
func writePreview(b *strings.Builder, bx *Box, m *chip8.Machine, query string) {
	b.WriteString("### Try keys first, free\n\n")
	if stopped(m) {
		b.WriteString("This machine is stopped, so no key changes it.\n\n")
		return
	}
	keys, bad := previewKeys(queryValue(query, "preview"))
	seq := ""
	for _, k := range keys {
		seq += strconv.Itoa(k) + ","
	}
	if len(keys) >= maxPreviewKeys {
		seq = ""
	}
	b.WriteString("Pick a key: this page shows the frame it would produce, then pick the next one (up to " + strconv.Itoa(maxPreviewKeys) +
		" keys in a row). It is computed by this node's VM when the page renders, not a transaction.")
	if len(keys) >= maxPreviewKeys {
		b.WriteString(" The chain is full: the keys below start a new one.")
	}
	if len(keys) > 0 {
		b.WriteString(" [Start over](" + link("m/"+bx.ID) + ")")
	}
	b.WriteString("\n\n")
	for i, row := range keypadRows {
		b.WriteString("|")
		for _, k := range row {
			b.WriteString(" [" + hexDigit(k) + "](" + link("m/"+bx.ID+"?preview="+seq+strconv.Itoa(k)) + ") |")
		}
		b.WriteString("\n")
		if i == 0 {
			b.WriteString("|:-:|:-:|:-:|:-:|\n")
		}
	}
	b.WriteString("\n")
	if bad {
		b.WriteString("Preview: keys must be 0-15, at most " + strconv.Itoa(maxPreviewKeys) + ", separated by commas.\n\n")
		return
	}
	if len(keys) == 0 {
		return
	}
	p := bx.machine()
	committed := m.FB
	label := ""
	var st chip8.Status
	done := 0
	for _, k := range keys {
		_, st = p.Press(uint8(k), defaultCycles)
		done++
		if label != "" {
			label += " → "
		}
		label += hexDigit(k)
		if stopped(p) {
			break
		}
	}
	b.WriteString("**Preview of " + label + ": computed by this node's VM, not a transaction.**\n\n")
	b.WriteString("| Committed frame | If you press " + label + " |\n|:-:|:-:|\n")
	b.WriteString("| " + svgImg(committed, committed, "committed frame") + " | " + svgImg(p.FB, committed, "preview after "+label) + " |\n\n")
	if done < len(keys) {
		b.WriteString("The machine stops (" + p.State.String() + ") after key " + strconv.Itoa(done) + " of " + strconv.Itoa(len(keys)) + "; the rest would do nothing.\n\n")
	}
	same := p.FrameHash() == m.FrameHash()
	switch {
	case same && st == chip8.WaitingKey:
		b.WriteString("Same frame: the ROM is waiting for a key it would not act on, or the keys change nothing visible.\n\n")
	case same:
		b.WriteString("Same frame: these keys change nothing you can see right now.\n\n")
	default:
		after := "after the press"
		if done > 1 {
			after = "after the presses"
		}
		next := "Each key is its own transaction on the keypad below (or fork first)."
		if bx.ID == exhibit {
			next = "Fork this position and press the same key on your fork: the committed frame will have this hash."
		}
		b.WriteString("Frame `" + p.FrameHash()[:16] + "` " + after + ", `" + m.FrameHash()[:16] + "` now. " + next + "\n\n")
	}
}

// previewKeys parses "5" or "5,5,2": up to maxPreviewKeys keys, each 0-15.
// bad is true for anything else (the page then says so and previews nothing).
func previewKeys(pv string) (keys []int, bad bool) {
	if pv == "" {
		return nil, false
	}
	pv = strings.ReplaceAll(strings.ReplaceAll(pv, "%2C", ","), "%2c", ",") // a client may escape the comma
	parts := strings.Split(pv, ",")
	if len(parts) > maxPreviewKeys {
		return nil, true
	}
	for _, s := range parts {
		k, err := strconv.Atoi(s)
		if err != nil || k < 0 || k > 15 || len(s) > 2 {
			return nil, true
		}
		keys = append(keys, k)
	}
	return keys, false
}
