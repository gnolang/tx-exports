package crosslens

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// self is this realm's path on gnoweb, such as /r/someone/crosslens.
var self string

func init(cur realm) {
	self = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render serves the register ("", "page/2") and the reports of one package
// (its full path, as in ":gno.land/r/demo/counter").
func Render(path string) string {
	if path == "" {
		return renderHome(1)
	}
	if strings.HasPrefix(path, "page/") {
		n, err := strconv.Atoi(path[len("page/"):])
		if err != nil || n < 1 || n > maxCount {
			return "# Page not found\n"
		}
		return renderHome(n)
	}
	return renderTarget(path)
}

func renderHome(page int) string {
	out := "# CrossLens\n\nPre-mainnet checkups for Gno packages: who can change state, who can move coins, and what happens when a stranger tries.\n\n"
	if byID.Size() == 0 {
		return out + "No reports yet.\n"
	}
	out += "| Package | Open entry points | Tests | Signed by |\n|---|---|---|---|\n"
	byID.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		r := v.(*report)
		out += ufmt.Sprintf("| [%s](%s:%s) | %s | %s | %s |\n", r.target, self, r.target, r.openText(), r.testText(), r.signer())
		return false
	})
	out += "\n" + strconv.Itoa(byID.Size()) + " reports."
	if page > 1 {
		out += ufmt.Sprintf(" [Newer](%s:page/%d)", self, page-1)
	}
	if page*pageSize < byID.Size() {
		out += ufmt.Sprintf(" [Older](%s:page/%d)", self, page+1)
	}
	return out + "\n"
}

func renderTarget(target string) string {
	out := ""
	// "!" sorts right after the space that separates target and submitter.
	byKey.Iterate(target+" ", target+"!", func(_ string, v any) bool {
		out += v.(*report).render()
		return false
	})
	if out == "" {
		return "# No report\n\nNobody has submitted a checkup for this path.\n"
	}
	return "# " + target + "\n\n[Source](" + strings.TrimPrefix(target, "gno.land") + "$source)\n\n" + out +
		"A report is a claim signed by its submitter. To recompute it from the on-chain source:\n\n```\ncrosslens verify -realm gno.land" + self + " -submitter ADDRESS " + target + "\n```\n"
}

func (r *report) render() string {
	return "## Signed by " + r.signer() + "\n\n" + ufmt.Sprintf(
		"| Check | Result |\n|---|---|\n| Exported functions | %d, %d crossing |\n| Can change state | %d |\n| Can move coins or tokens | %d |\n| Open entry points | %s |\n| Generated tests | %s |\n\nSubmitter `%s`, block %d\n\nSource hash `%s`\n\n",
		r.functions, r.crossing, r.writers, r.movers, r.openText(), r.testText(), r.submitter.String(), r.height, r.hash)
}

func (r *report) openText() string {
	if r.open == 0 {
		return "none"
	}
	return "⚠️ " + strconv.Itoa(r.open)
}

func (r *report) testText() string {
	if r.total == 0 {
		return "not run"
	}
	icon := "✅ "
	if r.passed < r.total {
		icon = "❌ "
	}
	return icon + strconv.Itoa(r.passed) + "/" + strconv.Itoa(r.total)
}

func (r *report) signer() string {
	if r.byAuthor() {
		return "package author"
	}
	s := r.submitter.String()
	if len(s) > 12 {
		s = s[:8] + "…" + s[len(s)-4:]
	}
	return "third party " + s
}
