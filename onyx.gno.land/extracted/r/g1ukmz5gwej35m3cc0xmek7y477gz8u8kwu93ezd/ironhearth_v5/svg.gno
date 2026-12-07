package ironhearth_v5

import (
	"encoding/base64"
	"strings"

	bossdna "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/bossdna_v5/v1"
	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
	"gno.land/p/nt/ufmt/v0"
)

func svgEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	s = strings.ReplaceAll(s, "'", "&#39;")
	return s
}

func formatGNOT(ugnot int64) string {
	return raidmath.FormatGNOT(ugnot)
}

type actPalette struct {
	dark  string
	mid   string
	rim   string
	core  string
	eye   string
	metal string
}

var actPalettes = [10]actPalette{
	{dark: "#14100e", mid: "#29201b", rim: "#ea580c", core: "#f97316", eye: "#fb923c", metal: "#9ca3af"},
	{dark: "#161110", mid: "#2e2422", rim: "#f59e0b", core: "#ef4444", eye: "#fbbf24", metal: "#a8a29e"},
	{dark: "#0b1711", mid: "#183022", rim: "#22c55e", core: "#84cc16", eye: "#a3e635", metal: "#cbd5e1"},
	{dark: "#09141d", mid: "#142a3a", rim: "#06b6d4", core: "#22d3ee", eye: "#67e8f9", metal: "#94a3b8"},
	{dark: "#14110b", mid: "#2c2415", rim: "#f59e0b", core: "#eab308", eye: "#fde047", metal: "#fbbf24"},
	{dark: "#0b1626", mid: "#19304d", rim: "#38bdf8", core: "#60a5fa", eye: "#7dd3fc", metal: "#cbd5e1"},
	{dark: "#0e0a14", mid: "#1f162b", rim: "#c084fc", core: "#e11d48", eye: "#f43f5e", metal: "#a78bfa"},
	{dark: "#171411", mid: "#302820", rim: "#2dd4bf", core: "#14b8a6", eye: "#5eead4", metal: "#d97706"},
	{dark: "#0d091d", mid: "#1e163f", rim: "#e879f9", core: "#38bdf8", eye: "#f0abfc", metal: "#c4b5fd"},
	{dark: "#0a1411", mid: "#152b23", rim: "#10b981", core: "#34d399", eye: "#fde68a", metal: "#f59e0b"},
}

func renderMutationLayer(carapace string, shieldStacks int) string {
	var extra string
	switch carapace {
	case CarapaceIronplate:
		extra = `<polygon points="-110,-28 -90,-48 -78,-18 -90,14 -110,-2" fill="#10241e" stroke="#52b788" stroke-width="2.2"/>` +
			`<polygon points="110,-28 90,-48 78,-18 90,14 110,-2" fill="#10241e" stroke="#52b788" stroke-width="2.2"/>`
	case CarapaceNullward:
		extra = `<circle cx="0" cy="-6" r="98" fill="none" stroke="#34d399" stroke-width="1.8" stroke-dasharray="10 6" opacity="0.75"/>` +
			`<circle cx="0" cy="-6" r="84" fill="none" stroke="#10b981" stroke-width="1.2" opacity="0.55"/>`
	case CarapaceShadowscale:
		extra = `<polygon points="-108,-18 -132,-56 -84,-42" fill="#1f1a0a" stroke="#f59e0b" stroke-width="2"/>` +
			`<polygon points="108,-18 132,-56 84,-42" fill="#1f1a0a" stroke="#f59e0b" stroke-width="2"/>` +
			`<polygon points="-98,28 -124,6 -86,4" fill="#1f1a0a" stroke="#f59e0b" stroke-width="1.8"/>` +
			`<polygon points="98,28 124,6 86,4" fill="#1f1a0a" stroke="#f59e0b" stroke-width="1.8"/>`
	}
	if shieldStacks > 0 {
		extra += `<path d="M-74,-76 Q0,-104 74,-76" fill="none" stroke="#34d399" stroke-width="3" stroke-linecap="round"/>`
	}
	return extra
}

func renderBossArtwork(wave int, archetype string, enraged bool, carapace string, shieldStacks int) string {
	w := normalizeWave(wave)
	actIdx := (w - 1) / 10
	p := actPalettes[actIdx]
	if enraged {
		p.rim = "#fa896b"
		p.core = "#ef4444"
		p.eye = "#fca5a5"
	}

	var sb strings.Builder
	sb.WriteString(`<g transform="translate(155, 195)">`)
	sb.WriteString(`<ellipse cx="0" cy="86" rx="94" ry="14" fill="#030508" opacity="0.9"/>`)
	sb.WriteString(renderMutationLayer(carapace, shieldStacks))

	// 5 deterministic back aura / spike variants
	switch w % 5 {
	case 0:
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="-8" r="82" fill="none" stroke="%s" stroke-width="2" stroke-dasharray="10 5" opacity="0.6"/>`, p.rim))
	case 1:
		sb.WriteString(ufmt.Sprintf(`<path d="M-86,-16 L-108,-66 L-44,-34 M86,-16 L108,-66 L44,-34" fill="none" stroke="%s" stroke-width="3" opacity="0.55"/>`, p.metal))
	case 2:
		sb.WriteString(ufmt.Sprintf(`<polygon points="-64,-64 -44,-92 -34,-54" fill="%s" stroke="#030508"/><polygon points="64,-64 44,-92 34,-54" fill="%s" stroke="#030508"/>`, p.dark, p.dark))
	case 3:
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="-6" r="70" fill="none" stroke="%s" stroke-width="1.6" opacity="0.45"/><line x1="-88" y1="-6" x2="88" y2="-6" stroke="%s" stroke-width="1.2" opacity="0.4"/>`, p.core, p.rim))
	default:
		sb.WriteString(ufmt.Sprintf(`<path d="M-76,-48 L-102,-20 L-74,10 M76,-48 L102,-20 L74,10" fill="none" stroke="%s" stroke-width="3" opacity="0.6"/>`, p.rim))
	}

	// Milestone & Wave 100 sovereign halos
	if w == MaxWaves {
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="-10" r="96" fill="none" stroke="%s" stroke-width="2.4" opacity="0.8"/><polygon points="0,-112 6,-96 -6,-96" fill="#fde68a"/><polygon points="-32,-104 -24,-88 -36,-90" fill="#fde68a"/><polygon points="32,-104 24,-88 36,-90" fill="#fde68a"/>`, p.metal))
	} else if w%10 == 0 {
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="-8" r="90" fill="none" stroke="%s" stroke-width="2.2" opacity="0.72"/>`, p.metal))
	}

	// Archetype silhouette + layered armor ribs/plates
	switch archetype {
	case "drake":
		sb.WriteString(ufmt.Sprintf(
			`<path d="M-54,-18 L-118,-72 L-82,-12 L-108,18 L-54,6 Z M54,-18 L118,-72 L82,-12 L108,18 L54,6 Z" fill="%s" stroke="#030508" stroke-width="2.2"/>`+
				`<path d="M-46,-28 L-28,-58 L0,-42 L28,-58 L46,-28 L38,52 L0,68 L-38,52 Z" fill="%s" stroke="%s" stroke-width="2.2"/>`+
				`<path d="M-28,-10 L0,6 L28,-10 M-24,14 L0,28 L24,14" fill="none" stroke="%s" stroke-width="1.5" opacity="0.65"/>`,
			p.dark, p.mid, p.rim, p.rim,
		))
	case "golem":
		sb.WriteString(ufmt.Sprintf(
			`<polygon points="-106,-24 -76,-48 -62,22 -98,36" fill="%s" stroke="#030508" stroke-width="2.2"/>`+
				`<polygon points="106,-24 76,-48 62,22 98,36" fill="%s" stroke="#030508" stroke-width="2.2"/>`+
				`<polygon points="-64,-54 -24,-74 24,-74 64,-54 78,26 48,68 -48,68 -78,26" fill="%s" stroke="%s" stroke-width="2.4"/>`+
				`<polygon points="-38,-36 0,-52 38,-36 44,18 0,44 -44,18" fill="%s" stroke="%s" stroke-width="1.6"/>`,
			p.dark, p.dark, p.mid, p.rim, p.dark, p.core,
		))
	case "lich":
		sb.WriteString(ufmt.Sprintf(
			`<path d="M-66,70 L-52,-28 L-22,-54 L22,-54 L52,-28 L66,70 L34,54 L0,72 L-34,54 Z" fill="%s" stroke="%s" stroke-width="2.3"/>`+
				`<path d="M-26,-56 C-26,-84 26,-84 26,-56 L18,-26 L-18,-26 Z" fill="#cbd5e1" stroke="#030508" stroke-width="2"/>`+
				`<path d="M-24,12 H24 M-18,26 H18 M-12,40 H12" stroke="#94a3b8" stroke-width="2.2" stroke-linecap="round"/>`,
			p.mid, p.rim,
		))
	default:
		sb.WriteString(ufmt.Sprintf(
			`<path d="M-98,26 C-92,-22 -44,-34 0,-20 C44,-34 92,-22 98,26 C84,64 36,72 0,60 C-36,72 -84,64 -98,26 Z" fill="%s" stroke="#030508" stroke-width="2.4"/>`+
				`<path d="M-54,-22 C-50,-74 50,-74 54,-22 L38,42 L0,58 L-38,42 Z" fill="%s" stroke="%s" stroke-width="2.2"/>`,
			p.dark, p.mid, p.rim,
		))
	}

	// 5 crown / horn variants
	switch (w / 2) % 5 {
	case 0:
		sb.WriteString(ufmt.Sprintf(`<polygon points="-32,-56 -48,-92 -14,-66 0,-98 14,-66 48,-92 32,-56" fill="%s" stroke="#030508" stroke-width="1.6"/>`, p.metal))
	case 1:
		sb.WriteString(ufmt.Sprintf(`<path d="M-14,-62 C-38,-96 -64,-74 -48,-46 M14,-62 C38,-96 64,-74 48,-46" fill="none" stroke="%s" stroke-width="5" stroke-linecap="round"/>`, p.rim))
	case 2:
		sb.WriteString(ufmt.Sprintf(`<polygon points="-24,-58 -24,-84 -10,-68 0,-92 10,-68 24,-84 24,-58" fill="%s" stroke="#030508" stroke-width="1.5"/>`, p.core))
	case 3:
		sb.WriteString(ufmt.Sprintf(`<path d="M-30,-60 L-42,-88 L-16,-70 M30,-60 L42,-88 L16,-70" fill="none" stroke="%s" stroke-width="4" stroke-linecap="round"/>`, p.metal))
	default:
		sb.WriteString(ufmt.Sprintf(`<polygon points="-28,-58 0,-96 28,-58" fill="%s" stroke="#030508" stroke-width="1.8"/>`, p.dark))
	}

	// 5 terrifying eye arrangements
	switch (w / 3) % 5 {
	case 0:
		sb.WriteString(ufmt.Sprintf(`<polygon points="-24,-34 -8,-26 -20,-20" fill="%s"/><polygon points="24,-34 8,-26 20,-20" fill="%s"/>`, p.eye, p.eye))
	case 1:
		sb.WriteString(ufmt.Sprintf(`<circle cx="-16" cy="-28" r="6" fill="#030508"/><circle cx="-16" cy="-28" r="3" fill="%s"/><circle cx="16" cy="-28" r="6" fill="#030508"/><circle cx="16" cy="-28" r="3" fill="%s"/>`, p.eye, p.eye))
	case 2:
		sb.WriteString(ufmt.Sprintf(`<circle cx="-14" cy="-28" r="4" fill="%s"/><circle cx="14" cy="-28" r="4" fill="%s"/><polygon points="0,-46 4,-38 0,-30 -4,-38" fill="%s"/>`, p.eye, p.eye, p.core))
	case 3:
		sb.WriteString(ufmt.Sprintf(`<rect x="-24" y="-32" width="18" height="6" rx="2" fill="%s"/><rect x="6" y="-32" width="18" height="6" rx="2" fill="%s"/>`, p.eye, p.eye))
	default:
		sb.WriteString(ufmt.Sprintf(`<circle cx="-16" cy="-26" r="4" fill="%s"/><circle cx="16" cy="-26" r="4" fill="%s"/><circle cx="-24" cy="-34" r="2.5" fill="%s"/><circle cx="24" cy="-34" r="2.5" fill="%s"/>`, p.eye, p.eye, p.core, p.core))
	}

	// 4 jaw / fang / core horror variations + wave-seeded glowing fissures
	ex := ((w * 17) % 40) - 20
	ey := ((w * 23) % 20) + 10
	switch w % 4 {
	case 0:
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="18" r="14" fill="%s" opacity="0.9"/><polygon points="-18,-6 -10,8 -2,-6 6,8 14,-6" fill="#e5dec9" stroke="#030508"/>`, p.core))
	case 1:
		sb.WriteString(ufmt.Sprintf(`<polygon points="0,4 16,20 0,36 -16,20" fill="%s"/><path d="M-20,-6 H20 M-12,-6 V6 M0,-6 V6 M12,-6 V6" stroke="#e5dec9" stroke-width="2"/>`, p.core))
	case 2:
		sb.WriteString(ufmt.Sprintf(`<circle cx="0" cy="18" r="15" fill="#030508" stroke="%s" stroke-width="2"/><circle cx="0" cy="18" r="7" fill="%s"/><polygon points="-14,-8 -6,4 0,-8 6,4 14,-8" fill="#e5dec9"/>`, p.rim, p.core))
	default:
		sb.WriteString(ufmt.Sprintf(`<path d="M-16,18 Q0,4 16,18 Q0,32 -16,18 Z" fill="%s"/><path d="M-16,-6 L0,8 L16,-6" fill="#030508" stroke="#e5dec9" stroke-width="1.5"/>`, p.core))
	}
	sb.WriteString(ufmt.Sprintf(`<path d="M%d,%d L%d,%d" stroke="%s" stroke-width="1.6" opacity="0.75"/><circle cx="%d" cy="%d" r="2.2" fill="%s"/>`, ex, ey, ex+10, ey+14, p.core, -ex-42, -ey-24, p.eye))
	sb.WriteString(`</g>`)
	return sb.String()
}

func renderArenaSVGMarkdown(view BossState) string {
	hpPct := int64(0)
	if view.MaxHP > 0 {
		hpPct = (view.CurrentHP * 100) / view.MaxHP
	}
	if hpPct < 0 {
		hpPct = 0
	}
	if hpPct > 100 {
		hpPct = 100
	}
	barWidth := (440 * hpPct) / 100

	hpStart := "#1b4332"
	hpEnd := "#10b981"
	waveBadgeText := ufmt.Sprintf("WAVE %d / %d BOSS", view.Wave, MaxWaves)
	waveBadgeColor := "#52b788"
	if view.IsCustom {
		waveBadgeText = "CUSTOM SIEGE BOSS"
		waveBadgeColor = "#fde68a"
	}
	if view.Enraged {
		hpStart = "#b91c1c"
		hpEnd = "#fa896b"
		if view.IsCustom {
			waveBadgeText = "CUSTOM SIEGE • ENRAGED +20%"
		} else {
			waveBadgeText = ufmt.Sprintf("WAVE %d / %d • ENRAGED +20%%", view.Wave, MaxWaves)
		}
		waveBadgeColor = "#fa896b"
	}

	sunderText := "SUNDER: INACTIVE"
	sunderFill := "#07100e"
	sunderTextColor := "#94a3b8"
	if view.SunderCharges > 0 {
		sunderText = ufmt.Sprintf("ARMOR SUNDERED +35%% (%dx)", view.SunderCharges)
		sunderFill = "#10241e"
		sunderTextColor = "#d8f3dc"
	}

	resText := "RESONANCE: INACTIVE"
	resFill := "#07100e"
	resTextColor := "#94a3b8"
	if view.ResonanceCharges > 0 {
		resText = ufmt.Sprintf("ARCANE RESONANCE +25%% (%dx)", view.ResonanceCharges)
		resFill = "#10241e"
		resTextColor = "#34d399"
	}

	dnaLabel := "DNA: GENESIS STRAIN (RECORDING ATTACKS)"
	var dnaBars string
	if view.Genome.Active {
		dnaLabel = ufmt.Sprintf("DNA: %s (-35%% %s / +35%% %s) | %s",
			strings.ToUpper(view.Genome.CarapaceLabel),
			strings.ToUpper(view.Genome.ResistClass),
			strings.ToUpper(view.Genome.WeakClass),
			strings.ToUpper(view.Genome.TraitLabel),
		)
		if view.Genome.SrcVanguardPct+view.Genome.SrcArcanistPct+view.Genome.SrcRoguePct > 0 {
			vW := (440 * view.Genome.SrcVanguardPct) / 100
			aW := (440 * view.Genome.SrcArcanistPct) / 100
			rW := 440 - vW - aW
			if rW < 0 {
				rW = 0
			}
			dnaBars = `<rect x="325" y="186" width="440" height="6" rx="3" fill="#07100e"/>` +
				ufmt.Sprintf(`<rect x="325" y="186" width="%d" height="6" rx="2" fill="#10b981"/>`, vW) +
				ufmt.Sprintf(`<rect x="%d" y="186" width="%d" height="6" rx="2" fill="#34d399"/>`, 325+vW, aW) +
				ufmt.Sprintf(`<rect x="%d" y="186" width="%d" height="6" rx="2" fill="#f59e0b"/>`, 325+vW+aW, rW)
		} else {
			dnaBars = `<rect x="325" y="186" width="440" height="6" rx="3" fill="#10241e"/>`
		}
	} else {
		dnaBars = `<rect x="325" y="186" width="440" height="6" rx="3" fill="#10241e"/>`
	}

	top := sortedLeaderboard(3)
	var leaderSVG strings.Builder
	maxTopDmg := int64(1)
	if len(top) > 0 && top[0].TotalDamage > 0 {
		maxTopDmg = top[0].TotalDamage
	}
	for i := 0; i < 3; i++ {
		y := 240 + i*31
		if i < len(top) {
			r := top[i]
			w := (160 * r.TotalDamage) / maxTopDmg
			if w < 8 && r.TotalDamage > 0 {
				w = 8
			}
			leaderSVG.WriteString(ufmt.Sprintf(
				`<text x="325" y="%d" fill="#ffffff" font-family="sans-serif" font-size="12">#%d %s (Lv.%d %s)</text>`,
				y, i+1, svgEscape(r.Callsign), r.Level, svgEscape(r.ClassID),
			))
			leaderSVG.WriteString(ufmt.Sprintf(
				`<rect x="555" y="%d" width="160" height="10" rx="5" fill="#07100e"/>`,
				y-9,
			))
			leaderSVG.WriteString(ufmt.Sprintf(
				`<rect x="555" y="%d" width="%d" height="10" rx="5" fill="#10b981"/>`,
				y-9, w,
			))
			leaderSVG.WriteString(ufmt.Sprintf(
				`<text x="725" y="%d" fill="#d8f3dc" font-family="monospace" font-size="12">%d</text>`,
				y, r.TotalDamage,
			))
		} else {
			leaderSVG.WriteString(ufmt.Sprintf(
				`<text x="325" y="%d" fill="#64748b" font-family="sans-serif" font-size="12">#%d Open Tavern Seat</text>`,
				y, i+1,
			))
		}
	}

	nameFontSize := 26
	if len(view.Name) > 26 {
		nameFontSize = 18
	} else if len(view.Name) > 20 {
		nameFontSize = 20
	}

	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="820" height="360" viewBox="0 0 820 360">` +
		`<defs><linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0%" stop-color="#090e17"/><stop offset="100%" stop-color="#11241f"/></linearGradient>` +
		`<linearGradient id="card" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0%" stop-color="#0c1815"/><stop offset="100%" stop-color="#10241e"/></linearGradient>` +
		`<linearGradient id="hp" x1="0" y1="0" x2="1" y2="0"><stop offset="0%" stop-color="` + hpStart + `"/><stop offset="100%" stop-color="` + hpEnd + `"/></linearGradient></defs>` +
		`<rect width="820" height="360" rx="16" fill="url(#bg)"/>` +
		`<rect x="20" y="20" width="270" height="320" rx="14" fill="url(#card)"/>` +
		ufmt.Sprintf(`<text x="155" y="48" text-anchor="middle" fill="%s" font-family="monospace" font-size="12" font-weight="bold">%s</text>`, waveBadgeColor, svgEscape(waveBadgeText)) +
		renderBossArtwork(view.Wave, view.Archetype, view.Enraged, view.Genome.Carapace, view.Genome.ShieldStacks) +
		ufmt.Sprintf(`<text x="155" y="320" text-anchor="middle" fill="#94a3b8" font-family="sans-serif" font-size="12">%s</text>`, svgEscape(view.Subtitle)) +
		`<text x="325" y="46" fill="#52b788" font-family="monospace" font-size="12" font-weight="bold">IRONHEARTH RAID • FOREST EMERALD ARENA</text>` +
		ufmt.Sprintf(`<text x="325" y="80" fill="#ffffff" font-family="sans-serif" font-size="%d" font-weight="bold">%s</text>`, nameFontSize, svgEscape(view.Name)) +
		`<rect x="615" y="58" width="165" height="28" rx="8" fill="#1f1a0a"/>` +
		ufmt.Sprintf(`<text x="768" y="77" text-anchor="end" fill="#fde68a" font-family="monospace" font-size="13" font-weight="bold">POT: %s</text>`, svgEscape(formatGNOT(view.BountyPoolUgnot))) +
		`<rect x="325" y="98" width="440" height="22" rx="8" fill="#07100e"/>` +
		ufmt.Sprintf(`<rect x="325" y="98" width="%d" height="22" rx="8" fill="url(#hp)"/>`, barWidth) +
		ufmt.Sprintf(`<text x="545" y="113" text-anchor="middle" fill="#ffffff" font-family="monospace" font-size="12" font-weight="bold">%d / %d HP (%d%%)</text>`, view.CurrentHP, view.MaxHP, hpPct) +
		ufmt.Sprintf(`<rect x="325" y="130" width="214" height="26" rx="8" fill="%s"/>`, sunderFill) +
		ufmt.Sprintf(`<text x="432" y="147" text-anchor="middle" fill="%s" font-family="monospace" font-size="11">%s</text>`, sunderTextColor, svgEscape(sunderText)) +
		ufmt.Sprintf(`<rect x="551" y="130" width="214" height="26" rx="8" fill="%s"/>`, resFill) +
		ufmt.Sprintf(`<text x="658" y="147" text-anchor="middle" fill="%s" font-family="monospace" font-size="11">%s</text>`, resTextColor, svgEscape(resText)) +
		ufmt.Sprintf(`<text x="325" y="178" fill="#d8f3dc" font-family="monospace" font-size="10" font-weight="bold">%s</text>`, svgEscape(dnaLabel)) +
		dnaBars +
		`<text x="325" y="216" fill="#52b788" font-family="monospace" font-size="12" font-weight="bold">TOP RAIDERS</text>` +
		leaderSVG.String() +
		ufmt.Sprintf(`<text x="325" y="334" fill="#94a3b8" font-family="monospace" font-size="10">Enlisted: %d | Slain: %d | Paid: %s | DNA #%d:%s</text>`,
			raiders.Size(), totalBossesSlain, svgEscape(formatGNOT(totalBountyPaidUgnot)),
			view.Genome.Generation, svgEscape(bossdna.ShortHash(view.Genome.LineageHash))) +
		`</svg>`

	b64 := base64.StdEncoding.EncodeToString([]byte(svg))
	return "![Ironhearth Raid Arena](data:image/svg+xml;base64," + b64 + ")"
}

func renderRaiderCardSVGMarkdown(rp *RaiderProfile) string {
	lvl := rp.Level
	if lvl <= 0 {
		lvl = computeLevel(rp.XP)
	}
	relics := relicList(rp.RelicsMask)
	relicSummary := "None unlocked yet"
	if len(relics) > 0 {
		relicSummary = strings.Join(relics, " • ")
	}

	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="680" height="210" viewBox="0 0 680 210">` +
		`<defs><linearGradient id="rcard" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0%" stop-color="#0c1815"/><stop offset="100%" stop-color="#11241f"/></linearGradient></defs>` +
		`<rect width="680" height="210" rx="16" fill="url(#rcard)"/>` +
		`<rect x="24" y="24" width="110" height="26" rx="8" fill="#10241e"/>` +
		ufmt.Sprintf(`<text x="79" y="41" text-anchor="middle" fill="#d8f3dc" font-family="monospace" font-size="12" font-weight="bold">LV. %d %s</text>`, lvl, svgEscape(strings.ToUpper(rp.ClassID))) +
		ufmt.Sprintf(`<text x="24" y="82" fill="#ffffff" font-family="sans-serif" font-size="24" font-weight="bold">%s</text>`, svgEscape(rp.Callsign)) +
		ufmt.Sprintf(`<text x="24" y="106" fill="#94a3b8" font-family="monospace" font-size="12">%s | %s</text>`, svgEscape(rp.Address.String()), svgEscape(rp.HighestTitle)) +
		`<rect x="24" y="124" width="195" height="60" rx="10" fill="#07100e"/>` +
		`<text x="38" y="146" fill="#94a3b8" font-family="sans-serif" font-size="11">TOTAL DAMAGE</text>` +
		ufmt.Sprintf(`<text x="38" y="170" fill="#10b981" font-family="monospace" font-size="18" font-weight="bold">%d</text>`, rp.TotalDamage) +
		`<rect x="234" y="124" width="195" height="60" rx="10" fill="#07100e"/>` +
		`<text x="248" y="146" fill="#94a3b8" font-family="sans-serif" font-size="11">XP &amp; BOSS KILLS</text>` +
		ufmt.Sprintf(`<text x="248" y="170" fill="#d8f3dc" font-family="monospace" font-size="18" font-weight="bold">%d XP (%d Kills)</text>`, rp.XP, rp.BossKills) +
		`<rect x="444" y="124" width="212" height="60" rx="10" fill="#1f1a0a"/>` +
		`<text x="458" y="146" fill="#f59e0b" font-family="sans-serif" font-size="11">BOUNTY EARNED</text>` +
		ufmt.Sprintf(`<text x="458" y="170" fill="#fde68a" font-family="monospace" font-size="17" font-weight="bold">%s</text>`, svgEscape(formatGNOT(rp.ClaimableUgnot+rp.TotalEarnedUgnot))) +
		ufmt.Sprintf(`<text x="656" y="41" text-anchor="end" fill="#52b788" font-family="monospace" font-size="11">RELICS: %s</text>`, svgEscape(relicSummary)) +
		`</svg>`

	b64 := base64.StdEncoding.EncodeToString([]byte(svg))
	return "![Raider Dossier Card](data:image/svg+xml;base64," + b64 + ")"
}

func renderCursedPhaseSVGMarkdown(activeRooms int) string {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" width="760" height="118" viewBox="0 0 760 118">` +
		`<rect width="760" height="118" rx="14" fill="#090e17"/>` +
		`<text x="20" y="28" fill="#52b788" font-family="monospace" font-size="11" font-weight="bold">CURSED RAID: DARK PACT • SHA-256 COMMIT-REVEAL PROTOCOL</text>` +
		ufmt.Sprintf(`<text x="740" y="28" text-anchor="end" fill="#fde68a" font-family="monospace" font-size="11" font-weight="bold">ROOMS: %d</text>`, activeRooms) +
		`<rect x="20" y="42" width="222" height="58" rx="10" fill="#10241e" stroke="#10b981" stroke-width="1.2"/>` +
		`<text x="34" y="64" fill="#34d399" font-family="monospace" font-size="11" font-weight="bold">1. SHA-256 COMMIT</text>` +
		`<text x="34" y="84" fill="#d8f3dc" font-family="sans-serif" font-size="11">Seal action + salt off-chain</text>` +
		`<path d="M248 71 H264" stroke="#52b788" stroke-width="2"/>` +
		`<rect x="268" y="42" width="224" height="58" rx="10" fill="#10241e" stroke="#f59e0b" stroke-width="1.2"/>` +
		`<text x="282" y="64" fill="#fde68a" font-family="monospace" font-size="11" font-weight="bold">2. REVEAL &amp; WARD SLASH</text>` +
		`<text x="282" y="84" fill="#d8f3dc" font-family="sans-serif" font-size="11">Strike, Ward (-50% Betrayer), Betray</text>` +
		`<path d="M498 71 H514" stroke="#52b788" stroke-width="2"/>` +
		`<rect x="518" y="42" width="222" height="58" rx="10" fill="#10241e" stroke="#fa896b" stroke-width="1.2"/>` +
		`<text x="532" y="64" fill="#fa896b" font-family="monospace" font-size="11" font-weight="bold">3. VOTE EXILE / PAYOUT</text>` +
		`<text x="532" y="84" fill="#d8f3dc" font-family="sans-serif" font-size="11">Majority exile or zero-dust settle</text>` +
		`</svg>`
	b64 := base64.StdEncoding.EncodeToString([]byte(svg))
	return "![Cursed Raid Dark Pact Protocol](data:image/svg+xml;base64," + b64 + ")"
}
