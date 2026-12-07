package susucircle

import (
	"strings"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v0"
	"gno.land/r/sys/users"
)

// webPath is this realm's path as gnoweb serves it, e.g.
// "/r/g1.../susucircle". It is filled in once at deploy time.
var webPath string

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// shortAddr turns g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz into g1zhfy…fgxz.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// who renders a member as a link to their SusuCircle page, labelled with
// their registered gno.land username when they have one.
func who(a address) string {
	return "[" + label(a) + "](" + webPath + ":u/" + a.String() + ")"
}

// label is "@username" for registered users, a short address otherwise.
func label(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return "@" + susu.EscapeMarkdown(u.Name())
	}
	return shortAddr(a)
}

// circleLink renders a circle's (escaped) name as a link to its page.
func circleLink(c *circle) string {
	return "[" + susu.EscapeMarkdown(c.name) + "](" + webPath + ":c/" + c.num() + ")"
}

// actionLink points at gnoweb's transaction helper for one of our
// functions, pre-filling its arguments. send, when non-empty, pre-fills the
// coins to attach (e.g. "1000000ugnot").
func actionLink(label, fn string, send string, args ...string) string {
	q := webPath + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		q += "&" + args[i] + "=" + args[i+1]
	}
	if send != "" {
		q += "&.send=" + send
	}
	return "[" + label + "](" + q + ")"
}
