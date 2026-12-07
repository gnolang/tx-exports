package dice

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealview/v1"
	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// SecsPerBlock is only used to estimate countdowns.
const SecsPerBlock = 4

const pageSize = 10

var selfPath string

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

func height() int64 { return runtime.ChainHeight() }

var faces = []string{"", "⚀", "⚁", "⚂", "⚃", "⚄", "⚅"}

// Render serves "", "<id>" and "<id>/seal?addr=&words=&salt=".
func Render(path string) string {
	route, rawQuery, _ := strings.Cut(path, "?")
	q, _ := url.ParseQuery(rawQuery)
	parts := strings.Split(strings.Trim(route, "/"), "/")
	if route == "" {
		return renderHome(q)
	}
	id, err := strconv.Atoi(parts[0])
	if err != nil {
		return "# 404\n\nUnknown page. [All tables](" + selfPath + ")\n"
	}
	v := tables.Get(key(id))
	if v == nil {
		return "# 404\n\nTable " + strconv.Itoa(id) + " does not exist. [All tables](" + selfPath + ")\n"
	}
	t := v.(*table)
	if len(parts) == 2 && parts[1] == "seal" {
		return renderSeal(t, q)
	}
	return renderTable(t)
}

func link(id int) string { return selfPath + ":" + strconv.Itoa(id) }

func renderHome(q url.Values) string {
	var b strings.Builder
	b.WriteString("# 🎲 Fair Dice\n\n")
	b.WriteString("A dice table where **nobody controls the dice** — not the host, not the validators, not the last player. ")
	b.WriteString("Every player seals a secret; once *all* secrets are opened they are hashed together into one random seed, ")
	b.WriteString("and every roll is derived from that seed. Anyone can recompute every roll.\n\n")
	b.WriteString("Powered by [sealwax](/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1) `Seed()`, `Draw()` and `Shuffle()`.\n\n")
	b.WriteString("## Tables\n\n")
	total := tables.Size()
	if total == 0 {
		b.WriteString("_No tables yet._\n\n")
	} else {
		page, _ := strconv.Atoi(q.Get("page"))
		if page < 1 {
			page = 1
		}
		h := height()
		b.WriteString("| # | Table | Phase | Players | Time left |\n|---|---|---|---|---|\n")
		offset := (page - 1) * pageSize
		tables.ReverseIterateByOffset(offset, pageSize, func(_ string, v any) bool {
			t := v.(*table)
			b.WriteString("| " + strconv.Itoa(t.id) + " | [" + sanitize.TableCell(t.name) + "](" + link(t.id) + ") | " +
				phaseLabel(t.round.PhaseAt(h)) + " | " + strconv.Itoa(t.round.Size()) +
				" | " + sealview.Countdown(t.round.BlocksLeft(), SecsPerBlock) + " |\n")
			return false
		})
		b.WriteString("\n")
		if offset+pageSize < total {
			b.WriteString("[Older tables →](" + selfPath + ":?page=" + strconv.Itoa(page+1) + ")\n\n")
		}
	}
	b.WriteString("## Open a table\n\n")
	b.WriteString("<gno-form exec=\"NewTable\">\n")
	b.WriteString("<gno-input name=\"name\" type=\"text\" placeholder=\"Friday night at the Gnome Tavern\" />\n")
	b.WriteString("<gno-input name=\"players\" type=\"text\" placeholder=\"Optional: invited g1... addresses, comma separated (empty = open table)\" />\n")
	b.WriteString("<gno-input name=\"commitBlocks\" type=\"number\" placeholder=\"Joining phase in blocks\" />\n")
	b.WriteString("<gno-input name=\"revealBlocks\" type=\"number\" placeholder=\"Reveal phase in blocks\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func phaseLabel(p sealwax.Phase) string {
	switch p {
	case sealwax.PhaseCommit:
		return "🔒 joining"
	case sealwax.PhaseReveal:
		return "🔓 revealing"
	}
	return "🏁 rolled"
}

func renderTable(t *table) string {
	h := height()
	phase := t.round.PhaseAt(h)
	var b strings.Builder
	b.WriteString("# 🎲 " + sanitize.InlineText(t.name) + "\n\n")
	kind := "open table"
	if t.players != nil {
		kind = "private table, " + strconv.Itoa(len(t.players)) + " invited"
	}
	b.WriteString("Table #" + strconv.Itoa(t.id) + " · host " + sealview.UserLink(t.host) + " · " + kind + " · [all tables](" + selfPath + ")\n\n")
	b.WriteString(sealview.Status(t.round, h, SecsPerBlock) + "\n")

	switch phase {
	case sealwax.PhaseCommit:
		b.WriteString("## Take a seat\n\n")
		b.WriteString("Seal a secret: any lucky words (max " + strconv.Itoa(MaxWordsLen) + " bytes) plus a random salt. ")
		b.WriteString("The salt is what makes the dice unpredictable — use `openssl rand -hex 16`.\n\n")
		b.WriteString(sealview.SealRecipe(t.round.ID(), "fortune favours the bold"))
		b.WriteString("\nOr use the calculator (demo convenience):\n\n")
		b.WriteString("<gno-form path=\"" + strconv.Itoa(t.id) + "/seal\">\n")
		b.WriteString("<gno-input name=\"addr\" type=\"text\" placeholder=\"Your address g1...\" />\n")
		b.WriteString("<gno-input name=\"words\" type=\"text\" placeholder=\"Lucky words\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Salt: 16+ chars of 0-9 a-z A-Z - _\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString(joinForm(t.id, ""))
	case sealwax.PhaseReveal:
		b.WriteString("## Open your secret\n\nThe dice roll as soon as every player has opened. If anyone stays silent until the deadline, the table is void — a quitter can veto a roll, but never choose one.\n\n")
		b.WriteString("<gno-form exec=\"Reveal\">\n")
		b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + strconv.Itoa(t.id) + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"words\" type=\"text\" placeholder=\"Your lucky words\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Your salt\" />\n")
		b.WriteString("</gno-form>\n\n")
	default:
		b.WriteString(renderOutcome(t))
	}

	b.WriteString("## Players\n\n")
	b.WriteString(sealview.EntriesTable(t.round, h, "Lucky words", nil))
	return b.String()
}

func renderOutcome(t *table) string {
	out, ok := t.outcome()
	var b strings.Builder
	b.WriteString("## The dice have spoken\n\n")
	if !ok {
		b.WriteString("_Nobody joined: no roll._\n\n")
		return b.String()
	}
	if out.Void {
		names := []string{}
		for _, a := range out.Forfeited {
			names = append(names, sealview.UserLink(a))
		}
		b.WriteString("> [!WARNING] Table void\n> Not every player opened their secret, so the dice were not rolled. ")
		b.WriteString("Rolling with the remaining secrets would let a quitter choose the outcome. Did not open: " + strings.Join(names, ", ") + "\n\n")
		return b.String()
	}
	b.WriteString("| Player | Dice | Total |\n|---|---|---|\n")
	for _, r := range out.Rolls {
		mark := ""
		if r.Player == out.Winner {
			mark = " 🏆"
		}
		b.WriteString("| " + sealview.UserLink(r.Player) + mark + " | " + faces[r.Die1] + " " + faces[r.Die2] +
			" (" + strconv.Itoa(r.Die1) + "+" + strconv.Itoa(r.Die2) + ") | **" + strconv.Itoa(r.Total()) + "** |\n")
	}
	b.WriteString("\n> [!SUCCESS] Winner: " + sealview.UserLink(out.Winner) + "\n")
	if out.TieBreak {
		b.WriteString("> Several players had the best total; the tie was broken with `Draw(seed, \"tiebreak\", n)`.\n")
	}
	b.WriteString("\n")
	if len(out.Seating) > 1 {
		b.WriteString("**Next round's seating** (`Shuffle(seed, \"seating\")`): ")
		names := []string{}
		for _, i := range out.Seating {
			names = append(names, sealview.UserLink(out.Rolls[i].Player))
		}
		b.WriteString(strings.Join(names, " → ") + "\n\n")
	}
	b.WriteString("<details><summary>Verify the roll</summary>\n\n")
	b.WriteString("Seed = sha256 of `sealwax/v1/seed|<round>|` followed by `<address>|<len(words)>|<words>|<len(salt)>|<salt>|` for every opened player in seat order.\n\n")
	b.WriteString("- Round: `" + t.round.ID() + "`\n- Seed: `" + out.SeedHex + "`\n")
	b.WriteString("- Die *k* of player *P* = `Draw(seed, \"die<k>/<P>\", 6) + 1`\n\n</details>\n\n")
	return b.String()
}

func joinForm(id int, seal string) string {
	var b strings.Builder
	b.WriteString("<gno-form exec=\"Join\">\n")
	b.WriteString("<gno-input name=\"id\" type=\"number\" value=\"" + strconv.Itoa(id) + "\" readonly=\"true\" />\n")
	if seal != "" {
		b.WriteString("<gno-input name=\"seal\" type=\"text\" value=\"" + seal + "\" readonly=\"true\" />\n")
	} else {
		b.WriteString("<gno-input name=\"seal\" type=\"text\" placeholder=\"64-char hex seal\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	return b.String()
}

func renderSeal(t *table, q url.Values) string {
	var b strings.Builder
	b.WriteString("# Seal calculator · table #" + strconv.Itoa(t.id) + "\n\n[← back to the table](" + link(t.id) + ")\n\n")
	words := q.Get("words")
	if len(words) > MaxWordsLen {
		b.WriteString("Lucky words must be at most " + strconv.Itoa(MaxWordsLen) + " bytes.\n")
		return b.String()
	}
	who := address(strings.TrimSpace(q.Get("addr")))
	salt := strings.TrimSpace(q.Get("salt"))
	b.WriteString(sealview.SealHelper(t.round.ID(), who, words, salt))
	if who.IsValid() && sealwax.ValidSalt(salt) {
		b.WriteString("\n**Now take your seat** (send from `" + string(who) + "`):\n\n")
		b.WriteString(joinForm(t.id, sealwax.Commitment(t.round.ID(), who, words, salt)))
	}
	return b.String()
}
