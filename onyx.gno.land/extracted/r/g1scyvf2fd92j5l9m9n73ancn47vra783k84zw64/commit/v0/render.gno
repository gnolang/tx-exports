package commit

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const listLimit = 20

// webPath is this realm's gnoweb path, e.g. "/r/<addr>/commit/v0". It is read
// at deploy time so links work under whatever address deploys the realm.
var webPath string

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render shows the newest groups at "" and one group at "<id>".
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || !groups.Has(key(id)) {
		return "# Group not found\n"
	}
	return renderGroup(mustGroup(id))
}

func renderHome() string {
	out := "# commit\n\nStake GNOT with friends and keep a habit.\n\n"
	if lastID == 0 {
		return out + "No groups yet.\n"
	}
	now := time.Now().Unix()
	out += "## Newest groups\n\n"
	groups.ReverseIterateByOffset(0, listLimit, func(_ string, v any) bool {
		g := v.(*group)
		out += "- [#" + strconv.Itoa(g.id) + "](" + link(g.id) + ") " +
			sanitize.InlineText(g.name) + " · " + g.status(now) +
			" · pot " + formatGNOT(g.pot()) + "\n"
		return false
	})
	return out
}

func renderGroup(g *group) string {
	now := time.Now().Unix()
	status := g.status(now)

	out := "# " + sanitize.InlineText(g.name) + "\n\n"
	out += "- Status: **" + status + "**\n"
	out += "- Stake: " + formatGNOT(g.stake) + " each\n"
	out += "- Pot: " + formatGNOT(g.pot()) + "\n"
	out += "- Joining closes: " + formatTime(g.startAt) + "\n"
	out += "- Ends: " + formatTime(g.endAt) + "\n\n"
	out += "## Members\n\n"
	for _, m := range g.members {
		state := "invited"
		switch {
		case m.refunded:
			state = "refunded"
		case m.joined:
			state = "staked"
		}
		out += "- " + m.addr.String() + " · " + state + "\n"
	}
	return out
}

// link is the gnoweb path to a group page, derived from this realm's path.
func link(id int) string {
	return webPath + ":" + strconv.Itoa(id)
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006 15:04 UTC")
}

func formatGNOT(ugnot int64) string {
	s := strconv.FormatInt(ugnot/1000000, 10)
	if rem := ugnot % 1000000; rem != 0 {
		frac := strconv.FormatInt(1000000+rem, 10)[1:]
		s += "." + strings.TrimRight(frac, "0")
	}
	return s + " GNOT"
}
