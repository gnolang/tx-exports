package idox_profile_v2

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

func accentColor(addr string) string {
	palette := []string{"#1D3C2E", "#254C3A", "#2C5E4F", "#3B6E5C", "#8A5A32", "#4A5D4E"}
	sum := 0
	for i := 0; i < len(addr); i++ {
		sum += int(addr[i])
	}
	return palette[sum%len(palette)]
}

func buildSVG(m *MemberPass) string {
	stage, _ := stageOf(m)
	c := accentColor(m.Owner.String())
	svg := `<svg viewBox="0 0 200 200" width="200" height="200" xmlns="http://www.w3.org/2000/svg">`
	if m.Doxxed {
		svg += `<defs><filter id="doxGlow" x="-20%" y="-20%" width="140%" height="140%">`
		svg += `<feGaussianBlur stdDeviation="4.5" result="blur"/>`
		svg += `<feMerge><feMergeNode in="blur"/><feMergeNode in="SourceGraphic"/></feMerge></filter></defs>`
		svg += `<circle cx="100" cy="100" r="92" fill="none" stroke="#34D399" stroke-width="5" filter="url(#doxGlow)"/>`
	}
	svg += `<circle cx="100" cy="100" r="88" fill="#F7FAF8" stroke="` + c + `" stroke-width="3.5"/>`
	if stage >= 2 {
		svg += `<polygon points="100,28 36,136 164,136" fill="none" stroke="` + c + `" stroke-width="2.2"/>`
		svg += `<polygon points="100,172 36,64 164,64" fill="none" stroke="` + c + `" stroke-width="2.2"/>`
	}
	if stage >= 3 {
		svg += `<circle cx="100" cy="100" r="80" fill="none" stroke="` + c + `" stroke-width="1.5" stroke-dasharray="6 4"/>`
		svg += `<polygon points="100,48 54,148 146,148" fill="none" stroke="` + c + `" stroke-width="1.8"/>`
		svg += `<polygon points="100,152 54,52 146,52" fill="none" stroke="` + c + `" stroke-width="1.8"/>`
	}
	if stage >= 4 {
		svg += `<circle cx="100" cy="100" r="84" fill="none" stroke="#B48A3E" stroke-width="2"/>`
		svg += `<polygon points="100,66 72,118 128,118" fill="none" stroke="#B48A3E" stroke-width="1.8"/>`
		svg += `<polygon points="100,134 72,82 128,82" fill="none" stroke="#B48A3E" stroke-width="1.8"/>`
	}
	svg += `<circle cx="100" cy="100" r="6" fill="` + c + `"/></svg>`
	return svg
}

func buildGnomeSVG(m *MemberPass) string {
	hat := accentColor(m.Owner.String())
	svg := `<svg viewBox="0 0 200 200" width="200" height="200" xmlns="http://www.w3.org/2000/svg">`
	svg += `<defs><filter id="gGlow" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="4" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter></defs>`
	svg += `<circle cx="100" cy="100" r="92" fill="#183126" stroke="#34D399" stroke-width="4" filter="url(#gGlow)"/>`
	svg += `<polygon points="100,20 46,102 154,102" fill="` + hat + `" stroke="#E7F0EB" stroke-width="2.5"/>`
	svg += `<polygon points="100,48 84,78 116,78" fill="none" stroke="#B48A3E" stroke-width="1.6"/>`
	svg += `<ellipse cx="100" cy="112" rx="34" ry="20" fill="#F2D2B6"/>`
	svg += `<circle cx="100" cy="112" r="9" fill="#E5B08B"/>`
	svg += `<path d="M58,116 Q100,184 142,116 Q120,126 100,124 Q80,126 58,116 Z" fill="#F7FAF8" stroke="#DCE5E0" stroke-width="2"/>`
	svg += ufmt.Sprintf(`<text x="100" y="182" text-anchor="middle" fill="#A7F3D0" font-family="monospace" font-size="11" font-weight="bold">GNOMAIL #%d / 420</text></svg>`, m.GnomeMintID)
	return svg
}

func Render(path string) string {
	if strings.HasPrefix(path, "svg/") {
		v := profiles.Get(strings.TrimPrefix(path, "svg/"))
		if v == nil {
			return "404: member not found"
		}
		return buildSVG(v.(*MemberPass))
	}
	if strings.HasPrefix(path, "gnome/") {
		v := profiles.Get(strings.TrimPrefix(path, "gnome/"))
		if v == nil || v.(*MemberPass).GnomeMintID == 0 {
			return "404: no GnoMail Gnome minted for this wallet"
		}
		return buildGnomeSVG(v.(*MemberPass))
	}
	if strings.HasPrefix(path, "json/member/") {
		v := profiles.Get(strings.TrimPrefix(path, "json/member/"))
		if v == nil {
			return `{"error":"member not found"}`
		}
		m := v.(*MemberPass)
		st, lbl := stageOf(m)
		return ufmt.Sprintf(
			`{"owner":%q,"handle":%q,"stage":%d,"stage_name":%q,"posts":%d,"threads":%d,"steps":%d,"verified":%v,"doxxed":%v,"display_name":%q,"org":%q,"x_handle":%q,"has_gnomail":%v,"gnome_mint_id":%d,"gnome_remaining":%d,"session_pub_key":%q}`,
			m.Owner.String(), m.Handle, st, lbl, m.PostsCount, m.ThreadsStarted, m.CompletedSteps, m.HasVerified,
			m.Doxxed, m.DisplayName, m.OrgName, m.XHandle, m.HasGnoMail, m.GnomeMintID, GnomeMintsRemaining(), m.SessionPubKey,
		)
	}
	out := ufmt.Sprintf("# IDOX Member Passes (GnoMail Gnomes Minted: %d / %d)\n\n", gnomeMintCount, MaxGnomeMints)
	if profiles.Size() == 0 {
		return out + "_No member passes claimed yet._\n"
	}
	out += "| Handle | Stage | Doxxed | GnoMail Gnome | Posts |\n| :--- | :--- | :--- | :--- | :--- |\n"
	profiles.Iterate("", "", func(_ string, val any) bool {
		m := val.(*MemberPass)
		st, lbl := stageOf(m)
		g := "—"
		if m.GnomeMintID > 0 {
			g = ufmt.Sprintf("[Gnome #%d](:gnome/%s)", m.GnomeMintID, m.Owner.String())
		}
		out += ufmt.Sprintf("| **%s** | Stage %d · %s | %v | %s | %d |\n", m.Handle, st, lbl, m.Doxxed, g, m.PostsCount)
		return false
	})
	return out
}
