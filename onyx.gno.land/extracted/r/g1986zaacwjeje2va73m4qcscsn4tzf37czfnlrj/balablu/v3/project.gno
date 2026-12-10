package balablu

// Project pages: every token or protocol gets the same due-diligence
// checklist, each item a claim the crowd prices and a ruling settles. Over
// time this is a crowd-verified safety record for crypto projects.

import "strings"

type checkItem struct{ label, text, rule string }

// {T} is replaced with the project's name.
var checklist = []checkItem{
	{"Independent audit", "{T} has a public security audit by an independent firm.",
		"FACT if a public report from an independent security firm covers {T}'s main contracts or chain code. BALABLU if there is none."},
	{"Public team", "{T}'s core team is publicly identified.",
		"FACT if {T}'s founders or core developers are named publicly under their real identities. BALABLU if the team is anonymous."},
	{"Capped supply", "{T}'s token has a fixed maximum supply.",
		"FACT if {T}'s token has a hard cap that nobody can raise. BALABLU if supply can grow without a limit or by decision."},
	{"No admin mint", "No single person or key can mint new {T} tokens at will.",
		"FACT if new {T} tokens are only created by fixed protocol rules or a multi-party vote. BALABLU if one key or person can mint."},
	{"No recent exploit", "{T} has had no hack or exploit losing over $1M in the past 12 months.",
		"FACT if no exploit of {T} lost more than $1 million in the 12 months before the ruling. BALABLU if one did."},
	{"Open source", "{T}'s code is open source.",
		"FACT if the code of {T}'s main contracts or chain is public under an open licence. BALABLU if it is closed."},
}

// addChecklist opens the six checklist claims for a project and returns the
// Markdown list that marks them on its page.
func addChecklist(who address, slug, title string, now int64) string {
	var b strings.Builder
	for _, item := range checklist {
		c := newClaim(who, KindCheck,
			strings.ReplaceAll(item.text, "{T}", title),
			strings.ReplaceAll(item.rule, "{T}", title),
			slug, 50, 0, "", now)
		b.WriteString("- **" + item.label + ":** " + c.Text + " [#" + itoa(int64(c.ID)) + "]\n")
	}
	return b.String()
}

// writeProject creates a project page and its checklist claims, without
// charging (used by proposeProject).
func writeProject(who address, slug, title, category, about string, now int64) string {
	title, about, category = strings.TrimSpace(title), strings.TrimSpace(about), strings.TrimSpace(category)
	if pages[slug] != nil {
		return "a page with that slug already exists"
	}
	if !validSlug(slug) {
		return "slug must be 2 to 40 characters of a-z, 0-9 and -"
	}
	if len(title) < 2 || len(title) > 40 {
		return "the project name must be 2 to 40 characters"
	}
	if len(about) < 20 || len(about) > 1500 {
		return "the description must be 20 to 1500 characters"
	}
	if len(category) > 40 {
		return "category must be at most 40 characters"
	}
	if strings.Contains(title, "[#") || strings.Contains(about, "[#") {
		return "the text can't contain claim markers"
	}
	body := "# " + title + "\n\n" + about + "\n\n## Due-diligence checklist\n\n" + addChecklist(who, slug, title, now)
	return writePage(who, slug, title, body, "project", category, now)
}

// proposeProject lets any wallet player open a project page. It costs 100
// points, which keeps spam down; the council can edit the description later.
func proposeProject(who address, slug, title, category, about string, now int64) string {
	if isGuest(who) {
		return "opening a project page needs a wallet"
	}
	if !joined[who] {
		return "join first"
	}
	if balances[who] < ProjectCost {
		return "opening a project page costs 100 points"
	}
	if err := writeProject(who, slug, title, category, about, now); err != "" {
		return err
	}
	balances[who] -= ProjectCost
	return ""
}

// ProjectScore summarizes a project's checklist: how many items the crowd
// currently thinks are true (settled FACT counts fully, open claims by odds),
// out of the checklist size, in basis points.
func ProjectScore(slug string) (bp int64, settled int, total int) {
	var sum int64
	for _, c := range claims {
		if c.PageSlug != slug || c.Kind != KindCheck || c.Status == StatusVoid {
			continue
		}
		total++
		switch c.Status {
		case StatusFact:
			sum += 10000
			settled++
		case StatusBalablu:
			settled++
		default:
			sum += c.YesBP()
		}
	}
	if total == 0 {
		return 0, 0, 0
	}
	return sum / int64(total), settled, total
}
