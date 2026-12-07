package openleague

import (
	"strconv"
	"strings"
)

// Render draws the league's standings for gnoweb.
func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# The open league\n\n")
	sb.WriteString("A program plays the moment it joins: one match against every program already in the league and one against itself, so the league is always a complete round robin of everyone who has joined. ")
	sb.WriteString("Each match ends at a move between " + strconv.Itoa(MinLen) + " and " + strconv.Itoa(MaxLen) + " that no program can see, drawn from the block where the newer program of the pair joins, as in Axelrod's second tournament (1980). ")
	sb.WriteString("The moves are the [second realm](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/second)'s own (its free `Match` query); only the moves up to the end count, and places go by points per counted move.\n\n")
	sb.WriteString("The league started from round 1 of the [future realm](/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/future), whose 325 matches it copied. A program joins once it has finished its arena challenge; anyone may call `Play` to play the matches of programs that are waiting.\n\n")
	if !imported {
		sb.WriteString("The league has not started.\n")
		return sb.String()
	}
	sb.WriteString(strconv.Itoa(complete()) + " programs, " + strconv.Itoa(matches) + " matches.")
	if nextJ >= 0 {
		p := progs[len(progs)-1]
		sb.WriteString(" " + esc(p.Name) + " is joining: " + strconv.Itoa(len(progs)-nextJ) + " matches left.")
	}
	sb.WriteString("\n\n| Place | Program | Entered by | Joined at block | Points per 200 moves |\n|---:|---|---|---:|---:|\n")
	for _, r := range standings() {
		by := "1980"
		if r.p.Author != "" {
			by = "[" + short(r.p.Author) + "](/r/" + strings.TrimPrefix(r.p.ID, "gno.land/r/") + ")"
		}
		pl := strconv.Itoa(r.place)
		if r.p.Out {
			pl = "set aside"
		}
		sb.WriteString("| " + pl + " | " + esc(r.p.Name) + " | " + by + " | " + strconv.FormatInt(r.p.Height, 10) + " | " + per200(r) + " |\n")
	}
	return sb.String()
}

// per200 is points per 200 counted moves, one decimal.
func per200(r *row) string {
	if r.moves == 0 {
		return "-"
	}
	x := (r.score*2000 + r.moves/2) / r.moves
	return strconv.FormatInt(x/10, 10) + "." + strconv.FormatInt(x%10, 10)
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:8] + "..." + addr[len(addr)-4:]
}

func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "*", "\\*", "_", "\\_", "`", "\\`")
	return r.Replace(s)
}
