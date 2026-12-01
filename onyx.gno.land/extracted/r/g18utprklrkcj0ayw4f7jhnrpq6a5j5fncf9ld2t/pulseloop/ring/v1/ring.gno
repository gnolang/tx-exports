// Package ring is a webring for Gno realms.
//
// A realm joins by calling Join from its own code, then adds Footer to its
// Render output to link to its two neighbours. A realm that is already deployed
// can be listed by the address that owns its path, using Add; it is then linked
// to by its neighbours but does not link back.
//
// One admin can remove members, to deal with spam.
package ring

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	admin = address("g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t")

	realmPrefix = "gno.land/r/"

	maxMembers        = 200
	maxListedPerOwner = 3
	maxTitle          = 40
	maxPath           = 128
	pageSize          = 50
)

type member struct {
	path   string
	title  string
	listed bool // added with Add, not by the realm's own code
}

var (
	// members is kept in join order. The last member links back to the first.
	members []member
	// removed holds the paths the admin has removed. They cannot come back
	// until restored.
	removed = map[string]bool{}
)

// Join adds the calling realm to the loop, or updates its title.
// The path comes from the VM, so no realm can join on behalf of another.
func Join(cur realm, title string) {
	path := cur.Previous().PkgPath()
	if !strings.HasPrefix(path, realmPrefix) {
		panic("only a realm can join: call Join from your realm's code")
	}
	put(path, checkTitle(title), false)
}

// Leave removes the calling realm from the loop.
func Leave(cur realm) {
	drop(cur.Previous().PkgPath())
}

// Add lists a realm under the caller's own address, without any code in that
// realm. The ring does not check that anything is deployed at path.
func Add(cur realm, path, title string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Add directly from your account")
	}
	checkOwnPath(prev.Address(), path)
	title = checkTitle(title)

	if i := indexOf(path); i >= 0 {
		if !members[i].listed {
			panic("this realm joined with its own code")
		}
	} else if listedUnder(prev.Address()) >= maxListedPerOwner {
		panic("an address can list at most " + strconv.Itoa(maxListedPerOwner) + " realms")
	}
	put(path, title, true)
}

// Drop removes a realm under the caller's own address, however it joined.
func Drop(cur realm, path string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Drop directly from your account")
	}
	checkOwnPath(prev.Address(), path)
	drop(path)
}

// Remove takes a realm out of the loop and keeps it out. Admin only.
func Remove(cur realm, path string) {
	assertAdmin(cur.Previous().Address())
	removed[path] = true
	if indexOf(path) >= 0 {
		drop(path)
	}
}

// Restore lets a removed realm join again. Admin only.
func Restore(cur realm, path string) {
	assertAdmin(cur.Previous().Address())
	delete(removed, path)
}

// Size returns the number of members.
func Size() int {
	return len(members)
}

// Has reports whether path is in the loop.
func Has(path string) bool {
	return indexOf(path) >= 0
}

// List returns up to limit members in ring order, starting at offset, for
// programs to read. Each line is: path, tab, title, tab, "code" or "listed".
func List(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > pageSize {
		limit = pageSize
	}
	var out strings.Builder
	for i := offset; i < len(members) && i < offset+limit; i++ {
		m := members[i]
		kind := "code"
		if m.listed {
			kind = "listed"
		}
		out.WriteString(m.path + "\t" + m.title + "\t" + kind + "\n")
	}
	return out.String()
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

// Render lists the members, pageSize at a time. path is the page number.
func Render(path string) string {
	page := 1
	if n, err := strconv.Atoi(path); err == nil && n > 1 && n <= maxMembers {
		page = n
	}
	start := (page - 1) * pageSize

	var out strings.Builder
	out.WriteString("# PulseLoop\n\nMembers: " + strconv.Itoa(len(members)) + "\n\n")
	for i := start; i < len(members) && i < start+pageSize; i++ {
		out.WriteString("- " + link(members[i]))
		if members[i].listed {
			out.WriteString(" (listed by owner)")
		}
		out.WriteString("\n")
	}
	if start+pageSize < len(members) {
		out.WriteString("\n[Next page](" + selfLink + ":" + strconv.Itoa(page+1) + ")\n")
	}
	return out.String()
}

const selfLink = "/r/g18utprklrkcj0ayw4f7jhnrpq6a5j5fncf9ld2t/pulseloop/ring/v1"

func put(path, title string, listed bool) {
	if removed[path] {
		panic("this realm was removed by the admin")
	}
	if i := indexOf(path); i >= 0 {
		members[i].title = title
		members[i].listed = listed
		return
	}
	if len(members) >= maxMembers {
		panic("the loop is full")
	}
	members = append(members, member{path: path, title: title, listed: listed})
}

func drop(path string) {
	i := indexOf(path)
	if i < 0 {
		panic("not a member")
	}
	members = append(members[:i], members[i+1:]...)
}

func indexOf(path string) int {
	for i := range members {
		if members[i].path == path {
			return i
		}
	}
	return -1
}

func listedUnder(owner address) int {
	prefix := realmPrefix + owner.String() + "/"
	n := 0
	for i := range members {
		if members[i].listed && strings.HasPrefix(members[i].path, prefix) {
			n++
		}
	}
	return n
}

func assertAdmin(caller address) {
	if caller != admin {
		panic("admin only")
	}
}

// checkOwnPath panics unless path is a well formed realm path under owner's
// address. The path ends up in markdown links, so only the characters a
// package path may contain are accepted.
func checkOwnPath(owner address, path string) {
	prefix := realmPrefix + owner.String() + "/"
	if !strings.HasPrefix(path, prefix) || len(path) > maxPath {
		panic("path must start with " + prefix + " and be at most " + strconv.Itoa(maxPath) + " bytes")
	}
	for _, part := range strings.Split(path[len(prefix):], "/") {
		if part == "" {
			panic("path has an empty part")
		}
		for _, c := range part {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
				panic("path may only use a to z, 0 to 9, _ and /")
			}
		}
	}
}

func checkTitle(title string) string {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitle {
		panic("title must be 1 to " + strconv.Itoa(maxTitle) + " bytes")
	}
	for _, c := range title {
		if c < ' ' || c == 0x7f {
			panic("title must not contain control characters")
		}
	}
	return title
}

func link(m member) string {
	url := strings.TrimPrefix(m.path, "gno.land")
	return "[" + sanitize.InlineText(m.title) + "](" + url + ")"
}
