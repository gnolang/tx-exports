// Render returns markdown pages for the sects realm.
// Routes: "" (sect list), "sects/<id>" (detail with members + achievements).
package sects

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
)

// Render returns markdown for the given path.
func Render(path string) string {
	if path == "" {
		list, total := ListSectsPaged(0, 50)
		var b strings.Builder
		b.WriteString("# RealmCraft — Sects\n\n")
		b.WriteString("Sects are fellowships of cultivators. Found one with `CreateSect(name, motto)` (100 XP), join one, rise to Elder, and share sect-bound techniques.\n\n")
		b.WriteString("Showing " + strconv.Itoa(len(list)) + " of " + strconv.FormatInt(total, 10) + " sects.\n\n")
		if len(list) == 0 {
			b.WriteString("No sects yet. The mountain waits for its first banner.\n")
			return b.String()
		}
		for _, s := range list {
			b.WriteString("- **#" + strconv.FormatInt(s.ID, 10) + " " + rules.SanitizeRender(s.Name) + "**")
			if s.Motto != "" {
				b.WriteString(" — *" + rules.SanitizeRender(s.Motto) + "*")
			}
			b.WriteString(" — " + strconv.FormatInt(s.MemberCount, 10) + " members, " +
				strconv.FormatInt(s.Reputation, 10) + " reputation\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "sects" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Unknown sect\n\nNo sect exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		s, ok := GetSect(id)
		if !ok {
			return "# Unknown sect\n\nNo sect exists with ID " + strconv.FormatInt(id, 10) + ".\n"
		}
		var b strings.Builder
		b.WriteString("# " + rules.SanitizeRender(s.Name) + "\n\n")
		if s.Motto != "" {
			b.WriteString("*" + rules.SanitizeRender(s.Motto) + "*\n\n")
		}
		b.WriteString("- Leader: `" + rules.SanitizeRender(s.Leader.String()) + "`\n")
		b.WriteString("- Founder: `" + rules.SanitizeRender(s.Founder.String()) + "`\n")
		b.WriteString("- Members: " + strconv.FormatInt(s.MemberCount, 10) + "\n")
		b.WriteString("- Reputation: " + strconv.FormatInt(s.Reputation, 10) + "\n")
		b.WriteString("- Achievements: " + strconv.FormatInt(s.AchievementCount, 10) + "\n")
		b.WriteString("\n## Members\n\n")
		hasMembers := false
		if mm, ok := members[s.ID]; ok {
			for _, m := range mm {
				hasMembers = true
				b.WriteString("- `" + rules.SanitizeRender(m.Addr.String()) + "` — " + RankName(m.Rank) +
					" — contributed " + strconv.FormatInt(m.Contribution, 10) + " XP\n")
			}
		}
		if !hasMembers {
			b.WriteString("No members. The banner stands alone.\n")
		}
		b.WriteString("\n## Achievements\n\n")
		if len(s.Achievements) == 0 {
			b.WriteString("No achievements yet.\n")
		} else {
			for _, a := range s.Achievements {
				b.WriteString("- " + a + "\n")
			}
		}
		return b.String()
	}
	return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (sect list) or `sects/<id>`.\n"
}
