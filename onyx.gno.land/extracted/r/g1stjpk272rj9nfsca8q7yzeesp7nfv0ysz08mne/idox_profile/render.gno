package idox_profile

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
	svg += `<circle cx="100" cy="100" r="96" fill="#F7FAF8" stroke="` + c + `" stroke-width="4"/>`
	if stage >= 2 {
		svg += `<polygon points="100,26 32,138 168,138" fill="none" stroke="` + c + `" stroke-width="2.2"/>`
		svg += `<polygon points="100,174 32,62 168,62" fill="none" stroke="` + c + `" stroke-width="2.2"/>`
	}
	if stage >= 3 {
		svg += `<circle cx="100" cy="100" r="86" fill="none" stroke="` + c + `" stroke-width="1.5" stroke-dasharray="6 4"/>`
		svg += `<polygon points="100,46 52,150 148,150" fill="none" stroke="` + c + `" stroke-width="1.8"/>`
		svg += `<polygon points="100,154 52,50 148,50" fill="none" stroke="` + c + `" stroke-width="1.8"/>`
	}
	if stage >= 4 {
		svg += `<circle cx="100" cy="100" r="91" fill="none" stroke="#B48A3E" stroke-width="2.2"/>`
		svg += `<polygon points="100,66 72,118 128,118" fill="none" stroke="#B48A3E" stroke-width="1.8"/>`
		svg += `<polygon points="100,134 72,82 128,82" fill="none" stroke="#B48A3E" stroke-width="1.8"/>`
	}
	svg += `<circle cx="100" cy="100" r="6" fill="` + c + `"/></svg>`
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
	if strings.HasPrefix(path, "json/member/") {
		v := profiles.Get(strings.TrimPrefix(path, "json/member/"))
		if v == nil {
			return `{"error":"member not found"}`
		}
		m := v.(*MemberPass)
		st, lbl := stageOf(m)
		return ufmt.Sprintf(
			`{"owner":%q,"handle":%q,"stage":%d,"stage_name":%q,"posts":%d,"threads":%d,"steps":%d,"verified":%v,"session_pub_key":%q}`,
			m.Owner.String(), m.Handle, st, lbl, m.PostsCount, m.ThreadsStarted, m.CompletedSteps, m.HasVerified, m.SessionPubKey,
		)
	}
	if strings.HasPrefix(path, "member/") {
		v := profiles.Get(strings.TrimPrefix(path, "member/"))
		if v == nil {
			return "# Member Not Found\n"
		}
		m := v.(*MemberPass)
		st, lbl := stageOf(m)
		return ufmt.Sprintf("# %s — Stage %d (%s)\n\n- **Wallet:** `%s`\n- **Posts:** %d · **Threads:** %d · **Completed Steps:** %d\n- **Verified Badge:** %v\n- **Live SVG Route:** [:svg/%s](:svg/%s)\n",
			m.Handle, st, lbl, m.Owner.String(), m.PostsCount, m.ThreadsStarted, m.CompletedSteps, m.HasVerified, m.Owner.String(), m.Owner.String())
	}
	out := "# IDOX Member Passes (Soulbound Identity)\n\n"
	if profiles.Size() == 0 {
		return out + "_No member passes claimed yet._\n"
	}
	out += "| Handle | Stage | Posts | Threads | Verified | Profile |\n| :--- | :--- | :--- | :--- | :--- | :--- |\n"
	profiles.Iterate("", "", func(_ string, val any) bool {
		m := val.(*MemberPass)
		st, lbl := stageOf(m)
		out += ufmt.Sprintf("| **%s** | Stage %d · %s | %d | %d | %v | [View](:member/%s) |\n",
			m.Handle, st, lbl, m.PostsCount, m.ThreadsStarted, m.HasVerified, m.Owner.String())
		return false
	})
	return out
}
