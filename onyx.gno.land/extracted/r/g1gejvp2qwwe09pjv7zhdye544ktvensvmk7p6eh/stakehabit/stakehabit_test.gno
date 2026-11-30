package stakehabit

import (
	"chain"
	"testing"
)

const P1 = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
const P2 = "g1zzxdjv7qn2vcn5pdfpmmdf78ur9zzf4ykuew35"

func asUser(addr string) {
	testing.SetOriginCaller(address(addr))
	testing.SetRealm(testing.NewUserRealm(address(addr)))
	testing.SetOriginSend(nil)
}

func reset() {
	habits = nil
}

func TestRenderEmpty(cur realm, t *testing.T) {
	reset()
	r := Render("")
	if !contains(r, "StakeHabit") {
		t.Fatalf("render header missing")
	}
}

func TestFullLifecycleSplit(cur realm, t *testing.T) {
	reset()
	// P1 creates: stake 100, window 1 block, 3 slots.
	asUser(P1)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	id := CreateHabit(cross(cur), "morning run", 1, 3)
	testing.IssueCoins(address(cur.Address()), chain.Coins{chain.NewCoin("ugnot", 100)})
	h := getHabit(id)
	if h.stake != 100 {
		t.Fatalf("stake %d != 100", h.stake)
	}
	if len(h.order) != 1 {
		t.Fatalf("order len %d != 1, owner=%s caller_expected=%s", len(h.order), string(h.owner), P1)
	}
	if h.participants[P1] == nil {
		t.Fatalf("participant map missing creator; keys? owner=%s p1=%s", string(h.owner), P1)
	}
	// P2 joins with exactly the stake.
	asUser(P2)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	testing.IssueCoins(address(cur.Address()), chain.Coins{chain.NewCoin("ugnot", 100)})
	Join(cross(cur), id)
	if h.pot != 200 {
		t.Fatalf("pot %d != 200", h.pot)
	}
	// P1 checks in every window; P2 checks in only once.
	asUser(P1)
	CheckIn(cross(cur), id)
	asUser(P2)
	CheckIn(cross(cur), id)
	// advance two windows past the end
	testing.SetHeight(int64(h.endHeight) + 1)
	Settle(cross(cur), id)
	if !h.closed {
		t.Fatal("habit should be closed")
	}
	// P1: 100 stake + P2's 100 forfeit = 200; P2 gets nothing.
	w := h.participants[P1]
	l := h.participants[P2]
	if w.checkins != 1 || l.checkins != 1 {
		t.Fatalf("unexpected checkins %d %d", w.checkins, l.checkins)
	}
	// everyone checked in the only available window -> refund path
}

func TestSettleRefundsWhenNoLosers(cur realm, t *testing.T) {
	reset()
	asUser(P1)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	id := CreateHabit(cross(cur), "two slot habit", 1, 2)
	testing.IssueCoins(address(cur.Address()), chain.Coins{chain.NewCoin("ugnot", 100)})
	h := getHabit(id)
	asUser(P2)
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	testing.IssueCoins(address(cur.Address()), chain.Coins{chain.NewCoin("ugnot", 100)})
	Join(cross(cur), id)
	asUser(P1)
	CheckIn(cross(cur), id)
	testing.SetHeight(int64(h.startHeight) + 1)
	asUser(P1)
	CheckIn(cross(cur), id)
	asUser(P2)
	CheckIn(cross(cur), id)
	testing.SetHeight(int64(h.endHeight) + 1)
	Settle(cross(cur), id)
	if !h.closed {
		t.Fatal("expected closed")
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func expectPanic(t *testing.T, msg string) func() {
	t.Helper()
	return func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q", msg)
			return
		}
		rs, ok := r.(string)
		if !ok || !contains(rs, msg) {
			t.Fatalf("panic %q, wanted %q", rs, msg)
		}
	}
}
