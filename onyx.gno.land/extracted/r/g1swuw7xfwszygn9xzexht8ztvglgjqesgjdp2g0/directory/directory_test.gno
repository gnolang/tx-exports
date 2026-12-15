package directory

import (
	"strings"
	"testing"

	"gno.land/p/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/wire"
	"gno.land/p/nt/avl/v0"
)

const (
	testAdmin = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testAlice = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	testBob   = address("g1w4ek2u33ta047h6lta047h6lta047h6l9wm5sx")
)

func resetState(newAdmin address) {
	admin = newAdmin
	realms = *avl.NewTree()
}

func assertPanicsWith(t *testing.T, want string, fn func()) {
	t.Helper()
	var recovered any
	revived := revive(func() {
		defer func() {
			recovered = recover()
		}()
		fn()
	})
	r := recovered
	if r == nil {
		r = revived
	}
	if r == nil {
		t.Fatalf("expected panic %q, did not panic", want)
	}
	got := ""
	switch v := r.(type) {
	case string:
		got = v
	case error:
		got = v.Error()
	default:
		t.Fatalf("unexpected panic type %T (%v)", r, r)
	}
	if !strings.Contains(got, want) {
		t.Fatalf("panic %q does not contain %q", got, want)
	}
}

func TestRegisterAndQuery(cur realm, t *testing.T) {
	resetState(testAdmin)

	schema := wire.SchemaJSON("1.0.0", wire.Event("Roll", wire.Field("player", "address")))

	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Register(cur, "gno.land/r/alice/dice", "Tavern Dice", "GAMING", "1.0.0", "https://github.com/alice/dice", schema)
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testBob))
	func(cur realm) {
		Register(cur, "gno.land/r/bob/swap", "Oak Swap", "defi", "", "", "")
		Register(cur, "gno.land/r/bob/misc", "Misc Tool", "unknown-cat", "0.2.0", "", "")
	}(cross(cur))

	if Count() != 3 {
		t.Fatalf("Count() = %d, want 3", Count())
	}
	if !Has("gno.land/r/alice/dice") {
		t.Fatal("expected alice/dice to be registered")
	}

	got := Get("gno.land/r/alice/dice")
	if got.Owner != testAlice || got.Category != "gaming" || got.Verified {
		t.Fatalf("unexpected entry: %+v", got)
	}

	swap := Get("gno.land/r/bob/swap")
	if swap.Version != "0.1.0" {
		t.Fatalf("default Version = %q, want 0.1.0", swap.Version)
	}

	misc := Get("gno.land/r/bob/misc")
	if misc.Category != "other" {
		t.Fatalf("normalized Category = %q, want other", misc.Category)
	}

	all := List(0, 10)
	if len(all) != 3 {
		t.Fatalf("List len = %d, want 3", len(all))
	}
	if all[0].PkgPath != "gno.land/r/alice/dice" {
		t.Fatalf("unexpected first entry %q", all[0].PkgPath)
	}

	gaming := ListByCategory("gaming", 0, 10)
	if len(gaming) != 1 || gaming[0].PkgPath != "gno.land/r/alice/dice" {
		t.Fatalf("unexpected gaming list: %+v", gaming)
	}

	// Non-owner cannot update alice's entry.
	testing.SetRealm(testing.NewUserRealm(testBob))
	assertPanicsWith(t, "unauthorized", func() {
		func(cur realm) {
			Register(cur, "gno.land/r/alice/dice", "Hijacked", "gaming", "2.0.0", "", "")
		}(cross(cur))
	})

	// Owner can update alice's entry.
	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Register(cur, "gno.land/r/alice/dice", "Tavern Dice v2", "gaming", "1.1.0", "https://github.com/alice/dice", schema)
	}(cross(cur))

	updated := Get("gno.land/r/alice/dice")
	if updated.Name != "Tavern Dice v2" || updated.Version != "1.1.0" {
		t.Fatalf("entry not updated: %+v", updated)
	}
}

func TestUpdateEventsVerifyAndAdminTransfer(cur realm, t *testing.T) {
	resetState(testAdmin)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Register(cur, "gno.land/r/alice/quest", "Quest Board", "social", "0.1.0", "", "")
		UpdateEvents(cur, "gno.land/r/alice/quest", "0.2.0", `{"events":[{"name":"QuestPosted"}]}`)
	}(cross(cur))

	got := Get("gno.land/r/alice/quest")
	if got.Version != "0.2.0" || !strings.Contains(got.EventsJSON, "QuestPosted") {
		t.Fatalf("UpdateEvents failed: %+v", got)
	}

	// Non-admin cannot verify.
	testing.SetRealm(testing.NewUserRealm(testAlice))
	assertPanicsWith(t, "admin only", func() {
		func(cur realm) {
			SetVerified(cur, "gno.land/r/alice/quest", true, "sha256:abc")
		}(cross(cur))
	})

	// Admin verifies entry.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	func(cur realm) {
		SetVerified(cur, "gno.land/r/alice/quest", true, "sha256:deadbeef")
	}(cross(cur))

	verified := Get("gno.land/r/alice/quest")
	if !verified.Verified || verified.VerifyHash != "sha256:deadbeef" {
		t.Fatalf("verify failed: %+v", verified)
	}

	// Transfer admin to Alice, then Bob fails, Alice succeeds.
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	func(cur realm) {
		TransferAdmin(cur, testAlice)
	}(cross(cur))

	if Admin() != testAlice {
		t.Fatalf("Admin() = %s, want %s", Admin(), testAlice)
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	assertPanicsWith(t, "admin only", func() {
		func(cur realm) {
			SetVerified(cur, "gno.land/r/alice/quest", false, "")
		}(cross(cur))
	})
}

func TestRemove(cur realm, t *testing.T) {
	resetState(testAdmin)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Register(cur, "gno.land/r/alice/tmp", "Temp", "other", "0.1.0", "", "")
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testBob))
	assertPanicsWith(t, "unauthorized", func() {
		func(cur realm) {
			Remove(cur, "gno.land/r/alice/tmp")
		}(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Remove(cur, "gno.land/r/alice/tmp")
	}(cross(cur))

	if Has("gno.land/r/alice/tmp") || Count() != 0 {
		t.Fatal("expected entry to be removed")
	}
}

func TestRenderAndWireSchema(cur realm, t *testing.T) {
	resetState(testAdmin)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	func(cur realm) {
		Register(cur, "gno.land/r/alice/dice", "Tavern Dice", "gaming", "1.0.0", "https://github.com/alice/dice", `{"events":[{"name":"Rolled"}]}`)
	}(cross(cur))

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	func(cur realm) {
		SetVerified(cur, "gno.land/r/alice/dice", true, "sha256:1234")
	}(cross(cur))

	home := Render("")
	if !strings.Contains(home, "# Cask Realm Directory") || !strings.Contains(home, "Tavern Dice") || !strings.Contains(home, "Verified") {
		t.Fatalf("unexpected home render:\n%s", home)
	}

	catView := Render("cat/defi")
	if !strings.Contains(catView, "No realms registered yet") {
		t.Fatalf("unexpected empty category render:\n%s", catView)
	}

	detail := Render("pkg/gno.land/r/alice/dice")
	if !strings.Contains(detail, "cask gen gno.land/r/alice/dice") || !strings.Contains(detail, "Rolled") {
		t.Fatalf("unexpected detail render:\n%s", detail)
	}

	missing := Render("pkg/gno.land/r/missing/realm")
	if !strings.Contains(missing, "Realm Not Found") {
		t.Fatalf("unexpected missing render:\n%s", missing)
	}

	schema := WireSchema()
	if !strings.Contains(schema, `"RealmRegistered"`) || !strings.Contains(schema, `"RealmVerified"`) {
		t.Fatalf("unexpected WireSchema: %s", schema)
	}
}

func TestValidationPanics(cur realm, t *testing.T) {
	resetState(testAdmin)
	testing.SetRealm(testing.NewUserRealm(testAlice))

	assertPanicsWith(t, "pkgPath cannot be empty", func() {
		func(cur realm) {
			Register(cur, "", "Bad", "other", "", "", "")
		}(cross(cur))
	})

	assertPanicsWith(t, "must start with gno.land/r/ or gno.land/p/", func() {
		func(cur realm) {
			Register(cur, "github.com/foo/bar", "Bad", "other", "", "", "")
		}(cross(cur))
	})

	assertPanicsWith(t, "name cannot be empty", func() {
		func(cur realm) {
			Register(cur, "gno.land/r/alice/ok", "   ", "other", "", "", "")
		}(cross(cur))
	})
}
