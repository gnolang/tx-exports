package susucircle

import (
	"chain"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"

	susu "gno.land/p/g1zhfyrt7m9zcehhr6peuvnwms5u78gne0udfgxz/susucircle/v1"
)

const contribution int64 = 1_000_000

func fullCircle(cur realm, t *testing.T) uint64 {
	return newFullCircle(cur, t, contribution, ama, kofi, esi)
}

// deposit has member pay exactly the contribution into circle id.
func deposit(cur realm, member address, id uint64) {
	withCoins(ugnot(contribution))
	testing.SetRealm(testing.NewUserRealm(member))
	Deposit(cross(cur), id)
}

type depositCase struct {
	name  string
	setup func(cur realm, t *testing.T) uint64
	from  address
	send  chain.Coins
	want  string
}

// Every way a deposit can be wrong is refused, and none of them change the
// pot.
func TestDepositRejections(cur realm, t *testing.T) {
	tests := []depositCase{
		{"no coins", fullCircle, kofi, nil, susu.ErrNoPayment.Error()},
		{"underpaid", fullCircle, kofi, ugnot(contribution - 1), susu.ErrWrongAmount.Error()},
		{"overpaid", fullCircle, kofi, ugnot(contribution + 1), susu.ErrWrongAmount.Error()},
		{"two rounds at once", fullCircle, kofi, ugnot(2 * contribution), susu.ErrWrongAmount.Error()},
		{"wrong denom", fullCircle, kofi, chain.Coins{{Denom: "ufake", Amount: contribution}}, susu.ErrWrongDenom.Error()},
		{"outsider", fullCircle, yaw, ugnot(contribution), ErrNotMember.Error()},
		{
			"circle still open",
			func(cur realm, t *testing.T) uint64 {
				withoutCoins()
				testing.SetRealm(testing.NewUserRealm(ama))
				return CreateCircle(cross(cur), "Half full", 3, contribution, testRoundMinutes, false)
			},
			ama, ugnot(contribution), susu.ErrNotActive.Error(),
		},
		{
			"circle cancelled",
			func(cur realm, t *testing.T) uint64 {
				id := fullCircle(cur, t)
				withoutCoins()
				testing.SetRealm(testing.NewUserRealm(ama))
				Cancel(cross(cur), id)
				return id
			},
			kofi, ugnot(contribution), susu.ErrNotActive.Error(),
		},
		{
			"paid twice in one round",
			func(cur realm, t *testing.T) uint64 {
				id := fullCircle(cur, t)
				deposit(cur, kofi, id)
				return id
			},
			kofi, ugnot(contribution), ErrAlreadyPaid.Error(),
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) { runDepositCase(cur, t, tc) })
	}
}

// Subtest bodies live in functions that take cur, so that
// testing.SetRealm applies to the frame making the crossing call.
func runDepositCase(cur realm, t *testing.T, tc depositCase) {
	reset()
	id := tc.setup(cur, t)
	heldBefore := Held()
	_, _, _, _, _, potBefore, _ := CircleInfo(id)

	withCoins(tc.send)
	testing.SetRealm(testing.NewUserRealm(tc.from))
	uassert.AbortsWithMessage(t, cur, tc.want, func() { Deposit(cross(cur), id) })

	_, _, _, _, _, potAfter, _ := CircleInfo(id)
	uassert.Equal(t, potBefore, potAfter)
	uassert.Equal(t, heldBefore, Held())
}

// A full rotation: three rounds, three payouts, in join order, each paid
// only when the round is complete.
func TestFullRotation(cur realm, t *testing.T) {
	reset()
	members := []address{ama, kofi, esi}
	id := fullCircle(cur, t)
	pot := susu.PotSize(3, contribution)

	for round := 1; round <= 3; round++ {
		recipient := members[round-1]
		to, ok := NextRecipient(id)
		urequire.True(t, ok)
		uassert.Equal(t, recipient, to)
		start := balance(recipient)

		// Pay in a different order each round; the recipient is not special.
		order := []address{members[round%3], members[(round+1)%3], members[(round+2)%3]}
		for i, m := range order {
			deposit(cur, m, id)
			if i < 2 {
				// No early payout: the pot waits for the last member.
				uassert.True(t, HasPaid(id, m))
				uassert.Equal(t, start, balance(recipient), "paid out before the round was funded")
				_, _, _, _, _, potNow, _ := CircleInfo(id)
				uassert.Equal(t, int64(i+1)*contribution, potNow)
				uassert.Equal(t, int64(i+1)*contribution, Held())
			}
		}
		uassert.Equal(t, start+pot, balance(recipient), "recipient did not get the pot")
		uassert.Equal(t, round, PayoutsMade(id))
		uassert.Equal(t, int64(0), Held())
	}

	_, status, _, _, _, potLeft, _ := CircleInfo(id)
	uassert.Equal(t, "completed", status)
	uassert.Equal(t, int64(0), potLeft)
	uassert.Equal(t, 3*pot, PaidOut())
	_, ok := NextRecipient(id)
	uassert.False(t, ok)
	for _, m := range members {
		uassert.Equal(t, pot, balance(m), "every member collects exactly once")
	}

	// Nothing more can be paid into a finished circle.
	withCoins(ugnot(contribution))
	testing.SetRealm(testing.NewUserRealm(ama))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotActive.Error(), func() { Deposit(cross(cur), id) })
}

// Two circles share the realm's balance; each pot is paid only from its
// own members' deposits.
func TestCirclesAreIsolated(cur realm, t *testing.T) {
	reset()
	a := fullCircle(cur, t)
	b := newFullCircle(cur, t, 3*contribution, yaw, adjoa, kofi)

	deposit(cur, ama, a)
	for _, m := range []address{yaw, adjoa} {
		withCoins(ugnot(3 * contribution))
		testing.SetRealm(testing.NewUserRealm(m))
		Deposit(cross(cur), b)
	}
	uassert.Equal(t, 7*contribution, Held())

	// Kofi's contribution to a would be the wrong amount for b.
	withCoins(ugnot(contribution))
	testing.SetRealm(testing.NewUserRealm(kofi))
	uassert.AbortsWithMessage(t, cur, susu.ErrWrongAmount.Error(), func() { Deposit(cross(cur), b) })

	// Kofi is in both: paying b completes b, and does not count towards a.
	withCoins(ugnot(3 * contribution))
	testing.SetRealm(testing.NewUserRealm(kofi))
	Deposit(cross(cur), b)
	uassert.False(t, HasPaid(a, kofi))
	uassert.Equal(t, 9*contribution, balance(yaw))
	uassert.Equal(t, contribution, Held())
}

type cancelCase struct {
	name     string
	setup    func(cur realm, t *testing.T) uint64
	by       address
	want     string            // expected abort, "" for success
	refunded map[address]int64 // what each member should get back
}

func TestCancel(cur realm, t *testing.T) {
	tests := []cancelCase{
		{
			name: "open circle, nothing held",
			setup: func(cur realm, t *testing.T) uint64 {
				withoutCoins()
				testing.SetRealm(testing.NewUserRealm(ama))
				id := CreateCircle(cross(cur), "Open", 4, contribution, testRoundMinutes, false)
				testing.SetRealm(testing.NewUserRealm(kofi))
				Join(cross(cur), id)
				return id
			},
			by:       ama,
			refunded: map[address]int64{ama: 0, kofi: 0},
		},
		{
			name:     "full but nobody has paid",
			setup:    fullCircle,
			by:       ama,
			refunded: map[address]int64{ama: 0, kofi: 0, esi: 0},
		},
		{
			name: "part-funded first round is refunded",
			setup: func(cur realm, t *testing.T) uint64 {
				id := fullCircle(cur, t)
				deposit(cur, kofi, id)
				deposit(cur, esi, id)
				return id
			},
			by:       ama,
			refunded: map[address]int64{ama: 0, kofi: contribution, esi: contribution},
		},
		{
			name:  "only the organiser",
			setup: fullCircle,
			by:    kofi,
			want:  ErrNotOrganiser.Error(),
		},
		{
			name: "not after someone has collected",
			setup: func(cur realm, t *testing.T) uint64 {
				id := fullCircle(cur, t)
				for _, m := range []address{ama, kofi, esi, kofi} {
					deposit(cur, m, id)
				}
				return id
			},
			by:   ama,
			want: susu.ErrCannotCancel.Error(),
		},
		{
			name: "not twice",
			setup: func(cur realm, t *testing.T) uint64 {
				withoutCoins()
				testing.SetRealm(testing.NewUserRealm(ama))
				id := CreateCircle(cross(cur), "Twice", 3, contribution, testRoundMinutes, false)
				testing.SetRealm(testing.NewUserRealm(ama))
				Cancel(cross(cur), id)
				return id
			},
			by:   ama,
			want: susu.ErrCannotCancel.Error(),
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) { runCancelCase(cur, t, tc) })
	}
}

func runCancelCase(cur realm, t *testing.T, tc cancelCase) {
	reset()
	id := tc.setup(cur, t)
	heldBefore := Held()

	withoutCoins()
	testing.SetRealm(testing.NewUserRealm(tc.by))
	if tc.want != "" {
		uassert.AbortsWithMessage(t, cur, tc.want, func() { Cancel(cross(cur), id) })
		uassert.Equal(t, heldBefore, Held())
		return
	}

	start := map[address]int64{}
	for m := range tc.refunded {
		start[m] = balance(m)
	}
	Cancel(cross(cur), id)

	_, status, _, _, _, pot, _ := CircleInfo(id)
	uassert.Equal(t, "cancelled", status)
	uassert.Equal(t, int64(0), pot)
	uassert.Equal(t, int64(0), Held())
	for m, want := range tc.refunded {
		uassert.Equal(t, start[m]+want, balance(m), "refund for "+m.String())
	}

	testing.SetRealm(testing.NewUserRealm(yaw))
	uassert.AbortsWithMessage(t, cur, susu.ErrNotOpen.Error(), func() { Join(cross(cur), id) })
}

// settle is the only code that moves a pot; it refuses a round that is not
// fully funded even if something were to call it early.
func TestSettleRefusesEarlyPayout(cur realm, t *testing.T) {
	reset()
	id := fullCircle(cur, t)
	deposit(cur, kofi, id)

	c := mustGetCircle(id)
	uassert.PanicsWithMessage(t, cur, ErrRoundNotFunded.Error(), func() { c.settle(nil, realmAddr) })
	uassert.Equal(t, 0, len(c.history))
	uassert.Equal(t, contribution, Held())
}
