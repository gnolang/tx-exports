package realmledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

const (
	okPath   = "gno.land/r/example/app"
	okSource = "https://example.org/release"
	notUser  = "only user-call (maketx call) accepted"
	notOwner = "only the publisher of this project may do that"
)

func TestRegisterReturnsSequentialIDs(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 1, Register(cross(cur), "first"))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Register(cross(cur), "second"))
	uassert.True(t, projects[0].owner == alice && projects[1].owner == bob, "owners are the signers")
}

func TestRegisterNameValidation(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, name := range []string{"", "   ", " leading", "trailing ", strings.Repeat("x", 81), "line\nbreak", "tick`", "café"} {
		name := name
		uassert.AbortsContains(t, cur, "name must be", func() { Register(cross(cur), name) }, name)
	}
	uassert.Equal(t, 0, len(projects))
	uassert.Equal(t, 1, Register(cross(cur), strings.Repeat("x", 80)))
}

func TestRegisterNameIsUniquePerPublisher(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	Register(cross(cur), "Shared")
	uassert.AbortsContains(t, cur, "already registered", func() { Register(cross(cur), "Shared") })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 2, Register(cross(cur), "Shared"))
}

func TestRegisterPerPublisherLimit(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < maxPerPublisher; i++ {
		Register(cross(cur), "project "+strconv.Itoa(i))
	}
	uassert.AbortsContains(t, cur, "limit of 20 projects", func() { Register(cross(cur), "one too many") })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, maxPerPublisher+1, Register(cross(cur), "bob is unaffected"))
}

func TestRegisterWhenRegistryIsFull(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	projects = make([]project, maxProjects)
	uassert.AbortsContains(t, cur, "registry is full", func() { Register(cross(cur), "late") })
	uassert.Equal(t, maxProjects, len(projects))
}

func TestOnlyDirectUserCallsAreAccepted(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "direct")
	Publish(cross(cur), id, "v1", okPath, okSource, "note")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/forwarder"))
	uassert.AbortsWithMessage(t, cur, notUser, func() { Register(cross(cur), "forwarded") })
	uassert.AbortsWithMessage(t, cur, notUser, func() { Publish(cross(cur), id, "v2", okPath, okSource, "note") })
	uassert.AbortsWithMessage(t, cur, notUser, func() { Retire(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, notUser, func() { Replace(cross(cur), id, id+1) })
	uassert.Equal(t, 1, len(projects))
	uassert.Equal(t, 1, len(projects[0].notices))
	uassert.False(t, projects[0].retired, "forwarded call must not retire")
}

func TestUnknownProjectID(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, id := range []int{-1, 0, 1} {
		id := id
		uassert.AbortsWithMessage(t, cur, "unknown project ID", func() { Publish(cross(cur), id, "v1", okPath, okSource, "note") })
		uassert.AbortsWithMessage(t, cur, "unknown project ID", func() { Retire(cross(cur), id) })
		uassert.AbortsWithMessage(t, cur, "unknown project ID", func() { Replace(cross(cur), id, 2) })
	}
}

func TestOnlyThePublisherMayChangeAProject(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "mine")
	Register(cross(cur), "also mine")
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, notOwner, func() { Publish(cross(cur), id, "v1", okPath, okSource, "note") })
	uassert.AbortsWithMessage(t, cur, notOwner, func() { Retire(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, notOwner, func() { Replace(cross(cur), id, 2) })
	uassert.Equal(t, 0, len(projects[0].notices))
	uassert.False(t, projects[0].retired, "outsider must not retire")
	uassert.Equal(t, 0, projects[0].replacement)
}

func TestPublishFieldValidation(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "fields")
	cases := []struct {
		name, version, path, source, note, want string
	}{
		{"empty version", "", okPath, okSource, "note", "version must be"},
		{"long version", strings.Repeat("v", 41), okPath, okSource, "note", "version must be"},
		{"backtick in version", "v`1", okPath, okSource, "note", "version must be"},
		{"padded version", " v1", okPath, okSource, "note", "version must be"},
		{"trailing space in version", "v1 ", okPath, okSource, "note", "version must be"},
		{"path in another namespace", "v1", "gno.land/p/a/b", okSource, "note", "realm path"},
		{"path with prefix only", "v1", "gno.land/r/", okSource, "note", "realm path"},
		{"path that closes a link", "v1", "gno.land/r/a/)bad", okSource, "note", "realm path"},
		{"path with userinfo", "v1", "gno.land/r/a@b", okSource, "note", "realm path"},
		{"path too long", "v1", "gno.land/r/" + strings.Repeat("x", 150), okSource, "note", "realm path"},
		{"plain http source", "v1", okPath, "http://example.org", "note", "source must be"},
		{"source with userinfo look-alike", "v1", okPath, "https://gno.land@evil.example/x", "note", "source must be"},
		{"source with scheme only", "v1", okPath, "https://", "note", "source must be"},
		{"source that closes a link", "v1", okPath, "https://a.example/) [bad](https://evil.example", "note", "source must be"},
		{"source with backslash", "v1", okPath, "https://a.example/\\evil", "note", "source must be"},
		{"source with newline", "v1", okPath, "https://a.example/\nx", "note", "source must be"},
		{"source too long", "v1", okPath, "https://" + strings.Repeat("x", 193), "note", "source must be"},
		{"empty note", "v1", okPath, okSource, "", "note must be"},
		{"padded note", "v1", okPath, okSource, " note", "note must be"},
		{"long note", "v1", okPath, okSource, strings.Repeat("n", 281), "note must be"},
		{"multi-line note", "v1", okPath, okSource, "a\nb", "note must be"},
		{"backtick in note", "v1", okPath, okSource, "a`b", "note must be"},
	}
	for _, c := range cases {
		c := c
		uassert.AbortsContains(t, cur, c.want, func() { Publish(cross(cur), id, c.version, c.path, c.source, c.note) }, c.name)
	}
	uassert.Equal(t, 0, len(projects[0].notices))
	Publish(cross(cur), id, strings.Repeat("v", 40), "gno.land/r/"+strings.Repeat("x", 149), "https://"+strings.Repeat("x", 192), strings.Repeat("n", 280))
	uassert.Equal(t, 1, len(projects[0].notices))
}

func TestPublishRejectsDuplicateVersion(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "versions")
	Publish(cross(cur), id, "v1", okPath, okSource, "first")
	uassert.AbortsWithMessage(t, cur, "this version was already published", func() { Publish(cross(cur), id, "v1", okPath, okSource, "again") })
	Publish(cross(cur), id, "v2", okPath, okSource, "second")
	uassert.Equal(t, 2, len(projects[0].notices))
}

func TestPublishNoticeLimit(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "busy")
	for i := 0; i < maxNotices; i++ {
		Publish(cross(cur), id, "v"+strconv.Itoa(i), okPath, okSource, "release")
	}
	uassert.AbortsContains(t, cur, "limit of 50 notices", func() { Publish(cross(cur), id, "overflow", okPath, okSource, "release") })
	uassert.Equal(t, maxNotices, len(projects[0].notices))
}

func TestRetireIsPermanentAndKeepsHistory(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Register(cross(cur), "closing")
	Publish(cross(cur), id, "v1", okPath, okSource, "kept forever")
	Retire(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "the project is already retired", func() { Retire(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "the project is retired", func() { Publish(cross(cur), id, "v2", okPath, okSource, "late") })
	uassert.True(t, strings.Contains(Render("project/1"), "kept forever"), "history survives retirement")
	uassert.True(t, strings.Contains(Render("project/1"), "Retired"), "status is shown")
}

func TestReplaceLinksARetiredProjectToItsSuccessor(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	old := Register(cross(cur), "old")
	next := Register(cross(cur), "new")
	uassert.AbortsContains(t, cur, "retire the project", func() { Replace(cross(cur), old, next) })
	Retire(cross(cur), old)
	Replace(cross(cur), old, next)
	page := Render("project/1")
	uassert.True(t, strings.Contains(page, "successor: [Project 2]"), "project page links the successor")
	uassert.False(t, strings.Contains(page, "also retired"), "successor is active")
	uassert.True(t, strings.Contains(Render(""), "retired → [Project 2]"), "index links the successor")
	Retire(cross(cur), next)
	uassert.True(t, strings.Contains(Render("project/1"), "(also retired)"), "page flags a retired successor")
	uassert.AbortsWithMessage(t, cur, "a successor is already set", func() { Replace(cross(cur), old, next) })
}

func TestReplaceRules(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(alice))
	a := Register(cross(cur), "a")
	b := Register(cross(cur), "b")
	c := Register(cross(cur), "c")
	Retire(cross(cur), a)
	Retire(cross(cur), b)
	for _, successor := range []int{a, 0, -1, 99} {
		successor := successor
		uassert.AbortsContains(t, cur, "later project", func() { Replace(cross(cur), a, successor) })
	}
	uassert.AbortsContains(t, cur, "later project", func() { Replace(cross(cur), b, a) })
	uassert.AbortsContains(t, cur, "successor is retired", func() { Replace(cross(cur), a, b) })
	testing.SetRealm(testing.NewUserRealm(bob))
	d := Register(cross(cur), "d")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "same publisher", func() { Replace(cross(cur), a, d) })
	uassert.Equal(t, 0, projects[a-1].replacement)
	Replace(cross(cur), a, c)
	uassert.Equal(t, c, projects[a-1].replacement)
}
