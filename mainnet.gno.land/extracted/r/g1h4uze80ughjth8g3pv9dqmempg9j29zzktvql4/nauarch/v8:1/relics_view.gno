package nauarch

import (
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
)

func relicJSON(tid string) string {
	kind, name := "skin", skinName(tid)
	switch {
	case strings.HasPrefix(tid, "flagship/"):
		kind, name = "flagship", ""
	case strings.HasPrefix(tid, "medal/"):
		kind, name = "medal", strings.Split(tid, "/")[1]
	}
	return `{"id":` + q(tid) + `,"kind":` + q(kind) + `,"name":` + q(name) + `}`
}

func RelicsJSON(addr address) string {
	var sb strings.Builder
	sb.WriteString(`{"account":` + q(addr.String()) + `,"relics":[`)
	for i, tid := range held(addr) {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(relicJSON(tid))
	}
	sb.WriteString(`],"earned":[`)
	first := true
	for _, m := range Medals {
		e, ok := earned.Get(earnedKey(addr, m.Kind)).(*Earned)
		if !ok {
			continue
		}
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(`{"kind":` + q(e.Kind) + `,"battle":` + strconv.Itoa(e.Battle) + `,"minted":` + strconv.FormatBool(e.Minted) + `}`)
	}
	skin, streak := "", 0
	if c, ok := captainOf(addr); ok {
		skin, streak = equipped(c), c.Streak
	}
	sb.WriteString(`],"equipped":` + qn(skin) + `,"streak":` + strconv.Itoa(streak) + `}`)
	return sb.String()
}

func CatalogJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"collection":` + q(Relics.ID()) + `,"supply":` + strconv.FormatInt(Relics.TotalSupply(), 10) + `,"skins":[`)
	for i, s := range Skins {
		if i > 0 {
			sb.WriteString(",")
		}
		minted, _ := skinMinted.Get(s.Name).(int)
		sb.WriteString(`{"name":` + q(s.Name) + `,"title":` + q(s.Title) + `,"rank":` + q(Ranks[s.Rank].Title) + `,"price":` + q(strconv.FormatInt(s.Price, 10)) + `,"minted":` + strconv.Itoa(minted) + `}`)
	}
	sb.WriteString(`],"medals":[`)
	for i, m := range Medals {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"kind":` + q(m.Kind) + `,"title":` + q(m.Title) + `,"note":` + q(m.Note) + `}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	digits := strconv.FormatInt(frac, 10)
	padded := strings.Repeat("0", 6-len(digits)) + digits
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(padded, "0") + " GNOT"
}

func priceText(s Skin) string {
	switch {
	case s.Price < 0:
		return "top three of a weekly season"
	case s.Price > 0:
		return gnot(s.Price)
	case s.Rank > 0:
		return "free at " + Ranks[s.Rank].Title
	default:
		return "free"
	}
}

func renderCatalog() string {
	var sb strings.Builder
	sb.WriteString("# Relics\n\nFlagships, skins and medals are GRC721 tokens of the collection `" + Relics.ID() + "`. Cosmetic only: no relic changes a shot.\n\n")
	sb.WriteString("## Skins\n\n| | Skin | How | Minted |\n|---|---|---|---|\n")
	for _, s := range Skins {
		minted, _ := skinMinted.Get(s.Name).(int)
		sb.WriteString(ufmt.Sprintf("| %s | %s | %s | %d |\n", image(shipSVG(s, 1, 56), s.Title), s.Title, priceText(s), minted))
	}
	sb.WriteString("\n## Medals\n\n| | Medal | Earned for |\n|---|---|---|\n")
	for _, m := range Medals {
		sb.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", image(medalSVG(m, 40), m.Title), m.Title, m.Note))
	}
	sb.WriteString("\n" + backLink())
	return sb.String()
}

func renderRelic(tid string) string {
	owner, err := Relics.OwnerOf(grc721.TokenID(tid))
	if err != nil {
		return notFound()
	}
	var sb strings.Builder
	switch {
	case strings.HasPrefix(tid, "flagship/"):
		c, _ := captainOf(owner)
		r, skin := 0, Skins[0]
		if c != nil {
			r = rankOf(c.XP)
			if s, ok := skinOf(equipped(c)); ok {
				skin = s
			}
		}
		sb.WriteString(ufmt.Sprintf("# Flagship of %s\n\n%s\n\nA %s under %s colours. It gains a mast with every rank its captain earns. Bound to its captain.\n\n", name(owner), image(shipSVG(skin, r+1, 220), "Flagship"), Ranks[r].Ship, skin.Title))
	case strings.HasPrefix(tid, "medal/"):
		m, ok := medalOf(strings.Split(tid, "/")[1])
		if !ok {
			return notFound()
		}
		e, _ := earned.Get(earnedKey(owner, m.Kind)).(*Earned)
		battle := ""
		if e != nil && e.Battle > 0 {
			battle = " in " + link("battle "+strconv.Itoa(e.Battle), "battle/"+strconv.Itoa(e.Battle))
		}
		sb.WriteString(ufmt.Sprintf("# %s\n\n%s\n\n%s. Won by %s%s. Bound to its captain.\n\n", m.Title, image(medalSVG(m, 160), m.Title), m.Note, captainLink(owner), battle))
	default:
		s, ok := skinOf(skinName(tid))
		if !ok {
			return notFound()
		}
		sb.WriteString(ufmt.Sprintf("# %s skin\n\n%s\n\nToken `%s`, held by %s.\n\n", s.Title, image(shipSVG(s, 2, 220), s.Title), tid, captainLink(owner)))
	}
	sb.WriteString(link("All relics", "relics") + " · " + backLink())
	return sb.String()
}

func cabinLine(addr address) string {
	tids := held(addr)
	if len(tids) == 0 {
		return ""
	}
	parts := make([]string, 0, len(tids))
	for _, tid := range tids {
		parts = append(parts, link(tid, "relic/"+tid))
	}
	return "Relics: " + strings.Join(parts, ", ") + "\n\n"
}

func shipSVG(s Skin, masts int, w int) string {
	if masts > len(Ranks) {
		masts = len(Ranks)
	}
	h := w * 3 / 4
	var sb strings.Builder
	open(&sb, w, h)
	rect(&sb, 0, 0, w, h, "#0e171d")
	rect(&sb, 0, h*3/4, w, h/4, "#14506e")
	deck := h * 3 / 4
	sb.WriteString(`<polygon points="` + pt(w/10, deck-h/10) + ` ` + pt(w*9/10, deck-h/10) + ` ` + pt(w*3/4, deck+h/12) + ` ` + pt(w/4, deck+h/12) + `" fill="` + s.Hull + `" stroke="#eee8da" stroke-width="2"/>`)
	gap := w * 6 / 10 / (masts + 1)
	for i := 1; i <= masts; i++ {
		x := w/5 + i*gap
		top := h / 8
		if i%2 == 0 {
			top = h / 5
		}
		rect(&sb, x-1, top, 3, deck-h/10-top, "#eee8da")
		sb.WriteString(`<polygon points="` + pt(x+2, top+4) + ` ` + pt(x+2, deck-h/6) + ` ` + pt(x+gap*3/4, deck-h/6) + `" fill="` + s.Sail + `" stroke="#0e171d" stroke-width="1"/>`)
		sb.WriteString(`<polygon points="` + pt(x, top-10) + ` ` + pt(x+gap/2, top-6) + ` ` + pt(x, top-2) + `" fill="` + s.Flag + `"/>`)
	}
	sb.WriteString("</svg>")
	return sb.String()
}

func medalSVG(m MedalKind, w int) string {
	var sb strings.Builder
	open(&sb, w, w)
	sb.WriteString(`<polygon points="` + pt(w*3/10, 0) + ` ` + pt(w*7/10, 0) + ` ` + pt(w*6/10, w/2) + ` ` + pt(w*4/10, w/2) + `" fill="#b02a3a"/>`)
	circle(&sb, w/2, w*6/10, w*36/100, m.Color)
	circle(&sb, w/2, w*6/10, w*26/100, "#0e171d")
	circle(&sb, w/2, w*6/10, w*12/100, m.Color)
	sb.WriteString("</svg>")
	return sb.String()
}

func pt(x, y int) string { return strconv.Itoa(x) + "," + strconv.Itoa(y) }
