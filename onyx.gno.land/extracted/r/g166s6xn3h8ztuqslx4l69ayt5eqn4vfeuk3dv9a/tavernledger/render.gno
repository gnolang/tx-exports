package tavernledger

import (
	"strconv"
	"strings"
)

// Render serves the gnoweb Markdown pages for this realm.
//
// Routes (append :/<path> to the realm URL):
//   - ""            home: stats, how it works, top contributors, recent activity
//   - "leaderboard" full ranked table
//   - "profile/<address>" one contributor's page
//   - "categories"  endorsement categories and counts
//   - "guide"       copy-paste gnokey commands
//
// All user text reaching these pages was sanitized at write time by
// cleanText, so concatenation here cannot break out of the Markdown.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "categories":
		return renderCategories()
	case path == "guide":
		return renderGuide()
	case strings.HasPrefix(path, "profile/"):
		return renderProfile(strings.TrimPrefix(path, "profile/"))
	default:
		return "# TavernLedger\n\nPage not found. Try the home page, `leaderboard`, `categories`, `guide`, or `profile/<address>`.\n"
	}
}

func renderHome() string {
	profilesN, endorsementsN, tipsN, tipped, claimed, pending := Stats()
	var b strings.Builder
	b.WriteString("# TavernLedger\n\n")
	b.WriteString("**On-chain reputation and tips for the people who help.**\n\n")
	b.WriteString("Open-source contributors and community helpers register a profile, peers endorse them for concrete work in fixed categories, and tips in GNOT ride along with endorsements into a claimable ledger balance. Reputation comes from breadth of peer recognition — one endorsement per peer, per category, never yourself — and the leaderboard score caps what money can add, so rank cannot simply be bought.\n\n")

	b.WriteString("## The ledger so far\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Contributors | " + strconv.Itoa(profilesN) + " |\n")
	b.WriteString("| Endorsements | " + strconv.Itoa(endorsementsN) + " |\n")
	b.WriteString("| Standalone tips | " + strconv.Itoa(tipsN) + " |\n")
	b.WriteString("| Total tipped | " + formatGNOT(tipped) + " |\n")
	b.WriteString("| Claimed by contributors | " + formatGNOT(claimed) + " |\n")
	b.WriteString("| Waiting to be claimed | " + formatGNOT(pending) + " |\n\n")

	b.WriteString("## Top contributors\n\n")
	ranked := rankedProfiles()
	if len(ranked) == 0 {
		b.WriteString("No contributors yet. Be the first: register a profile (see the `guide` page).\n\n")
	} else {
		b.WriteString(leaderboardTable(ranked, 5))
		b.WriteString("\nFull ranking on the `leaderboard` page.\n\n")
	}

	b.WriteString("## Recent endorsements\n\n")
	if len(endorsements) == 0 {
		b.WriteString("None yet.\n\n")
	} else {
		start := len(endorsements) - 5
		if start < 0 {
			start = 0
		}
		for i := len(endorsements) - 1; i >= start; i-- {
			e := endorsements[i]
			b.WriteString("- **" + nameOf(e.To) + "** endorsed for **" + e.Category + "** by " + nameOf(e.From) + " — \"" + e.Note + "\"")
			if e.TipUgnot > 0 {
				b.WriteString(" (+" + formatGNOT(e.TipUgnot) + " tip)")
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Register** a profile with your name and skills.\n")
	b.WriteString("2. **Endorse** a peer for concrete work — code, review, docs, mentoring, design, community, ops or research — with a short note. Optionally attach a GNOT tip.\n")
	b.WriteString("3. **Claim** your accumulated tips whenever you like.\n\n")
	b.WriteString("Rules that keep it honest: no self-endorsement, one endorsement per peer per category, both parties must be registered, tips capped per call, and every coin accounted for (`tipped = claimed + pending`).\n\n")
	b.WriteString("See the `guide` page for copy-paste commands, or use the Actions tab above.\n")
	return b.String()
}

func leaderboardTable(ranked []*Profile, limit int) string {
	if limit > 0 && limit < len(ranked) {
		ranked = ranked[:limit]
	}
	var b strings.Builder
	b.WriteString("| # | Contributor | Badge | Score | Endorsements | Peers | Tips received |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for i, p := range ranked {
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + p.Name + " | " + BadgeOf(p) +
			" | " + strconv.FormatInt(ScoreOf(p), 10) +
			" | " + strconv.Itoa(p.Endorsements) +
			" | " + strconv.Itoa(p.DistinctPeers) +
			" | " + formatGNOT(p.TipsReceived) + " |\n")
	}
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# TavernLedger leaderboard\n\n")
	b.WriteString("Score = 10 per endorsement + 5 per distinct endorsing peer + tip bonus (1 point per 0.1 GNOT tipped, capped at 50). Breadth of peer recognition wins; money alone cannot buy rank.\n\n")
	ranked := rankedProfiles()
	if len(ranked) == 0 {
		b.WriteString("No contributors yet.\n")
		return b.String()
	}
	b.WriteString(leaderboardTable(ranked, 0))
	b.WriteString("\nOpen a contributor page with `profile/<address>`.\n")
	return b.String()
}

func renderProfile(addrStr string) string {
	addr := address(addrStr)
	p, ok := profiles[addr]
	if !ok {
		return "# TavernLedger\n\nNo profile registered for `" + cleanText(addrStr, 64) + "` yet.\n"
	}
	var b strings.Builder
	b.WriteString("# " + p.Name + "\n\n")
	b.WriteString("**" + BadgeOf(p) + "** · score " + strconv.FormatInt(ScoreOf(p), 10) + "\n\n")
	if p.Bio != "" {
		b.WriteString(p.Bio + "\n\n")
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Address | `" + p.Addr.String() + "` |\n")
	if len(p.Skills) > 0 {
		b.WriteString("| Skills | " + strings.Join(p.Skills, ", ") + " |\n")
	}
	b.WriteString("| Endorsements | " + strconv.Itoa(p.Endorsements) + " from " + strconv.Itoa(p.DistinctPeers) + " peers |\n")
	b.WriteString("| Tips received | " + formatGNOT(p.TipsReceived) + " |\n")
	b.WriteString("| Tips claimed | " + formatGNOT(p.TipsClaimed) + " |\n")
	b.WriteString("| Pending (claimable) | " + formatGNOT(p.PendingTips) + " |\n\n")

	b.WriteString("## Endorsements by category\n\n")
	found := false
	for _, c := range Categories {
		if n := p.ByCategory[c]; n > 0 {
			b.WriteString("- **" + c + "**: " + strconv.Itoa(n) + "\n")
			found = true
		}
	}
	if !found {
		b.WriteString("None yet.\n")
	}
	b.WriteString("\n## What peers said\n\n")
	shown := 0
	for i := len(endorsements) - 1; i >= 0 && shown < 10; i-- {
		e := endorsements[i]
		if e.To != p.Addr {
			continue
		}
		b.WriteString("- **" + e.Category + "** — \"" + e.Note + "\" · " + nameOf(e.From))
		if e.TipUgnot > 0 {
			b.WriteString(" (+" + formatGNOT(e.TipUgnot) + ")")
		}
		b.WriteString("\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("No endorsements yet. Know their work? Endorse them (see the `guide` page).\n")
	}
	return b.String()
}

func renderCategories() string {
	counts := make(map[string]int)
	for _, e := range endorsements {
		counts[e.Category]++
	}
	descriptions := map[string]string{
		"code":      "shipping features and fixes",
		"review":    "code review and QA",
		"docs":      "documentation and guides",
		"mentoring": "teaching and onboarding help",
		"design":    "UX, visual and product design",
		"community": "moderation, events, support",
		"ops":       "infrastructure, releases, reliability",
		"research":  "analysis, specs, experiments",
	}
	var b strings.Builder
	b.WriteString("# Endorsement categories\n\n")
	b.WriteString("| Category | For | Endorsements |\n|---|---|---|\n")
	for _, c := range Categories {
		b.WriteString("| **" + c + "** | " + descriptions[c] + " | " + strconv.Itoa(counts[c]) + " |\n")
	}
	b.WriteString("\nOne endorsement per peer, per category: to grow a profile, help more people in more ways.\n")
	return b.String()
}

func renderGuide() string {
	return `# Using TavernLedger

Every action is a direct wallet call. In gnoweb, use the **Actions** tab
above; from a terminal, use ` + "`gnokey`" + ` (replace the package path,
chain id, remote and key name with yours):

Register your profile:

` + "```" + `
gnokey maketx call -pkgpath "gno.land/r/<your-g1-addr>/tavernledger" \
  -func "RegisterProfile" -args "Your Name" -args "go, docs, review" \
  -args "Short bio line" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 mykey
` + "```" + `

Endorse a peer, with an optional 0.1 GNOT tip attached:

` + "```" + `
gnokey maketx call -pkgpath "gno.land/r/<your-g1-addr>/tavernledger" \
  -func "Endorse" -args "<recipient-g1-addr>" -args "review" \
  -args "Caught the race condition in my PR before it shipped" \
  -send 100000ugnot \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 mykey
` + "```" + `

Claim your accumulated tips:

` + "```" + `
gnokey maketx call -pkgpath "gno.land/r/<your-g1-addr>/tavernledger" \
  -func "ClaimTips" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 mykey
` + "```" + `

Read-only queries cost no gas, e.g. the leaderboard:

` + "```" + `
gnokey query vm/qeval \
  -data "gno.land/r/<your-g1-addr>/tavernledger.Leaderboard(10)" \
  -remote https://rpc.onyx.testnets.gno.land:443
` + "```" + `
`
}

func nameOf(addr address) string {
	if p, ok := profiles[addr]; ok {
		return p.Name
	}
	s := addr.String()
	if len(s) > 12 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}
