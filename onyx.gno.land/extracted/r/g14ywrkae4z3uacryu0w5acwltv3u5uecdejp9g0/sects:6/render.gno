// Render returns markdown pages for the sects realm.
// Routes: "" (sect list), "sects/<id>" (detail with members + achievements).
package sects

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

// Render returns markdown for the given path.
func Render(path string) string {
	if path == "" {
		return renderSectListPage(0)
	}
	parts := strings.Split(path, "/")
	// "sects/page/<offset>" — one page of the sect directory.
	if len(parts) == 3 && parts[0] == "sects" && parts[1] == "page" {
		off, err := strconv.ParseInt(parts[2], 10, 64)
		if err != nil || off < 0 {
			return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (sect list) or `sects/<id>`.\n"
		}
		return renderSectListPage(off)
	}
	if len(parts) == 2 && parts[0] == "sects" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Unknown sect\n\nNo sect exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		s, ok := GetSect(id)
		if !ok {
			return "# Unknown sect\n\nNo sect exists with ID " + strconv.FormatInt(id, 10) + ".\n"
		}
		return renderSectDetail(s, 0)
	}
	// "sects/<id>/members/<offset>" — one page of a sect's members.
	if len(parts) == 4 && parts[0] == "sects" && parts[2] == "members" {
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return "# Unknown sect\n\nNo sect exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		s, ok := GetSect(id)
		if !ok {
			return "# Unknown sect\n\nNo sect exists with ID " + strconv.FormatInt(id, 10) + ".\n"
		}
		off, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil || off < 0 {
			return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (sect list) or `sects/<id>`.\n"
		}
		return renderSectDetail(s, off)
	}
	return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (sect list) or `sects/<id>`.\n"
}

// renderSectListPage returns one page (50) of the sect directory. An
// offset past the end is an empty page with the total, not an error —
// and it says so, instead of the empty-collection text (UP-10).
func renderSectListPage(offset int64) string {
	list, total := ListSectsPaged(offset, 50)
	var b strings.Builder
	b.WriteString("# RealmCraft — Sects\n\n")
	b.WriteString("Sects are fellowships of cultivators. Found one with `CreateSect(name, motto)` (100 XP), join one, rise to Elder, and share sect-bound techniques.\n\n")
	b.WriteString("Showing " + strconv.Itoa(len(list)) + " of " + strconv.FormatInt(total, 10) + " sects.\n\n")
	if len(list) == 0 {
		if total == 0 {
			b.WriteString("No sects yet. The mountain waits for its first banner.\n")
		} else {
			b.WriteString("No sects on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " sects. First page: `sects`.\n")
		}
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
	if offset > 0 {
		prev := offset - 50
		if prev < 0 {
			prev = 0
		}
		b.WriteString("\nPrevious page: `sects/page/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(list)) < total {
		b.WriteString("\nNext page: `sects/page/" + strconv.FormatInt(offset+50, 10) + "`.\n")
	}
	return b.String()
}

// renderSectDetail renders one sect with one page (50) of its members in
// join order (UP-10: the old code ranged the members map, whose order is
// unspecified). An offset past the end is an empty member page with the
// total, not the empty-sect text.
func renderSectDetail(s types.Sect, offset int64) string {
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
	members, total := ListMembersPaged(s.ID, offset, 50)
	b.WriteString("Showing " + strconv.Itoa(len(members)) + " of " + strconv.FormatInt(total, 10) + " members.\n\n")
	if len(members) == 0 {
		if total == 0 {
			b.WriteString("No members. The banner stands alone.\n")
		} else {
			b.WriteString("No members on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " members. First page: `sects/" +
				strconv.FormatInt(s.ID, 10) + "`.\n")
		}
	} else {
		for _, m := range members {
			b.WriteString("- `" + rules.SanitizeRender(m.Addr.String()) + "` — " + RankName(m.Rank) +
				" — contributed " + strconv.FormatInt(m.Contribution, 10) + " XP\n")
		}
		if offset > 0 {
			prev := offset - 50
			if prev < 0 {
				prev = 0
			}
			b.WriteString("\nPrevious page: `sects/" + strconv.FormatInt(s.ID, 10) + "/members/" + strconv.FormatInt(prev, 10) + "`.\n")
		}
		if offset+int64(len(members)) < total {
			b.WriteString("\nNext page: `sects/" + strconv.FormatInt(s.ID, 10) + "/members/" + strconv.FormatInt(offset+50, 10) + "`.\n")
		}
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
