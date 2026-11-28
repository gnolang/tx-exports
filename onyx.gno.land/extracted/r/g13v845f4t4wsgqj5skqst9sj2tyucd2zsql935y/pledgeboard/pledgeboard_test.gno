package pledgeboard

import (
	"strings"
	"testing"
)

// Test users: throwaway testnet-only keys created locally with gnokey
// (see BUILD-LOG.md). Only their public addresses are used here.
var (
	alice = address("g1q4t8mpccue9c9hmsfk907l2k039qzw6n8h63a2")
	bob   = address("g1ck7xrvmyjdgmcsvsjgmw6wv0v2empw40d970w7")
	carol = address("g1rj42gzg5arlp7qlcrfz28hqparc92zrn85yh9j")
)

func TestMakePledge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := MakePledge(cross(cur), "I will ship my hackathon project before the deadline", 1000)
	if id != 1 {
		t.Fatalf("expected first pledge ID 1, got %d", id)
	}
	if PledgeCount() != 1 {
		t.Fatalf("expected pledge count 1, got %d", PledgeCount())
	}
	if IsDone(id) {
		t.Fatalf("new pledge must not be done")
	}
	p := findPledge(id)
	if p.Author != alice {
		t.Fatalf("expected author alice, got %s", p.Author.String())
	}
	if p.Deadline != p.CreatedAt+1000 {
		t.Fatalf("expected deadline = created+1000, got %d vs %d", p.Deadline, p.CreatedAt)
	}
}

func TestCompletePledge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := MakePledge(cross(cur), "I will run 5k every morning this week", 500)
	CompletePledge(cross(cur), id)
	if !IsDone(id) {
		t.Fatalf("pledge should be done after CompletePledge")
	}
}

func TestSupportPledge(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := MakePledge(cross(cur), "I will learn Gno and deploy a realm", 500)
	testing.SetRealm(testing.NewUserRealm(bob))
	SupportPledge(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(carol))
	SupportPledge(cross(cur), id)
	if SupportCount(id) != 2 {
		t.Fatalf("expected 2 supporters, got %d", SupportCount(id))
	}
}

func TestRenderBoard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	MakePledge(cross(cur), "Render me on the board", 500)
	out := Render("")
	if !strings.Contains(out, "Tavern Pledge Board") {
		t.Fatalf("board render missing title:\n%s", out)
	}
	if !strings.Contains(out, "Render me on the board") {
		t.Fatalf("board render missing pledge text:\n%s", out)
	}
	detail := Render("pledge/1")
	if !strings.Contains(detail, "Supporters (0)") {
		t.Fatalf("detail render missing supporters section:\n%s", detail)
	}
	missing := Render("pledge/999")
	if !strings.Contains(missing, "not found") {
		t.Fatalf("expected not-found message, got:\n%s", missing)
	}
}

// NOTE on guard-rail (panic) tests: a panic raised inside a crossed
// realm call aborts the whole `gno test` VM run and cannot be caught
// with recover() in a unit test, so the panic cases are not part of
// this suite. They were verified one-by-one in scratch copies of
// this package (see BUILD-LOG.md, Fase 1):
//   - empty pledge text        -> "pledge text must not be empty"
//   - complete by non-author   -> "only the pledge author can complete it"
//   - author supports own      -> "you cannot support your own pledge"
//   - double support           -> "you already support this pledge"
