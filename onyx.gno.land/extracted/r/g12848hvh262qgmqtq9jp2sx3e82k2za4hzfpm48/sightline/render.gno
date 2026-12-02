package sightline

import (
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/svgkit"
	"gno.land/p/moul/realmpath/v0"
)

const (
	realmBasePath      = "/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline"
	gnoscanAccountBase = "https://gnoscan.io/account/"
	gnoscanChainQuery  = "?chainId=onyx-1"
)

// Render serves the Sightline On-Chain Intel dashboard, interactive filters, and address profiles.
func Render(path string) string {
	req := realmpath.Parse(path)
	cleanPath := strings.Trim(req.Path, "/")

	if cleanPath == "" {
		catFilter := strings.TrimSpace(req.Query.Get("cat"))
		if catFilter != "" && !IsValidCategory(catFilter) {
			catFilter = ""
		}
		sortBy := normalizeSort(strings.TrimSpace(req.Query.Get("sort")))
		return renderHome(catFilter, sortBy)
	}

	if strings.HasPrefix(cleanPath, "g1") {
		return renderProfile(cleanPath)
	}

	return renderNotFound(cleanPath)
}

func normalizeSort(s string) string {
	switch s {
	case "top", "flagged", "latest":
		return s
	default:
		return "top"
	}
}

func buildHomeLink(cat, sortBy string) string {
	hasCat := cat != ""
	hasSort := sortBy != "" && sortBy != "top"
	if !hasCat && !hasSort {
		return realmBasePath
	}

	var b strings.Builder
	b.WriteString(realmBasePath)
	b.WriteString(":?")
	if hasCat {
		b.WriteString("cat=")
		b.WriteString(cat)
		if hasSort {
			b.WriteByte('&')
		}
	}
	if hasSort {
		b.WriteString("sort=")
		b.WriteString(sortBy)
	}
	return b.String()
}

func renderHome(catFilter, sortBy string) string {
	var b strings.Builder
	b.Grow(3072)

	b.WriteString("# Sightline On-Chain Intel\n\n")
	b.WriteString("Decentralized address identity, trust scoring, and risk intelligence layer for the Onyx network.\n\n")

	// Summary SVG badges
	labeledBadge := svgkit.SVGDataURI(svgkit.Badge("Labeled", strconv.Itoa(entities.Size()), "#38bdf8"))
	endorseBadge := svgkit.SVGDataURI(svgkit.Badge("Endorsements", strconv.FormatInt(totalEndorsements, 10), "#34d399"))
	flagBadge := svgkit.SVGDataURI(svgkit.Badge("Flags", strconv.FormatInt(totalFlags, 10), "#f87171"))
	noteBadge := svgkit.SVGDataURI(svgkit.Badge("Intel Notes", strconv.FormatInt(totalNotes, 10), "#a78bfa"))

	b.WriteString("![Labeled](")
	b.WriteString(labeledBadge)
	b.WriteString(") ![Endorsements](")
	b.WriteString(endorseBadge)
	b.WriteString(") ![Flags](")
	b.WriteString(flagBadge)
	b.WriteString(") ![Intel Notes](")
	b.WriteString(noteBadge)
	b.WriteString(")\n\n")

	// Collect category counts and filtered entity list
	var counts [8]int64
	var list []*Entity
	entities.Iterate("", "", func(key string, value any) bool {
		ent := value.(*Entity)
		for i := 0; i < len(validCategories); i++ {
			if ent.Category == validCategories[i] {
				counts[i]++
				break
			}
		}
		if catFilter == "" || ent.Category == catFilter {
			list = append(list, ent)
		}
		return false
	})

	var chartItems []svgkit.BarItem
	for i := 0; i < len(validCategories); i++ {
		if counts[i] > 0 {
			cat := validCategories[i]
			chartItems = append(chartItems, svgkit.BarItem{
				Label: cat,
				Value: counts[i],
				Color: CategoryColor(cat),
			})
		}
	}

	b.WriteString("## Category Breakdown\n\n")
	b.WriteString("![Category Breakdown](")
	b.WriteString(svgkit.SVGDataURI(svgkit.BarChart("Category Breakdown", chartItems, 520)))
	b.WriteString(")\n\n")

	// Interactive Category Filter Bar
	b.WriteString("## Labeled Addresses\n\n")
	b.WriteString("**Filter:** ")
	writeNavPill(&b, "All", buildHomeLink("", sortBy), catFilter == "")
	for i := 0; i < len(validCategories); i++ {
		cat := validCategories[i]
		b.WriteString(" | ")
		writeNavPill(&b, cat, buildHomeLink(cat, sortBy), catFilter == cat)
	}
	b.WriteString("\n\n**Sort:** ")
	writeNavPill(&b, "Top Endorsed", buildHomeLink(catFilter, "top"), sortBy == "top")
	b.WriteString(" | ")
	writeNavPill(&b, "Most Flagged", buildHomeLink(catFilter, "flagged"), sortBy == "flagged")
	b.WriteString(" | ")
	writeNavPill(&b, "Latest", buildHomeLink(catFilter, "latest"), sortBy == "latest")
	b.WriteString("\n\n")

	if len(list) == 0 {
		if entities.Size() == 0 {
			b.WriteString("_No labeled addresses registered yet._\n\n")
		} else {
			b.WriteString("_No addresses match the selected category filter._\n\n")
		}
		b.WriteString("[Register an address](")
		b.WriteString(realmBasePath)
		b.WriteString("$help&func=RegisterLabel)\n")
	} else {
		sortEntities(list, sortBy)

		b.WriteString("| Address | Name | Category | Trust | Status | Notes |\n")
		b.WriteString("| --- | --- | --- | ---: | --- | ---: |\n")

		for i := 0; i < len(list); i++ {
			ent := list[i]
			addrStr := ent.Address.String()
			score := computeTrustScore(ent)
			status, _ := computeTrustStatus(ent)

			b.WriteString("| [`")
			b.WriteString(shortAddr(addrStr))
			b.WriteString("`](")
			b.WriteString(realmBasePath)
			b.WriteByte(':')
			b.WriteString(addrStr)
			b.WriteString(") | ")
			b.WriteString(escapeMarkdownCell(ent.Name))
			b.WriteString(" | ")
			b.WriteString(ent.Category)
			b.WriteString(" | ")
			b.WriteString(formatSigned(score))
			b.WriteString(" | ")
			b.WriteString(status)
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(len(ent.Notes)))
			b.WriteString(" |\n")
		}
	}

	// Recent Intel Activity Feed
	if len(recentActivity) > 0 {
		b.WriteString("\n## Recent Intel Activity\n\n")
		b.WriteString("| Event | Target | Actor | Detail | Block |\n")
		b.WriteString("| --- | --- | --- | --- | ---: |\n")

		shown := 0
		for i := len(recentActivity) - 1; i >= 0 && shown < 8; i-- {
			ev := recentActivity[i]
			tStr := ev.Target.String()
			aStr := ev.Actor.String()
			b.WriteString("| `")
			b.WriteString(ev.Kind)
			b.WriteString("` | [`")
			b.WriteString(shortAddr(tStr))
			b.WriteString("`](")
			b.WriteString(realmBasePath)
			b.WriteByte(':')
			b.WriteString(tStr)
			b.WriteString(") | [`")
			b.WriteString(shortAddr(aStr))
			b.WriteString("`](")
			b.WriteString(realmBasePath)
			b.WriteByte(':')
			b.WriteString(aStr)
			b.WriteString(") | ")
			b.WriteString(escapeMarkdownCell(ev.Detail))
			b.WriteString(" | #")
			b.WriteString(strconv.FormatInt(ev.BlockHeight, 10))
			b.WriteString(" |\n")
			shown++
		}
	}

	b.WriteString("\n---\n\n")
	b.WriteString("Actions: [RegisterLabel](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=RegisterLabel) | [Endorse](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Endorse) | [Flag](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Flag) | [AddIntelNote](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=AddIntelNote)\n")

	return b.String()
}

func renderProfile(rawAddr string) string {
	addr := address(rawAddr)
	if !addr.IsValid() {
		return renderNotFound(rawAddr)
	}

	addrStr := addr.String()
	coins := banker.NewReadonlyBanker().GetCoins(addr)
	ugnot := coins.AmountOf("ugnot")
	ugnotStr := strconv.FormatInt(ugnot, 10)

	identiconURI := svgkit.SVGDataURI(svgkit.Identicon(addrStr, 72))
	balanceBadge := svgkit.SVGDataURI(svgkit.Badge("Balance", ugnotStr+" ugnot", "#0284c7"))

	var b strings.Builder
	b.Grow(2048)

	b.WriteString("[Back to Sightline Registry](")
	b.WriteString(realmBasePath)
	b.WriteString(") | [Inspect History on Gnoscan](")
	b.WriteString(gnoscanAccountBase)
	b.WriteString(addrStr)
	b.WriteString(gnoscanChainQuery)
	b.WriteString(")\n\n")

	b.WriteString("# Address Profile\n\n")
	b.WriteString("![Identicon](")
	b.WriteString(identiconURI)
	b.WriteString(")\n\n")
	b.WriteString("`")
	b.WriteString(addrStr)
	b.WriteString("`\n\n")

	if raw := entities.Get(addrStr); raw != nil {
		ent := raw.(*Entity)
		score := computeTrustScore(ent)
		status, statusColor := computeTrustStatus(ent)

		statusBadge := svgkit.SVGDataURI(svgkit.Badge("Status", status, statusColor))
		catBadge := svgkit.SVGDataURI(svgkit.Badge("Category", ent.Category, CategoryColor(ent.Category)))
		trustBadge := svgkit.SVGDataURI(svgkit.Badge("Trust Score", formatSigned(score), statusColor))
		endorseBadge := svgkit.SVGDataURI(svgkit.Badge("Endorsements", strconv.FormatInt(ent.Endorsements, 10), "#34d399"))
		flagBadge := svgkit.SVGDataURI(svgkit.Badge("Flags", strconv.FormatInt(ent.Flags, 10), "#f87171"))

		b.WriteString("![Status](")
		b.WriteString(statusBadge)
		b.WriteString(") ![Category](")
		b.WriteString(catBadge)
		b.WriteString(") ![Trust Score](")
		b.WriteString(trustBadge)
		b.WriteString(") ![Balance](")
		b.WriteString(balanceBadge)
		b.WriteString(") ![Endorsements](")
		b.WriteString(endorseBadge)
		b.WriteString(") ![Flags](")
		b.WriteString(flagBadge)
		b.WriteString(")\n\n")

		b.WriteString("## ")
		b.WriteString(escapeMarkdownCell(ent.Name))
		b.WriteString("\n\n")

		if ent.Note != "" {
			b.WriteString("> ")
			b.WriteString(escapeMarkdownCell(ent.Note))
			b.WriteString("\n\n")
		} else {
			b.WriteString("_No author note provided._\n\n")
		}

		// Trust Trend Sparkline
		history := ent.TrustHistory
		if len(history) < 2 {
			history = []int64{0, score}
		}
		b.WriteString("### Trust Score Trend\n\n")
		b.WriteString("![Trust Trend](")
		b.WriteString(svgkit.SVGDataURI(svgkit.Sparkline(history, 360, 64, statusColor)))
		b.WriteString(")\n\n")

		authorStr := ent.Author.String()
		b.WriteString("| Field | Value |\n")
		b.WriteString("| --- | --- |\n")
		b.WriteString("| Label | ")
		b.WriteString(escapeMarkdownCell(ent.Name))
		b.WriteString(" |\n")
		b.WriteString("| Category | ")
		b.WriteString(ent.Category)
		b.WriteString(" |\n")
		b.WriteString("| Security Status | ")
		b.WriteString(status)
		b.WriteString(" |\n")
		b.WriteString("| Trust Score | ")
		b.WriteString(formatSigned(score))
		b.WriteString(" |\n")
		b.WriteString("| Live Balance | ")
		b.WriteString(ugnotStr)
		b.WriteString(" ugnot |\n")
		b.WriteString("| Author | [`")
		b.WriteString(authorStr)
		b.WriteString("`](")
		b.WriteString(realmBasePath)
		b.WriteByte(':')
		b.WriteString(authorStr)
		b.WriteString(") |\n")
		b.WriteString("| Endorsements / Flags | ")
		b.WriteString(strconv.FormatInt(ent.Endorsements, 10))
		b.WriteString(" / ")
		b.WriteString(strconv.FormatInt(ent.Flags, 10))
		b.WriteString(" |\n")
		b.WriteString("| Last Updated Block | #")
		b.WriteString(strconv.FormatInt(ent.BlockHeight, 10))
		b.WriteString(" |\n")
		b.WriteString("| Explorer | [View on Gnoscan](")
		b.WriteString(gnoscanAccountBase)
		b.WriteString(addrStr)
		b.WriteString(gnoscanChainQuery)
		b.WriteString(") |\n\n")

		// Community Intel Notes
		b.WriteString("## Community Intel Notes\n\n")
		if len(ent.Notes) == 0 {
			b.WriteString("_No community intel notes submitted yet._\n\n")
		} else {
			for i := len(ent.Notes) - 1; i >= 0; i-- {
				n := ent.Notes[i]
				nAuthor := n.Author.String()
				b.WriteString("- **[`")
				b.WriteString(shortAddr(nAuthor))
				b.WriteString("`](")
				b.WriteString(realmBasePath)
				b.WriteByte(':')
				b.WriteString(nAuthor)
				b.WriteString(")** (block #")
				b.WriteString(strconv.FormatInt(n.BlockHeight, 10))
				b.WriteString("): ")
				b.WriteString(escapeMarkdownCell(n.Text))
				b.WriteByte('\n')
			}
			b.WriteByte('\n')
		}
	} else {
		statusBadge := svgkit.SVGDataURI(svgkit.Badge("Status", "Unlabeled Address", "#64748b"))

		b.WriteString("![Status](")
		b.WriteString(statusBadge)
		b.WriteString(") ![Balance](")
		b.WriteString(balanceBadge)
		b.WriteString(")\n\n")

		b.WriteString("## Unlabeled Address\n\n")
		b.WriteString("This address has not been labeled in the Sightline registry yet.\n\n")
		b.WriteString("- **Live Balance:** ")
		b.WriteString(ugnotStr)
		b.WriteString(" ugnot\n")
		b.WriteString("- **Explorer:** [Inspect History on Gnoscan](")
		b.WriteString(gnoscanAccountBase)
		b.WriteString(addrStr)
		b.WriteString(gnoscanChainQuery)
		b.WriteString(")\n\n")
	}

	b.WriteString("## On-Chain Actions\n\n")
	b.WriteString("- [RegisterLabel](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=RegisterLabel) — Register or update this address's label\n")
	b.WriteString("- [Endorse](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Endorse) — Endorse this address label (+1 trust)\n")
	b.WriteString("- [Flag](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Flag) — Flag this address for risk (-2 trust)\n")
	b.WriteString("- [AddIntelNote](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=AddIntelNote) — Append a community intelligence note\n")

	return b.String()
}

func renderNotFound(rawPath string) string {
	var b strings.Builder
	b.Grow(256)
	b.WriteString("# Sightline On-Chain Intel\n\n")
	b.WriteString("Unknown route or invalid address: `")
	b.WriteString(escapeMarkdownCell(rawPath))
	b.WriteString("`\n\n")
	b.WriteString("[Back to Sightline Registry](")
	b.WriteString(realmBasePath)
	b.WriteString(")\n")
	return b.String()
}

func writeNavPill(b *strings.Builder, label, href string, active bool) {
	if active {
		b.WriteString("**")
		b.WriteString(label)
		b.WriteString("**")
		return
	}
	b.WriteByte('[')
	b.WriteString(label)
	b.WriteString("](")
	b.WriteString(href)
	b.WriteByte(')')
}

func sortEntities(list []*Entity, sortBy string) {
	for i := 1; i < len(list); i++ {
		item := list[i]
		j := i - 1
		for j >= 0 && entityBefore(item, list[j], sortBy) {
			list[j+1] = list[j]
			j--
		}
		list[j+1] = item
	}
}

func entityBefore(a, b *Entity, sortBy string) bool {
	switch sortBy {
	case "flagged":
		if a.Flags != b.Flags {
			return a.Flags > b.Flags
		}
		if computeTrustScore(a) != computeTrustScore(b) {
			return computeTrustScore(a) < computeTrustScore(b)
		}
	case "latest":
		if a.BlockHeight != b.BlockHeight {
			return a.BlockHeight > b.BlockHeight
		}
	default: // "top"
		sa := computeTrustScore(a)
		sb := computeTrustScore(b)
		if sa != sb {
			return sa > sb
		}
		if a.Endorsements != b.Endorsements {
			return a.Endorsements > b.Endorsements
		}
	}
	return a.Address.String() < b.Address.String()
}

func shortAddr(addr string) string {
	if len(addr) <= 16 {
		return addr
	}
	return addr[:10] + "..." + addr[len(addr)-6:]
}

func formatSigned(n int64) string {
	if n > 0 {
		return "+" + strconv.FormatInt(n, 10)
	}
	return strconv.FormatInt(n, 10)
}

func escapeMarkdownCell(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '|':
			b.WriteString(`\|`)
		case '\n', '\r':
			b.WriteByte(' ')
		case '`':
			b.WriteByte('\'')
		default:
			b.WriteByte(c)
		}
	}
	return b.String()
}