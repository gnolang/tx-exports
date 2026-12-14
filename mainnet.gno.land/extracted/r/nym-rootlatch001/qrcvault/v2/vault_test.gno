package qrcvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"crypto/bech32"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-rootlatch001/qrc/v1"
	"gno.land/p/nym-rootlatch001/qrcsigner/v1"
	"gno.land/r/nym-rootlatch001/qrcregistry/v1"
)

const vaultPath = "gno.land/r/nym-rootlatch001/qrcvault/v2"

// day is the waiting period most tests choose.
const day int64 = 24 * 60 * 60

var (
	vaultAddress = chain.PackageAddress(vaultPath)

	// relayer has nothing to do with any account here. Stops and withdrawals
	// sent from it must stand on their approvals alone.
	relayer = testing.NewUserRealm(testutils.TestAddress("vault-relayer"))
)

// holder plays the owner of an account: it holds the one-time keys of one
// commit and signs with them, as a wallet would off-chain.
type holder struct {
	account address
	id      qrc.ID
	kit     *qrcsigner.Kit
}

// newHolder derives the commit number generation of account. Every
// generation of an account comes from one secret, as in a wallet.
func newHolder(account address, generation uint32) *holder {
	entropy := sha256.Sum256([]byte("vault v2 test entropy of " + account.String()))
	id := qrc.ID{
		ChainID:    runtime.ChainID(),
		Registry:   registryPath,
		Account:    account.String(),
		Generation: generation,
	}
	return &holder{account: account, id: id, kit: qrcsigner.New(entropy[:], id, qrc.MinHeight)}
}

func (h *holder) roots() (rootSHA256, rootKeccak256 string) {
	a, b := h.kit.Roots()
	return hex.EncodeToString(a[:]), hex.EncodeToString(b[:])
}

// sign signs payload for the realm at app with one-time key number leaf.
func (h *holder) sign(app string, leaf int, payload string) (proofSHA256, proofKeccak256 []byte) {
	return h.kit.Sign(leaf, qrc.AuthorizeMessage(h.id, uint32(leaf), app, []byte(payload)))
}

// approveStop signs, with one-time key number leaf, a stop by this vault.
func (h *holder) approveStop(leaf, nonce int, validUntil int64) (proofSHA256, proofKeccak256 []byte) {
	return h.sign(vaultPath, leaf, StopPayload(nonce, validUntil))
}

// approveWithdraw signs, with one-time key number leaf, the payment of
// amount ugnot to the address to by this vault.
func (h *holder) approveWithdraw(leaf int, amount int64, to address, nonce int, validUntil int64) (proofSHA256, proofKeccak256 []byte) {
	return h.sign(vaultPath, leaf, WithdrawPayload(amount, to, nonce, validUntil))
}

// signRotate signs, with one-time key number leaf, the replacement of h's
// commit by next's.
func (h *holder) signRotate(leaf int, next *holder) (proofSHA256, proofKeccak256 []byte) {
	rootSHA256, rootKeccak256 := next.kit.Roots()
	return h.kit.Sign(leaf, qrc.RotateMessage(h.id, uint32(leaf), rootSHA256, rootKeccak256, qrc.MinHeight))
}

// The helpers below take the realm second because a function that takes it
// first is a crossing function. The test must have made the right account
// the caller beforehand: testing.SetRealm only acts on the function that
// calls it.

// register registers h's commit in the registry.
func register(h *holder, rlm realm) {
	rootSHA256, rootKeccak256 := h.roots()
	qrcregistry.Register(cross(rlm), rootSHA256, rootKeccak256, qrc.MinHeight)
}

// deposit deposits amount ugnot for the calling account with the waiting
// period delay, the coins moved to the vault first, as the chain moves them
// before the call.
func deposit(amount, delay int64, rlm realm) {
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: amount}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(vaultAddress, coins)
	Deposit(cross(rlm), delay)
	testing.SetOriginSend(nil)
}

// rotate moves h's account to next's commit with one-time key number leaf.
func rotate(h *holder, leaf int, next *holder, rlm realm) {
	proofSHA256, proofKeccak256 := h.signRotate(leaf, next)
	rootSHA256, rootKeccak256 := next.roots()
	qrcregistry.Rotate(cross(rlm), h.account, leaf, rootSHA256, rootKeccak256, qrc.MinHeight, proofSHA256, proofKeccak256)
}

// spend spends the one-time keys from to to-1 of h's commit on approvals
// for the realm at app, which must be the calling realm.
func spend(h *holder, from, to int, app string, rlm realm) {
	payload := []byte("spent in another app")
	for leaf := from; leaf < to; leaf++ {
		a, b := h.kit.Sign(leaf, qrc.AuthorizeMessage(h.id, uint32(leaf), app, payload))
		qrcregistry.Authorize(cross(rlm), h.account, leaf, payload, a, b)
	}
}

// wait moves the block time seconds later. testing.SkipHeights would drop
// the chain ID from the context, and with it every commit ID the keys sign.
func wait(seconds int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(seconds) * time.Second)
	ctx.Height += seconds/5 + 1
	testing.SetContext(ctx)
}

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// bech32m spells account under the bech32m checksum, which IsValid accepts.
func bech32m(account address) address {
	hrp, data, err := bech32.Decode(account.String())
	if err != nil {
		panic(err)
	}
	spelled, err := bech32.EncodeM(hrp, data)
	if err != nil {
		panic(err)
	}
	return address(spelled)
}

func TestPayloads(t *testing.T) {
	// What a wallet signs: any implementation must write these very bytes.
	uassert.Equal(t, "stop nonce 0 valid until 1767225600", StopPayload(0, 1767225600))
	uassert.Equal(t, "stop nonce 41 valid until 0", StopPayload(41, 0))
	uassert.Equal(t,
		"withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 1 valid until 1767225600",
		WithdrawPayload(2500000, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 1, 1767225600))
}

func TestDeposit(cur realm, t *testing.T) {
	alice := testutils.TestAddress("deposit-alice")
	h := newHolder(alice, 0)
	five := chain.Coins{chain.Coin{Denom: Denom, Amount: 5000000}}

	// Coins nothing could stop are refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(five)
	uassert.AbortsContains(t, cur, "no commit in the registry", func() {
		Deposit(cross(cur), day)
	})
	register(h, cur)

	// The coins sent with a transaction reach the vault only when the
	// account calls it directly.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/app"))
	uassert.AbortsContains(t, cur, "direct call", func() {
		Deposit(cross(cur), day)
	})
	// A script run by the account itself receives the coins, not the vault.
	testing.SetRealm(runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run"))
	uassert.AbortsContains(t, cur, "direct call", func() {
		Deposit(cross(cur), day)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	for _, sent := range []chain.Coins{
		nil,
		{chain.Coin{Denom: "uatom", Amount: 5}},
		{chain.Coin{Denom: Denom, Amount: 5}, chain.Coin{Denom: "uatom", Amount: 5}},
	} {
		testing.SetOriginSend(sent)
		uassert.AbortsContains(t, cur, "send ugnot with the call, and nothing else", func() {
			Deposit(cross(cur), day)
		})
	}
	testing.SetOriginSend(five)
	for _, delay := range []int64{0, -1, MinDelay - 1, MaxDelay + 1} {
		uassert.AbortsContains(t, cur, "the waiting period must be between 60 and 2592000 seconds", func() {
			Deposit(cross(cur), delay)
		})
	}
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), Balance(alice))
	uassert.Equal(t, int64(0), Delay(alice))
	uassert.Equal(t, "null", Lookup(alice))

	before, accounts := Total()
	deposit(5000000, day, cur)
	uassert.Equal(t, day, Delay(alice))
	// A later deposit lengthens the waiting period, and never shortens it.
	deposit(250000, MinDelay, cur)
	uassert.Equal(t, day, Delay(alice))
	deposit(250000, 7*day, cur)
	uassert.Equal(t, 7*day, Delay(alice))

	uassert.Equal(t, int64(5500000), Balance(alice))
	uassert.Equal(t, 0, Nonce(alice))
	uassert.False(t, Stopped(alice))
	after, nowAccounts := Total()
	uassert.Equal(t, before+5500000, after)
	uassert.Equal(t, accounts+1, nowAccounts)
	uassert.Equal(t, `{"account":"`+alice.String()+`","balance":5500000,"delay":604800,"nonce":0,"stopped":false}`, Lookup(alice))
}

// TestDepositIntoSpentCommit refuses coins for an account whose keys are all
// spent: nothing could stop a withdrawal of them, or renew the keys.
func TestDepositIntoSpentCommit(cur realm, t *testing.T) {
	const spender = "gno.land/r/someone/spender"
	carol := testutils.TestAddress("spent-carol")
	h := newHolder(carol, 0)
	leaves := qrc.Leaves(qrc.MinHeight)
	testing.SetRealm(testing.NewUserRealm(carol))
	register(h, cur)

	// With one key left, a renewal can still bring the keys back.
	testing.SetRealm(testing.NewCodeRealm(spender))
	spend(h, 0, leaves-1, spender, cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	deposit(1000000, day, cur)

	testing.SetRealm(testing.NewCodeRealm(spender))
	spend(h, leaves-1, leaves, spender, cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{chain.Coin{Denom: Denom, Amount: 1000000}})
	uassert.AbortsContains(t, cur, "every one-time key of this account is spent", func() {
		Deposit(cross(cur), day)
	})
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(1000000), Balance(carol))
}

func TestRequest(cur realm, t *testing.T) {
	alice := testutils.TestAddress("request-alice")
	bob := testutils.TestAddress("request-bob")
	h := newHolder(alice, 0)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "holds nothing", func() {
		Request(cross(cur), 1, bob)
	})
	register(h, cur)
	deposit(3000000, day, cur)

	// Only the account itself asks.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/app"))
	uassert.AbortsContains(t, cur, "only the account itself can request a withdrawal", func() {
		Request(cross(cur), 1000000, bob)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "between 1 and 3000000 ugnot", func() {
		Request(cross(cur), 3000001, bob)
	})
	uassert.AbortsContains(t, cur, "between 1 and 3000000 ugnot", func() {
		Request(cross(cur), 0, bob)
	})
	for _, to := range []address{
		address("g1notanaddress"),
		address(strings.ToUpper(bob.String())),
		bech32m(bob),
	} {
		uassert.AbortsContains(t, cur, "written as the chain writes it", func() {
			Request(cross(cur), 1000000, to)
		})
	}
	uassert.AbortsContains(t, cur, "the vault cannot pay itself", func() {
		Request(cross(cur), 1000000, vaultAddress)
	})
	// Nothing paid to the registry or to the first vault could come out.
	for _, to := range []address{chain.PackageAddress(registryPath), chain.PackageAddress(firstPath)} {
		uassert.AbortsContains(t, cur, "the vault cannot pay the registry or the first vault", func() {
			Request(cross(cur), 1000000, to)
		})
	}
	_, _, _, waiting := Pending(alice)
	uassert.False(t, waiting, "a refused request leaves nothing waiting")

	now := time.Now().Unix()
	Request(cross(cur), 1000000, bob)
	amount, to, releaseAt, ok := Pending(alice)
	uassert.True(t, ok)
	uassert.Equal(t, int64(1000000), amount)
	uassert.Equal(t, bob, to)
	uassert.Equal(t, now+day, releaseAt)
	// Asking moves nothing.
	uassert.Equal(t, int64(3000000), Balance(alice))
	uassert.Equal(t,
		`{"account":"`+alice.String()+`","balance":3000000,"delay":86400,"nonce":0,"stopped":false,`+
			`"pendingAmount":1000000,"pendingTo":"`+bob.String()+`","releaseAt":`+strconv.FormatInt(now+day, 10)+`}`,
		Lookup(alice))

	// One request waits at a time.
	uassert.AbortsContains(t, cur, "is waiting already", func() {
		Request(cross(cur), 1000000, alice)
	})

	// A script the account runs asks for it as well as a direct call.
	Cancel(cross(cur))
	testing.SetRealm(runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run"))
	Request(cross(cur), 500000, alice)
	amount, to, _, _ = Pending(alice)
	uassert.Equal(t, int64(500000), amount)
	uassert.Equal(t, alice, to)
}

func TestCancel(cur realm, t *testing.T) {
	alice := testutils.TestAddress("cancel-alice")
	bob := testutils.TestAddress("cancel-bob")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(2000000, MinDelay, cur)

	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Cancel(cross(cur))
	})
	Request(cross(cur), 2000000, bob)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/app"))
	uassert.AbortsContains(t, cur, "only the account itself can cancel its withdrawal", func() {
		Cancel(cross(cur))
	})
	// Someone else's cancel finds nothing of its own to call off.
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Cancel(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur))
	_, _, _, ok := Pending(alice)
	uassert.False(t, ok)

	wait(MinDelay)
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Release(cross(cur), alice)
	})
	uassert.Equal(t, int64(2000000), Balance(alice))
}

func TestRelease(cur realm, t *testing.T) {
	alice := testutils.TestAddress("release-alice")
	bob := testutils.TestAddress("release-bob")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(3000000, day, cur)

	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Release(cross(cur), alice)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Request(cross(cur), 2000000, bob)
	_, _, releaseAt, _ := Pending(alice)

	// Nothing moves before the waiting period is over, whoever asks.
	for _, sender := range []runtime.Realm{relayer, testing.NewUserRealm(alice)} {
		testing.SetRealm(sender)
		uassert.AbortsContains(t, cur, "this withdrawal waits until "+strconv.FormatInt(releaseAt, 10), func() {
			Release(cross(cur), alice)
		})
	}
	wait(day - 1)
	uassert.AbortsContains(t, cur, "this withdrawal waits until", func() {
		Release(cross(cur), alice)
	})

	// Then anyone may send it, and the coins go where the request said.
	wait(1)
	testing.SetRealm(relayer)
	vaultBefore, bobBefore, totalBefore := coinsOf(vaultAddress), coinsOf(bob), total
	Release(cross(cur), alice)
	uassert.Equal(t, bobBefore+2000000, coinsOf(bob))
	uassert.Equal(t, vaultBefore-2000000, coinsOf(vaultAddress))
	uassert.Equal(t, totalBefore-2000000, total)
	uassert.Equal(t, int64(1000000), Balance(alice))
	uassert.Equal(t, 0, Nonce(alice), "a release takes no approval")
	_, _, _, ok := Pending(alice)
	uassert.False(t, ok)

	// It pays once, and the account can ask again.
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Release(cross(cur), alice)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Request(cross(cur), 1000000, alice)
}

// TestStolenUsualKey is what the vault is for. Whoever holds the usual key
// of an account asks for everything; the owner stops it with a one-time key
// from another wallet, then takes the coins out with another.
func TestStolenUsualKey(cur realm, t *testing.T) {
	alice := testutils.TestAddress("stolen-alice")
	mallory := testutils.TestAddress("stolen-mallory")
	fresh := testutils.TestAddress("stolen-fresh")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(10000000, day, cur)

	// Mallory signs with alice's usual key: to the chain, she is alice.
	thief := testing.NewUserRealm(alice)
	testing.SetRealm(thief)
	Request(cross(cur), 10000000, mallory)

	// The owner, from a wallet that has nothing to do with the account.
	wait(60 * 60)
	until := time.Now().Unix() + 60*60
	a, b := h.approveStop(0, 0, until)
	testing.SetRealm(relayer)
	Stop(cross(cur), alice, 0, until, 0, a, b)
	uassert.True(t, Stopped(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 0))
	uassert.Equal(t, 1, Nonce(alice))
	_, _, _, ok := Pending(alice)
	uassert.False(t, ok)

	// The usual key can do nothing more with the coins.
	wait(day)
	testing.SetRealm(thief)
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Release(cross(cur), alice)
	})
	uassert.AbortsContains(t, cur, "a one-time key stopped this account", func() {
		Request(cross(cur), 10000000, mallory)
	})
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Cancel(cross(cur))
	})
	uassert.Equal(t, int64(0), coinsOf(mallory))

	// The one-time keys still can.
	until = time.Now().Unix() + 60*60
	a, b = h.approveWithdraw(1, 10000000, fresh, 1, until)
	testing.SetRealm(relayer)
	Withdraw(cross(cur), alice, 10000000, fresh, 1, until, 1, a, b)
	uassert.Equal(t, int64(10000000), coinsOf(fresh))
	uassert.Equal(t, int64(0), Balance(alice))
}

// TestUnstoppedRequest is the other side: a request nobody stops in time is
// paid, whoever made it. The vault watches nothing and warns nobody.
func TestUnstoppedRequest(cur realm, t *testing.T) {
	alice := testutils.TestAddress("unstopped-alice")
	mallory := testutils.TestAddress("unstopped-mallory")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(4000000, MinDelay, cur)
	Request(cross(cur), 4000000, mallory)

	wait(MinDelay)
	testing.SetRealm(testing.NewUserRealm(mallory))
	Release(cross(cur), alice)
	uassert.Equal(t, int64(4000000), coinsOf(mallory))

	// Too late for a stop to bring anything back.
	until := time.Now().Unix() + 60*60
	a, b := h.approveStop(0, 0, until)
	testing.SetRealm(relayer)
	Stop(cross(cur), alice, 0, until, 0, a, b)
	uassert.True(t, Stopped(alice))
	uassert.Equal(t, int64(0), Balance(alice))
}

func TestStop(cur realm, t *testing.T) {
	alice := testutils.TestAddress("stop-alice")
	bob := testutils.TestAddress("stop-bob")
	nobody := testutils.TestAddress("stop-nobody")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)

	now := time.Now().Unix()
	until := now + 3600
	a, b := h.approveStop(0, 0, until)
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "this account never deposited here", func() {
		Stop(cross(cur), alice, 0, until, 0, a, b)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	deposit(2000000, day, cur)
	Request(cross(cur), 2000000, bob)

	// Whoever sees an approval cannot change a word of it.
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Stop(cross(cur), alice, 0, until+1, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Stop(cross(cur), alice, 0, until, 1, a, b)
	})
	// A withdrawal approved with the same nonce is not a stop.
	wa, wb := h.approveWithdraw(1, 2000000, bob, 0, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Stop(cross(cur), alice, 0, until, 1, wa, wb)
	})
	// Nor is a stop approved for another realm, such as the first vault.
	ea, eb := h.sign(firstPath, 2, StopPayload(0, until))
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Stop(cross(cur), alice, 0, until, 2, ea, eb)
	})

	// What the vault checks itself.
	uassert.AbortsContains(t, cur, "carries nonce 1, and the next approval of this account must carry nonce 0", func() {
		Stop(cross(cur), alice, 1, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "this account never deposited here", func() {
		Stop(cross(cur), nobody, 0, until, 0, a, b)
	})
	// The account as the chain writes it, and in no other spelling.
	uassert.AbortsContains(t, cur, "this account never deposited here", func() {
		Stop(cross(cur), address(strings.ToUpper(alice.String())), 0, until, 0, a, b)
	})
	lateA, lateB := h.approveStop(3, 0, now-1)
	uassert.AbortsContains(t, cur, "was valid until "+strconv.FormatInt(now-1, 10), func() {
		Stop(cross(cur), alice, 0, now-1, 3, lateA, lateB)
	})
	for leaf := 0; leaf < 4; leaf++ {
		uassert.False(t, qrcregistry.IsUsed(alice, leaf), "a refused stop spends no key")
	}
	uassert.False(t, Stopped(alice))

	Stop(cross(cur), alice, 0, until, 0, a, b)
	uassert.True(t, Stopped(alice))
	uassert.Equal(t, 1, Nonce(alice))
	uassert.Equal(t, int64(2000000), Balance(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 0))

	// A stop goes through once, and a stopped account needs no other.
	uassert.AbortsContains(t, cur, "stopped already", func() {
		Stop(cross(cur), alice, 0, until, 0, a, b)
	})
	nextA, nextB := h.approveStop(4, 1, until)
	uassert.AbortsContains(t, cur, "stopped already", func() {
		Stop(cross(cur), alice, 1, until, 4, nextA, nextB)
	})
	uassert.False(t, qrcregistry.IsUsed(alice, 4))

	// Deposits still come in, and only the one-time keys take them out.
	testing.SetRealm(testing.NewUserRealm(alice))
	deposit(1000000, day, cur)
	uassert.Equal(t, int64(3000000), Balance(alice))
	uassert.AbortsContains(t, cur, "a one-time key stopped this account", func() {
		Request(cross(cur), 1, alice)
	})
}

// TestStopFirst stops an account before anything was requested, as an owner
// does who learns the usual key leaked before the thief uses it.
func TestStopFirst(cur realm, t *testing.T) {
	alice := testutils.TestAddress("stopfirst-alice")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(1000000, day, cur)

	until := time.Now().Unix() + 3600
	a, b := h.approveStop(0, 0, until)
	testing.SetRealm(relayer)
	Stop(cross(cur), alice, 0, until, 0, a, b)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "a one-time key stopped this account", func() {
		Request(cross(cur), 1000000, alice)
	})
	uassert.True(t, strings.Contains(Lookup(alice), `"nonce":1,"stopped":true}`))
}

func TestWithdraw(cur realm, t *testing.T) {
	alice := testutils.TestAddress("withdraw-alice")
	bob := testutils.TestAddress("withdraw-bob")
	mallory := testutils.TestAddress("withdraw-mallory")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(5000000, day, cur)
	Request(cross(cur), 4000000, mallory)

	now := time.Now().Unix()
	until := now + 3600
	a, b := h.approveWithdraw(0, 2000000, bob, 0, until)

	// Whoever sees an approval cannot change a word of it.
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 2000000, mallory, 0, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 3000000, bob, 0, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until+1, 0, a, b)
	})
	// A stop approved with the same nonce is not a withdrawal.
	sa, sb := h.approveStop(1, 0, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until, 1, sa, sb)
	})

	// What the vault checks itself.
	uassert.AbortsContains(t, cur, "carries nonce 1, and the next approval of this account must carry nonce 0", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 1, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "between 1 and 5000000 ugnot", func() {
		Withdraw(cross(cur), alice, 5000001, bob, 0, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "between 1 and 5000000 ugnot", func() {
		Withdraw(cross(cur), alice, 0, bob, 0, until, 0, a, b)
	})
	uassert.AbortsContains(t, cur, "holds nothing", func() {
		Withdraw(cross(cur), bob, 1, bob, 0, until, 0, a, b)
	})
	for _, to := range []address{
		address("g1notanaddress"),
		address(strings.ToUpper(bob.String())),
		bech32m(bob),
		// The vault's own address in another spelling is no way around the
		// check below.
		address(strings.ToUpper(vaultAddress.String())),
		bech32m(vaultAddress),
	} {
		uassert.AbortsContains(t, cur, "written as the chain writes it", func() {
			Withdraw(cross(cur), alice, 2000000, to, 0, until, 0, a, b)
		})
	}
	uassert.AbortsContains(t, cur, "the vault cannot pay itself", func() {
		Withdraw(cross(cur), alice, 2000000, vaultAddress, 0, until, 0, a, b)
	})
	for _, to := range []address{chain.PackageAddress(registryPath), chain.PackageAddress(firstPath)} {
		uassert.AbortsContains(t, cur, "the vault cannot pay the registry or the first vault", func() {
			Withdraw(cross(cur), alice, 2000000, to, 0, until, 0, a, b)
		})
	}
	lateA, lateB := h.approveWithdraw(2, 2000000, bob, 0, now-1)
	uassert.AbortsContains(t, cur, "was valid until "+strconv.FormatInt(now-1, 10), func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, now-1, 2, lateA, lateB)
	})
	for leaf := 0; leaf < 3; leaf++ {
		uassert.False(t, qrcregistry.IsUsed(alice, leaf), "a refused withdrawal spends no key")
	}
	uassert.Equal(t, int64(5000000), Balance(alice))

	// It pays at once, and calls off what was waiting.
	vaultBefore, bobBefore := coinsOf(vaultAddress), coinsOf(bob)
	Withdraw(cross(cur), alice, 2000000, bob, 0, until, 0, a, b)
	uassert.Equal(t, bobBefore+2000000, coinsOf(bob))
	uassert.Equal(t, vaultBefore-2000000, coinsOf(vaultAddress))
	uassert.Equal(t, int64(3000000), Balance(alice))
	uassert.Equal(t, 1, Nonce(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 0))
	uassert.False(t, Stopped(alice), "a withdrawal stops nothing")
	_, _, _, ok := Pending(alice)
	uassert.False(t, ok)
	wait(day)
	uassert.AbortsContains(t, cur, "no withdrawal of this account is waiting", func() {
		Release(cross(cur), alice)
	})

	// An approval goes through once.
	uassert.AbortsContains(t, cur, "carries nonce 0", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until+day, 0, a, b)
	})

	// Sent by the account itself, a withdrawal still needs an approval.
	until = time.Now().Unix() + 3600
	testing.SetRealm(testing.NewUserRealm(alice))
	nextA, nextB := h.approveWithdraw(3, 1000000, alice, 1, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 3000000, alice, 1, until, 3, nextA, nextB)
	})
	Withdraw(cross(cur), alice, 1000000, alice, 1, until, 3, nextA, nextB)
	uassert.Equal(t, int64(2000000), Balance(alice))
	uassert.Equal(t, 2, Nonce(alice))
}

// TestReplaceApproval signs a stop and a withdrawal with the same nonce: the
// first to land goes through, and the other never can.
func TestReplaceApproval(cur realm, t *testing.T) {
	alice := testutils.TestAddress("replace-alice")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(1000000, day, cur)
	until := time.Now().Unix() + 3600

	stopA, stopB := h.approveStop(0, 0, until)
	backA, backB := h.approveWithdraw(1, 400000, alice, 0, until)

	testing.SetRealm(relayer)
	Withdraw(cross(cur), alice, 400000, alice, 0, until, 1, backA, backB)
	uassert.AbortsContains(t, cur, "carries nonce 0", func() {
		Stop(cross(cur), alice, 0, until, 0, stopA, stopB)
	})
	uassert.False(t, Stopped(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 1))
	// The key of the replaced approval is still unspent in the registry, but
	// its signature is out: a wallet never signs with it again.
	uassert.False(t, qrcregistry.IsUsed(alice, 0))
}

// TestRenewal renews the keys of an account: approvals signed with the old
// keys die with them, and the new keys stop and open the vault.
func TestRenewal(cur realm, t *testing.T) {
	alice := testutils.TestAddress("renewal-alice")
	bob := testutils.TestAddress("renewal-bob")
	first := newHolder(alice, 0)
	second := newHolder(alice, 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(first, cur)
	deposit(3000000, day, cur)
	Request(cross(cur), 3000000, bob)
	until := time.Now().Unix() + 3600
	oldA, oldB := first.approveStop(0, 0, until)

	testing.SetRealm(relayer)
	rotate(first, 1, second, cur)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Stop(cross(cur), alice, 0, until, 0, oldA, oldB)
	})
	newA, newB := second.approveStop(0, 0, until)
	Stop(cross(cur), alice, 0, until, 0, newA, newB)
	uassert.True(t, Stopped(alice))

	a, b := second.approveWithdraw(1, 1000000, bob, 1, until)
	Withdraw(cross(cur), alice, 1000000, bob, 1, until, 1, a, b)
	uassert.Equal(t, int64(2000000), Balance(alice))
	uassert.Equal(t, 2, Nonce(alice))
}

// TestLastKey spends the keys of a commit until one is left: the vault keeps
// that one for a renewal, for stops as for withdrawals.
func TestLastKey(cur realm, t *testing.T) {
	const burner = "gno.land/r/someone/burner"
	alice := testutils.TestAddress("lastkey-alice")
	bob := testutils.TestAddress("lastkey-bob")
	first := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(first, cur)
	deposit(2000000, day, cur)
	Request(cross(cur), 2000000, bob)
	leaves := qrc.Leaves(qrc.MinHeight)
	until := time.Now().Unix() + 3600

	// Another app spends every key but the last one.
	testing.SetRealm(testing.NewCodeRealm(burner))
	spend(first, 0, leaves-1, burner, cur)
	uassert.True(t, strings.Contains(Render(alice.String()), "| One-time keys left | 1 |"))

	// The vault refuses before it looks at the proofs, so a wallet learns it
	// without signing anything with the last key.
	last := leaves - 1
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "kept for a renewal", func() {
		Stop(cross(cur), alice, 0, until, last, nil, nil)
	})
	uassert.AbortsContains(t, cur, "kept for a renewal", func() {
		Withdraw(cross(cur), alice, 1000000, bob, 0, until, last, nil, nil)
	})
	uassert.False(t, qrcregistry.IsUsed(alice, last))

	// Renewed with that key, the account stops what is waiting in time.
	second := newHolder(alice, 1)
	rotate(first, last, second, cur)
	a, b := second.approveStop(0, 0, until)
	Stop(cross(cur), alice, 0, until, 0, a, b)
	uassert.True(t, Stopped(alice))
	uassert.Equal(t, int64(2000000), Balance(alice))
}

func TestRender(cur realm, t *testing.T) {
	alice := testutils.TestAddress("render-alice")
	bob := testutils.TestAddress("render-bob")
	carol := testutils.TestAddress("render-carol")
	nobody := testutils.TestAddress("render-nobody")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(2500000, 2*60, cur)
	registry := "/" + strings.TrimPrefix(registryPath, "gno.land/")
	first := "/" + strings.TrimPrefix(firstPath, "gno.land/")

	home := Render("")
	amount, accounts := Total()
	for _, want := range []string{
		"# Vault\n",
		"[registry](" + registry + ")",
		"The vault holds **" + gnot(amount) + " GNOT** for **" + strconv.Itoa(accounts) + "** accounts.",
		"<gno-form path=\"account\">",
		"| Stop | a one-time key | at once: the waiting withdrawal is cancelled, and the usual key can request no more |",
		"    stop nonce 0 valid until 1767225600\n",
		"    withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 1 valid until 1767225600\n",
		"[The first version](" + first + ")",
	} {
		if !strings.Contains(home, want) {
			t.Fatalf("the home page lacks %q:\n%s", want, home)
		}
	}

	page := Render(alice.String())
	for _, want := range []string{
		"# " + alice.String() + "\n",
		"The vault holds **2.5 GNOT** for this account.",
		"| Waiting period | 2 minutes |",
		"| Usual key | can request withdrawals |",
		"| Nonce of the next approval | 0 |",
		"| One-time keys left | 64 |",
		"[Its commit in the registry](" + registry + ":" + alice.String() + ")",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("the account page lacks %q:\n%s", want, page)
		}
	}
	if strings.Contains(page, "Waiting withdrawal") {
		t.Fatalf("the account page shows a withdrawal nobody asked for:\n%s", page)
	}
	uassert.Equal(t, page, Render("account?address="+alice.String()))
	uassert.Equal(t, page, Render("account?address=+"+strings.ToUpper(alice.String())+"+"))
	// The same address under the bech32m checksum shows the same page.
	spelled := bech32m(alice)
	uassert.True(t, spelled.IsValid())
	uassert.NotEqual(t, alice, spelled)
	uassert.Equal(t, page, Render(spelled.String()))
	uassert.Equal(t, page, Render(strings.ToUpper(spelled.String())))

	Request(cross(cur), 1500000, bob)
	_, _, releaseAt, _ := Pending(alice)
	page = Render(alice.String())
	for _, want := range []string{
		"## Waiting withdrawal\n",
		"**1.5 GNOT** to `" + bob.String() + "`.",
		"Anyone can send Release from " + when(releaseAt) + ".",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("the account page lacks %q:\n%s", want, page)
		}
	}

	until := time.Now().Unix() + 3600
	a, b := h.approveStop(0, 0, until)
	testing.SetRealm(relayer)
	Stop(cross(cur), alice, 0, until, 0, a, b)
	page = Render(alice.String())
	uassert.True(t, strings.Contains(page, "| Usual key | stopped: only the one-time keys take the coins out |"))
	uassert.True(t, strings.Contains(page, "| Nonce of the next approval | 1 |"))
	uassert.False(t, strings.Contains(page, "Waiting withdrawal"))

	testing.SetRealm(testing.NewUserRealm(carol))
	register(newHolder(carol, 0), cur)
	uassert.True(t, strings.Contains(Render(carol.String()), "This account never deposited here."))
	uassert.True(t, strings.Contains(Render(nobody.String()), "no commit in the [registry]"))
	uassert.True(t, strings.Contains(Render("account?address=g1nope"), "# Not an address"))
}

func TestWhen(t *testing.T) {
	uassert.Equal(t, "2026-01-01 00:00:00 UTC", when(1767225600))
	uassert.Equal(t, "1970-01-01 00:01:00 UTC", when(60))
}

func TestDuration(t *testing.T) {
	for seconds, want := range map[int64]string{
		0:           "0 seconds",
		1:           "1 second",
		60:          "1 minute",
		90:          "1 minute 30 seconds",
		2 * 60:      "2 minutes",
		60 * 60:     "1 hour",
		day:         "1 day",
		day + 43200: "1 day 12 hours",
		7 * day:     "7 days",
		MaxDelay:    "30 days",
	} {
		uassert.Equal(t, want, duration(seconds))
	}
}

func TestGnot(t *testing.T) {
	for amount, want := range map[int64]string{
		0:          "0",
		1:          "0.000001",
		250000:     "0.25",
		1000000:    "1",
		2500000:    "2.5",
		1234567890: "1234.56789",
	} {
		uassert.Equal(t, want, gnot(amount))
	}
}
