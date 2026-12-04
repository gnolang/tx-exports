package realmledger

import (
	"errors"
	"strings"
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

const baseURL = "/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger"

func validLink(s string, max int, prefix string) bool {
	if len(s) <= len(prefix) || len(s) > max || !strings.HasPrefix(s, prefix) {
		return false
	}
	for _, c := range s {
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || strings.ContainsRune("-._~:/?#@!$&'*+,;=%", c)) {
			return false
		}
	}
	return true
}

func validText(s string, max int) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for _, c := range s {
		if c < 32 || c > 126 || c == '`' {
			return false
		}
	}
	return strings.TrimSpace(s) != ""
}

func Register(cur realm, name string) (int, error) {
	if !cur.Previous().IsUserCall() {
		return 0, errors.New("direct user call required")
	}
	if !validText(name, 80) || len(projects) >= 500 {
		return 0, errors.New("invalid name or registry full")
	}
	owner := cur.Previous().Address()
	for _, p := range projects {
		if p.owner == owner && p.name == name {
			return 0, errors.New("project already registered by this address")
		}
	}
	projects = append(projects, project{name: name, owner: owner})
	return len(projects), nil
}

func Publish(cur realm, id int, version, path, source, note string) error {
	if !cur.Previous().IsUserCall() || id < 1 || id > len(projects) {
		return errors.New("invalid project or caller")
	}
	p := &projects[id-1]
	if p.owner != cur.Previous().Address() || p.retired {
		return errors.New("not the active project owner")
	}
	if len(p.notices) >= 50 || !validText(version, 40) || !validLink(path, 160, "gno.land/r/") || !validLink(source, 200, "https://") || !validText(note, 280) {
		return errors.New("invalid notice or project is full")
	}
	for _, n := range p.notices {
		if n.version == version {
			return errors.New("version already published")
		}
	}
	p.notices = append(p.notices, notice{version: version, path: path, source: source, note: note})
	return nil
}

func Retire(cur realm, id int) error {
	if !cur.Previous().IsUserCall() || id < 1 || id > len(projects) {
		return errors.New("invalid project or caller")
	}
	p := &projects[id-1]
	if p.owner != cur.Previous().Address() || p.retired {
		return errors.New("not the active project owner")
	}
	p.retired = true
	return nil
}

func Replace(cur realm, id, replacement int) error {
	if !cur.Previous().IsUserCall() || id < 1 || id > len(projects) || replacement <= id || replacement > len(projects) {
		return errors.New("invalid project or replacement")
	}
	p := &projects[id-1]
	next := &projects[replacement-1]
	if p.owner != cur.Previous().Address() || next.owner != p.owner || !p.retired || next.retired || p.replacement != 0 {
		return errors.New("replacement requires the same owner, a retired project and an active successor")
	}
	p.replacement = replacement
	return nil
}
