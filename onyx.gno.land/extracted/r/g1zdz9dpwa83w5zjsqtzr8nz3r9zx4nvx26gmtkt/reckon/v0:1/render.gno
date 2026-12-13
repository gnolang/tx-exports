// Rendering. gnoweb turns this into the page a visitor and a judge see first,
// so it has to be useful without JavaScript and safe with hostile cell text.
package reckon

import (
	"strconv"
	"strings"

	"gno.land/p/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/engine/v0"
)

// realmHref links to another page of this realm. gnoweb addresses a render
// sub-path with `:` after the package path, not with a slash, so
// `/r/reckon/v0:sheet/1` calls Render("sheet/1"). The chain domain is trimmed
// so a deploy still renames the realm in one place.
func realmHref(args string) string {
	p := "/" + strings.TrimPrefix(realmPath, "gno.land/")
	if args == "" {
		return p
	}
	return p + ":" + args
}

// Render is the gnoweb entry point. It routes "" to the index, "about" to the
// language reference, and "sheet/<id>" (or "sheet/<id>/json") to a model.
func Render(path string) string {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderIndex()
	}
	if path == "about" {
		return renderAbout()
	}

	parts := strings.Split(path, "/")
	if parts[0] != "sheet" || len(parts) < 2 {
		return notFound("Unknown page.")
	}
	id, ok := parseID(parts[1])
	if !ok {
		return notFound("That sheet id is not a number.")
	}
	if len(parts) >= 3 && parts[2] == "json" {
		return renderSheetJSON(id)
	}
	return renderSheet(id)
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Reckon\n\n")
	b.WriteString("**Models you can audit, not spreadsheets you have to trust.**\n\n")
	b.WriteString("A Reckon sheet is a grid of integers and formulas stored on Gno.land. ")
	b.WriteString("The realm evaluates it, renders it here, and exposes every result to other realms. ")
	b.WriteString("A grant budget, a runway plan, or a vesting schedule becomes a public object with an owner, ")
	b.WriteString("a write count and a last-write height, instead of a private file with a screenshot.\n\n")
	b.WriteString("_No spreadsheet server. No hidden formula. The book is the chain._\n\n")

	b.WriteString("## Models\n\n")
	if len(sheets) == 0 {
		b.WriteString("_No models yet. Create one with the commands below._\n\n")
	} else {
		b.WriteString("| # | Model | Owner | Cells | Writes | Updated |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, s := range sheets {
			if s == nil {
				continue
			}
			b.WriteString("| ")
			b.WriteString(strconv.Itoa(s.ID))
			b.WriteString(" | [")
			b.WriteString(mdText(s.Title))
			b.WriteString("](")
			b.WriteString(realmHref("sheet/" + strconv.Itoa(s.ID)))
			b.WriteString(") | `")
			b.WriteString(shortAddr(s.Owner))
			b.WriteString("` | ")
			b.WriteString(strconv.Itoa(s.Book.Len()))
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(s.Writes))
			b.WriteString(" | ")
			b.WriteString(strconv.FormatInt(s.Updated, 10))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Start a model\n\n")
	b.WriteString("Every write is one `gnokey maketx call`. Replace `<key>`, `<chain-id>` and `<rpc>` ")
	b.WriteString("with your own; `gnokey maketx call -h` is the authority on flags.\n\n")
	b.WriteString("```sh\n")
	b.WriteString(gnoCmd("NewSheet", `"Q4 operating plan"`))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("SetCell", "0", `"A1"`, `"Line"`))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("SetCell", "0", `"B1"`, `"=SUM(B2:B5)"`))
	b.WriteString("\n```\n\n")
	b.WriteString("Three gallery models are generated on chain. `runway`, `grant` and `vesting` ")
	b.WriteString("each create a sheet you own, already filled in:\n\n")
	b.WriteString("```sh\n")
	b.WriteString(gnoCmd("NewExample", `"runway"`))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("Fork", "0"))
	b.WriteString("\n```\n\n")

	b.WriteString("## The language\n\n")
	b.WriteString("| Piece | Accepted |\n|---|---|\n")
	b.WriteString("| Values | 64-bit integers. Text is a label, not an operand |\n")
	b.WriteString("| Cells | `A1` to `L40` |\n")
	b.WriteString("| Ranges | `A1:B6`, at most 400 cells |\n")
	b.WriteString("| Operators | `+ - * / %`, comparisons `= != < <= > >=` |\n")
	b.WriteString("| Functions | `SUM AVG MIN MAX COUNT IF ABS` |\n")
	b.WriteString("| Errors | `#REF! #VALUE! #NAME? #DIV/0! #CYCLE! #RANGE!` |\n\n")
	b.WriteString("Formulas are evaluated on chain, so the stored result and the visible result are the same number. ")
	b.WriteString("A cycle is reported, not looped. Division is integer division, which is stated rather than discovered.\n\n")
	b.WriteString("[Language, limits and security notes](" + realmHref("about") + ")\n")
	return b.String()
}

func renderSheet(id int) string {
	s, err := get(id)
	if err != nil {
		return notFound("No sheet with that id.")
	}

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(mdText(s.Title))
	b.WriteString("\n\n")
	b.WriteString("- **Sheet** `")
	b.WriteString(strconv.Itoa(s.ID))
	b.WriteString("`\n- **Owner** `")
	b.WriteString(s.Owner.String())
	b.WriteString("`\n- **Cells** ")
	b.WriteString(strconv.Itoa(s.Book.Len()))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(engine.MaxCells))
	b.WriteString("\n- **Writes** ")
	b.WriteString(strconv.Itoa(s.Writes))
	b.WriteString("\n- **Last write at height** `")
	b.WriteString(strconv.FormatInt(s.Updated, 10))
	b.WriteString("`\n")

	if len(s.Editors) > 0 {
		b.WriteString("- **Editors** ")
		shown := 0
		for _, e := range s.Editors {
			if shown == 5 {
				b.WriteString(", and ")
				b.WriteString(strconv.Itoa(len(s.Editors) - shown))
				b.WriteString(" more")
				break
			}
			if shown > 0 {
				b.WriteString(", ")
			}
			b.WriteString("`")
			b.WriteString(shortAddr(e))
			b.WriteString("`")
			shown++
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")

	errs := 0
	for _, c := range s.Book.Snapshot() {
		if c.Err != "" {
			errs++
		}
	}
	if errs > 0 {
		b.WriteString("**")
		b.WriteString(strconv.Itoa(errs))
		b.WriteString(" ")
		b.WriteString(plural(errs, "cell has", "cells have"))
		b.WriteString(" an error.** The grid shows the token; the audit table explains where it came from.\n\n")
	}

	rows, cols := s.Book.Bounds()
	// Every row fits: the grid is capped at 40 rows, and a model whose answer
	// sits in its last row still shows that answer without opening the JSON.
	// Columns are clipped because a 12-column table is unreadable on a phone.
	maxRows, maxCols := rows, cols
	clipped := false
	if maxCols > 8 {
		maxCols = 8
		clipped = true
	}

	b.WriteString("## Grid\n\n")
	b.WriteString("| |")
	for c := 0; c < maxCols; c++ {
		b.WriteString(" ")
		b.WriteString(colName(c))
		b.WriteString(" |")
	}
	b.WriteString("\n|---|")
	for c := 0; c < maxCols; c++ {
		b.WriteString("---|")
	}
	b.WriteString("\n")
	for r := 1; r <= maxRows; r++ {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(r))
		b.WriteString(" |")
		for c := 0; c < maxCols; c++ {
			b.WriteString(" ")
			b.WriteString(cellDisplay(s.Book, colName(c)+strconv.Itoa(r)))
			b.WriteString(" |")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n")
	if clipped {
		b.WriteString("_Showing all ")
		b.WriteString(strconv.Itoa(maxRows))
		b.WriteString(" rows and the first ")
		b.WriteString(strconv.Itoa(maxCols))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(cols))
		b.WriteString(" columns. The [JSON view](")
		b.WriteString(realmHref("sheet/" + strconv.Itoa(s.ID) + "/json"))
		b.WriteString(") has all ")
		b.WriteString(strconv.Itoa(rows))
		b.WriteString(" by ")
		b.WriteString(strconv.Itoa(cols))
		b.WriteString(" cells._\n\n")
	}

	b.WriteString("## Formula audit\n\n")
	b.WriteString("Every formula is stored with the cell and re-evaluated on write. ")
	b.WriteString("This table is the whole calculation, not a summary of it.\n\n")
	hasFormulas := false
	for _, c := range s.Book.Snapshot() {
		if len(c.Input) == 0 || c.Input[0] != '=' {
			continue
		}
		if !hasFormulas {
			b.WriteString("| Cell | Formula | Result |\n|---|---|---|\n")
			hasFormulas = true
		}
		b.WriteString("| `")
		b.WriteString(c.Ref)
		b.WriteString("` | `")
		b.WriteString(c.Input)
		b.WriteString("` | ")
		if c.Err != "" {
			b.WriteString("`")
			b.WriteString(c.Err)
			b.WriteString("`")
		} else {
			b.WriteString(strconv.FormatInt(c.Value, 10))
		}
		b.WriteString(" |\n")
	}
	if !hasFormulas {
		b.WriteString("_This sheet has no formulas yet._\n")
	}
	b.WriteString("\n")

	b.WriteString("## Read it from another realm\n\n")
	b.WriteString("The read API takes no realm token, so another realm imports this one and calls it directly. ")
	b.WriteString("A result that is missing, textual, or in error returns `false` rather than a wrong number.\n\n")
	b.WriteString("```go\n")
	b.WriteString("import \"")
	b.WriteString(realmPath)
	b.WriteString("\"\n\n")
	b.WriteString("if v, ok := reckon.Value(")
	b.WriteString(strconv.Itoa(s.ID))
	b.WriteString(", \"B11\"); ok {\n")
	b.WriteString("\t// v is the stored, on-chain result.\n}\n")
	b.WriteString("\n```\n\n")
	b.WriteString("A client can read the full sheet through `vm/qeval`:\n\n")
	b.WriteString("```sh\n")
	b.WriteString("gnokey query vm/qeval \\\n")
	b.WriteString(`  -data '`)
	b.WriteString(realmPath)
	b.WriteString(".SheetJSON(")
	b.WriteString(strconv.Itoa(s.ID))
	b.WriteString(`)' \`)
	b.WriteString("\n  -remote <rpc>\n")
	b.WriteString("```\n\n")

	b.WriteString("## Write to it\n\n")
	if len(s.Editors) == 0 {
		b.WriteString("Only the owner may write. To collaborate, the owner grants an editor:\n\n")
		b.WriteString("```sh\n")
		b.WriteString(gnoCmd("GrantEditor", strconv.Itoa(s.ID), "<address>"))
		b.WriteString("\n```\n\n")
	}
	b.WriteString("Writing one cell recalcs the sheet atomically:\n\n")
	b.WriteString("```sh\n")
	b.WriteString(gnoCmd("SetCell", strconv.Itoa(s.ID), `"B9"`, `"260000"`))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("ClearCell", strconv.Itoa(s.ID), `"B9"`))
	b.WriteString("\n```\n\n")
	b.WriteString("You do not need to own a sheet to experiment. Fork it into a sheet you own:\n\n")
	b.WriteString("```sh\n")
	b.WriteString(gnoCmd("Fork", strconv.Itoa(s.ID)))
	b.WriteString("\n```\n\n")
	b.WriteString("[Back to all models](" + realmHref("") + ")\n")
	return b.String()
}

func renderSheetJSON(id int) string {
	s, err := get(id)
	if err != nil {
		return notFound("No sheet with that id.")
	}
	raw := sheetJSON(s)
	fence := fenceFor(raw)
	var b strings.Builder
	b.WriteString("# Sheet ")
	b.WriteString(strconv.Itoa(id))
	b.WriteString(" as JSON\n\n")
	b.WriteString("_")
	b.WriteString(mdText(s.Title))
	b.WriteString("_\n\n")
	b.WriteString(fence)
	b.WriteString("json\n")
	b.WriteString(raw)
	b.WriteString("\n")
	b.WriteString(fence)
	b.WriteString("\n\n[Back to the sheet](")
	b.WriteString(realmHref("sheet/" + strconv.Itoa(id)))
	b.WriteString(")\n")
	return b.String()
}

func renderAbout() string {
	var b strings.Builder
	b.WriteString("# Reckon: language, limits, security\n\n")
	b.WriteString("Reckon is two pieces: `gno.land/p/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/engine/v0`, a pure formula engine, ")
	b.WriteString("and `gno.land/r/g1zdz9dpwa83w5zjsqtzr8nz3r9zx4nvx26gmtkt/reckon/v0`, the realm that stores sheets and decides who may write. ")
	b.WriteString("The split is deliberate. The maths has no chain access, no clock and no caller, so it can be tested ")
	b.WriteString("and imported on its own.\n\n")

	b.WriteString("## Language\n\n")
	b.WriteString("A cell holds an integer, a text label, or a formula. A leading `=` marks a formula. ")
	b.WriteString("Text is for humans: a formula that reads a text cell gets `#VALUE!`.\n\n")
	b.WriteString("| Form | Meaning |\n|---|---|\n")
	b.WriteString("| `42`, `-7` | integer literal |\n")
	b.WriteString("| `A1`, `L40` | cell reference |\n")
	b.WriteString("| `A1:B6` | range, expanded row-major |\n")
	b.WriteString("| `=A1+B2*3` | arithmetic with precedence |\n")
	b.WriteString("| `=IF(A1>0,1,0)` | conditional; only the taken branch is evaluated |\n")
	b.WriteString("| `=SUM(A1:A6)` | aggregate; labels inside a range are skipped |\n\n")
	b.WriteString("Aggregates: `SUM AVG MIN MAX COUNT`. Scalar: `ABS`. ")
	b.WriteString("Comparisons return `1` or `0`. `AVG` is integer division, so `AVG(1,2)` is `1`.\n\n")

	b.WriteString("## Errors are values\n\n")
	b.WriteString("A bad formula never aborts an edit to another cell. The cell stores a token instead:\n\n")
	b.WriteString("| Token | Cause |\n|---|---|\n")
	b.WriteString("| `#REF!` | a reference outside the A1:L40 grid, including a range endpoint |\n")
	b.WriteString("| `#VALUE!` | arithmetic on text, a range used as a value, or a chain deeper than 256 |\n")
	b.WriteString("| `#NAME?` | an unknown function, or wrong argument count |\n")
	b.WriteString("| `#DIV/0!` | division or modulo by zero |\n")
	b.WriteString("| `#CYCLE!` | a reference loop, including a cell pointing at itself |\n")
	b.WriteString("| `#RANGE!` | a range larger than 400 cells |\n\n")
	b.WriteString("Syntax errors are different: they are rejected before the write, so a typo cannot destroy the previous value.\n\n")

	b.WriteString("## Limits\n\n")
	b.WriteString("| Limit | Value | Why |\n|---|---|---|\n")
	b.WriteString("| Cells per sheet | 200 | one render stays bounded |\n")
	b.WriteString("| Grid | 12 columns, 40 rows | no ZZ99 walks on every query |\n")
	b.WriteString("| Formula or literal | 512 bytes | parse cost is capped |\n")
	b.WriteString("| Text label | 200 bytes | render cost is capped |\n")
	b.WriteString("| Range | 400 cells | expansion is capped |\n")
	b.WriteString("| Sheets per realm | 100 | state growth is capped |\n")
	b.WriteString("| Editors per sheet | 20 | ACL scan is capped |\n")
	b.WriteString("| Formula depth | 256 | recursion is capped |\n\n")

	b.WriteString("## Security\n\n")
	b.WriteString("- Writes use `cur.Previous().Address()`; a realm value is never stored.\n")
	b.WriteString("- Reads return numbers, strings and value copies, never a pointer into state.\n")
	b.WriteString("- A refused write leaves the sheet untouched: parsing happens before commit.\n")
	b.WriteString("- Cell text is escaped before it enters a Markdown table, and JSON is escaped byte by byte.\n")
	b.WriteString("- Integer-only arithmetic means no floating-point platform differences between nodes.\n")
	b.WriteString("- Cycle detection uses an explicit visiting set, so a malicious sheet cannot recurse forever.\n")
	b.WriteString("- The grid view clips at 8 columns and lists every formula; the JSON view is the complete data path.\n\n")

	b.WriteString("## Composition\n\n")
	b.WriteString("Reads are exported functions without a realm token:\n\n")
	b.WriteString("```go\n")
	b.WriteString("v, ok := reckon.Value(sheetID, \"B11\")\n")
	b.WriteString("raw := reckon.SheetJSON(sheetID)\n")
	b.WriteString("```\n\n")
	b.WriteString("To write from another realm, grant that realm's address editor access and call `SetCell` with a realm token. ")
	b.WriteString("The caller the sheet sees is the calling realm, which is exactly the audit trail you want.\n\n")

	b.WriteString("[Back to all models](" + realmHref("") + ")\n")
	return b.String()
}

func notFound(msg string) string {
	return "# Reckon\n\n" + mdText(msg) + "\n\n[Back to all models](" + realmHref("") + ")\n"
}

// ---------------------------------------------------------------------------
// Rendering helpers
// ---------------------------------------------------------------------------

func cellDisplay(bk *engine.Book, ref string) string {
	c, ok := bk.Get(ref)
	if !ok {
		return ""
	}
	if c.IsText {
		return mdText(c.Text)
	}
	if c.Err != "" {
		return "`" + c.Err + "`"
	}
	return strconv.FormatInt(c.Value, 10)
}

func colName(c int) string {
	const letters = "ABCDEFGHIJKL"
	if c < 0 || c >= len(letters) {
		return "?"
	}
	return letters[c : c+1]
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// gnoCmd renders one call as a ready-to-edit shell command. It is shown as
// text and never executed.
func gnoCmd(fn string, args ...string) string {
	s := "gnokey maketx call \\\n"
	s += "  -pkgpath " + realmPath + " \\\n"
	s += "  -func " + fn
	for _, a := range args {
		s += " -args " + a
	}
	s += " \\\n"
	s += "  -gas-fee 1000000ugnot -gas-wanted 10000000 \\\n"
	s += "  -chainid <chain-id> -remote <rpc> \\\n"
	s += "  <key>"
	return s
}

// fenceFor picks a code fence longer than any backtick run in s, so a text
// cell cannot close the fence around the JSON view.
func fenceFor(s string) string {
	max, run := 0, 0
	for i := 0; i < len(s); i++ {
		if s[i] == '`' {
			run++
			if run > max {
				max = run
			}
		} else {
			run = 0
		}
	}
	n := max + 1
	if n < 3 {
		n = 3
	}
	out := ""
	for i := 0; i < n; i++ {
		out += "`"
	}
	return out
}

// mdText makes one user string safe inside a GFM table cell. HTML is escaped
// first, then Markdown's structural characters. Newlines become spaces so a
// label cannot open a new row.
func mdText(s string) string {
	s = strings.Replace(s, "&", "&amp;", -1)
	s = strings.Replace(s, "<", "&lt;", -1)
	s = strings.Replace(s, ">", "&gt;", -1)
	s = strings.Replace(s, "\\", "\\\\", -1)
	s = strings.Replace(s, "|", "\\|", -1)
	s = strings.Replace(s, "[", "\\[", -1)
	s = strings.Replace(s, "]", "\\]", -1)
	s = strings.Replace(s, "`", "\\`", -1)
	s = strings.Replace(s, "\n", " ", -1)
	s = strings.Replace(s, "\r", " ", -1)
	return s
}
