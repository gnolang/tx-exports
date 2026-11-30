package intel

import (
	"chain/banker"
	"strconv"
	"strings"

	"gno.land/p/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/svgkit"
	"gno.land/p/moul/realmpath/v0"
)

const realmBasePath = "/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/intel"

// Render serves the Sightline On-Chain Intel Markdown dashboard and address profiles.
func Render(path string) string {
	req := realmpath.Parse(path)
	cleanPath := strings.Trim(req.Path, "/")

	if cleanPath == "" {
		return renderHome()
	}

	if strings.HasPrefix(cleanPath, "g1") {
		return renderProfile(cleanPath)
	}

	return renderNotFound(cleanPath)
}

func renderHome() string {
	var b strings.Builder
	b.Grow(2048)

	b.WriteString("# Sightline On-Chain Intel\n\n")
	b.WriteString("Community-curated address intelligence registry and visual profiler for the Onyx network.\n\n")

	labeledBadge := svgkit.SVGDataURI(svgkit.Badge("Labeled Addresses", strconv.Itoa(entities.Size()), "#38bdf8"))
	endorseBadge := svgkit.SVGDataURI(svgkit.Badge("Endorsements", strconv.FormatInt(totalEndorsements, 10), "#34d399"))
	b.WriteString("![Labeled Addresses](")
	b.WriteString(labeledBadge)
	b.WriteString(") ![Endorsements](")
	b.WriteString(endorseBadge)
	b.WriteString(")\n\n")

	var counts [8]int64
	entities.Iterate("", "", func(key string, value any) bool {
		ent := value.(*Entity)
		for i := 0; i < len(validCategories); i++ {
			if ent.Category == validCategories[i] {
				counts[i]++
				break
			}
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

	b.WriteString("## Labeled Addresses\n\n")
	if entities.Size() == 0 {
		b.WriteString("_No labeled addresses registered yet._\n\n")
		b.WriteString("[Register the first address](")
		b.WriteString(realmBasePath)
		b.WriteString("$help&func=RegisterLabel)\n")
		return b.String()
	}

	b.WriteString("| Address | Name | Category | Endorsements | Flags |\n")
	b.WriteString("| --- | --- | --- | ---: | ---: |\n")

	entities.Iterate("", "", func(key string, value any) bool {
		ent := value.(*Entity)
		addrStr := ent.Address.String()
		b.WriteString("| [`")
		b.WriteString(addrStr)
		b.WriteString("`](")
		b.WriteString(realmBasePath)
		b.WriteByte(':')
		b.WriteString(addrStr)
		b.WriteString(") | ")
		b.WriteString(escapeMarkdownCell(ent.Name))
		b.WriteString(" | ")
		b.WriteString(ent.Category)
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(ent.Endorsements, 10))
		b.WriteString(" | ")
		b.WriteString(strconv.FormatInt(ent.Flags, 10))
		b.WriteString(" |\n")
		return false
	})

	b.WriteString("\n---\n\n")
	b.WriteString("Actions: [RegisterLabel](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=RegisterLabel) | [Endorse](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Endorse) | [Flag](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Flag)\n")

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
	b.Grow(1536)

	b.WriteString("[Back to Sightline Registry](")
	b.WriteString(realmBasePath)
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
		catBadge := svgkit.SVGDataURI(svgkit.Badge("Category", ent.Category, CategoryColor(ent.Category)))
		endorseBadge := svgkit.SVGDataURI(svgkit.Badge("Endorsements", strconv.FormatInt(ent.Endorsements, 10), "#34d399"))
		flagBadge := svgkit.SVGDataURI(svgkit.Badge("Flags", strconv.FormatInt(ent.Flags, 10), "#f87171"))

		b.WriteString("![Category](")
		b.WriteString(catBadge)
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
			b.WriteString("_No note provided._\n\n")
		}

		authorStr := ent.Author.String()
		b.WriteString("| Field | Value |\n")
		b.WriteString("| --- | --- |\n")
		b.WriteString("| Label | ")
		b.WriteString(escapeMarkdownCell(ent.Name))
		b.WriteString(" |\n")
		b.WriteString("| Category | ")
		b.WriteString(ent.Category)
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
		b.WriteString("| Endorsements | ")
		b.WriteString(strconv.FormatInt(ent.Endorsements, 10))
		b.WriteString(" |\n")
		b.WriteString("| Flags | ")
		b.WriteString(strconv.FormatInt(ent.Flags, 10))
		b.WriteString(" |\n")
		b.WriteString("| Last Updated Block | ")
		b.WriteString(strconv.FormatInt(ent.BlockHeight, 10))
		b.WriteString(" |\n\n")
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
		b.WriteString(" ugnot\n\n")
	}

	b.WriteString("## On-Chain Actions\n\n")
	b.WriteString("- [RegisterLabel](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=RegisterLabel) — Register or update this address's label\n")
	b.WriteString("- [Endorse](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Endorse) — Endorse this address label\n")
	b.WriteString("- [Flag](")
	b.WriteString(realmBasePath)
	b.WriteString("$help&func=Flag) — Flag this address for review or risk\n")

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