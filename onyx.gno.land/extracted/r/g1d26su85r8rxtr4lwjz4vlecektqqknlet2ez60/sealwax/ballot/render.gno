package ballot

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

func height() int64 { return runtime.ChainHeight() }

// Render serves:
//
//	""               list of polls
//	"<id>"           one poll
//	"<id>/seal?..."  seal calculator (addr, option, salt)
func Render(path string) string {
	route, rawQuery, _ := strings.Cut(path, "?")
	q, _ := url.ParseQuery(rawQuery)
	parts := strings.Split(strings.Trim(route, "/"), "/")
	if route == "" {
		return renderHome(q)
	}
	id, err := strconv.Atoi(parts[0])
	if err != nil {
		return "# 404\n\nUnknown page. [Back to all polls](" + homeLink() + ")\n"
	}
	v := polls.Get(pollKey(id))
	if v == nil {
		return "# 404\n\nPoll " + strconv.Itoa(id) + " does not exist. [Back to all polls](" + homeLink() + ")\n"
	}
	p := v.(*poll)
	if len(parts) == 2 && parts[1] == "seal" {
		return renderSeal(p, q)
	}
	return renderPoll(p)
}

var selfPath string // e.g. /r/<ns>/sealwax/ballot

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

func homeLink() string { return selfPath }

func pollLink(id int) string { return homeLink() + ":" + strconv.Itoa(id) }

func renderHome(q url.Values) string {
	var b strings.Builder
	b.WriteString("# 🗳️ Sealed Ballot\n\n")
	b.WriteString("Polls where **nobody can see the votes until voting is over** — not the other voters, not the poll creator, not the validators. ")
	b.WriteString("Each vote is a hash-sealed envelope ([sealwax](/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1) commit–reveal). ")
	b.WriteString("When sealing closes, voters open their envelopes and the poll tallies itself.\n\n")
	b.WriteString("<gno-columns>\n### 1 · Seal\nPick an option, add a random salt, publish only the hash.\n<gno-columns-sep />\n")
	b.WriteString("### 2 · Reveal\nAfter the deadline, publish option + salt. The realm checks it against your seal.\n<gno-columns-sep />\n")
	b.WriteString("### 3 · Tally\nWhen every seal is opened (or time is up) results are final.\n</gno-columns>\n\n")

	b.WriteString("## Polls\n\n")
	total := polls.Size()
	if total == 0 {
		b.WriteString("_No polls yet — be the first to open one below._\n\n")
	} else {
		page, _ := strconv.Atoi(q.Get("page"))
		if page < 1 {
			page = 1
		}
		h := height()
		b.WriteString("| # | Question | Phase | Sealed / opened | Time left |\n|---|---|---|---|---|\n")
		offset := (page - 1) * pageSize
		polls.ReverseIterateByOffset(offset, pageSize, func(_ string, v any) bool {
			p := v.(*poll)
			b.WriteString("| " + strconv.Itoa(p.id) + " | [" + sanitize.TableCell(p.question) + "](" + pollLink(p.id) + ") | " +
				phaseLabel(p.round.PhaseAt(h)) + " | " + strconv.Itoa(p.round.Size()) + " / " + strconv.Itoa(p.round.RevealedCount()) +
				" | " + sealview.Countdown(p.round.BlocksLeft(), SecsPerBlock) + " |\n")
			return false
		})
		b.WriteString("\n")
		if offset+pageSize < total {
			b.WriteString("[Older polls →](" + homeLink() + ":?page=" + strconv.Itoa(page+1) + ")\n\n")
		}
	}

	b.WriteString("## Open a poll\n\n")
	b.WriteString("<gno-form exec=\"NewPoll\">\n")
	b.WriteString("<gno-input name=\"question\" type=\"text\" placeholder=\"What should the bard play tonight?\" />\n")
	b.WriteString("<gno-input name=\"options\" type=\"text\" placeholder=\"Options separated by ; (e.g. Ballad;Jig;Sea shanty)\" />\n")
	b.WriteString("<gno-input name=\"voters\" type=\"text\" placeholder=\"Optional voter allowlist: g1... addresses separated by commas (empty = anyone)\" />\n")
	b.WriteString("<gno-input name=\"commitBlocks\" type=\"number\" placeholder=\"Sealing phase length in blocks (e.g. 900 = ~1h)\" />\n")
	b.WriteString("<gno-input name=\"revealBlocks\" type=\"number\" placeholder=\"Reveal phase length in blocks (e.g. 900)\" />\n")
	b.WriteString("</gno-form>\n")
	return b.String()
}

func phaseLabel(p sealwax.Phase) string {
	switch p {
	case sealwax.PhaseCommit:
		return "🔒 sealing"
	case sealwax.PhaseReveal:
		return "🔓 revealing"
	}
	return "🏁 closed"
}

func renderPoll(p *poll) string {
	h := height()
	phase := p.round.PhaseAt(h)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(p.question) + "\n\n")
	who := "open to everyone"
	if p.voters != nil {
		who = strconv.Itoa(len(p.voters)) + " eligible voters"
	}
	b.WriteString("Poll #" + strconv.Itoa(p.id) + " · opened by " + sealview.UserLink(p.creator) +
		" at block " + strconv.FormatInt(p.createdAt, 10) + " · " + who + " · [all polls](" + homeLink() + ")\n\n")
	b.WriteString(sealview.Status(p.round, h, SecsPerBlock) + "\n")

	if phase == sealwax.PhaseClosed {
		b.WriteString(renderResults(p))
	} else {
		b.WriteString("## Options\n\n")
		for i, o := range p.options {
			b.WriteString(strconv.Itoa(i+1) + ". " + sanitize.InlineText(o) + "\n")
		}
		b.WriteString("\n_Results are hidden until the poll closes._\n\n")
	}

	switch phase {
	case sealwax.PhaseCommit:
		b.WriteString("## Cast a sealed vote\n\n")
		b.WriteString("**Step 1 — make your seal.** Your value is the option *number*.\n\n")
		b.WriteString(sealview.SealRecipe(p.round.ID(), "2"))
		b.WriteString("\nOr use the calculator (demo convenience — see the warning on the next page):\n\n")
		b.WriteString("<gno-form path=\"" + strconv.Itoa(p.id) + "/seal\">\n")
		b.WriteString("<gno-input name=\"addr\" type=\"text\" placeholder=\"Your address g1...\" />\n")
		b.WriteString("<gno-input name=\"option\" type=\"number\" placeholder=\"Option number\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Salt: 16+ chars of 0-9 a-z A-Z - _\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("**Step 2 — publish the seal.** You can re-seal (change your vote) until sealing closes.\n\n")
		b.WriteString(voteForm(p.id, ""))
	case sealwax.PhaseReveal:
		b.WriteString("## Open your vote\n\n")
		b.WriteString("Sealing is over. Publish the option number and the salt you used. Unopened votes are not counted. ")
		b.WriteString("Note: an opened vote is public as soon as its transaction is in a block; this page only adds them up when the poll closes.\n\n")
		b.WriteString("<gno-form exec=\"Reveal\">\n")
		b.WriteString("<gno-input name=\"pollID\" type=\"number\" value=\"" + strconv.Itoa(p.id) + "\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"option\" type=\"number\" placeholder=\"Option number you sealed\" />\n")
		b.WriteString("<gno-input name=\"salt\" type=\"text\" placeholder=\"Your salt\" />\n")
		b.WriteString("</gno-form>\n\n")
	}

	b.WriteString("## Ballot box\n\n")
	showVotes := phase == sealwax.PhaseClosed
	b.WriteString(sealview.EntriesTable(p.round, h, "Vote", func(e sealwax.Entry) string {
		if !showVotes {
			return "_tallied at close_"
		}
		return p.optionLabel(e.Value)
	}))
	b.WriteString("\n<details><summary>Verify it yourself</summary>\n\n")
	b.WriteString("Round ID: `" + p.round.ID() + "`. Every opened row can be re-checked off-chain: ")
	b.WriteString("`sha256(\"sealwax/v1|<round>|<address>|<len>|<option>|<salt>\")` must equal the seal published in the voter's Vote transaction.\n\n</details>\n")
	return b.String()
}

func (p *poll) optionLabel(v string) string {
	n, err := strconv.Atoi(v)
	if err != nil || n < 1 || n > len(p.options) {
		return "?"
	}
	return strconv.Itoa(n) + " · " + sanitize.TableCell(p.options[n-1])
}

func renderResults(p *poll) string {
	counts := p.tally()
	total := 0
	best := 0
	for _, c := range counts {
		total += c
		if c > best {
			best = c
		}
	}
	var b strings.Builder
	b.WriteString("## Results\n\n")
	if total == 0 {
		b.WriteString("_No vote was opened — the poll has no result._\n\n")
		return b.String()
	}
	winners := []string{}
	b.WriteString("| Option | Votes | Share |\n|---|---|---|\n")
	for i, o := range p.options {
		c := counts[i]
		mark := ""
		if c == best {
			mark = " 🏆"
			winners = append(winners, sanitize.InlineText(o))
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " · " + sanitize.TableCell(o) + mark + " | " + strconv.Itoa(c) +
			" | " + sealview.Progress(c, total, 20) + " |\n")
	}
	b.WriteString("\n")
	if len(winners) == 1 {
		b.WriteString("> [!SUCCESS] Winner: " + winners[0] + "\n")
	} else {
		b.WriteString("> [!INFO] Tie between: " + strings.Join(winners, ", ") + "\n")
	}
	b.WriteString("> " + strconv.Itoa(total) + " of " + strconv.Itoa(p.round.Size()) + " sealed votes were opened.\n\n")
	return b.String()
}

func voteForm(id int, seal string) string {
	var b strings.Builder
	b.WriteString("<gno-form exec=\"Vote\">\n")
	b.WriteString("<gno-input name=\"pollID\" type=\"number\" value=\"" + strconv.Itoa(id) + "\" readonly=\"true\" />\n")
	if seal != "" {
		b.WriteString("<gno-input name=\"seal\" type=\"text\" value=\"" + seal + "\" readonly=\"true\" />\n")
	} else {
		b.WriteString("<gno-input name=\"seal\" type=\"text\" placeholder=\"64-char hex seal\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	return b.String()
}

func renderSeal(p *poll, q url.Values) string {
	var b strings.Builder
	b.WriteString("# Seal calculator · poll #" + strconv.Itoa(p.id) + "\n\n")
	b.WriteString("[← back to the poll](" + pollLink(p.id) + ")\n\n")
	opt, err := strconv.Atoi(q.Get("option"))
	if err != nil || opt < 1 || opt > len(p.options) {
		b.WriteString("Pick an option number between 1 and " + strconv.Itoa(len(p.options)) + ".\n")
		return b.String()
	}
	who := address(strings.TrimSpace(q.Get("addr")))
	salt := strings.TrimSpace(q.Get("salt"))
	b.WriteString("You are sealing option **" + p.optionLabel(strconv.Itoa(opt)) + "**.\n\n")
	b.WriteString(sealview.SealHelper(p.round.ID(), who, strconv.Itoa(opt), salt))
	if who.IsValid() && sealwax.ValidSalt(salt) {
		b.WriteString("\n**Now publish it** (send the transaction from `" + string(who) + "`):\n\n")
		b.WriteString(voteForm(p.id, sealwax.Commitment(p.round.ID(), who, strconv.Itoa(opt), salt)))
	}
	b.WriteString("\n---\n\n" + sealview.SealRecipe(p.round.ID(), strconv.Itoa(opt)))
	return b.String()
}
