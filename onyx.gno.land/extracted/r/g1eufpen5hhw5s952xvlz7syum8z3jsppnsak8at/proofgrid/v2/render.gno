package proofgrid

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1eufpen5hhw5s952xvlz7syum8z3jsppnsak8at/nonogram"
)

const (
	homeScan     = 300 // newest boards the home page looks at
	homeFinished = 8   // finished boards shown on the home page
	galleryPage  = 24  // finished boards per gallery page
	topPlayers   = 10
)

// One colour per hand, reused in order when a board has more hands than colours.
var palette = []string{"#2b3a67", "#c2452d", "#2f7d5b", "#b7791f", "#6b3fa0", "#1f7a8c", "#a33b6d", "#5c6b2e"}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func page(path string) string {
	if path == "" {
		return base()
	}
	return base() + ":" + path
}

// tx links to the form of a function with some arguments filled in. Values must be plain
// numbers or words; nothing here needs escaping.
func tx(fn string, kv ...string) string {
	out := base() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		out += "&" + kv[i] + "=" + kv[i+1]
	}
	return out
}

func itoa(n int) string { return strconv.Itoa(n) }

func short(addr address) string {
	s := addr.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func playerLink(addr address) string {
	return "[" + short(addr) + "](" + page("p/"+addr.String()) + ")"
}

func day(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return itoa(n) + " " + word + "s"
}

func (b *Board) name() string {
	return "#" + itoa(b.id) + " " + b.title
}

func (b *Board) size() string {
	return itoa(b.puzzle.W) + "×" + itoa(b.puzzle.H)
}

// Render is the whole interface: gnoweb shows what it returns.
//
//	""            the table: open boards, finished pictures, most active hands
//	b/7           board 7
//	b/7/3/12      row 3, column 12 of board 7, with the two claims you can make
//	p/g1...       one address's record
//	done, done/2  every finished picture, newest first
//	rules         how it works
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "rules" && len(parts) == 1:
		return renderRules()
	case parts[0] == "done" && len(parts) <= 2:
		n := 1
		if len(parts) == 2 {
			n, _ = strconv.Atoi(parts[1])
		}
		return renderGallery(n)
	case parts[0] == "p" && len(parts) == 2:
		return renderPlayer(parts[1])
	case parts[0] == "b" && (len(parts) == 2 || len(parts) == 4):
		id, err := strconv.Atoi(parts[1])
		b, ok := boards.Get(boardKey(id)).(*Board)
		if err != nil || id < 1 || !ok {
			break
		}
		if len(parts) == 2 {
			return renderBoard(b)
		}
		row, err1 := strconv.Atoi(parts[2])
		col, err2 := strconv.Atoi(parts[3])
		if err1 != nil || err2 != nil || row < 1 || row > b.puzzle.H || col < 1 || col > b.puzzle.W {
			break
		}
		return renderCell(b, row-1, col-1)
	}
	return "# Nothing here\n\nThat page does not exist. [Back to the table](" + page("") + ")\n"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Proofgrid\n\n")
	sb.WriteString("One picture, many hands. Each board is a nonogram that starts blank. You claim a cell is filled or empty, and the chain accepts the claim only if the clues prove it. Guesses never land, and nobody can finish a board alone.\n\n")

	open := []*Board{}
	finished := []*Board{}
	boards.ReverseIterateByOffset(0, homeScan, func(_ string, v any) bool {
		b := v.(*Board)
		if b.left > 0 {
			open = append(open, b)
		} else if len(finished) < homeFinished {
			finished = append(finished, b)
		}
		return false
	})

	sb.WriteString("## Open boards\n\n")
	if !set {
		sb.WriteString("The table is not set yet. [Set the table](" + tx("SetTable") + ") to lay out the six starter boards; it works once, and anyone may do it.\n\n")
	} else if len(open) == 0 {
		sb.WriteString("Every board is finished. [Add a picture](" + tx("Propose") + ") to open a new one.\n\n")
	} else {
		sb.WriteString("| Board | Size | Proven | Hands |\n| --- | --- | --- | --- |\n")
		for i := len(open) - 1; i >= 0; i-- { // oldest first, so the small starter boards lead
			b := open[i]
			cells := len(b.cells)
			sb.WriteString("| [" + b.name() + "](" + page("b/"+itoa(b.id)) + ") | " + b.size() + " | " +
				itoa(cells-b.left) + " of " + itoa(cells) + " | " + itoa(len(b.hands)) + " |\n")
		}
		sb.WriteString("\n")
	}

	if len(finished) > 0 {
		sb.WriteString("## Finished\n\n")
		for _, b := range finished {
			sb.WriteString("[" + picture(b, 6) + "](" + page("b/"+itoa(b.id)) + ") ")
		}
		sb.WriteString("\n\n[All finished pictures](" + page("done") + ")\n\n")
	}

	sb.WriteString(renderTop())

	all := nextID - 1
	sb.WriteString("## The table so far\n\n")
	sb.WriteString(plural(total, "cell") + " proven on " + plural(all, "board") + ", " + itoa(all-openCount) + " finished, by " + plural(players.Size(), "hand") + ".\n\n")
	sb.WriteString("[How it works](" + page("rules") + ") · [Add a picture](" + tx("Propose") + ")\n")
	return sb.String()
}

func renderTop() string {
	type row struct {
		addr string
		p    *Player
	}
	top := []row{}
	players.IterateByOffset(0, 2000, func(key string, v any) bool {
		p := v.(*Player)
		if p.cells == 0 {
			return false
		}
		at := len(top)
		for at > 0 && top[at-1].p.cells < p.cells {
			at--
		}
		if at >= topPlayers {
			return false
		}
		top = append(top, row{})
		copy(top[at+1:], top[at:])
		top[at] = row{key, p}
		if len(top) > topPlayers {
			top = top[:topPlayers]
		}
		return false
	})
	if len(top) == 0 {
		return ""
	}
	var sb strings.Builder
	sb.WriteString("## Most cells proven\n\n| Hand | Cells | Boards helped | Last cells placed |\n| --- | --- | --- | --- |\n")
	for _, r := range top {
		sb.WriteString("| " + playerLink(address(r.addr)) + " | " + itoa(r.p.cells) + " | " + itoa(r.p.boards) + " | " + itoa(r.p.closings) + " |\n")
	}
	sb.WriteString("\n")
	return sb.String()
}

var glyph = [3]string{"□", "■", "·"}

// colClue stacks the runs of a column clue, the way they are printed above a nonogram.
func colClue(clue []int) string {
	return strings.ReplaceAll(nonogram.ClueString(clue), " ", "  ")
}

// rowClue keeps the runs of a row clue on one line where the page is wide enough. Commas,
// because gnoweb breaks a table cell at any space. It stays plain text on purpose: an image
// would collapse to nothing in a tight table, while text only wraps.
func rowClue(clue []int) string {
	return "**" + strings.ReplaceAll(nonogram.ClueString(clue), " ", ",") + "**"
}

func renderBoard(b *Board) string {
	p := b.puzzle
	cells := len(b.cells)
	id := itoa(b.id)
	var sb strings.Builder
	sb.WriteString("# " + b.name() + "\n\n")
	sb.WriteString(b.size() + " · proposed by " + playerLink(b.author) + " on " + day(b.opened) + " · ")
	if b.left == 0 {
		sb.WriteString("finished on " + day(b.solved) + " by " + plural(len(b.hands), "hand") + "\n\n")
		sb.WriteString(picture(b, 320/b.puzzle.W) + "\n\n")
		sb.WriteString("Every cell is coloured by the address that proved it. The last cell was placed by " + playerLink(b.closing) + ".\n\n")
	} else {
		sb.WriteString(itoa(cells-b.left) + " of " + itoa(cells) + " cells proven\n\n")
		sb.WriteString("Pick a □ to make a claim about it. ■ is proven filled, · is proven empty. The numbers are the lengths of the filled runs in that row or column, in order: `2,1` beside a row means a run of two, a gap, then one.\n\n")
	}

	// The grid. Column clues run along the top, row clues down the left.
	sb.WriteString("| |")
	for c := 0; c < p.W; c++ {
		sb.WriteString(" " + colClue(p.Cols[c]) + " |")
	}
	sb.WriteString("\n| ---: |")
	for c := 0; c < p.W; c++ {
		sb.WriteString(" :-: |")
	}
	sb.WriteString("\n")
	for r := 0; r < p.H; r++ {
		sb.WriteString("| " + rowClue(p.Rows[r]) + " |")
		for c := 0; c < p.W; c++ {
			v := b.cells[r*p.W+c]
			if v == nonogram.Unknown {
				sb.WriteString(" [□](" + page("b/"+id+"/"+itoa(r+1)+"/"+itoa(c+1)) + ") |")
			} else {
				sb.WriteString(" " + glyph[v] + " |")
			}
		}
		sb.WriteString("\n")
	}
	sb.WriteString("\n")

	if b.left > 0 {
		sb.WriteString("One address may prove at most " + itoa(b.share()) + " cells here, half the board, so it takes at least two hands to finish.\n\n")
		sb.WriteString("To claim several cells of one line at once, use [MarkLine](" + tx("MarkLine", "board", id) + "): `line` is `r3` for row 3 or `c5` for column 5, and `marks` has one character per cell, `#` filled, `.` empty, `?` no claim.\n\n")
	}

	if len(b.hands) > 0 {
		sb.WriteString("## Hands\n\n| | Hand | Cells proven |\n| --- | --- | --- |\n")
		for i, addr := range b.hands {
			sb.WriteString("| " + swatch(i) + " | " + playerLink(addr) + " | " + itoa(b.proven[i]) + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("[Back to the table](" + page("") + ")\n")
	return sb.String()
}

func lineText(line []byte, mark int) string {
	var sb strings.Builder
	for i, v := range line {
		if i > 0 {
			sb.WriteByte(' ')
		}
		if i == mark {
			sb.WriteString("[" + glyph[v] + "]")
		} else {
			sb.WriteString(glyph[v])
		}
	}
	return sb.String()
}

func renderCell(b *Board, r, c int) string {
	p := b.puzzle
	id, row, col := itoa(b.id), itoa(r+1), itoa(c+1)
	back := "[Back to board " + b.name() + "](" + page("b/"+id) + ")\n"
	var sb strings.Builder
	sb.WriteString("# " + b.name() + ": row " + row + ", column " + col + "\n\n")
	sb.WriteString("| Line | Clue | As it stands |\n| --- | --- | --- |\n")
	sb.WriteString("| Row " + row + " | **" + nonogram.ClueString(p.Rows[r]) + "** | `" + lineText(p.Row(b.cells, r), c) + "` |\n")
	sb.WriteString("| Column " + col + " | **" + nonogram.ClueString(p.Cols[c]) + "** | `" + lineText(p.Col(b.cells, c), r) + "` |\n\n")
	sb.WriteString("The cell in brackets is the one you are looking at. □ unknown, ■ filled, · empty.\n\n")

	v := b.cells[r*p.W+c]
	if v != nonogram.Unknown {
		who := b.hands[b.prover[r*p.W+c]-1]
		sb.WriteString("This cell is proven **" + cellName(v) + "**, by " + playerLink(who) + ".\n\n" + back)
		return sb.String()
	}
	sb.WriteString("**[Claim it is filled](" + tx("Mark", "board", id, "row", row, "col", col, "filled", "true") + ")** · ")
	sb.WriteString("**[Claim it is empty](" + tx("Mark", "board", id, "row", row, "col", col, "filled", "false") + ")**\n\n")
	sb.WriteString("The claim lands only if this row or this column, exactly as shown above, leaves the cell no other choice. If neither line settles it yet, or the clues prove the opposite, the transaction fails and nothing changes.\n\n")
	sb.WriteString(back)
	return sb.String()
}

func renderPlayer(addr string) string {
	p, ok := players.Get(addr).(*Player)
	if !ok {
		return "# Unknown hand\n\nThat address has not proven a cell or proposed a board yet. [Back to the table](" + page("") + ")\n"
	}
	var sb strings.Builder
	sb.WriteString("# " + short(address(addr)) + "\n\n`" + addr + "`\n\n")
	sb.WriteString("| | |\n| --- | --- |\n")
	sb.WriteString("| Cells proven | " + itoa(p.cells) + " |\n")
	sb.WriteString("| Boards helped | " + itoa(p.boards) + " |\n")
	sb.WriteString("| Last cells placed | " + itoa(p.closings) + " |\n")
	sb.WriteString("| Boards proposed | " + itoa(p.proposed) + " |\n\n")
	sb.WriteString("[Back to the table](" + page("") + ")\n")
	return sb.String()
}

func renderGallery(n int) string {
	if n < 1 {
		n = 1
	}
	var sb strings.Builder
	sb.WriteString("# Finished pictures\n\n")
	skip := (n - 1) * galleryPage
	shown := 0
	more := false
	boards.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Board)
		if b.left > 0 {
			return false
		}
		if skip > 0 {
			skip--
			return false
		}
		if shown == galleryPage {
			more = true
			return true
		}
		sb.WriteString("[" + picture(b, 6) + "](" + page("b/"+itoa(b.id)) + ") ")
		shown++
		return false
	})
	if shown == 0 {
		sb.WriteString("Nothing here yet.")
	}
	sb.WriteString("\n\n")
	if n > 1 {
		sb.WriteString("[Newer](" + page("done/"+itoa(n-1)) + ") · ")
	}
	if more {
		sb.WriteString("[Older](" + page("done/"+itoa(n+1)) + ") · ")
	}
	sb.WriteString("[Back to the table](" + page("") + ")\n")
	return sb.String()
}

func renderRules() string {
	return `# How Proofgrid works

**The puzzle.** Each board is a nonogram. The numbers beside a row or above a column are the lengths of its filled runs, in order, with at least one empty cell between two runs. ` + "`3 1`" + ` on a row of ten means a run of three, a gap, then a single cell, somewhere in that row.

**A claim.** You pick an unknown cell and claim it is filled or empty. The realm takes the cell's row and its column as they stand on chain, works out every arrangement of runs that still fits each of them, and accepts your claim only if one of the two lines leaves the cell no other choice. Anything else fails and changes nothing. You never have to trust another player's cell: every one of them passed the same check.

**Your half.** One address may prove at most half of a board's cells. The last cell always comes from a second hand.

**New boards.** Anyone can add a picture with ` + "`Propose`" + `, from ` + itoa(MinSide) + `×` + itoa(MinSide) + ` up to ` + itoa(MaxSide) + `×` + itoa(MaxSide) + `. Before accepting it, the realm solves it with the same line logic. A picture that would need a guess, or that has more than one solution, is refused, so every board on the table can be finished by reasoning alone. Only the clues are stored; the board starts blank.

**What this is not.** Nothing here is secret. The clues are public and anyone can solve a board on paper before touching it; the chain only checks that each step is sound. There are no coins, no prizes and no randomness in this realm. It is a table to sit at, and a record of who reasoned which cell.

**For developers.** The solver is a separate pure package, ` + "`nonogram`" + `, that any realm can import: ` + "`Deduce`" + ` for one line, ` + "`Forced`" + ` for one cell, ` + "`Solve`" + ` for a grid. This realm also exposes ` + "`Clues`" + `, ` + "`State`" + ` and ` + "`ProvenBy`" + ` for reading a board from code.

[Back to the table](` + page("") + `)
`
}

// picture draws a board as an inline SVG image. Each filled cell takes the colour of the
// hand that proved it; unknown cells are left as paper.
func picture(b *Board, px int) string {
	p := b.puzzle
	w, h := p.W*px, p.H*px
	var sb strings.Builder
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + itoa(w) + `" height="` + itoa(h) + `" viewBox="0 0 ` + itoa(w) + ` ` + itoa(h) + `">`)
	sb.WriteString(`<rect width="` + itoa(w) + `" height="` + itoa(h) + `" fill="#f4efe6"/>`)
	for r := 0; r < p.H; r++ {
		for c := 0; c < p.W; {
			i := r*p.W + c
			if b.cells[i] != nonogram.Filled {
				c++
				continue
			}
			end := c + 1 // merge a run proven by the same hand into one rectangle
			for end < p.W && b.cells[r*p.W+end] == nonogram.Filled && b.prover[r*p.W+end] == b.prover[i] {
				end++
			}
			sb.WriteString(`<rect x="` + itoa(c*px) + `" y="` + itoa(r*px) + `" width="` + itoa((end-c)*px) + `" height="` + itoa(px) + `" fill="` + palette[int(b.prover[i]-1)%len(palette)] + `"/>`)
			c = end
		}
	}
	sb.WriteString(`</svg>`)
	return "![" + b.name() + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(sb.String())) + ")"
}

func swatch(hand int) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14"><rect width="14" height="14" fill="` + palette[hand%len(palette)] + `"/></svg>`
	return "![colour](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
