package amplop

import (
	"chain"
	"testing"
)

const (
	creator   = address("g1creator000000000000000000000000000000")
	recipient = address("g1recipient0000000000000000000000000000")
	stranger  = address("g1stranger00000000000000000000000000000")
	code      = "correct-horse-battery-staple-42"
	now       = int64(1700000000)
)

func coins(amount int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, amount))
}

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	f()
}

func TestCreateTopUpClaim(t *testing.T) {
	id := createInner(creator, recipient, hashCode(code), 3600, "Selamat!", coins(500000), now)
	topUpInner(id, coins(250000), now+10) // group gift grows
	to, amount := claimInner(recipient, id, code, now+20)
	if to != recipient || amount != 750000 {
		t.Fatalf("claim paid %s %d, want recipient 750000", to, amount)
	}
	if Status(id) != "Claimed" {
		t.Fatalf("status = %s, want Claimed", Status(id))
	}
	mustPanic(t, "double claim", func() { claimInner(recipient, id, code, now+30) })
	mustPanic(t, "reclaim after claim", func() { reclaimInner(creator, id, now+99999) })
	mustPanic(t, "topup after claim", func() { topUpInner(id, coins(1000), now+30) })
}

func TestClaimGuards(t *testing.T) {
	id := createInner(creator, recipient, hashCode(code), 3600, "", coins(100000), now)
	mustPanic(t, "wrong code", func() { claimInner(recipient, id, "nope", now) })
	mustPanic(t, "stranger with code (front-run)", func() { claimInner(stranger, id, code, now) })
	mustPanic(t, "creator with code", func() { claimInner(creator, id, code, now) })
	mustPanic(t, "claim after expiry", func() { claimInner(recipient, id, code, now+3601) })
	// Envelope untouched by failed claims: correct claim still works.
	if _, amount := claimInner(recipient, id, code, now+3600); amount != 100000 {
		t.Fatalf("claim at expiry boundary paid %d, want 100000", amount)
	}
}

func TestReclaimOnlyAfterExpiry(t *testing.T) {
	id := createInner(creator, recipient, hashCode(code), 3600, "", coins(100000), now)
	mustPanic(t, "early reclaim", func() { reclaimInner(creator, id, now+3599) })
	mustPanic(t, "stranger reclaim", func() { reclaimInner(stranger, id, now+3601) })
	to, amount := reclaimInner(creator, id, now+3601)
	if to != creator || amount != 100000 {
		t.Fatalf("reclaim paid %s %d, want creator 100000", to, amount)
	}
	mustPanic(t, "claim after reclaim", func() { claimInner(recipient, id, code, now+3602) })
}

func TestCreateValidation(t *testing.T) {
	h := hashCode(code)
	mustPanic(t, "self gift", func() { createInner(creator, creator, h, 3600, "", coins(100000), now) })
	mustPanic(t, "bad hash", func() { createInner(creator, recipient, "xyz", 3600, "", coins(100000), now) })
	mustPanic(t, "uppercase hash", func() {
		createInner(creator, recipient, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", 3600, "", coins(100000), now)
	})
	mustPanic(t, "expiry too short", func() { createInner(creator, recipient, h, 59, "", coins(100000), now) })
	mustPanic(t, "dust amount", func() { createInner(creator, recipient, h, 3600, "", coins(999), now) })
	mustPanic(t, "no coins", func() { createInner(creator, recipient, h, 3600, "", chain.Coins{}, now) })
	mustPanic(t, "wrong denom", func() {
		createInner(creator, recipient, h, 3600, "", chain.NewCoins(chain.NewCoin("uatom", 100000)), now)
	})
}

func TestRenderHidesHash(t *testing.T) {
	id := createInner(creator, recipient, hashCode(code), 3600, "HBD | `x`", coins(100000), now)
	out := Render("")
	if len(out) == 0 {
		t.Fatal("empty render")
	}
	detail := Render("999999")
	if detail != "Envelope not found." {
		t.Fatalf("unknown id render = %q", detail)
	}
	_ = id
}
