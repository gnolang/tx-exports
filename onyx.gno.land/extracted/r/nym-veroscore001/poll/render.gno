package poll

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

var pagePath string // like /r/nym-veroscore001/poll

// oraclePage is the oracle this realm imports, as gnoweb serves it: the page that shows a
// wallet's scores and how to bring its facts on chain.
const oraclePage = "/r/nym-veroscore001/oracle"

func init() {
	pagePath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// Render shows the newest polls (path "") or one poll (path ":<number>"). Poll text
// passed plainText on the way in and is escaped again here.
func Render(path string) string {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(polls) {
		return "# No such poll\n\n[All polls](" + pagePath + ")\n"
	}
	return renderPoll(id)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# People-only polls\n\n")
	b.WriteString("An example built on [Vero](" + oraclePage + "), the oracle of proof for gno.land wallets. A wallet votes once, and only if Vero scores it as a person at the poll's bar, so a script with a thousand fresh wallets gets no say and an agent wallet never votes.\n\n")
	if len(polls) == 0 {
		b.WriteString("No polls yet.\n\n")
	} else {
		b.WriteString("| Poll | Question | Bar | Votes |\n|---|---|---|---|\n")
		for id := len(polls); id >= 1 && id > len(polls)-shownPolls; id-- {
			p := polls[id-1]
			b.WriteString("| [" + strconv.Itoa(id) + "](" + pagePath + ":" + strconv.Itoa(id) + ") | " + mdText(p.question) + " | " + strconv.Itoa(p.bar) + " | " + strconv.Itoa(p.voters.Size()) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Open a poll\n\n")
	b.WriteString("It takes a Vero person score of 50, and a wallet opens at most 3. Options are 2 to 5 answers split by `|`, and the bar is the person score a voter needs.\n\n")
	b.WriteString("<gno-form exec=\"Open\">\n  <gno-input name=\"question\" placeholder=\"Question\" />\n  <gno-input name=\"options\" placeholder=\"Yes | No\" />\n  <gno-input name=\"bar\" type=\"number\" placeholder=\"Bar, 1 to 100\" />\n</gno-form>\n\n")
	b.WriteString("## How it uses Vero\n\n```go\n// facts already on chain\nif !vero.IsHuman(caller, p.bar) {\n\tpanic(\"not a person at this bar\")\n}\n\n")
	b.WriteString("// or the voter carries its own proof, checked here and not stored\nwallet, person, _, ok := vero.Check(leaf, index, aunts)\nif !ok || wallet != caller || person < p.bar {\n\tpanic(\"not a person at this bar\")\n}\n```\n")
	return b.String()
}

func renderPoll(id int) string {
	p := polls[id-1]
	n := strconv.Itoa(id)
	var b strings.Builder
	b.WriteString("# " + mdText(p.question) + "\n\n")
	b.WriteString("Poll " + n + ". A voter needs a Vero person score of " + strconv.Itoa(p.bar) + " or more. " + strconv.Itoa(p.voters.Size()) + " " + plural(p.voters.Size(), "vote") + " so far.\n\n")
	b.WriteString("| Option | Answer | Votes |\n|---|---|---|\n")
	for i, o := range p.options {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + mdText(o) + " | " + strconv.Itoa(p.votes[i]) + " |\n")
	}
	b.WriteString("\n## Vote\n\nWith the number of your answer. [Vero](" + oraclePage + ") shows your wallet's person score. If your facts are not on chain yet, bring them there first, or use `VoteWithProof` with your leaf and proof from Vero's latest snapshot.\n\n")
	b.WriteString("<gno-form exec=\"Vote\">\n  <gno-input name=\"id\" type=\"number\" placeholder=\"Poll number\" value=\"" + n + "\" readonly=\"true\" />\n  <gno-input name=\"option\" type=\"number\" placeholder=\"Answer number\" />\n</gno-form>\n\n")
	b.WriteString("[All polls](" + pagePath + ")\n")
	return b.String()
}

// mdText escapes every character that markdown or HTML could read as markup.
func mdText(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~&\"'", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func plural(n int, word string) string {
	if n == 1 {
		return word
	}
	return word + "s"
}
