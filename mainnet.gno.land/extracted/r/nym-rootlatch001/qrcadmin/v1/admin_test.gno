package qrcadmin

import (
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

const adminPath = "gno.land/r/nym-rootlatch001/qrcadmin/v1"

var (
	// relayer has nothing to do with any account here. Hand-overs sent from
	// it must stand on their approvals alone.
	relayer = testing.NewUserRealm(testutils.TestAddress("admin-relayer"))

	// publisher plays the account that publishes the realm. No account
	// publishes it in a test, so the seat starts empty: TestEmptySeat seats
	// publisher there, as publishing does on a chain.
	publisher = testutils.TestAddress("admin-publisher")

	// holders keeps, by address, the holder of each account protected in
	// these tests. The seat moves from test to test, so each test takes the
	// holder of whoever holds it.
	holders = map[string]*holder{}
)

// holder plays the owner of an account: it holds the one-time keys of one
// commit and signs with them, as a wallet would off-chain.
type holder struct {
	account address
	id      qrc.ID
	kit     *qrcsigner.Kit
	next    int // the next one-time key that never signed anything
}

// newHolder derives the commit number generation of account. Every
// generation of an account comes from one secret, as in a wallet.
func newHolder(account address, generation uint32) *holder {
	entropy := sha256.Sum256([]byte("admin test entropy of " + account.String()))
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

// take returns the next one-time key of h that never signed anything, as a
// wallet keeps a journal of the keys it used.
func (h *holder) take() int {
	leaf := h.next
	h.next++
	return leaf
}

// sign signs payload for the realm at app with one-time key number leaf.
func (h *holder) sign(app string, leaf int, payload string) (proofSHA256, proofKeccak256 []byte) {
	return h.kit.Sign(leaf, qrc.AuthorizeMessage(h.id, uint32(leaf), app, []byte(payload)))
}

// approveHandOver signs, with one-time key number leaf, the hand-over of the
// seat to the account to.
func (h *holder) approveHandOver(leaf int, to address, nonce int, validUntil int64) (proofSHA256, proofKeccak256 []byte) {
	return h.sign(adminPath, leaf, HandOverPayload(to, nonce, validUntil))
}

// The helpers below take the realm last because a function that takes it
// first is a crossing function. The test must have made the right account
// the caller beforehand: testing.SetRealm only acts on the function that
// calls it.

// protect registers a commit for account, which must be the caller, and
// returns the holder of its keys.
func protect(account address, rlm realm) *holder {
	h := newHolder(account, 0)
	rootSHA256, rootKeccak256 := h.roots()
	qrcregistry.Register(cross(rlm), rootSHA256, rootKeccak256, qrc.MinHeight)
	holders[account.String()] = h
	return h
}

// seat returns the holder of the account that holds the seat.
func seat() *holder {
	h := holders[Admin().String()]
	if h == nil {
		panic("the admin protected no account in these tests")
	}
	return h
}

// handOver hands the seat to the account to with the next one-time key of
// the admin.
func handOver(to address, rlm realm) {
	h := seat()
	leaf := h.take()
	nonce := Nonce()
	until := time.Now().Unix() + 3600
	a, b := h.approveHandOver(leaf, to, nonce, until)
	HandOver(cross(rlm), to, nonce, until, leaf, a, b)
}

// spend spends the one-time keys from to to-1 of h's commit on approvals for
// the realm at app, which must be the calling realm.
func spend(h *holder, from, to int, app string, rlm realm) {
	payload := []byte("spent in another app")
	for leaf := from; leaf < to; leaf++ {
		a, b := h.kit.Sign(leaf, qrc.AuthorizeMessage(h.id, uint32(leaf), app, payload))
		qrcregistry.Authorize(cross(rlm), h.account, leaf, payload, a, b)
	}
	h.next = to
}

// rotate moves h's account to next's commit with one-time key number leaf.
func rotate(h *holder, leaf int, next *holder, rlm realm) {
	rawSHA256, rawKeccak256 := next.kit.Roots()
	proofSHA256, proofKeccak256 := h.kit.Sign(leaf, qrc.RotateMessage(h.id, uint32(leaf), rawSHA256, rawKeccak256, qrc.MinHeight))
	rootSHA256, rootKeccak256 := next.roots()
	qrcregistry.Rotate(cross(rlm), h.account, leaf, rootSHA256, rootKeccak256, qrc.MinHeight, proofSHA256, proofKeccak256)
	holders[h.account.String()] = next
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

func TestPayload(t *testing.T) {
	// What a wallet signs: any implementation must write these very bytes.
	uassert.Equal(t,
		"hand over to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600",
		HandOverPayload("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 0, 1767225600))
	uassert.Equal(t,
		"hand over to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 41 valid until 0",
		HandOverPayload("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 41, 0))
}

// TestEmptySeat runs before the other tests that touch the seat. In a test,
// no account publishes the realm, so the seat starts empty and nothing can
// move it: no caller is the admin, and no commit belongs to an empty address.
func TestEmptySeat(cur realm, t *testing.T) {
	bob := testutils.TestAddress("empty-bob")
	uassert.Equal(t, address(""), Admin())
	testing.SetRealm(testing.NewUserRealm(bob))
	protect(bob, cur)
	uassert.AbortsContains(t, cur, "only the admin can set the notice", func() {
		SetNotice(cross(cur), "mine now")
	})
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "the admin has no commit in the registry", func() {
		HandOver(cross(cur), bob, 0, time.Now().Unix()+3600, 0, nil, nil)
	})

	// What publishing does on a chain: init seats the account that sent the
	// package.
	admin = publisher
	uassert.Equal(t, publisher, Admin())
	uassert.Equal(t, 0, Nonce())
}

func TestSetNotice(cur realm, t *testing.T) {
	stranger := testutils.TestAddress("notice-stranger")
	testing.SetRealm(testing.NewUserRealm(publisher))
	SetNotice(cross(cur), "Open from 9 to 5, UTC.")
	uassert.Equal(t, "Open from 9 to 5, UTC.", Notice())

	longest := strings.Repeat("a", NoticeMax)
	SetNotice(cross(cur), longest)
	uassert.Equal(t, longest, Notice())
	uassert.AbortsContains(t, cur, "at most "+strconv.Itoa(NoticeMax)+" characters long", func() {
		SetNotice(cross(cur), longest+"a")
	})
	uassert.AbortsContains(t, cur, "printable ASCII characters, on one line", func() {
		SetNotice(cross(cur), "two\nlines")
	})
	uassert.AbortsContains(t, cur, "printable ASCII characters, on one line", func() {
		SetNotice(cross(cur), "caf\u00e9")
	})
	uassert.Equal(t, longest, Notice())
	SetNotice(cross(cur), "")
	uassert.Equal(t, "", Notice())

	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "only the admin can set the notice", func() {
		SetNotice(cross(cur), "mine now")
	})
	// Nor can a realm, whatever calls it.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/caller"))
	uassert.AbortsContains(t, cur, "only the admin can set the notice", func() {
		SetNotice(cross(cur), "mine now")
	})
	uassert.Equal(t, "", Notice())
}

func TestHandOver(cur realm, t *testing.T) {
	alice := testutils.TestAddress("handover-alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	protect(alice, cur)

	// Until the admin holds a commit, nothing can hand the seat over.
	uassert.True(t, strings.Contains(Render(""), "| One-time keys left | none: the admin holds no commit, so nothing can hand the seat over |"))
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "the admin has no commit in the registry", func() {
		HandOver(cross(cur), alice, 0, time.Now().Unix()+3600, 0, nil, nil)
	})

	testing.SetRealm(testing.NewUserRealm(publisher))
	first := protect(publisher, cur)
	testing.SetRealm(relayer)
	handOver(alice, cur)
	uassert.Equal(t, alice, Admin())
	uassert.Equal(t, 1, Nonce())
	uassert.True(t, qrcregistry.IsUsed(publisher, 0))
	uassert.Equal(t, 1, first.next)

	// The usual key of the old admin has no say any more, and that of the
	// new admin has.
	testing.SetRealm(testing.NewUserRealm(publisher))
	uassert.AbortsContains(t, cur, "only the admin can set the notice", func() {
		SetNotice(cross(cur), "still mine")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	SetNotice(cross(cur), "Alice holds the seat.")
	uassert.Equal(t, "Alice holds the seat.", Notice())
}

// TestStolenUsualKey plays a thief who holds the usual key of the admin.
func TestStolenUsualKey(cur realm, t *testing.T) {
	owner := seat()
	mallory := testutils.TestAddress("stolen-mallory")
	fresh := testutils.TestAddress("stolen-fresh")
	testing.SetRealm(testing.NewUserRealm(mallory))
	thiefKeys := protect(mallory, cur)
	testing.SetRealm(testing.NewUserRealm(fresh))
	protect(fresh, cur)

	// To the chain, the thief is the admin, so the everyday part is the
	// thief's to do.
	thief := testing.NewUserRealm(owner.account)
	testing.SetRealm(thief)
	SetNotice(cross(cur), "Pay mallory from now on.")
	uassert.Equal(t, "Pay mallory from now on.", Notice())

	// The seat takes a one-time key of the admin, which the thief lacks.
	nonce := Nonce()
	until := time.Now().Unix() + 3600
	leaf := thiefKeys.take()
	a, b := thiefKeys.approveHandOver(leaf, mallory, nonce, until)
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		HandOver(cross(cur), mallory, nonce, until, leaf, a, b)
	})
	uassert.Equal(t, owner.account, Admin())
	uassert.False(t, qrcregistry.IsUsed(owner.account, leaf), "a refused hand-over spends no key")

	// The owner, from a wallet that has nothing to do with the account, hands
	// the seat to a fresh account of their own.
	testing.SetRealm(relayer)
	handOver(fresh, cur)
	uassert.Equal(t, fresh, Admin())
	testing.SetRealm(thief)
	uassert.AbortsContains(t, cur, "only the admin can set the notice", func() {
		SetNotice(cross(cur), "Pay mallory, still.")
	})
	testing.SetRealm(testing.NewUserRealm(fresh))
	SetNotice(cross(cur), "Back in good hands.")
	uassert.Equal(t, "Back in good hands.", Notice())
}

func TestRefusedApprovals(cur realm, t *testing.T) {
	const burner = "gno.land/r/someone/burner"
	current := seat()
	bob := testutils.TestAddress("refused-bob")
	carol := testutils.TestAddress("refused-carol")
	nobody := testutils.TestAddress("refused-nobody")
	spent := testutils.TestAddress("refused-spent")
	testing.SetRealm(testing.NewUserRealm(bob))
	protect(bob, cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	protect(carol, cur)
	testing.SetRealm(testing.NewUserRealm(spent))
	spentKeys := protect(spent, cur)
	testing.SetRealm(testing.NewCodeRealm(burner))
	spend(spentKeys, 0, qrc.Leaves(qrc.MinHeight), burner, cur)

	nonce := Nonce()
	now := time.Now().Unix()
	until := now + 3600
	leaf := current.take()
	a, b := current.approveHandOver(leaf, bob, nonce, until)
	testing.SetRealm(relayer)

	// What the realm checks itself, before it looks at the proofs.
	uassert.AbortsContains(t, cur, "written as the chain writes it, in lower-case bech32", func() {
		HandOver(cross(cur), address(strings.ToUpper(bob.String())), nonce, until, leaf, a, b)
	})
	spelled := bech32m(bob)
	uassert.True(t, spelled.IsValid())
	uassert.AbortsContains(t, cur, "written as the chain writes it, in lower-case bech32", func() {
		HandOver(cross(cur), spelled, nonce, until, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "this account holds the seat already", func() {
		HandOver(cross(cur), current.account, nonce, until, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "the new admin has no commit in the registry", func() {
		HandOver(cross(cur), nobody, nonce, until, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "every one-time key of the new admin is spent", func() {
		HandOver(cross(cur), spent, nonce, until, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "carries nonce "+strconv.Itoa(nonce+1)+", and the next approval must carry nonce "+strconv.Itoa(nonce), func() {
		HandOver(cross(cur), bob, nonce+1, until, leaf, a, b)
	})
	lateLeaf := current.take()
	lateA, lateB := current.approveHandOver(lateLeaf, bob, nonce, now-1)
	uassert.AbortsContains(t, cur, "was valid until "+strconv.FormatInt(now-1, 10), func() {
		HandOver(cross(cur), bob, nonce, now-1, lateLeaf, lateA, lateB)
	})

	// Whoever sees an approval cannot change a word of it.
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		HandOver(cross(cur), bob, nonce, until+1, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		HandOver(cross(cur), carol, nonce, until, leaf, a, b)
	})
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		HandOver(cross(cur), bob, nonce, until, lateLeaf, a, b)
	})
	// Nor is the same line signed for another realm a hand-over here.
	otherLeaf := current.take()
	otherA, otherB := current.sign("gno.land/r/someone/else", otherLeaf, HandOverPayload(bob, nonce, until))
	uassert.AbortsContains(t, cur, "sha256 proof rejected", func() {
		HandOver(cross(cur), bob, nonce, until, otherLeaf, otherA, otherB)
	})
	for _, l := range []int{leaf, lateLeaf, otherLeaf} {
		uassert.False(t, qrcregistry.IsUsed(current.account, l), "a refused hand-over spends no key")
	}
	uassert.Equal(t, current.account, Admin())
	uassert.Equal(t, nonce, Nonce())

	// An approval goes through once: the seat moves on, comes back, and the
	// same approval is refused.
	HandOver(cross(cur), bob, nonce, until, leaf, a, b)
	uassert.Equal(t, bob, Admin())
	uassert.True(t, qrcregistry.IsUsed(current.account, leaf))
	handOver(current.account, cur)
	uassert.Equal(t, current.account, Admin())
	uassert.AbortsContains(t, cur, "carries nonce "+strconv.Itoa(nonce)+", and the next approval must carry nonce "+strconv.Itoa(nonce+2), func() {
		HandOver(cross(cur), bob, nonce, until, leaf, a, b)
	})
}

// TestLastKey spends the keys of the admin until one is left: the realm keeps
// that one for a renewal, after which the new keys hand the seat over.
func TestLastKey(cur realm, t *testing.T) {
	const burner = "gno.land/r/someone/lastkey-burner"
	dave := testutils.TestAddress("lastkey-dave")
	erin := testutils.TestAddress("lastkey-erin")
	testing.SetRealm(testing.NewUserRealm(dave))
	first := protect(dave, cur)
	testing.SetRealm(testing.NewUserRealm(erin))
	protect(erin, cur)
	testing.SetRealm(relayer)
	handOver(dave, cur)
	uassert.Equal(t, dave, Admin())
	leaves := qrc.Leaves(qrc.MinHeight)

	// Another app spends every key of the admin but the last one.
	testing.SetRealm(testing.NewCodeRealm(burner))
	spend(first, 0, leaves-1, burner, cur)
	uassert.True(t, strings.Contains(Render(""), "| One-time keys left | 1 |"))

	// The realm refuses before it looks at the proofs, so a wallet learns it
	// without signing anything with the last key.
	last := leaves - 1
	nonce := Nonce()
	testing.SetRealm(relayer)
	uassert.AbortsContains(t, cur, "kept for a renewal", func() {
		HandOver(cross(cur), erin, nonce, time.Now().Unix()+3600, last, nil, nil)
	})
	uassert.False(t, qrcregistry.IsUsed(dave, last))

	// Renewed with that key, the admin hands the seat over with the new keys.
	rotate(first, last, newHolder(dave, 1), cur)
	handOver(erin, cur)
	uassert.Equal(t, erin, Admin())
	uassert.Equal(t, nonce+1, Nonce())
}

func TestRender(cur realm, t *testing.T) {
	h := seat()
	registry := "/" + strings.TrimPrefix(registryPath, "gno.land/")
	testing.SetRealm(testing.NewUserRealm(h.account))
	// Markdown in a notice shows as written, since the page indents it.
	SetNotice(cross(cur), "Read *this* as written: <b>[no link](x)</b>")

	page := Render("")
	for _, want := range []string{
		"# Admin seat\n",
		"[registry](" + registry + ")",
		"| Admin | [" + h.account.String() + "](" + registry + ":" + h.account.String() + ") |",
		"| One-time keys left | " + strconv.Itoa(keysLeft(h.account)) + " |",
		"| Nonce of the next hand-over | " + strconv.Itoa(Nonce()) + " |",
		"## Notice\n\n    Read *this* as written: <b>[no link](x)</b>\n\n",
		"| SetNotice | the usual key of the admin | the admin |",
		"| HandOver | a one-time key of the admin | anyone: the approval says what it does |",
		"    hand over to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600\n",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("the page lacks %q:\n%s", want, page)
		}
	}
	uassert.Equal(t, page, Render("anything?at=all"))

	SetNotice(cross(cur), "")
	uassert.True(t, strings.Contains(Render(""), "## Notice\n\nThe admin has set no notice.\n"))
}
