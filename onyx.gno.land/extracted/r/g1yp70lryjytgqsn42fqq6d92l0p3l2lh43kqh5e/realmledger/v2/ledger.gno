package realmledger

import (
	"chain"
	"strconv"
	"strings"
)

const (
	baseURL = "/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger/v2"

	maxProjects     = 500
	maxPerPublisher = 20
	maxNotices      = 50
	maxName         = 80
	maxVersion      = 40
	maxPath         = 160
	maxSource       = 200
	maxNote         = 280

	errNotUserCall = "only user-call (maketx call) accepted"
)

type notice struct {
	version string
	path    string
	source  string
	note    string
}

type project struct {
	name        string
	owner       address
	retired     bool
	replacement int
	notices     []notice
}

var projects []project

// validText accepts printable ASCII without backticks and without leading or
// trailing spaces, so publisher text can always be shown inside a Markdown code
// span and two names cannot differ only by padding.
func validText(s string, max int) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for _, c := range s {
		if c < 32 || c > 126 || c == '`' {
			return false
		}
	}
	return s == strings.TrimSpace(s)
}

// validLink accepts a URL-safe alphabet that cannot close a Markdown link or
// carry userinfo (no parentheses, brackets, spaces, backslashes or '@').
func validLink(s string, max int, prefix string) bool {
	if len(s) <= len(prefix) || len(s) > max || !strings.HasPrefix(s, prefix) {
		return false
	}
	for _, c := range s {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || strings.ContainsRune("-._~:/?#!$&'*+,;=%", c)) {
			return false
		}
	}
	return true
}

// lookup returns the project with the given ID.
func lookup(id int) *project {
	if id < 1 || id > len(projects) {
		panic("unknown project ID")
	}
	return &projects[id-1]
}

// ownedProject returns the project with the given ID if the transaction
// signer published it. Calls forwarded by another realm are rejected so a
// contract cannot publish on someone's behalf. The realm is the second
// parameter because a first realm parameter would make this a crossing function.
func ownedProject(id int, prev realm) *project {
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	p := lookup(id)
	if p.owner != prev.Address() {
		panic("only the publisher of this project may do that")
	}
	return p
}

// Register creates a project owned by the caller and returns its ID.
func Register(cur realm, name string) int {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(errNotUserCall)
	}
	owner := prev.Address()
	if !validText(name, maxName) {
		panic("name must be 1-80 printable ASCII characters without backticks")
	}
	if len(projects) >= maxProjects {
		panic("the registry is full")
	}
	owned := 0
	for _, p := range projects {
		if p.owner != owner {
			continue
		}
		if p.name == name {
			panic("this address already registered a project with that name")
		}
		owned++
	}
	if owned >= maxPerPublisher {
		panic("this address reached its limit of 20 projects")
	}
	projects = append(projects, project{name: name, owner: owner})
	id := len(projects)
	chain.Emit("ProjectRegistered", "id", strconv.Itoa(id), "publisher", owner.String())
	return id
}

// Publish appends a versioned notice to a project the caller owns.
func Publish(cur realm, id int, version, path, source, note string) {
	p := ownedProject(id, cur.Previous())
	switch {
	case p.retired:
		panic("the project is retired")
	case len(p.notices) >= maxNotices:
		panic("the project reached its limit of 50 notices")
	case !validText(version, maxVersion):
		panic("version must be 1-40 printable ASCII characters without backticks")
	case !validLink(path, maxPath, "gno.land/r/"):
		panic("realm path must start with gno.land/r/ and use URL-safe characters")
	case !validLink(source, maxSource, "https://"):
		panic("source must be an https:// link with URL-safe characters")
	case !validText(note, maxNote):
		panic("note must be 1-280 printable ASCII characters without backticks")
	}
	for _, n := range p.notices {
		if n.version == version {
			panic("this version was already published")
		}
	}
	p.notices = append(p.notices, notice{version: version, path: path, source: source, note: note})
	chain.Emit("NoticePublished", "project", strconv.Itoa(id), "version", version, "realm", path)
}

// Retire permanently closes a project to new notices. History stays readable.
func Retire(cur realm, id int) {
	p := ownedProject(id, cur.Previous())
	if p.retired {
		panic("the project is already retired")
	}
	p.retired = true
	chain.Emit("ProjectRetired", "id", strconv.Itoa(id))
}

// Replace permanently links a retired project to a later, active project by
// the same publisher.
func Replace(cur realm, id, successor int) {
	p := ownedProject(id, cur.Previous())
	if !p.retired {
		panic("retire the project before naming a successor")
	}
	if p.replacement != 0 {
		panic("a successor is already set")
	}
	if successor <= id || successor > len(projects) {
		panic("the successor must be a later project")
	}
	next := projects[successor-1]
	if next.owner != p.owner {
		panic("the successor must have the same publisher")
	}
	if next.retired {
		panic("the successor is retired")
	}
	p.replacement = successor
	chain.Emit("SuccessorSet", "id", strconv.Itoa(id), "successor", strconv.Itoa(successor))
}
