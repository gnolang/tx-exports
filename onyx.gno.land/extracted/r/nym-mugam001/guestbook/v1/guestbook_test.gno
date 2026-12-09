// Does not cover Render or MugamHints (render_test.gno, hints_test.gno), events (z0 filetest), a real relay realm (z1 to z3 filetests), nor sweeping coins other than ugnot.

package guestbook

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"math"
	"strconv"
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const relayPath = "gno.land/r/test/relay"

var (
	alice     = testutils.TestAddress("alice")
	bob       = testutils.TestAddress("bob")
	realmAddr = chain.PackageAddress("gno.land/r/nym-mugam001/guestbook/v1")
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

// "வணக்கம்" (hello in Tamil) is 7 characters of 3 bytes each, so 280
// characters take 840 bytes: the limit must count characters.
func TestSignTamilCountsCharactersNotBytes(cur realm, t *testing.T) {
	reset(cur)
	tamil := strings.Repeat("வணக்கம்", 40)
	uassert.Equal(t, 280, utf8.RuneCountInString(tamil))
	uassert.Equal(t, 840, len(tamil))
	signAs(cur, alice, tamil, 0)
	_, message, _, _ := Entry(1)
	uassert.Equal(t, tamil, message)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "guestbook: message is longer than 280 characters", func() {
		Sign(cross(cur), tamil+"அ")
	})
	uassert.Equal(t, 1, Count())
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

// bidiControls is written out by hand from the Unicode Bidi_Control list, so
// the tests do not trust the table Sign checks against.
var bidiControls = []rune{
	0x061C, 0x200E, 0x200F,
	0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
	0x2066, 0x2067, 0x2068, 0x2069,
}

func hexRunes(rs []rune) string {
	parts := make([]string, len(rs))
	for i, r := range rs {
		parts[i] = strconv.FormatInt(int64(r), 16)
	}
	return strings.Join(parts, " ")
}

func TestSignBidiControlPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, r := range bidiControls {
		for _, msg := range []string{string(r), "pay " + string(r) + "me", "gm" + string(r)} {
			uassert.AbortsWithMessage(t, cur, "guestbook: message contains a bidirectional control character, which can reorder how text displays", func() {
				Sign(cross(cur), msg)
			}, hexRunes([]rune{r}))
		}
	}
	uassert.Equal(t, 0, Count())
}

func TestBidiControlTableIsTheListedTwelve(t *testing.T) {
	var table []rune
	for _, rg := range unicode.Bidi_Control.R16 {
		for r := rune(rg.Lo); r <= rune(rg.Hi); r += rune(rg.Stride) {
			table = append(table, r)
		}
	}
	uassert.Equal(t, 0, len(unicode.Bidi_Control.R32))
	uassert.Equal(t, hexRunes(bidiControls), hexRunes(table))
}

// isBidiControl skips the table outside U+061C and U+200E to U+2069, so it must
// refuse and accept exactly the runes the table does. Above U+FFFF the table
// has no members (the test above checks R32 is empty) and the fast path never
// refuses, so this sweep covers every rune.
func TestBidiFastPathMatchesTable(t *testing.T) {
	var refused []rune
	for r := rune(0); r <= 0xFFFF; r++ {
		got := isBidiControl(r)
		if got != unicode.Is(unicode.Bidi_Control, r) {
			t.Error("isBidiControl disagrees with the table at U+" + strconv.FormatInt(int64(r), 16))
		}
		if got {
			refused = append(refused, r)
		}
	}
	uassert.Equal(t, hexRunes(bidiControls), hexRunes(refused))
}

// Right-to-left letters, the zero-width joiner and the code points either side
// of each refused range are ordinary text.
func TestSignAcceptsTextBesideBidiControls(cur realm, t *testing.T) {
	reset(cur)
	accepted := []string{
		"שלום עולם",
		"مرحبا بالعالم",
		"👩‍💻 at work",
		"؛ ؝ ‍ ‐   ⁥ ⁪",
	}
	for _, msg := range accepted {
		signAs(cur, alice, msg, 0)
	}
	uassert.Equal(t, len(accepted), Count())
	_, message, _, _ := Entry(3)
	uassert.Equal(t, "👩‍💻 at work", message)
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

// C25 with no coins arriving outside Sign: whatever mix of signs, refused
// calls and withdrawals happens, TotalTips equals the tips recorded since the
// last withdrawal, and the realm's ugnot balance is exactly TotalTips because
// every coin it holds came in as a tip. Equality holds only because this test
// sends nothing outside Sign. The invariant is "at least TotalTips", which
// TestSweepNeverTouchesTips checks with plain bank sends mixed in.
func TestTipsTrackCoinsSentWithSign(cur realm, t *testing.T) {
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

func TestSweepPaysOnlyStrayCoins(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "first tip", 10000)
	signAs(cur, bob, "second tip", 2500)
	// A plain bank send: the coins arrive with no Sign call.
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 777}})
	uassert.Equal(t, int64(13277), balance(realmAddr))
	ownerBefore := balance(owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{})
	uassert.Equal(t, int64(777), Sweep(cross(cur)))
	uassert.Equal(t, int64(12500), TotalTips())
	uassert.Equal(t, int64(12500), balance(realmAddr))
	uassert.Equal(t, ownerBefore+777, balance(owner))
	uassert.Equal(t, 2, Count())

	uassert.Equal(t, int64(12500), Withdraw(cross(cur)))
	uassert.Equal(t, int64(0), balance(realmAddr))
	uassert.Equal(t, ownerBefore+13277, balance(owner))
}

func TestSweepByNonOwnerPanics(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "tip", 7000)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 300}})
	for _, who := range []address{alice, bob} {
		testing.SetOriginCaller(who)
		testing.SetRealm(testing.NewUserRealm(who))
		uassert.AbortsWithMessage(t, cur, "guestbook: only the owner can sweep", func() {
			Sweep(cross(cur))
		})
	}
	uassert.Equal(t, int64(7000), TotalTips())
	uassert.Equal(t, int64(7300), balance(realmAddr))
}

// C24 for Sweep: the owner signs the transaction, but a realm sits between the
// owner and Sweep.
func TestSweepByOwnerThroughRealmPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", 300}})
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.Coins{})
	for _, via := range []runtime.Realm{
		testing.NewCodeRealm(relayPath),
		runtime.NewRealm(owner, "gno.land/e/"+owner.String()+"/run"),
	} {
		testing.SetRealm(via)
		uassert.AbortsWithMessage(t, cur, "guestbook: Sweep must be called directly from the owner's account, not through a realm", func() {
			Sweep(cross(cur))
		})
	}
	uassert.Equal(t, int64(300), balance(realmAddr))
	uassert.Equal(t, int64(0), balance(relayAddr))
}

func TestSweepNothingPanics(cur realm, t *testing.T) {
	reset(cur)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{})
	sweepFails := func(why string) {
		uassert.AbortsWithMessage(t, cur, "guestbook: nothing to sweep", func() {
			Sweep(cross(cur))
		}, why)
	}
	sweepFails("an empty realm")

	signAs(cur, alice, "tip", 5000)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{})
	sweepFails("only tips")

	testing.IssueCoins(realmAddr, chain.Coins{{"foo", 42}})
	sweepFails("only another coin beside the tips")

	// Fail closed if the balance were ever below the tips.
	unwithdrawn = 9000
	sweepFails("a balance below the tips")
	uassert.Equal(t, int64(5000), balance(realmAddr))
	unwithdrawn = 5000
	uassert.Equal(t, int64(42), banker.NewReadonlyBanker().GetCoin(realmAddr, "foo"))
}

// C25: whatever mix of tipped signs, plain bank sends, withdrawals and sweeps
// happens, after every call the realm's ugnot balance is at least TotalTips,
// being TotalTips plus the coins sent outside Sign. Sweep pays exactly the
// balance minus TotalTips and never changes TotalTips.
func TestSweepNeverTouchesTips(cur realm, t *testing.T) {
	reset(cur)
	seq := sequence(0x2545f4914f6cdd1d)
	amounts := []int64{0, 1, 999, 10000, 1000000, 4999999}
	wantTips := int64(0)
	stray := int64(0)
	sweeps := 0
	var seen [7]int
	for step := 0; step < 120; step++ {
		op := seq.below(7)
		seen[op]++
		at := "step " + strconv.Itoa(step)
		switch op {
		case 0:
			tip := amounts[seq.below(len(amounts))]
			signAs(cur, alice, at, tip)
			wantTips += tip
		case 1:
			amount := amounts[1+seq.below(len(amounts)-1)]
			testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", amount}})
			stray += amount
		case 2:
			testing.SetRealm(testing.NewUserRealm(owner))
			testing.SetOriginSend(chain.Coins{})
			if wantTips == 0 {
				uassert.AbortsContains(t, cur, "nothing to withdraw", func() { Withdraw(cross(cur)) })
				break
			}
			uassert.Equal(t, wantTips, Withdraw(cross(cur)), at)
			wantTips = 0
		case 3:
			testing.SetRealm(testing.NewUserRealm(owner))
			testing.SetOriginSend(chain.Coins{})
			if stray == 0 {
				uassert.AbortsContains(t, cur, "nothing to sweep", func() { Sweep(cross(cur)) })
				break
			}
			tipsBefore := TotalTips()
			ownerBefore := balance(owner)
			uassert.Equal(t, stray, Sweep(cross(cur)), at)
			uassert.Equal(t, ownerBefore+stray, balance(owner), at)
			uassert.Equal(t, tipsBefore, TotalTips(), at)
			uassert.Equal(t, TotalTips(), balance(realmAddr), at)
			stray = 0
			sweeps++
		case 4:
			testing.SetRealm(testing.NewUserRealm(bob))
			testing.SetOriginSend(chain.Coins{})
			uassert.AbortsContains(t, cur, "only the owner can sweep", func() { Sweep(cross(cur)) })
		case 5:
			testing.SetOriginCaller(owner)
			testing.SetRealm(testing.NewCodeRealm(relayPath))
			testing.SetOriginSend(chain.Coins{})
			uassert.AbortsContains(t, cur, "not through a realm", func() { Sweep(cross(cur)) })
		case 6:
			// Coins the owner attaches to the Sweep call arrive before it
			// runs. They are not tips, so they are swept back.
			amount := amounts[1+seq.below(len(amounts)-1)]
			testing.SetRealm(testing.NewUserRealm(owner))
			testing.IssueCoins(realmAddr, chain.Coins{{"ugnot", amount}})
			testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
			stray += amount
			tipsBefore := TotalTips()
			uassert.Equal(t, stray, Sweep(cross(cur)), at)
			uassert.Equal(t, tipsBefore, TotalTips(), at)
			stray = 0
			sweeps++
		}
		uassert.Equal(t, wantTips, TotalTips(), at)
		uassert.Equal(t, wantTips+stray, balance(realmAddr), at)
	}
	for op, n := range seen {
		uassert.True(t, n > 0, "operation "+strconv.Itoa(op)+" never ran")
	}
	uassert.True(t, sweeps > 1, "the sequence must sweep more than once")

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.Coins{})
	if stray > 0 {
		Sweep(cross(cur))
	}
	if wantTips > 0 {
		Withdraw(cross(cur))
	}
	uassert.Equal(t, int64(0), TotalTips())
	uassert.Equal(t, int64(0), balance(realmAddr))
}
