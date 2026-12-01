// Package ring is a webring for Gno realms.
// A realm joins by calling Join from its own code, then adds Footer to its
// Render output to link to its two neighbours.
package ring

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	realmPrefix = "gno.land/r/"
	maxTitle    = 40
)

type member struct {
	path  string
	title string
}

// members is kept in join order. The last member links back to the first.
var members []member

// Join adds the calling realm to the loop, or updates its title.
// The path comes from the VM, so nobody can join on behalf of another realm.
func Join(cur realm, title string) {
	path := cur.Previous().PkgPath()
	if !strings.HasPrefix(path, realmPrefix) {
		panic("only a realm can join: call Join from your realm's code")
	}
	title = checkTitle(title)

	if i := indexOf(path); i >= 0 {
		members[i].title = title
		return
	}
	members = append(members, member{path: path, title: title})
}

// Leave removes the calling realm from the loop.
func Leave(cur realm) {
	i := indexOf(cur.Previous().PkgPath())
	if i < 0 {
		panic("not a member")
	}
	members = append(members[:i], members[i+1:]...)
}

// Size returns the number of members.
func Size() int {
	return len(members)
}

// Footer returns markdown linking to the neighbours of the member at path.
// It returns an empty string if path is not a member.
func Footer(path string) string {
	i := indexOf(path)
	if i < 0 {
		return ""
	}
	out := "\n\n---\n\n**PulseLoop**"
	n := len(members)
	if n == 1 {
		return out + ": you are the first member."
	}
	prev := members[(i+n-1)%n]
	next := members[(i+1)%n]
	return out + " | previous: " + link(prev) + " | next: " + link(next)
}

// Render lists the members of the loop.
func Render(_ string) string {
	out := "# PulseLoop\n\nMembers: " + strconv.Itoa(len(members)) + "\n\n"
	for _, m := range members {
		out += "- " + link(m) + "\n"
	}
	return out
}

func indexOf(path string) int {
	for i, m := range members {
		if m.path == path {
			return i
		}
	}
	return -1
}

func checkTitle(title string) string {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitle {
		panic("title must be 1 to " + strconv.Itoa(maxTitle) + " bytes")
	}
	return title
}

func link(m member) string {
	url := strings.TrimPrefix(m.path, "gno.land")
	return "[" + sanitize.InlineText(m.title) + "](" + url + ")"
}
