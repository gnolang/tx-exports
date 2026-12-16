package deedpost

import (
	"strconv"
	"strings"
	"testing"
)

var (
	owner    = address("g1xrdmwd8ch03ugea98749llmn5c6jc6wv7fr8jr")
	delegate = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	stranger = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
)

func itoa(i int) string { return strconv.Itoa(i) }

func TestPostAckVerifyRevoke(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := PostDeed(cross(cur), delegate, "Mint scout", "free mints only, no paid buys", 500000, 0)
	if id < 1 || DeedCount() < 1 {
		t.Fatalf("expected a deed, got id=%d count=%d", id, DeedCount())
	}
	if IsActive(id) || Verify(id, delegate) {
		t.Fatalf("unacknowledged deed must not verify")
	}

	// Stranger and owner cannot acknowledge for the delegate.
	testing.SetRealm(testing.NewUserRealm(stranger))
	if rec := revive(func() { Acknowledge(cross(cur), id) }); rec == nil {
		t.Fatalf("stranger acknowledgement must panic")
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	if rec := revive(func() { Acknowledge(cross(cur), id) }); rec == nil {
		t.Fatalf("owner acknowledgement must panic")
	}

	testing.SetRealm(testing.NewUserRealm(delegate))
	Acknowledge(cross(cur), id)
	if !IsActive(id) || !Verify(id, delegate) {
		t.Fatalf("acknowledged deed must verify for its delegate")
	}
	if Verify(id, stranger) {
		t.Fatalf("deed must not verify for a stranger")
	}

	// Only the owner can revoke.
	testing.SetRealm(testing.NewUserRealm(delegate))
	if rec := revive(func() { Revoke(cross(cur), id) }); rec == nil {
		t.Fatalf("delegate revoke must panic")
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	Revoke(cross(cur), id)
	if IsActive(id) || Verify(id, delegate) {
		t.Fatalf("revoked deed must not verify")
	}
}

func TestRenounce(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := PostDeed(cross(cur), delegate, "Price watcher", "read-only checks", 0, 0)
	testing.SetRealm(testing.NewUserRealm(delegate))
	Acknowledge(cross(cur), id)
	Renounce(cross(cur), id)
	if Verify(id, delegate) {
		t.Fatalf("renounced deed must not verify")
	}
	if !strings.Contains(Render(""), "renounced") {
		t.Fatalf("render must show renounced status")
	}
}

func TestValidation(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	cases := []func(){
		func() { PostDeed(cross(cur), owner, "self", "scope", 0, 0) },
		func() { PostDeed(cross(cur), delegate, "", "scope", 0, 0) },
		func() { PostDeed(cross(cur), delegate, "t", "", 0, 0) },
		func() { PostDeed(cross(cur), delegate, "t", "scope", -1, 0) },
		func() { PostDeed(cross(cur), address("bad"), "t", "scope", 0, 0) },
	}
	for i, fn := range cases {
		if rec := revive(fn); rec == nil {
			t.Fatalf("validation case %d must panic", i)
		}
	}
	if Verify(9999, delegate) || IsActive(9999) {
		t.Fatalf("missing deed must not verify")
	}
}

func TestRenderEscapes(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	id := PostDeed(cross(cur), delegate, "[x](javascript:alert(1))", "<b>scope</b>", 1, 0)
	out := Render("")
	if strings.Contains(out, "[x](javascript") || strings.Contains(out, "<b>scope</b>") {
		t.Fatalf("render leaked unescaped caller text: %s", out)
	}
	if !strings.Contains(Render("deed/"+itoa(id)), "Deed #") {
		t.Fatalf("single-deed render missing")
	}
	if !strings.Contains(Render("deed/99"), "not found") {
		t.Fatalf("missing deed render wrong")
	}
}
