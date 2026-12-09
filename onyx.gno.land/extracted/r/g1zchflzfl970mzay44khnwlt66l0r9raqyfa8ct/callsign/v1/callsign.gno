// Package callsign links X (Twitter) accounts to Gno.land addresses and lets
// anyone send GNOT to an X account before its owner has ever used Gno.land.
//
// An X account is identified by its permanent numeric id, never by its
// handle: handles can be renamed and re-registered by someone else. Every
// link and every resolve is backed by a public tweet id, so anyone can check
// the evidence again later.
package callsign

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/xid"
)

const (
	Denom = "ugnot"

	// MinTip is the smallest tip accepted (0.01 GNOT), to keep dust out.
	MinTip int64 = 10_000
	// TipTTL is how long an unclaimed tip waits before the sender may take it back.
	TipTTL int64 = 30 * 86400
	// RelinkCooldown is how long a move of an X account to a new address
	// waits. During it the current address can veto and tips are held.
	RelinkCooldown int64 = 72 * 3600
	// AttestationTTL bounds how old an attestor signature may be.
	AttestationTTL int64 = 3600
	// ClockSkew tolerates attestor clocks slightly ahead of block time.
	ClockSkew int64 = 120
	// LinkTweetMaxAge bounds how old the proof tweet may be, read from its id.
	LinkTweetMaxAge int64 = 24 * 3600
	// MaxMemo caps the note attached to a tip.
	MaxMemo = 140
	// MaxAutoClaim caps how many held tips one transaction pays out.
	MaxAutoClaim = 20
)

var (
	ErrNotAdmin         = errors.New("callsign: admin only")
	ErrStale            = errors.New("callsign: attestation expired, ask the attestor again")
	ErrFuture           = errors.New("callsign: attestation is dated in the future")
	ErrOldTweet         = errors.New("callsign: proof tweet is older than 24h, post a new one")
	ErrTweetUsed        = errors.New("callsign: this tweet was already used as proof")
	ErrAddrTaken        = errors.New("callsign: this address is already linked to another X account; unlink first")
	ErrNotLinked        = errors.New("callsign: not linked")
	ErrNoRelink         = errors.New("callsign: no pending move for this account")
	ErrRelinkNotReady   = errors.New("callsign: the move is still in its cooldown")
	ErrTipTooSmall      = errors.New("callsign: tip below the 0.01 GNOT minimum")
	ErrOnlyUgnot        = errors.New("callsign: send ugnot only")
	ErrMemoTooLong      = errors.New("callsign: memo longer than 140 bytes")
	ErrBadMemo          = errors.New("callsign: memo must be valid UTF-8")
	ErrNoTip            = errors.New("callsign: no such tip")
	ErrNotSender        = errors.New("callsign: only the sender can refund")
	ErrNotRefundable    = errors.New("callsign: tip is not refundable yet")
	ErrTipNotHeld       = errors.New("callsign: tip is no longer held")
	ErrUnknownAttestor  = errors.New("callsign: unknown attestor")
	ErrBadThreshold     = errors.New("callsign: threshold must be between 1 and the number of attestors")
	ErrHandleNotLinked  = errors.New("callsign: this handle is not linked yet; tip it with a resolve attestation instead")
	ErrSelfMove         = errors.New("callsign: already linked to this address")
	ErrPausedForMove    = errors.New("callsign: this account is moving to a new address; try again after the cooldown")
)

// Identity is one X account linked to one address.
type Identity struct {
	UID       string // permanent X user id
	Handle    string // lowercase handle at the last attestation
	Addr      address
	Blue      bool  // X verified badge at the last attestation
	LinkedAt  int64 // unix seconds
	UpdatedAt int64
	Tweet     string   // proof tweet id of the last (re)link
	Attestors []string // hex keys that signed the last (re)link

	Received      int64 // ugnot received through Callsign
	ReceivedCount int
	Sent          int64
	SentCount     int
}

// Move is a pending relink of an X account to a different address.
type Move struct {
	UID     string
	From    address
	To      address
	Handle  string
	Blue    bool
	Tweet   string
	ReadyAt int64
}

type TipStatus int

const (
	TipHeld TipStatus = iota
	TipPaid
	TipRefunded
)

func (s TipStatus) String() string {
	switch s {
	case TipHeld:
		return "waiting"
	case TipPaid:
		return "claimed"
	case TipRefunded:
		return "refunded"
	}
	return "?"
}

// Tip is GNOT sent to an X account.
type Tip struct {
	ID        uint64
	From      address
	UID       string
	Handle    string // handle the sender saw
	Amount    int64
	Memo      string
	CreatedAt int64
	ExpiresAt int64
	Status    TipStatus
	PaidTo    address
	SettledAt int64
}

type Attestor struct {
	PubKey  string // lowercase hex ed25519 key
	Name    string
	AddedAt int64
}

var (
	admin = unsafe.OriginCaller()

	attestors = bptree.NewBPTree32() // pubhex -> *Attestor
	threshold = 1

	byUID    = bptree.NewBPTree32() // uid -> *Identity
	byHandle = bptree.NewBPTree32() // handle -> uid
	byAddr   = bptree.NewBPTree32() // address -> uid
	moves    = bptree.NewBPTree32() // uid -> *Move

	usedTweets = bptree.NewBPTree32() // tweet id -> uid

	tips       = bptree.NewBPTree32() // tipKey(id) -> Tip (stored by value: one object less per tip)
	held       = bptree.NewBPTree32() // uid + "/" + tipKey(id) -> true, for tips still waiting
	nextTipID  uint64 = 1
	totalTips  int64
	totalValue int64
	linkCount  int
	recent     []string // most recent linked uids, newest last
)

func pushRecent(uid string) {
	recent = append(recent, uid)
	if len(recent) > 20 {
		recent = append([]string{}, recent[len(recent)-20:]...)
	}
}

// ---------------------------------------------------------------------------
// Linking

// Link binds the caller's address to an X account, using an attestation
// that the account posted tweetID naming this address. Held tips for the
// account are paid to the caller in the same transaction (up to
// MaxAutoClaim; call Claim for the rest).
//
// If the account is already linked to another address, Link starts a move
// instead: it completes after RelinkCooldown unless the current address
// calls VetoMove.
func Link(cur realm, uid, handle, tweetID string, blue bool, iat int64, sigs string) string {
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	h, err := xid.NormalizeHandle(handle)
	must(err)
	uidN, err := xid.ParseID(uid)
	must(err)
	tid, err := xid.ParseID(tweetID)
	must(err)
	uid = strconv.FormatUint(uidN, 10)
	tweetID = strconv.FormatUint(tid, 10)

	checkFresh(iat, now)
	if now-xid.CreatedAt(tid) > LinkTweetMaxAge {
		panic(ErrOldTweet)
	}
	if usedTweets.Has(tweetID) {
		panic(ErrTweetUsed)
	}

	msg := xid.LinkMessage(runtime.ChainID(), cur.PkgPath(), uid, h, caller.String(), tweetID, blue, iat)
	signers := verify(msg, sigs)
	usedTweets.Set(tweetID, uid)

	if other, ok := get(byAddr, caller.String()); ok && other.(string) != uid {
		panic(ErrAddrTaken)
	}

	v, linked := get(byUID, uid)
	if !linked {
		id := &Identity{
			UID: uid, Handle: h, Addr: caller, Blue: blue,
			LinkedAt: now, UpdatedAt: now, Tweet: tweetID, Attestors: signers,
		}
		setHandle(uid, "", h)
		byUID.Set(uid, id)
		byAddr.Set(caller.String(), uid)
		linkCount++
		pushRecent(uid)
		chain.Emit("Linked", "uid", uid, "handle", h, "addr", caller.String())
		paid := payHeld(cur, id, MaxAutoClaim)
		return "linked " + xid.Name(h) + paidNote(paid)
	}

	id := v.(*Identity)
	if id.Addr == caller {
		// Same owner refreshing handle / badge.
		setHandle(uid, id.Handle, h)
		id.Handle, id.Blue, id.UpdatedAt, id.Tweet, id.Attestors = h, blue, now, tweetID, signers
		chain.Emit("Refreshed", "uid", uid, "handle", h)
		paid := payHeld(cur, id, MaxAutoClaim)
		return "refreshed " + xid.Name(h) + paidNote(paid)
	}

	// The X account proves control and names a new address: start a move.
	m := &Move{UID: uid, From: id.Addr, To: caller, Handle: h, Blue: blue, Tweet: tweetID, ReadyAt: now + RelinkCooldown}
	moves.Set(uid, m)
	chain.Emit("MoveStarted", "uid", uid, "from", id.Addr.String(), "to", caller.String(), "readyAt", strconv.FormatInt(m.ReadyAt, 10))
	return "move started: " + xid.Name(h) + " moves to your address after 72h unless the current address vetoes"
}

// FinishMove completes a move whose cooldown has passed. Anyone may call it.
func FinishMove(cur realm, uid string) string {
	now := time.Now().Unix()
	v, ok := get(moves, uid)
	if !ok {
		panic(ErrNoRelink)
	}
	m := v.(*Move)
	if now < m.ReadyAt {
		panic(ErrRelinkNotReady)
	}
	if other, taken := get(byAddr, m.To.String()); taken && other.(string) != uid {
		moves.Remove(uid)
		panic(ErrAddrTaken)
	}
	id := mustIdentity(uid)
	byAddr.Remove(id.Addr.String())
	setHandle(uid, id.Handle, m.Handle)
	id.Addr, id.Handle, id.Blue, id.Tweet, id.UpdatedAt = m.To, m.Handle, m.Blue, m.Tweet, now
	byAddr.Set(m.To.String(), uid)
	moves.Remove(uid)
	chain.Emit("MoveFinished", "uid", uid, "to", m.To.String())
	paid := payHeld(cur, id, MaxAutoClaim)
	return "moved " + xid.Name(id.Handle) + paidNote(paid)
}

// VetoMove cancels a pending move. Only the currently linked address may
// call it: if your X account was taken over, this keeps your link.
func VetoMove(cur realm) string {
	caller := cur.Previous().Address()
	uid := mustUIDOf(caller)
	if !moves.Has(uid) {
		panic(ErrNoRelink)
	}
	moves.Remove(uid)
	chain.Emit("MoveVetoed", "uid", uid)
	return "move cancelled"
}

// Unlink removes the caller's link. Tips sent later are held again until
// the account links anew. History stays on chain.
func Unlink(cur realm) string {
	caller := cur.Previous().Address()
	uid := mustUIDOf(caller)
	id := mustIdentity(uid)
	byAddr.Remove(caller.String())
	if v, ok := get(byHandle, id.Handle); ok && v.(string) == uid {
		byHandle.Remove(id.Handle)
	}
	byUID.Remove(uid)
	moves.Remove(uid)
	linkCount--
	chain.Emit("Unlinked", "uid", uid)
	return "unlinked " + xid.Name(id.Handle)
}

// ---------------------------------------------------------------------------
// Sending

// Send sends the attached ugnot to X account uid. A resolve attestation
// (uid is @handle right now) is required so a tip is never addressed by a
// handle alone. If the account is linked the GNOT goes straight to its
// address; otherwise it is held for TipTTL and the account can claim it by
// linking.
func Send(cur realm, uid, handle string, iat int64, sigs, memo string) uint64 {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	amount := attached()

	h, err := xid.NormalizeHandle(handle)
	must(err)
	uidN, err := xid.ParseID(uid)
	must(err)
	uid = strconv.FormatUint(uidN, 10)
	checkMemo(memo)
	checkFresh(iat, now)
	verify(xid.ResolveMessage(runtime.ChainID(), cur.PkgPath(), uid, h, iat), sigs)

	return deliver(cur, caller, uid, h, amount, memo, now)
}

// SendToHandle sends the attached ugnot to an X handle that is already
// linked. It needs no attestation, so it works straight from gnoweb.
func SendToHandle(cur realm, handle, memo string) uint64 {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	amount := attached()
	h, err := xid.NormalizeHandle(handle)
	must(err)
	checkMemo(memo)
	v, ok := get(byHandle, h)
	if !ok {
		panic(ErrHandleNotLinked)
	}
	return deliver(cur, caller, v.(string), h, amount, memo, now)
}

// Claim pays out up to MaxAutoClaim held tips of the caller's X account.
func Claim(cur realm) string {
	caller := cur.Previous().Address()
	id := mustIdentity(mustUIDOf(caller))
	paid := payHeld(cur, id, MaxAutoClaim)
	return "claimed" + paidNote(paid)
}

// Refund returns a held tip to its sender once it has expired.
func Refund(cur realm, tipID uint64) string {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	t := mustTip(tipID)
	if t.From != caller {
		panic(ErrNotSender)
	}
	if t.Status != TipHeld {
		panic(ErrTipNotHeld)
	}
	if now < t.ExpiresAt {
		panic(ErrNotRefundable)
	}
	t.Status, t.SettledAt = TipRefunded, now
	putTip(t)
	held.Remove(heldKey(t.UID, t.ID))
	pay(cur, caller, t.Amount)
	chain.Emit("Refunded", "tip", strconv.FormatUint(t.ID, 10))
	return "refunded " + formatGNOT(t.Amount)
}

func deliver(cur realm, from address, uid, handle string, amount int64, memo string, now int64) uint64 {
	t := Tip{
		ID: nextTipID, From: from, UID: uid, Handle: handle, Amount: amount,
		Memo: memo, CreatedAt: now, ExpiresAt: now + TipTTL, Status: TipHeld,
	}
	nextTipID++
	totalTips++
	totalValue += amount
	if sid, ok := get(byAddr, from.String()); ok {
		s := mustIdentity(sid.(string))
		s.Sent += amount
		s.SentCount++
	}

	v, linked := get(byUID, uid)
	if linked && !moves.Has(uid) {
		id := v.(*Identity)
		settleNoPay(&t, id, now)
		pay(cur, id.Addr, t.Amount)
	} else {
		held.Set(heldKey(uid, t.ID), true)
	}
	putTip(t)
	chain.Emit("Tipped", "tip", strconv.FormatUint(t.ID, 10), "uid", uid, "handle", handle,
		"amount", strconv.FormatInt(amount, 10), "status", t.Status.String())
	return t.ID
}

func payHeld(cur realm, id *Identity, max int) int64 {
	if moves.Has(id.UID) {
		return 0
	}
	prefix := id.UID + "/"
	var keys []string
	held.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		keys = append(keys, k)
		return len(keys) >= max
	})
	if len(keys) == 0 {
		return 0
	}
	now := time.Now().Unix()
	var total int64
	for _, k := range keys {
		held.Remove(k)
		t := mustTip(tipIDFromHeldKey(k))
		if t.Status == TipHeld {
			settleNoPay(&t, id, now)
			putTip(t)
			total += t.Amount
		}
	}
	if total > 0 {
		pay(cur, id.Addr, total)
	}
	return total
}

func settleNoPay(t *Tip, id *Identity, now int64) {
	t.Status, t.PaidTo, t.SettledAt = TipPaid, id.Addr, now
	id.Received += t.Amount
	id.ReceivedCount++
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom, amount}})
}

func attached() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic(ErrOnlyUgnot)
	}
	amount := sent[0].Amount
	if amount < MinTip {
		panic(ErrTipTooSmall)
	}
	return amount
}

// ---------------------------------------------------------------------------
// Attestors (admin)

func AddAttestor(cur realm, pubHex, name string) {
	assertAdmin(cur)
	sigs, err := xid.ParseSignatures(pubHex + ":" + zeroSig)
	must(err)
	attestors.Set(sigs[0].PubKeyHex, &Attestor{PubKey: sigs[0].PubKeyHex, Name: name, AddedAt: time.Now().Unix()})
	chain.Emit("AttestorAdded", "key", sigs[0].PubKeyHex, "name", name)
}

func RemoveAttestor(cur realm, pubHex string) {
	assertAdmin(cur)
	if _, ok := attestors.Remove(pubHex); !ok {
		panic(ErrUnknownAttestor)
	}
	if threshold > attestors.Size() && attestors.Size() > 0 {
		threshold = attestors.Size()
	}
	chain.Emit("AttestorRemoved", "key", pubHex)
}

func SetThreshold(cur realm, n int) {
	assertAdmin(cur)
	if n < 1 || n > attestors.Size() {
		panic(ErrBadThreshold)
	}
	threshold = n
}

// TransferAdmin hands attestor management to another address (for example
// a multisig or a DAO realm).
func TransferAdmin(cur realm, to address) {
	assertAdmin(cur)
	admin = to
	chain.Emit("AdminTransferred", "to", to.String())
}

// ---------------------------------------------------------------------------
// helpers

const zeroSig = "00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"

func verify(msg, sigs string) []string {
	signers, err := xid.VerifyQuorum(msg, sigs, threshold, func(p string) bool { return attestors.Has(p) })
	must(err)
	return signers
}

func checkFresh(iat, now int64) {
	if iat > now+ClockSkew {
		panic(ErrFuture)
	}
	if now-iat > AttestationTTL {
		panic(ErrStale)
	}
}

func checkMemo(memo string) {
	if len(memo) > MaxMemo {
		panic(ErrMemoTooLong)
	}
	if !utf8.ValidString(memo) {
		panic(ErrBadMemo)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
}

func setHandle(uid, old, nu string) {
	if old != "" {
		if v, ok := get(byHandle, old); ok && v.(string) == uid {
			byHandle.Remove(old)
		}
	}
	// A handle belongs to whoever proved it last: if someone else held it
	// before a rename, their stale index entry is replaced.
	if prev, ok := get(byHandle, nu); ok && prev.(string) != uid {
		if pv, ok := get(byUID, prev.(string)); ok {
			pv.(*Identity).Handle = ""
		}
	}
	byHandle.Set(nu, uid)
}

func heldKey(uid string, tid uint64) string { return uid + "/" + tipKey(tid) }

func tipIDFromHeldKey(k string) uint64 {
	i := strings.LastIndex(k, "/")
	n, _ := strconv.ParseUint(k[i+1:], 10, 64)
	return n
}

func putTip(t Tip) { tips.Set(tipKey(t.ID), t) }

func mustIdentity(uid string) *Identity {
	v, ok := get(byUID, uid)
	if !ok {
		panic(ErrNotLinked)
	}
	return v.(*Identity)
}

func mustUIDOf(a address) string {
	v, ok := get(byAddr, a.String())
	if !ok {
		panic(ErrNotLinked)
	}
	return v.(string)
}

func mustTip(id uint64) Tip {
	v, ok := get(tips, tipKey(id))
	if !ok {
		panic(ErrNoTip)
	}
	return v.(Tip)
}

func tipKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func paidNote(amount int64) string {
	if amount == 0 {
		return ""
	}
	return "; paid out " + formatGNOT(amount) + " in waiting tips"
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func get(t *bptree.BPTree, key string) (any, bool) {
	v := t.Get(key)
	return v, v != nil
}
