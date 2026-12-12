package tinker

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb pages. No wallet needed.
//
//	""               home: what Tinker is, totals, top streaks, newest ships
//	squad/<id>       members with today's state, shared streak, latest logs
//	u/<address>      a builder's profile
//	ship/<id>        one ship: paths, lines, confirmers, link to the code
//	pass/<address>   the builder's Tinker Pass as an SVG
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "squad/"):
		return renderSquad(strings.TrimPrefix(path, "squad/"))
	case strings.HasPrefix(path, "u/"):
		return renderUser(strings.TrimPrefix(path, "u/"))
	case strings.HasPrefix(path, "ship/"):
		return renderShip(strings.TrimPrefix(path, "ship/"))
	case strings.HasPrefix(path, "pass/"):
		return renderPass(strings.TrimPrefix(path, "pass/"))
	}
	return notFound()
}

func notFound() string {
	return "# Not found\n\n[Back to Tinker](" + realmLink + ")\n"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Tinker\n\n")
	sb.WriteString("Proof of ship for Gno builders. Small squads keep each other shipping, ")
	sb.WriteString("every deploy becomes a ship the squad confirms, and any realm can read the record.\n\n")
	sb.WriteString(ufmt.Sprintf("**%d** confirmed ships · **%d** builders · **%d** squads\n\n",
		totalShips, builders.Size(), squads.Size()))

	sb.WriteString("## Top streaks\n\n")
	top := topStreaks(topStreaksOnHome)
	if len(top) == 0 {
		sb.WriteString("No streaks yet. Post today's log to start one.\n\n")
	} else {
		for i, b := range top {
			sb.WriteString(ufmt.Sprintf("%d. %s, %s\n", i+1, userLink(b.Addr), days(liveStreak(b.Streak, b.LastLogDay, today()))))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Newest ships\n\n")
	n := 0
	confirmed.ReverseIterate("", "", func(_ string, v any) bool {
		sh, ok := getShip(v.(seqid.ID))
		if !ok {
			return false
		}
		sb.WriteString(ufmt.Sprintf("- %s by %s\n", shipLink(sh), userLink(sh.Builder)))
		n++
		return n >= 10
	})
	if n == 0 {
		sb.WriteString("No confirmed ships yet.\n")
	}
	return sb.String()
}

func renderSquad(idStr string) string {
	id, ok := parseID(idStr)
	if !ok {
		return notFound()
	}
	s, ok := getSquad(id)
	if !ok {
		return notFound()
	}
	day := today()

	var sb strings.Builder
	sb.WriteString("# " + sanitize.InlineText(s.Name) + "\n\n")
	if len(s.Members) == 0 {
		sb.WriteString("This squad is closed.\n\n")
	}
	sb.WriteString(ufmt.Sprintf("Shared streak: **%s** (best %d) · %d of %d members\n\n",
		days(liveStreak(s.Streak, s.LastFullDay, day)), s.BestStreak, len(s.Members), MaxMembers))

	sb.WriteString("## Today\n\n")
	for _, m := range s.Members {
		label := memberState(m, day)
		owner := ""
		if m == s.Owner {
			owner = " (owner)"
		}
		sb.WriteString(ufmt.Sprintf("- %s%s: %s\n", userLink(m), owner, label))
	}
	sb.WriteString("\n## Latest logs\n\n")

	prefix := idKey(s.ID) + ":"
	n := 0
	squadFeed.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		l, ok := getLog(v.(seqid.ID))
		if !ok {
			return false
		}
		sb.WriteString(renderLogLine(l))
		n++
		return n >= feedPageSize
	})
	if n == 0 {
		sb.WriteString("No logs yet.\n")
	}
	return sb.String()
}

func renderLogLine(l *Log) string {
	mark := ""
	if l.ShipID != 0 {
		if sh, ok := getShip(l.ShipID); ok {
			switch {
			case sh.Confirmed:
				mark = " · ship " + shipLink(sh) + ", confirmed"
			case sh.Pending:
				mark = " · ship " + shipLink(sh) + ", waiting for approval"
			default:
				mark = " · ship " + shipLink(sh)
			}
		}
	}
	return ufmt.Sprintf("- %s, day %s: %s (%d confirms)%s\n",
		userLink(l.Author), itoa64(l.Day), sanitize.InlineText(l.Text), l.Confirmers.Size(), mark)
}

// memberState is the label the squad page shows for one member today.
func memberState(m address, day int64) string {
	v := logByDay.Get(dayKey(m, day))
	if v == nil {
		return "quiet"
	}
	l, ok := getLog(v.(seqid.ID))
	if !ok || l.ShipID == 0 {
		return "logged today"
	}
	sh, ok := getShip(l.ShipID)
	if ok && sh.Pending {
		return "waiting for approval"
	}
	return "shipped today"
}

func renderUser(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return notFound()
	}
	var sb strings.Builder
	sb.WriteString("# Builder " + addr.String() + "\n\n")
	b, ok := getBuilder(addr)
	if !ok {
		sb.WriteString("Not on Tinker yet.\n")
		return sb.String()
	}
	sb.WriteString(ufmt.Sprintf("- Streak: **%s** (best %d)\n", days(liveStreak(b.Streak, b.LastLogDay, today())), b.BestStreak))
	sb.WriteString(ufmt.Sprintf("- Confirmed ships: **%d**\n", b.Ships))
	if b.PassLevel > 0 {
		sb.WriteString(ufmt.Sprintf("- Tinker Pass: level %d\n", b.PassLevel))
	} else {
		sb.WriteString("- Tinker Pass: not yet, it lands with the first confirmed ship\n")
	}
	if b.SquadID != 0 {
		if s, ok := getSquad(b.SquadID); ok {
			sb.WriteString("- Squad: " + squadLink(s) + "\n")
		}
	}
	sb.WriteString("\n## Ships\n\n")
	paths := ShipsOf(addr, 0, 20)
	if len(paths) == 0 {
		sb.WriteString("No confirmed ships yet.\n")
	}
	for _, p := range paths {
		sb.WriteString("- " + codeLink(p) + "\n")
	}
	return sb.String()
}

func renderShip(idStr string) string {
	id, ok := parseID(idStr)
	if !ok {
		return notFound()
	}
	sh, ok := getShip(id)
	if !ok {
		return notFound()
	}
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Ship %d\n\n", uint64(sh.ID)))
	sb.WriteString("- Package: " + codeLink(sh.PkgPath) + "\n")
	if sh.PrevPath != "" {
		sb.WriteString("- Previous version: " + codeLink(sh.PrevPath) + "\n")
	} else {
		sb.WriteString("- First version\n")
	}
	sb.WriteString(ufmt.Sprintf("- Lines: +%d / -%d\n", sh.Added, sh.Removed))
	sb.WriteString(ufmt.Sprintf("- Deploy height: %s\n", itoa64(sh.DeployHeight)))
	sb.WriteString("- Builder: " + userLink(sh.Builder) + "\n")
	switch {
	case sh.Confirmed:
		sb.WriteString("- Status: confirmed\n")
	case sh.Pending:
		sb.WriteString("- Status: waiting for approval\n")
	default:
		sb.WriteString("- Status: waiting for squad confirms\n")
	}
	if l, ok := getLog(sh.LogID); ok {
		sb.WriteString("\n## Confirmed by\n\n")
		if l.Confirmers.Size() == 0 {
			sb.WriteString("Nobody yet.\n")
		}
		l.Confirmers.Iterate("", "", func(k string, _ any) bool {
			sb.WriteString("- " + userLink(address(k)) + "\n")
			return false
		})
	}
	return sb.String()
}

// topStreaks returns up to n builders with the highest live streak.
func topStreaks(n int) []*Builder {
	day := today()
	top := []*Builder{}
	builders.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Builder)
		st := liveStreak(b.Streak, b.LastLogDay, day)
		if st == 0 {
			return false
		}
		i := len(top)
		for i > 0 && liveStreak(top[i-1].Streak, top[i-1].LastLogDay, day) < st {
			i--
		}
		if i >= n {
			return false
		}
		top = append(top, nil)
		copy(top[i+1:], top[i:])
		top[i] = b
		if len(top) > n {
			top = top[:n]
		}
		return false
	})
	return top
}

func parseID(s string) (seqid.ID, bool) {
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil || n == 0 {
		return 0, false
	}
	return seqid.ID(n), true
}

func userLink(a address) string {
	return "[" + shortAddr(a) + "](" + realmLink + ":u/" + a.String() + ")"
}

func squadLink(s *Squad) string {
	return ufmt.Sprintf("[%s](%s:squad/%d)", sanitize.InlineText(s.Name), realmLink, uint64(s.ID))
}

func shipLink(sh *Ship) string {
	return ufmt.Sprintf("[%s](%s:ship/%d)", sanitize.InlineText(sh.PkgPath), realmLink, uint64(sh.ID))
}

// codeLink points at the package's source on gnoweb.
func codeLink(pkgPath string) string {
	return "[" + sanitize.InlineText(pkgPath) + "](" + sanitize.URL(strings.TrimPrefix(pkgPath, "gno.land")) + ")"
}

func days(n int) string {
	if n == 1 {
		return "1 day"
	}
	return ufmt.Sprintf("%d days", n)
}
