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

const vaultPath = "gno.land/r/nym-rootlatch001/qrcvault/v1"

var (
	vaultAddress = chain.PackageAddress(vaultPath)

	// relayer has nothing to do with any account here. Withdrawals sent from
	// it must stand on their approvals alone.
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
	entropy := sha256.Sum256([]byte("vault test entropy of " + account.String()))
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

// approve signs, with one-time key number leaf, the payment of amount ugnot
// to the address to by this vault.
func (h *holder) approve(leaf int, amount int64, to address, nonce int, validUntil int64) (proofSHA256, proofKeccak256 []byte) {
	return h.approveFor(vaultPath, leaf, amount, to, nonce, validUntil)
}

// approveFor signs the same payment for the realm at app.
func (h *holder) approveFor(app string, leaf int, amount int64, to address, nonce int, validUntil int64) (proofSHA256, proofKeccak256 []byte) {
	payload := WithdrawPayload(amount, to, nonce, validUntil)
	return h.kit.Sign(leaf, qrc.AuthorizeMessage(h.id, uint32(leaf), app, []byte(payload)))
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

// deposit deposits amount ugnot for the calling account, the coins moved to
// the vault first, as the chain moves them before the call.
func deposit(amount int64, rlm realm) {
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: amount}}
	testing.SetOriginSend(coins)
	testing.IssueCoins(vaultAddress, coins)
	Deposit(cross(rlm))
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

func coinsOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

func TestWithdrawPayload(t *testing.T) {
	// What a wallet signs: any implementation must write these very bytes.
	uassert.Equal(t,
		"withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600",
		WithdrawPayload(2500000, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 0, 1767225600))
	uassert.Equal(t,
		"withdraw 1ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 41 valid until 0",
		WithdrawPayload(1, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 41, 0))
}

func TestDeposit(cur realm, t *testing.T) {
	alice := testutils.TestAddress("deposit-alice")
	h := newHolder(alice, 0)
	five := chain.Coins{chain.Coin{Denom: Denom, Amount: 5000000}}

	// Coins nothing could take out are refused.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(five)
	uassert.AbortsContains(t, cur, "no commit in the registry", func() {
		Deposit(cross(cur))
	})
	register(h, cur)

	// The coins sent with a transaction reach the vault only when the
	// account calls it directly.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/app"))
	uassert.AbortsContains(t, cur, "direct call", func() {
		Deposit(cross(cur))
	})
	// A script run by the account itself receives the coins, not the vault.
	testing.SetRealm(runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run"))
	uassert.AbortsContains(t, cur, "direct call", func() {
		Deposit(cross(cur))
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	for _, sent := range []chain.Coins{
		nil,
		{chain.Coin{Denom: "uatom", Amount: 5}},
		{chain.Coin{Denom: Denom, Amount: 5}, chain.Coin{Denom: "uatom", Amount: 5}},
	} {
		testing.SetOriginSend(sent)
		uassert.AbortsContains(t, cur, "send ugnot with the call, and nothing else", func() {
			Deposit(cross(cur))
		})
	}
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(0), Balance(alice))

	before, accounts := Total()
	deposit(5000000, cur)
	deposit(250000, cur)
	uassert.Equal(t, int64(5250000), Balance(alice))
	uassert.Equal(t, 0, Nonce(alice))
	after, nowAccounts := Total()
	uassert.Equal(t, before+5250000, after)
	uassert.Equal(t, accounts+1, nowAccounts)
}

// TestDepositIntoSpentCommit refuses coins for an account whose keys are all
// spent: it can neither withdraw nor renew, so nothing could take them out.
func TestDepositIntoSpentCommit(cur realm, t *testing.T) {
	const spender = "gno.land/r/someone/spender"
	carol := testutils.TestAddress("spent-carol")
	h := newHolder(carol, 0)
	leaves := qrc.Leaves(qrc.MinHeight)
	testing.SetRealm(testing.NewUserRealm(carol))
	register(h, cur)

	// With one key left, a renewal can still bring the coins out.
	testing.SetRealm(testing.NewCodeRealm(spender))
	spend(h, 0, leaves-1, spender, cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	deposit(1000000, cur)

	testing.SetRealm(testing.NewCodeRealm(spender))
	spend(h, leaves-1, leaves, spender, cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{chain.Coin{Denom: Denom, Amount: 1000000}})
	uassert.AbortsContains(t, cur, "every one-time key of this account is spent", func() {
		Deposit(cross(cur))
	})
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(1000000), Balance(carol))
}

func TestWithdraw(cur realm, t *testing.T) {
	alice := testutils.TestAddress("withdraw-alice")
	bob := testutils.TestAddress("withdraw-bob")
	mallory := testutils.TestAddress("withdraw-mallory")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(5000000, cur)

	now := time.Now().Unix()
	until := now + 3600
	a, b := h.approve(0, 2000000, bob, 0, until)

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
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until, 1, a, b)
	})

	// An approval made out to another realm does not open this one.
	elsewhereA, elsewhereB := h.approveFor("gno.land/r/someone/vault", 1, 2000000, bob, 0, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until, 1, elsewhereA, elsewhereB)
	})

	// What the vault checks itself.
	uassert.AbortsContains(t, cur, "carries nonce 1, and the next withdrawal of this account must carry nonce 0", func() {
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
	uassert.AbortsContains(t, cur, "to is not an address", func() {
		Withdraw(cross(cur), alice, 2000000, address("g1notanaddress"), 0, until, 0, a, b)
	})
	for _, self := range []address{vaultAddress, address(strings.ToUpper(vaultAddress.String()))} {
		uassert.AbortsContains(t, cur, "the vault cannot pay itself", func() {
			Withdraw(cross(cur), alice, 2000000, self, 0, until, 0, a, b)
		})
	}
	lateA, lateB := h.approve(2, 2000000, bob, 0, now-1)
	uassert.AbortsContains(t, cur, "was valid until "+strconv.FormatInt(now-1, 10), func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, now-1, 2, lateA, lateB)
	})
	for leaf := 0; leaf < 3; leaf++ {
		uassert.False(t, qrcregistry.IsUsed(alice, leaf), "a refused withdrawal spends no key")
	}
	uassert.Equal(t, int64(5000000), Balance(alice))

	vaultBefore, bobBefore := coinsOf(vaultAddress), coinsOf(bob)
	Withdraw(cross(cur), alice, 2000000, bob, 0, until, 0, a, b)
	uassert.Equal(t, bobBefore+2000000, coinsOf(bob))
	uassert.Equal(t, vaultBefore-2000000, coinsOf(vaultAddress))
	uassert.Equal(t, int64(3000000), Balance(alice))
	uassert.Equal(t, 1, Nonce(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 0))

	// An approval goes through once.
	uassert.AbortsContains(t, cur, "carries nonce 0", func() {
		Withdraw(cross(cur), alice, 2000000, bob, 0, until, 0, a, b)
	})

	// Sent by the account itself, a withdrawal still needs an approval.
	testing.SetRealm(testing.NewUserRealm(alice))
	nextA, nextB := h.approve(3, 1000000, alice, 1, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 3000000, alice, 1, until, 3, nextA, nextB)
	})
	Withdraw(cross(cur), alice, 1000000, alice, 1, until, 3, nextA, nextB)
	uassert.Equal(t, int64(2000000), Balance(alice))
	uassert.Equal(t, 2, Nonce(alice))
}

// TestReplaceApproval signs two approvals with the same nonce: the first to
// land goes through, and the other never can.
func TestReplaceApproval(cur realm, t *testing.T) {
	alice := testutils.TestAddress("replace-alice")
	bob := testutils.TestAddress("replace-bob")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(1000000, cur)
	until := time.Now().Unix() + 3600

	toBobA, toBobB := h.approve(0, 500000, bob, 0, until)
	backA, backB := h.approve(1, 400000, alice, 0, until)

	testing.SetRealm(relayer)
	Withdraw(cross(cur), alice, 400000, alice, 0, until, 1, backA, backB)
	uassert.AbortsContains(t, cur, "carries nonce 0", func() {
		Withdraw(cross(cur), alice, 500000, bob, 0, until, 0, toBobA, toBobB)
	})
	uassert.Equal(t, int64(600000), Balance(alice))
	uassert.True(t, qrcregistry.IsUsed(alice, 1))
	// The key of the replaced approval is still unspent in the registry, but
	// its signature is out: a wallet never signs with it again.
	uassert.False(t, qrcregistry.IsUsed(alice, 0))
}

// TestRenewal renews the keys of an account: approvals signed with the old
// keys die with them, and the new keys open the vault.
func TestRenewal(cur realm, t *testing.T) {
	alice := testutils.TestAddress("renewal-alice")
	bob := testutils.TestAddress("renewal-bob")
	first := newHolder(alice, 0)
	second := newHolder(alice, 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(first, cur)
	deposit(3000000, cur)
	until := time.Now().Unix() + 3600
	oldA, oldB := first.approve(0, 1000000, bob, 0, until)

	testing.SetRealm(relayer)
	rotate(first, 1, second, cur)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		Withdraw(cross(cur), alice, 1000000, bob, 0, until, 0, oldA, oldB)
	})
	newA, newB := second.approve(0, 1000000, bob, 0, until)
	Withdraw(cross(cur), alice, 1000000, bob, 0, until, 0, newA, newB)
	uassert.Equal(t, int64(2000000), Balance(alice))
	uassert.Equal(t, 1, Nonce(alice))
}

// TestLastKey spends the keys of a commit until one is left: the vault keeps
// that one for a renewal.
func TestLastKey(cur realm, t *testing.T) {
	const burner = "gno.land/r/someone/burner"
	alice := testutils.TestAddress("lastkey-alice")
	bob := testutils.TestAddress("lastkey-bob")
	first := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(first, cur)
	deposit(2000000, cur)
	leaves := qrc.Leaves(qrc.MinHeight)
	until := time.Now().Unix() + 3600

	// Another app spends every key but the last two.
	testing.SetRealm(testing.NewCodeRealm(burner))
	spend(first, 0, leaves-2, burner, cur)

	testing.SetRealm(relayer)
	a, b := first.approve(leaves-2, 1000000, bob, 0, until)
	Withdraw(cross(cur), alice, 1000000, bob, 0, until, leaves-2, a, b)
	uassert.True(t, strings.Contains(Render(alice.String()), "| One-time keys left | 1 |"))

	// The vault refuses before it looks at the proofs, so a wallet learns it
	// without signing anything with the last key.
	last := leaves - 1
	uassert.AbortsContains(t, cur, "kept for a renewal", func() {
		Withdraw(cross(cur), alice, 1000000, bob, 1, until, last, nil, nil)
	})
	uassert.False(t, qrcregistry.IsUsed(alice, last))

	// Renewed with that key, the account withdraws again.
	second := newHolder(alice, 1)
	rotate(first, last, second, cur)
	a, b = second.approve(0, 1000000, bob, 1, until)
	Withdraw(cross(cur), alice, 1000000, bob, 1, until, 0, a, b)
	uassert.Equal(t, int64(0), Balance(alice))
	uassert.Equal(t, 2, Nonce(alice))
	uassert.AbortsContains(t, cur, "holds nothing", func() {
		Withdraw(cross(cur), alice, 1, bob, 2, until, 1, nil, nil)
	})
}

func TestRender(cur realm, t *testing.T) {
	alice := testutils.TestAddress("render-alice")
	nobody := testutils.TestAddress("render-nobody")
	h := newHolder(alice, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	register(h, cur)
	deposit(2500000, cur)
	registry := "/" + strings.TrimPrefix(registryPath, "gno.land/")

	home := Render("")
	amount, accounts := Total()
	for _, want := range []string{
		"# Vault\n",
		"[registry](" + registry + ")",
		"The vault holds **" + gnot(amount) + " GNOT** for **" + strconv.Itoa(accounts) + "** accounts.",
		"<gno-form path=\"account\">",
		"    withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600\n",
	} {
		if !strings.Contains(home, want) {
			t.Fatalf("the home page lacks %q:\n%s", want, home)
		}
	}

	page := Render(alice.String())
	for _, want := range []string{
		"# " + alice.String() + "\n",
		"The vault holds **2.5 GNOT** for this account.",
		"| Nonce of the next withdrawal | 0 |",
		"| One-time keys left | 64 |",
		"[Its commit in the registry](" + registry + ":" + alice.String() + ")",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("the account page lacks %q:\n%s", want, page)
		}
	}
	uassert.Equal(t, page, Render("account?address="+alice.String()))
	uassert.Equal(t, page, Render("account?address=+"+strings.ToUpper(alice.String())+"+"))

	// The same address under the bech32m checksum, which IsValid accepts too,
	// shows the same page.
	hrp, data, err := bech32.Decode(alice.String())
	if err != nil {
		panic(err)
	}
	spelled, err := bech32.EncodeM(hrp, data)
	if err != nil {
		panic(err)
	}
	uassert.True(t, address(spelled).IsValid())
	uassert.NotEqual(t, alice.String(), spelled)
	uassert.Equal(t, page, Render(spelled))
	uassert.Equal(t, page, Render(strings.ToUpper(spelled)))

	uassert.True(t, strings.Contains(Render(nobody.String()), "no commit in the [registry]"))
	uassert.True(t, strings.Contains(Render("account?address=g1nope"), "# Not an address"))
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
