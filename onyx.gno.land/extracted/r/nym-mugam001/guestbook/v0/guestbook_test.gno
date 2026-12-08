// Does not cover Render or MugamHints (render_test.gno, hints_test.gno), nor a real relay realm holding coins (z1 and z2 filetests).

package guestbook

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"math"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const relayPath = "gno.land/r/test/relay"

var (
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	realmAddr = chain.PackageAddress("gno.land/r/nym-mugam001/guestbook/v0")
	relayAddr = chain.PackageAddress(relayPath)
)

// reset empties the guestbook. Realm state survives from one test to the
// next, but each test gets a fresh test banker (gnovm/pkg/test/test.go:546),
// so after reset the realm's balance and TotalTips are both zero.
func reset(cur realm) {
	entries = avl.Tree{}
	lastID = 0
	unwithdrawn = 0
	testing.SetOriginSend(chain.Coins{})
}

// signAs calls Sign directly from user addr with ugnot attached. Like the
// chain, it credits the coins to the realm before Sign runs.
func signAs(cur realm, addr address, message string, ugnot int64) int {
	testing.SetRealm(testing.NewUserRealm(addr))
	send := chain.Coins{}
	if ugnot > 0 {
		send = chain.Coins{{"ugnot", ugnot}}
		testing.IssueCoins(realmAddr, send)
	}
	testing.SetOriginSend(send)
	return Sign(cross(cur), message)
}

func TestReadsStartEmpty(cur realm, t *testing.T) {
	reset(cur)
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, int64(0), TotalTips())
}

func TestOwner(t *testing.T) {
	uassert.Equal(t, address("g1ruyz9ujtdpjlcdzxyscfnc6jqr04mzv8jzu8da"), Owner())
}

func TestSignRecordsEntry(cur realm, t *testing.T) {
	reset(cur)
	uassert.Equal(t, 1, signAs(cur, alice, "gm", 0))
	uassert.Equal(t, 2, signAs(cur, bob, "hello there", 0))
	uassert.Equal(t, 2, Count())
	uassert.Equal(t, int64(0), TotalTips())

	author, message, tip, height := Entry(1)
	uassert.Equal(t, alice, author)
	uassert.Equal(t, "gm", message)
	uassert.Equal(t, int64(0), tip)
	uassert.Equal(t, int64(123), height)

	author, message, _, _ = Entry(2)
	uassert.Equal(t, bob, author)
	uassert.Equal(t, "hello there", message)
}

func TestSignRecordsHeight(cur realm, t *testing.T) {
	reset(cur)
	testing.SetHeight(4567)
	signAs(cur, alice, "later", 0)
	_, _, _, height := Entry(1)
	uassert.Equal(t, int64(4567), height)
	testing.SetHeight(123)
}

func TestSignWithTip(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "with a tip", 10000)
	_, _, tip, _ := Entry(1)
	uassert.Equal(t, int64(10000), tip)
	uassert.Equal(t, int64(10000), TotalTips())

	signAs(cur, bob, "another", 1)
	uassert.Equal(t, int64(10001), TotalTips())
}

func TestSignAcceptsLimits(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "x", 0)
	signAs(cur, alice, strings.Repeat("a", 280), 0)
	// 280 runes of 4 bytes each: the limit counts characters, not bytes.
	signAs(cur, alice, strings.Repeat("😀", 280), 0)
	uassert.Equal(t, 3, Count())
}

func TestSignEmptyMessagePanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "guestbook: message is empty", func() {
		Sign(cross(cur), "")
	})
	uassert.Equal(t, 0, Count())
}

func TestSignTooManyRunesPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "guestbook: message is longer than 280 characters", func() {
		Sign(cross(cur), strings.Repeat("é", 281))
	})
	uassert.Equal(t, 0, Count())
}

func TestSignTooManyBytesPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "guestbook: message is longer than 280 characters", func() {
		Sign(cross(cur), strings.Repeat("a", 1121))
	})
	uassert.Equal(t, 0, Count())
}

func TestSignInvalidUTF8Panics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, bad := range []string{"\xff", "ok\xc3", "\xed\xa0\x80"} {
		uassert.AbortsWithMessage(t, cur, "guestbook: message is not valid UTF-8", func() {
			Sign(cross(cur), bad)
		})
	}
	uassert.Equal(t, 0, Count())
}

func TestSignControlCharacterPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, bad := range []string{"line\nbreak", "a\rb", "tab\t", "\x00", "del\x7f", "next\u0085line"} {
		uassert.AbortsWithMessage(t, cur, "guestbook: message contains a control character (newlines included)", func() {
			Sign(cross(cur), bad)
		})
	}
	uassert.Equal(t, 0, Count())
}

func TestSignOtherDenomPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, sent := range []chain.Coins{
		{{"foo", 5}},
		{{"foo", 5}, {"ugnot", 100}},
		{{"ugnot", 100}, {"zzz", 1}},
	} {
		testing.SetOriginSend(sent)
		uassert.AbortsWithMessage(t, cur, "guestbook: only ugnot can be sent with Sign", func() {
			Sign(cross(cur), "paid in the wrong coin")
		})
	}
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, int64(0), TotalTips())
}

func TestSignRelayedWithoutCoinsRecordsNoTip(cur realm, t *testing.T) {
	reset(cur)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(relayPath))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, 1, Sign(cross(cur), "relayed"))

	author, message, tip, _ := Entry(1)
	uassert.Equal(t, relayAddr, author)
	uassert.Equal(t, "relayed", message)
	uassert.Equal(t, int64(0), tip)
	uassert.Equal(t, int64(0), TotalTips())
}

func TestSignRelayedWithCoinsPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetOriginCaller(alice)
	// The relay realm received the 1 GNOT; this realm received nothing.
	testing.IssueCoins(relayAddr, chain.Coins{{"ugnot", 1000000}})
	testing.SetRealm(testing.NewCodeRealm(relayPath))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
	uassert.AbortsWithMessage(t, cur, "guestbook: a call through another realm cannot carry coins", func() {
		Sign(cross(cur), "relayed with a tip")
	})
	uassert.Equal(t, 0, Count())
	uassert.Equal(t, int64(0), TotalTips())
}

// A maketx run script is a user realm by IsUser, but not by IsUserCall: the
// script can spend the coins before it calls Sign.
func TestSignFromUserRunWithCoinsPanics(cur realm, t *testing.T) {
	reset(cur)
	run := runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run")
	testing.SetOriginCaller(alice)
	testing.SetRealm(run)
	uassert.True(t, run.IsUser())
	testing.SetOriginSend(chain.Coins{{"ugnot", 5000}})
	uassert.AbortsWithMessage(t, cur, "guestbook: a call through another realm cannot carry coins", func() {
		Sign(cross(cur), "from a script")
	})
	uassert.Equal(t, 0, Count())
}

func TestSignTipOverflowPanics(cur realm, t *testing.T) {
	reset(cur)
	unwithdrawn = math.MaxInt64 - 5
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 6}})
	uassert.AbortsWithMessage(t, cur, "guestbook: tips would overflow", func() {
		Sign(cross(cur), "one too many")
	})
	uassert.Equal(t, int64(math.MaxInt64-5), TotalTips())
	unwithdrawn = 0
}

func TestEntryUnknownIDPanics(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "only one", 0)
	for _, id := range []int{0, -1, 2, math.MaxInt64} {
		uassert.PanicsWithMessage(t, cur, "guestbook: no entry "+strconv.Itoa(id), func() {
			Entry(id)
		})
	}
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestWithdrawPaysOwner(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "first tip", 10000)
	signAs(cur, bob, "second tip", 2500)
	signAs(cur, bob, "no tip", 0)
	ownerBefore := balance(owner)
	uassert.Equal(t, int64(12500), balance(realmAddr))

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(12500), Withdraw(cross(cur)))

	uassert.Equal(t, int64(0), TotalTips())
	uassert.Equal(t, int64(0), balance(realmAddr))
	uassert.Equal(t, ownerBefore+12500, balance(owner))
	uassert.Equal(t, 3, Count())
	_, _, tip, _ := Entry(1)
	uassert.Equal(t, int64(10000), tip, "entries keep the tip they were signed with")
}

func TestWithdrawByNonOwnerPanics(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "tip", 7000)
	for _, who := range []address{alice, bob} {
		testing.SetOriginCaller(who)
		testing.SetRealm(testing.NewUserRealm(who))
		uassert.AbortsWithMessage(t, cur, "guestbook: only the owner can withdraw", func() {
			Withdraw(cross(cur))
		})
	}
	uassert.Equal(t, int64(7000), TotalTips())
	uassert.Equal(t, int64(7000), balance(realmAddr))
}

// The owner signs the transaction, but a realm sits between the owner and
// Withdraw: the immediate caller decides, not the transaction's origin.
func TestWithdrawByOwnerThroughRealmPanics(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "tip", 7000)
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.Coins{})
	for _, via := range []runtime.Realm{
		testing.NewCodeRealm(relayPath),
		runtime.NewRealm(owner, "gno.land/e/"+owner.String()+"/run"),
	} {
		testing.SetRealm(via)
		uassert.AbortsWithMessage(t, cur, "guestbook: Withdraw must be called directly from the owner's account, not through a realm", func() {
			Withdraw(cross(cur))
		})
	}
	uassert.Equal(t, int64(7000), TotalTips())
	uassert.Equal(t, int64(7000), balance(realmAddr))
	uassert.Equal(t, int64(0), balance(relayAddr))
}

func TestWithdrawNothingPanics(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "no tip", 0)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "guestbook: nothing to withdraw", func() {
		Withdraw(cross(cur))
	})
}

// sequence is a fixed-seed xorshift generator, so the run is the same every time.
type sequence uint64

func (s *sequence) below(n int) int {
	*s ^= *s << 13
	*s ^= *s >> 7
	*s ^= *s << 17
	return int(uint64(*s) % uint64(n))
}

// C25: whatever mix of signs, refused calls and withdrawals happens, the
// realm's ugnot balance equals TotalTips, and TotalTips equals the tips
// recorded since the last withdrawal.
func TestBalanceEqualsTotalTips(cur realm, t *testing.T) {
	reset(cur)
	seq := sequence(0x9e3779b97f4a7c15)
	tips := []int64{0, 1, 999, 10000, 1000000, 4999999}
	wantTips := int64(0)
	wantCount := 0
	withdrawals := 0
	var seen [8]int
	for step := 0; step < 80; step++ {
		op := seq.below(8)
		seen[op]++
		switch op {
		case 0, 1:
			tip := tips[seq.below(len(tips))]
			signAs(cur, alice, "step "+strconv.Itoa(step), tip)
			wantTips += tip
			wantCount++
		case 2:
			testing.SetRealm(testing.NewCodeRealm(relayPath))
			testing.SetOriginSend(chain.Coins{})
			Sign(cross(cur), "relayed")
			wantCount++
		case 3:
			testing.SetRealm(testing.NewCodeRealm(relayPath))
			testing.SetOriginSend(chain.Coins{{"ugnot", 1000000}})
			uassert.AbortsContains(t, cur, "cannot carry coins", func() { Sign(cross(cur), "relayed tip") })
		case 4:
			testing.SetRealm(testing.NewUserRealm(bob))
			testing.SetOriginSend(chain.Coins{{"foo", 1000000}})
			uassert.AbortsContains(t, cur, "only ugnot", func() { Sign(cross(cur), "wrong coin") })
		case 5:
			testing.SetRealm(testing.NewUserRealm(bob))
			testing.SetOriginSend(chain.Coins{})
			uassert.AbortsContains(t, cur, "only the owner", func() { Withdraw(cross(cur)) })
		case 6:
			testing.SetOriginCaller(owner)
			testing.SetRealm(testing.NewCodeRealm(relayPath))
			testing.SetOriginSend(chain.Coins{})
			uassert.AbortsContains(t, cur, "not through a realm", func() { Withdraw(cross(cur)) })
		case 7:
			testing.SetRealm(testing.NewUserRealm(owner))
			testing.SetOriginSend(chain.Coins{})
			if wantTips == 0 {
				uassert.AbortsContains(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur)) })
				break
			}
			before := balance(owner)
			uassert.Equal(t, wantTips, Withdraw(cross(cur)))
			uassert.Equal(t, before+wantTips, balance(owner))
			wantTips = 0
			withdrawals++
		}
		uassert.Equal(t, wantTips, TotalTips(), "step "+strconv.Itoa(step))
		uassert.Equal(t, TotalTips(), balance(realmAddr), "step "+strconv.Itoa(step))
		uassert.Equal(t, wantCount, Count(), "step "+strconv.Itoa(step))
	}
	for op, n := range seen {
		uassert.True(t, n > 0, "operation "+strconv.Itoa(op)+" never ran")
	}
	uassert.True(t, withdrawals > 1, "the sequence must withdraw more than once")

	if wantTips > 0 {
		testing.SetRealm(testing.NewUserRealm(owner))
		Withdraw(cross(cur))
	}
	uassert.Equal(t, int64(0), TotalTips())
	uassert.Equal(t, int64(0), balance(realmAddr))
}
