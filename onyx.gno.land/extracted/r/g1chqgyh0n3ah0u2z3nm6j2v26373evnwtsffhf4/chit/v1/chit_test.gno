package chit

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"encoding/base64"
	"strconv"
	"strings"
	"testing"
	"time"

	receipt "gno.land/p/g1chqgyh0n3ah0u2z3nm6j2v26373evnwtsffhf4/chit/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const realmPath = "gno.land/r/g1chqgyh0n3ah0u2z3nm6j2v26373evnwtsffhf4/chit/v1"

var (
	realmAddr = chain.PackageAddress(realmPath)
	owner     = testutils.TestAddress("owner")
	stranger  = testutils.TestAddress("stranger")
	prov1     = testutils.TestAddress("prov1")
	prov2     = testutils.TestAddress("prov2")
	twoWay    = string(prov1) + ":6000," + string(prov2) + ":4000"
	oneWay    = string(prov1) + ":10000"
)

func pubKey() [receipt.PubKeySize]byte {
	b, err := base64.StdEncoding.DecodeString(testPubKey)
	if err != nil || len(b) != receipt.PubKeySize {
		panic("bad test key")
	}
	var k [receipt.PubKeySize]byte
	copy(k[:], b)
	return k
}

func decodeSig(s string) [receipt.SignatureSize]byte {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(b) != receipt.SignatureSize {
		panic("bad test signature")
	}
	var out [receipt.SignatureSize]byte
	copy(out[:], b)
	return out
}

func sig(id uint64, cumulative int64) [receipt.SignatureSize]byte {
	s, ok := testSigs[id][cumulative]
	if !ok {
		panic("no test signature for this channel and total")
	}
	return decodeSig(s)
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf(Denom)
}

func now() int64 { return time.Now().Unix() }

// noSig stands for "no receipt" when Close or Reclaim has nothing to add.
var noSig [receipt.SignatureSize]byte

// advance moves the block clock forward, keeping the chain ID (SkipHeights
// clears it, and receipts bind the chain ID).
func advance(sec int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(sec) * time.Second)
	ctx.OriginSend = nil
	testing.SetContext(ctx)
}

// fund attaches capacity to the next OpenChannel and credits the realm with
// it, the way the chain does for -send. OpenChannel itself is called from the
// test body: runtime.AssertOriginCall only passes there under gno test.
func fund(capacity int64) {
	coins := chain.Coins{{Denom, capacity}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(realmAddr, coins)
}

// The first test runs on channel 1, the only ID with cross-chain vectors.
func TestReceiptForOtherNetworkOrRealmPaysNothing(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	uassert.Equal(t, uint64(1), id)

	testing.SetRealm(testing.NewUserRealm(prov1))
	bad := receipt.ErrInvalidSignature.Error()
	uassert.AbortsWithMessage(t, cur, bad, func() { Settle(cross(cur), id, 300, decodeSig(testSigOtherChain)) })
	uassert.AbortsWithMessage(t, cur, bad, func() { Settle(cross(cur), id, 300, decodeSig(testSigOtherRealm)) })
	// a receipt of another channel, same key and total
	uassert.AbortsWithMessage(t, cur, bad, func() { Settle(cross(cur), id, 300, sig(id+1, 300)) })
	// a signature over another total
	uassert.AbortsWithMessage(t, cur, bad, func() { Settle(cross(cur), id, 700, sig(id, 300)) })
	uassert.Equal(t, int64(0), balance(prov1))
}

func TestFullChannelLifecycle(cur realm, t *testing.T) {
	ownerBefore := balance(owner)
	realmBefore := balance(realmAddr)
	p1, p2 := balance(prov1), balance(prov2)

	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), twoWay, now()+86400)
	uassert.Equal(t, realmBefore+1000, balance(realmAddr))

	// provider settles twice; each pays only the difference
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 300, sig(id, 300))
	uassert.Equal(t, p1+180, balance(prov1))
	uassert.Equal(t, p2+120, balance(prov2))
	Settle(cross(cur), id, 700, sig(id, 700))
	uassert.Equal(t, p1+420, balance(prov1))
	uassert.Equal(t, p2+280, balance(prov2))

	// the owner closes with the agent's latest receipt: the provider is paid in
	// the same call without being online
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 900, sig(id, 900))
	uassert.Equal(t, p1+540, balance(prov1))
	uassert.Equal(t, p2+360, balance(prov2))
	ch := getChannel(id)
	uassert.Equal(t, now(), ch.End())
	uassert.Equal(t, now()+receipt.DisputeWindow, ch.Deadline())
	uassert.AbortsWithMessage(t, cur, ErrBeforeDeadline.Error(), func() { Reclaim(cross(cur), id, 900, noSig) })

	advance(receipt.DisputeWindow)
	testing.SetRealm(testing.NewUserRealm(prov1))
	uassert.AbortsWithMessage(t, cur, ErrPastDeadline.Error(), func() { Settle(cross(cur), id, 1000, sig(id, 1000)) })

	// nothing more to pay: the receipt equals what was settled, so no signature is checked
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), id, 900, noSig)
	uassert.Equal(t, ownerBefore+100, balance(owner))
	uassert.Equal(t, p1+540, balance(prov1))
	uassert.Equal(t, realmBefore, balance(realmAddr))
	uassert.False(t, channels.Has(idKey(id)))
	uassert.False(t, byOwner.Has(ownerKey(owner, id)))
	uassert.True(t, strings.Contains(Render("channel/"+itoa(id)), "does not exist or was reclaimed"))
}

func TestOldOrRepeatedReceiptPaysNothing(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 700, sig(id, 700))
	before := balance(prov1)
	msg := receipt.ErrNotIncreasing.Error()
	uassert.AbortsWithMessage(t, cur, msg, func() { Settle(cross(cur), id, 700, sig(id, 700)) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Settle(cross(cur), id, 300, sig(id, 300)) })
	uassert.Equal(t, before, balance(prov1))
}

func TestNeverPaysAboveCapacity(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(prov1))
	uassert.AbortsWithMessage(t, cur, receipt.ErrAboveCapacity.Error(), func() { Settle(cross(cur), id, 1001, sig(id, 1001)) })
	Settle(cross(cur), id, 1000, sig(id, 1000))
	uassert.Equal(t, int64(1000), getChannel(id).Settled)

	// a fully paid channel returns nothing and still frees its state
	advance(86400 + receipt.DisputeWindow)
	ownerBefore := balance(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), id, 1000, noSig)
	uassert.Equal(t, ownerBefore, balance(owner))
	uassert.False(t, channels.Has(idKey(id)))
}

func TestChannelIDIsNeverReused(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	first := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), first, 0, noSig)
	advance(receipt.DisputeWindow)
	Reclaim(cross(cur), first, 0, noSig)

	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	second := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	uassert.True(t, second > first)
	uassert.Equal(t, second, lastID)

	// the old channel's receipt cannot pay out of anything now
	testing.SetRealm(testing.NewUserRealm(prov1))
	uassert.AbortsWithMessage(t, cur, ErrUnknownChannel.Error(), func() { Settle(cross(cur), first, 300, sig(first, 300)) })
	// and it does not verify against the new channel either
	uassert.AbortsWithMessage(t, cur, receipt.ErrInvalidSignature.Error(), func() { Settle(cross(cur), second, 300, sig(first, 300)) })
}

func TestOnlyOwnerClosesAndReclaims(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	for _, who := range []address{stranger, prov1} {
		testing.SetRealm(testing.NewUserRealm(who))
		uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() { Close(cross(cur), id, 0, noSig) })
	}
	advance(MinChannelLife + receipt.DisputeWindow)
	for _, who := range []address{stranger, prov1} {
		testing.SetRealm(testing.NewUserRealm(who))
		uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() { Reclaim(cross(cur), id, 0, noSig) })
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), id, 0, noSig)
}

func TestAnyoneCanSettleButOnlyReceiversGetPaid(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), twoWay, now()+86400)
	s, o, p1, p2 := balance(stranger), balance(owner), balance(prov1), balance(prov2)
	testing.SetRealm(testing.NewUserRealm(stranger))
	Settle(cross(cur), id, 1000, sig(id, 1000))
	uassert.Equal(t, s, balance(stranger))
	uassert.Equal(t, o, balance(owner))
	uassert.Equal(t, p1+600, balance(prov1))
	uassert.Equal(t, p2+400, balance(prov2))
}

func TestProviderSettlesForTheDisputeWindowAfterExpiry(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	advance(MinChannelLife)
	// expired: no close any more, but the provider still settles
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, ErrChannelEnded.Error(), func() { Close(cross(cur), id, 0, noSig) })
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 300, sig(id, 300))

	advance(receipt.DisputeWindow - 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, ErrBeforeDeadline.Error(), func() { Reclaim(cross(cur), id, 0, noSig) })
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 700, sig(id, 700))

	advance(1)
	uassert.AbortsWithMessage(t, cur, ErrPastDeadline.Error(), func() { Settle(cross(cur), id, 1000, sig(id, 1000)) })
	testing.SetRealm(testing.NewUserRealm(owner))
	before := balance(owner)
	Reclaim(cross(cur), id, 0, noSig)
	uassert.Equal(t, before+300, balance(owner))
}

func TestCloseWithOldReceiptLeavesTheDisputeWindowToSettle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	p1 := balance(prov1)
	// the owner closes with an older receipt than the provider holds
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 300, sig(id, 300))
	uassert.Equal(t, p1+300, balance(prov1))

	advance(receipt.DisputeWindow - 1)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 1000, sig(id, 1000))
	uassert.Equal(t, p1+1000, balance(prov1))

	advance(1)
	testing.SetRealm(testing.NewUserRealm(owner))
	before := balance(owner)
	Reclaim(cross(cur), id, 300, noSig)
	uassert.Equal(t, before, balance(owner))
	uassert.False(t, channels.Has(idKey(id)))
}

func TestCloseChecksTheReceiptOnlyWhenItAddsSomething(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 300, sig(id, 300))
	p1 := balance(prov1)

	testing.SetRealm(testing.NewUserRealm(owner))
	bad := receipt.ErrInvalidSignature.Error()
	uassert.AbortsWithMessage(t, cur, bad, func() { Close(cross(cur), id, 700, sig(id, 300)) })
	uassert.AbortsWithMessage(t, cur, bad, func() { Close(cross(cur), id, 700, noSig) })
	uassert.AbortsWithMessage(t, cur, receipt.ErrAboveCapacity.Error(), func() { Close(cross(cur), id, 1001, sig(id, 1001)) })
	uassert.Equal(t, p1, balance(prov1))
	uassert.Equal(t, int64(0), getChannel(id).ClosedAt)

	// a total the provider already settled (it got there first) closes without paying
	Close(cross(cur), id, 300, noSig)
	uassert.Equal(t, p1, balance(prov1))
	uassert.Equal(t, now(), getChannel(id).ClosedAt)
	uassert.AbortsWithMessage(t, cur, ErrAlreadyClosed.Error(), func() { Close(cross(cur), id, 300, noSig) })
}

func TestReclaimPaysTheLatestReceiptFirst(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), twoWay, now()+MinChannelLife)
	p1, p2 := balance(prov1), balance(prov2)
	// expired with the provider offline the whole time
	advance(MinChannelLife + receipt.DisputeWindow)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, receipt.ErrInvalidSignature.Error(), func() { Reclaim(cross(cur), id, 700, sig(id, 300)) })
	before := balance(owner)
	Reclaim(cross(cur), id, 700, sig(id, 700))
	uassert.Equal(t, p1+420, balance(prov1))
	uassert.Equal(t, p2+280, balance(prov2))
	uassert.Equal(t, before+300, balance(owner))
	uassert.False(t, channels.Has(idKey(id)))
}

func TestCloseInTheLastSecondsStillLeavesTheDisputeWindow(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	advance(MinChannelLife - 1)
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 0, noSig)
	ch := getChannel(id)
	uassert.Equal(t, now(), ch.End())
	uassert.Equal(t, now()+receipt.DisputeWindow, ch.Deadline())
}

func TestCapacityIsWhatWasSent(cur realm, t *testing.T) {
	realmBefore := balance(realmAddr)
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1234)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+86400)
	uassert.Equal(t, int64(1234), getChannel(id).Capacity)
	uassert.Equal(t, realmBefore+1234, balance(realmAddr))
}

func TestReceiverWithAZeroPartGetsNothing(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), twoWay, now()+86400)
	p1, p2 := balance(prov1), balance(prov2)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 1, sig(id, 1))
	uassert.Equal(t, p1+1, balance(prov1))
	uassert.Equal(t, p2, balance(prov2))
}

func TestSplitsAtTheLengthLimit(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	// leading zeros keep the share at 10000 while the text reaches the limit
	pad := strings.Repeat("0", maxSplitsLen-len(oneWay))
	longest := string(prov1) + ":" + pad + "10000"
	uassert.Equal(t, maxSplitsLen, len(longest))
	ok := chain.Coins{{Denom, 1000}}
	id := openChannel(realmAddr, owner, ok, pubKey(), longest, now()+86400)
	uassert.Equal(t, uint64(10000), uint64(getChannel(id).Splits[0].BPS))
	uassert.PanicsWithMessage(t, cur, ErrBadSplits.Error(), func() {
		openChannel(realmAddr, owner, ok, pubKey(), string(prov1)+":0"+pad+"10000", now()+86400)
	})
}

func TestOpenRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	idsBefore := lastID
	k := pubKey()
	exp := now() + 86400
	try := func(send chain.Coins, key [receipt.PubKeySize]byte, splits string, expiresAt int64) func() {
		return func() {
			openChannel(realmAddr, owner, send, key, splits, expiresAt)
		}
	}
	ok := chain.Coins{{Denom, 1000}}

	deposit := ErrBadDeposit.Error()
	uassert.PanicsWithMessage(t, cur, deposit, try(nil, k, oneWay, exp))
	uassert.PanicsWithMessage(t, cur, deposit, try(chain.Coins{{Denom, 0}}, k, oneWay, exp))
	uassert.PanicsWithMessage(t, cur, deposit, try(chain.Coins{{"uatom", 1000}}, k, oneWay, exp))
	uassert.PanicsWithMessage(t, cur, deposit, try(chain.Coins{{Denom, 1000}, {"uatom", 1}}, k, oneWay, exp))

	var small [receipt.PubKeySize]byte
	small[0] = 0x01
	uassert.PanicsWithMessage(t, cur, receipt.ErrSmallOrderPubKey.Error(), try(ok, small, oneWay, exp))

	expiry := ErrBadExpiry.Error()
	uassert.PanicsWithMessage(t, cur, expiry, try(ok, k, oneWay, now()-1))
	uassert.PanicsWithMessage(t, cur, expiry, try(ok, k, oneWay, now()+MinChannelLife-1))
	uassert.PanicsWithMessage(t, cur, expiry, try(ok, k, oneWay, now()+MaxChannelLife+1))
	uassert.PanicsWithMessage(t, cur, expiry, try(ok, k, oneWay, exp*1000)) // milliseconds

	splits := ErrBadSplits.Error()
	uassert.PanicsWithMessage(t, cur, splits, try(ok, k, "", exp))
	uassert.PanicsWithMessage(t, cur, splits, try(ok, k, string(prov1), exp))
	uassert.PanicsWithMessage(t, cur, splits, try(ok, k, string(prov1)+":+10000", exp))
	uassert.PanicsWithMessage(t, cur, splits, try(ok, k, string(prov1)+":-1", exp))
	uassert.PanicsWithMessage(t, cur, splits, try(ok, k, strings.Repeat("a", maxSplitsLen+1), exp))
	five := strings.Repeat(string(prov1)+":2000,", 4) + string(prov1) + ":2000"
	uassert.PanicsWithMessage(t, cur, receipt.ErrTooManyReceivers.Error(), try(ok, k, five, exp))
	dup := string(prov1) + ":5000," + string(prov1) + ":5000"
	uassert.PanicsWithMessage(t, cur, receipt.ErrDuplicateReceiver.Error(), try(ok, k, dup, exp))
	upper := strings.ToUpper(string(prov1)) + ":10000"
	uassert.PanicsWithMessage(t, cur, receipt.ErrNonCanonical.Error(), try(ok, k, upper, exp))
	uassert.PanicsWithMessage(t, cur, receipt.ErrSharesNotTotal.Error(), try(ok, k, string(prov1)+":9999", exp))
	uassert.PanicsWithMessage(t, cur, ErrSelfReceiver.Error(), try(ok, k, string(realmAddr)+":10000", exp))

	// a call that is not the message's own entry brings no payment of its own
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	uassert.AbortsWithMessage(t, cur, "invalid non-origin call", func() {
		testing.SetOriginSend(ok)
		OpenChannel(cross(cur), k, oneWay, exp)
	})

	uassert.Equal(t, idsBefore, lastID)
}

func TestUnknownChannel(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	missing := lastID + 100
	msg := ErrUnknownChannel.Error()
	uassert.AbortsWithMessage(t, cur, msg, func() { Settle(cross(cur), missing, 300, sig(1, 300)) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Close(cross(cur), missing, 0, noSig) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Reclaim(cross(cur), missing, 0, noSig) })
}

// Coin balances do not carry over between test functions, so the channels
// are opened and settled here.
func TestRealmHoldsEveryUnpaidBalance(cur realm, t *testing.T) {
	base := balance(realmAddr)
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	a := OpenChannel(cross(cur), pubKey(), twoWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	b := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), a, 700, sig(a, 700))
	Settle(cross(cur), b, 300, sig(b, 300))
	advance(MinChannelLife + receipt.DisputeWindow)
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), b, 0, noSig)

	owed := getChannel(a).Capacity - getChannel(a).Settled
	uassert.Equal(t, int64(300), owed)
	uassert.Equal(t, base+owed, balance(realmAddr))
}

func TestRenderOwnerPage(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), twoWay, now()+86400)
	page := Render("owner/" + string(owner))
	uassert.True(t, strings.Contains(page, "## Channel "+itoa(id)))
	uassert.True(t, strings.Contains(page, "- Capacity: 1000 ugnot"))
	uassert.True(t, strings.Contains(page, "$help&func=Close&id="+itoa(id)))
	uassert.True(t, strings.Contains(Render("owner/"+string(stranger)), "No channels."))
	uassert.Equal(t, "Invalid address.", Render("owner/nope"))
	uassert.True(t, strings.Contains(Render(""), "Channels ever opened: "+itoa(lastID)))
}

func itoa(n uint64) string { return strconv.FormatUint(n, 10) }

var fourWay = string(prov1) + ":2500," + string(prov2) + ":2500," +
	string(testutils.TestAddress("prov3")) + ":2500," + string(testutils.TestAddress("prov4")) + ":2500"

// The two tests below exist to read gas with gno test -v: one open, and one
// open plus one settle, both with four receivers.
func TestGasOpenFourReceivers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	OpenChannel(cross(cur), pubKey(), fourWay, now()+86400)
}

func TestGasOpenAndSettleFourReceivers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), fourWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 1000, sig(id, 1000))
	uassert.Equal(t, int64(250), balance(prov2))
}

func TestGetChannelReadsEveryField(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	exp := now() + 86400
	id := OpenChannel(cross(cur), pubKey(), twoWay, exp)

	found, o, key, splits, capacity, settled, expiresAt, closedAt, deadline := GetChannel(id)
	uassert.True(t, found)
	uassert.Equal(t, owner, o)
	uassert.Equal(t, testPubKey, key)
	uassert.Equal(t, twoWay, splits)
	uassert.Equal(t, int64(1000), capacity)
	uassert.Equal(t, int64(0), settled)
	uassert.Equal(t, exp, expiresAt)
	uassert.Equal(t, int64(0), closedAt)
	uassert.Equal(t, exp+receipt.DisputeWindow, deadline)

	testing.SetRealm(testing.NewUserRealm(prov1))
	Settle(cross(cur), id, 300, sig(id, 300))
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 300, noSig)
	closeTime := now()
	found, _, _, _, _, settled, _, closedAt, deadline = GetChannel(id)
	uassert.True(t, found)
	uassert.Equal(t, int64(300), settled)
	uassert.Equal(t, closeTime, closedAt)
	uassert.Equal(t, closeTime+receipt.DisputeWindow, deadline)

	advance(receipt.DisputeWindow)
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), id, 300, noSig)
	found, o, key, _, capacity, _, _, _, _ = GetChannel(id)
	uassert.False(t, found)
	uassert.Equal(t, address(""), o)
	uassert.Equal(t, "", key)
	uassert.Equal(t, int64(0), capacity)
}

func TestCodeRealmCannotCloseOrReclaim(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() { Close(cross(cur), id, 0, noSig) })
	advance(MinChannelLife + receipt.DisputeWindow)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/proxy"))
	uassert.AbortsWithMessage(t, cur, ErrNotOwner.Error(), func() { Reclaim(cross(cur), id, 0, noSig) })
}

func TestRenderCountsUnreclaimedAndNeedsCanonicalOwner(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), oneWay, now()+MinChannelLife)
	advance(MinChannelLife)
	// an expired channel that still holds funds is listed and counted as not reclaimed
	page := Render("owner/" + string(owner))
	uassert.True(t, strings.Contains(page, "## Channel "+itoa(id)))
	uassert.True(t, strings.Contains(Render("channel/"+itoa(id)), "- Status: expired, provider can settle until "))
	advance(receipt.DisputeWindow)
	uassert.True(t, strings.Contains(Render("channel/"+itoa(id)), "- Status: ended, owner can [reclaim]("))
	home := Render("")
	uassert.True(t, strings.Contains(home, "- Channels not yet reclaimed: "+strconv.Itoa(channels.Size())))
	uassert.False(t, strings.Contains(home, "Open channels"))

	uassert.Equal(t, "Invalid address.", Render("owner/"+strings.ToUpper(string(owner))))
	// bech32m spelling of the same account as g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5
	uassert.Equal(t, "Invalid address.", Render("owner/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhusqvvk"))
	uassert.True(t, strings.Contains(Render("owner/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"), "No channels."))
	// the owner's own bytes under another prefix are not a gno.land address
	_, data, err := bech32.DecodeToBase256(string(owner))
	uassert.NoError(t, err)
	other, err := bech32.EncodeFromBase256("cosmos", data)
	uassert.NoError(t, err)
	uassert.Equal(t, "Invalid address.", Render("owner/"+other))
}

// The two tests below read gas for Close and Reclaim, each paying a receipt to
// four receivers, with gno test -v: subtract TestGasOpenFourReceivers from the
// first, and the first from the second.
func TestGasOpenAndCloseFourReceivers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), fourWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 300, sig(id, 300))
}

func TestGasOpenCloseAndReclaimFourReceivers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	fund(1000)
	id := OpenChannel(cross(cur), pubKey(), fourWay, now()+86400)
	testing.SetRealm(testing.NewUserRealm(owner))
	Close(cross(cur), id, 300, sig(id, 300))
	advance(receipt.DisputeWindow)
	testing.SetRealm(testing.NewUserRealm(owner))
	Reclaim(cross(cur), id, 1000, sig(id, 1000))
}
