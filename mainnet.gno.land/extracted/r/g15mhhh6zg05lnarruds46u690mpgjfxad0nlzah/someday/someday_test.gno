package someday

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

const (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftt4pajdhfvsqf5")
	bob   = address("g1ej0qca5ptsw9kfr64ey8jvfy9eacga6mpj2z0y")
	eve   = address("g1mm2telvzvhy68uhclhsu4xmwrn3p0srt663x3g")

	baseTime = int64(1_767_225_600) // 1 Jan 2026, 00:00 UTC
)

func TestSealCreatesCapsule(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))

	id := Seal(cross(cur), bob, baseTime+3600, "For Bob", "Open this later.", false)
	if id != 1 {
		t.Fatalf("first id = %d, want 1", id)
	}

	c := capsules[id]
	if c == nil {
		t.Fatal("capsule was not stored")
	}
	if c.Sender != alice || c.Recipient != bob {
		t.Fatalf("wrong sender/recipient: %s -> %s", c.Sender, c.Recipient)
	}
	if c.Title != "For Bob" || c.Payload != "Open this later." {
		t.Fatalf("letter was not stored: %#v", c)
	}
	if c.Status != StatusSealed {
		t.Fatalf("status = %q, want sealed", c.Status)
	}
	if c.CreatedAt != baseTime || c.UnlockAt != baseTime+3600 {
		t.Fatalf("times were not stored: created=%d unlock=%d", c.CreatedAt, c.UnlockAt)
	}
	if len(inboxIDs[bob]) != 1 || inboxIDs[bob][0] != id {
		t.Fatal("recipient index is wrong")
	}
	if len(outboxIDs[alice]) != 1 || outboxIDs[alice][0] != id {
		t.Fatal("sender index is wrong")
	}
	if TotalCapsules() != 1 {
		t.Fatalf("TotalCapsules = %d", TotalCapsules())
	}
}

func TestSealTrimsAndRejectsBadInput(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))

	id := Seal(cross(cur), bob, baseTime+600, "  hello  ", "  letter  ", false)
	c := capsules[id]
	if c.Title != "hello" || c.Payload != "letter" {
		t.Fatalf("input was not trimmed: %q %q", c.Title, c.Payload)
	}

	cases := []struct {
		name string
		want string
		fn   func()
	}{
		{"no recipient", "recipient is required", func() { Seal(cross(cur), "", baseTime+600, "t", "p", false) }},
		{"invalid recipient", "invalid recipient address", func() { Seal(cross(cur), "not-an-address", baseTime+600, "t", "p", false) }},
		{"unlock too soon", "unlock must be at least 5 minutes in the future", func() { Seal(cross(cur), bob, baseTime+299, "t", "p", false) }},
		{"unlock too far", "unlock is too far in the future", func() { Seal(cross(cur), bob, baseTime+MaxLockSeconds+1, "t", "p", false) }},
		{"no title", "title is required", func() { Seal(cross(cur), bob, baseTime+600, "  ", "p", false) }},
		{"long title", "title is too long", func() { Seal(cross(cur), bob, baseTime+600, strings.Repeat("x", MaxTitleBytes+1), "p", false) }},
		{"no letter", "letter is required", func() { Seal(cross(cur), bob, baseTime+600, "t", " ", false) }},
		{"long letter", "letter is too long", func() { Seal(cross(cur), bob, baseTime+600, "t", strings.Repeat("x", MaxPayloadBytes+1), false) }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			expectPanic(t, tc.fn, tc.want)
		})
	}
}

func TestSealAcceptsOnlyUgnot(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("foo", 1)))
	expectPanic(t, func() {
		Seal(cross(cur), bob, baseTime+600, "t", "p", false)
	}, "only ugnot gifts are supported")
}

func TestOpenTransfersGift(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	const gift = int64(2_500_000)

	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", gift)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", gift)))
	id := Seal(cross(cur), bob, baseTime+3600, "For Bob", "The gift is yours.", false)
	if LockedUgnot() != gift {
		t.Fatalf("locked = %d, want %d", LockedUgnot(), gift)
	}

	// Not even the recipient can open it early.
	asUser(bob, baseTime+3599)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, func() { Open(cross(cur), id) }, "capsule is still locked")

	// A stranger cannot collect it at any time.
	asUser(eve, baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(eve))
	expectPanic(t, func() { Open(cross(cur), id) }, "only the recipient can open this capsule")

	before := bankBalance(bob)
	asUser(bob, baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	Open(cross(cur), id)
	after := bankBalance(bob)

	c := capsules[id]
	if c.Status != StatusOpened || c.OpenedAt != baseTime+3600 {
		t.Fatalf("open state is wrong: %#v", c)
	}
	if after-before != gift {
		t.Fatalf("recipient balance delta = %d, want %d", after-before, gift)
	}
	if LockedUgnot() != 0 {
		t.Fatalf("locked = %d, want 0", LockedUgnot())
	}

	expectPanic(t, func() { Open(cross(cur), id) }, "capsule is already open")
}

func TestOpenWithoutGift(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), bob, baseTime+600, "No money", "Just words.", false)

	asUser(bob, baseTime+600)
	testing.SetRealm(testing.NewUserRealm(bob))
	Open(cross(cur), id)
	if capsules[id].Status != StatusOpened {
		t.Fatal("zero-gift capsule did not open")
	}
}

func TestCancelReturnsGift(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	const gift = int64(1_000_000)

	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", gift)))
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", gift)))
	id := Seal(cross(cur), bob, baseTime+3600, "Changed my mind", "Nothing.", false)

	// Neither the recipient nor a stranger can cancel.
	asUser(bob, baseTime+10)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, func() { Cancel(cross(cur), id) }, "only the sender can cancel this capsule")
	asUser(eve, baseTime+10)
	testing.SetRealm(testing.NewUserRealm(eve))
	expectPanic(t, func() { Cancel(cross(cur), id) }, "only the sender can cancel this capsule")

	asUser(alice, baseTime+10)
	testing.SetRealm(testing.NewUserRealm(alice))
	before := bankBalance(alice)
	Cancel(cross(cur), id)
	after := bankBalance(alice)

	if after-before != gift {
		t.Fatalf("sender refund delta = %d, want %d", after-before, gift)
	}
	if capsules[id].Status != StatusCanceled {
		t.Fatalf("status = %q, want canceled", capsules[id].Status)
	}
	if LockedUgnot() != 0 {
		t.Fatalf("locked = %d, want 0", LockedUgnot())
	}

	asUser(bob, baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	expectPanic(t, func() { Open(cross(cur), id) }, "capsule was canceled")
}

func TestSenderCannotCancelAfterUnlock(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), bob, baseTime+600, "No take-backs", "Yours.", false)

	asUser(alice, baseTime+600)
	testing.SetRealm(testing.NewUserRealm(alice))
	expectPanic(t, func() { Cancel(cross(cur), id) }, "unlock time has passed")

	// The recipient can still open it later.
	asUser(bob, baseTime+9999)
	testing.SetRealm(testing.NewUserRealm(bob))
	Open(cross(cur), id)
	if capsules[id].Status != StatusOpened {
		t.Fatal("recipient could not open after the unlock")
	}
}

func TestPublicLetterWaitsForUnlock(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), bob, baseTime+3600, "A public note", "the owls are not what they seem", false)
	path := "c/" + formatUint(id)

	before := Render(path)
	if strings.Contains(before, "the owls are not what they seem") {
		t.Fatal("public letter leaked before unlock")
	}
	if !strings.Contains(before, "sealed") {
		t.Fatal("locked page should say the letter is sealed")
	}

	asUser(bob, baseTime+3600)
	testing.SetRealm(testing.NewUserRealm(bob))
	after := Render(path)
	if !strings.Contains(after, "the owls are not what they seem") {
		t.Fatal("public letter did not appear at unlock")
	}
}

func TestPrivateCiphertextNeverRenders(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	secret := "sd1.c2FsdA.aXY.Y2lwaGVydGV4dA"
	id := Seal(cross(cur), bob, baseTime+600, "Private note", secret, true)

	asUser(bob, baseTime+600)
	testing.SetRealm(testing.NewUserRealm(bob))
	page := Render("c/" + formatUint(id))
	if strings.Contains(page, secret) {
		t.Fatal("ciphertext should not be dumped into gnoweb")
	}
	if !strings.Contains(page, "encrypted") {
		t.Fatal("private page should explain the encryption")
	}
}

func TestReadHelpers(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Seal(cross(cur), bob, baseTime+3600, "Quote: \"hello\"", "line one\nline two\\", false)

	encoded := CapsuleJSON(id)
	for _, want := range []string{`"title":"Quote: \"hello\""`, `"payload":"line one\nline two\\"`, `"status":"sealed"`} {
		if !strings.Contains(encoded, want) {
			t.Fatalf("CapsuleJSON missing %s: %s", want, encoded)
		}
	}
	if CapsuleJSON(999) != "" {
		t.Fatal("missing capsule should return an empty string")
	}
	if StatsJSON() != `{"capsules":1,"opened":0,"lockedUgnot":0}` {
		t.Fatalf("StatsJSON = %s", StatsJSON())
	}
	if !strings.Contains(RecentJSON(1), `"id":"1"`) {
		t.Fatalf("RecentJSON = %s", RecentJSON(1))
	}
	if !strings.Contains(InboxJSON(bob, 10), `"id":"1"`) {
		t.Fatalf("InboxJSON = %s", InboxJSON(bob, 10))
	}
	if !strings.Contains(OutboxJSON(alice, 10), `"id":"1"`) {
		t.Fatalf("OutboxJSON = %s", OutboxJSON(alice, 10))
	}
	if InboxJSON(eve, 10) != "[]" {
		t.Fatalf("empty inbox = %s", InboxJSON(eve, 10))
	}
}

func TestRenderHomeAndMailbox(cur realm, t *testing.T) {
	resetState()
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
	Seal(cross(cur), bob, baseTime+3600, "For later", "letter", false)

	home := Render("")
	if !strings.Contains(home, "Someday") || !strings.Contains(home, "For later") {
		t.Fatalf("home did not render capsules:\n%s", home)
	}
	inbox := Render("inbox/" + bob.String())
	if !strings.Contains(inbox, "For later") {
		t.Fatalf("inbox did not render: %s", inbox)
	}
	sent := Render("sent/" + alice.String())
	if !strings.Contains(sent, "For later") {
		t.Fatalf("sent page did not render: %s", sent)
	}
	if !strings.Contains(Render("about"), "There is no admin") {
		t.Fatal("about page is missing the rules")
	}
	if !strings.Contains(Render("c/999"), "does not exist") {
		t.Fatal("missing capsule page should be a 404")
	}
}

// --- test helpers -----------------------------------------------------------

func resetState() {
	capsules = map[uint64]*Capsule{}
	inboxIDs = map[address][]uint64{}
	outboxIDs = map[address][]uint64{}
	nextID = 1
	totalGifts = 0
	opened = 0
	asUser(alice, baseTime)
	testing.SetRealm(testing.NewUserRealm(alice))
}

func asUser(user address, at int64) {
	testing.SetOriginCaller(user)
	ctx := testing.GetContext()
	ctx.Time = time.Unix(at, 0)
	testing.SetContext(ctx)
}

func expectPanic(t *testing.T, fn func(), want ...string) {
	t.Helper()
	rec := revive(fn)
	if rec == nil {
		t.Fatal("expected a panic, got none")
	}
	if len(want) == 0 {
		return
	}
	message, ok := rec.(string)
	if !ok {
		t.Fatalf("panic was %T, want a string message", rec)
	}
	if message != want[0] {
		t.Fatalf("panic = %q, want %q", message, want[0])
	}
}

func bankBalance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func formatUint(v uint64) string {
	if v == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}
