// Package sealeddrop is Sealed Drop: a public dead-drop for leaks.
//
// Journalists and watchdogs open a "desk" with an encryption public key.
// A source encrypts a file to that key in the browser (nothing readable
// ever leaves the phone), uploads the ciphertext anywhere (IPFS, Arweave,
// any https host), and files a drop here with:
//
//   - the sha256 of the ciphertext, so nobody can swap the file later,
//   - the link to the ciphertext,
//   - a payout-bound commitment to a secret only the source knows.
//
// The chain timestamps the drop and issues a receipt fingerprint. The desk
// decrypts off-chain and publicly marks the drop verified or rejected, so
// readers can audit which desks actually follow up on what they receive.
// Desks can post ugnot bounties; the winning source collects by revealing
// the secret from the payout address committed to at submission time,
// which can be a different account from the one that submitted.
//
// What this does NOT give you: the submitting address is public. Sources
// should submit from a fresh account funded without links to them. See the
// README for the full threat model.
package sealeddrop

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/g1tgfxpelrduhmtnlsv8lv9wlxxw5jqcq8v925ql/dropkit"
	"gno.land/p/nt/avl/v0"
)

const (
	StatusPending  = "pending"
	StatusVerified = "verified"
	StatusRejected = "rejected"

	MinBountyDays = 1
	MaxBountyDays = 90
	Denom         = "ugnot"
)

type Desk struct {
	Handle   string
	Owner    address
	PubKey   string // base64 X25519 public key sources encrypt to
	Bio      string
	Created  time.Time
	Drops    int
	Verified int
	Rejected int
}

type Drop struct {
	ID          int
	Desk        string
	Title       string
	ContentHash string
	Link        string
	Commitment  string
	Submitter   address
	BountyID    int // 0 when not filed against a bounty
	Status      string
	Note        string
	Receipt     dropkit.Receipt
	Fingerprint string
	ReviewedAt  time.Time
	Proven      bool    // source revealed the secret
	ProvenBy    address // payout address that revealed it
}

type Bounty struct {
	ID      int
	Desk    string
	Title   string
	Brief   string
	Created time.Time
	Escrow  *dropkit.Escrow
	Drops   []int
}

var (
	desks       avl.Tree // handle -> *Desk
	deskOfOwner avl.Tree // owner address -> handle
	drops       avl.Tree // padded id -> *Drop
	bounties    avl.Tree // padded id -> *Bounty
	byPrint     avl.Tree // receipt fingerprint -> drop id

	dropCount   int
	bountyCount int
	escrowed    int64 // ugnot currently held for open/awarded bounties
	paidOut     int64
)

// ---------------------------------------------------------------- desks

// RegisterDesk opens a desk owned by the caller. handle is the public
// name (3-24 chars, a-z 0-9 - _), pubkey is the base64 X25519 public key
// generated on the helper page, bio is a one-line description.
// One desk per address.
func RegisterDesk(cur realm, handle, pubkey, bio string) {
	caller := cur.Previous().Address()
	require(dropkit.IsHandle(handle), "invalid handle: use 3-24 chars a-z 0-9 - _, starting with a letter")
	require(dropkit.IsBoxPubKey(pubkey), "invalid pubkey: expected base64 of a 32-byte X25519 key")
	require(!desks.Has(handle), "handle already taken")
	require(!deskOfOwner.Has(caller.String()), "this address already owns a desk")
	cleanBio, ok := dropkit.CleanText(bio, dropkit.MaxBioLen)
	require(ok, "bio too long")

	desks.Set(handle, &Desk{
		Handle:  handle,
		Owner:   caller,
		PubKey:  pubkey,
		Bio:     cleanBio,
		Created: time.Now(),
	})
	deskOfOwner.Set(caller.String(), handle)
	chain.Emit("DeskRegistered", "handle", handle, "owner", caller.String())
}

// RotateDeskKey replaces the desk's encryption key. Drops already filed
// stay encrypted to the old key; new sources will use the new one.
func RotateDeskKey(cur realm, pubkey string) {
	d := mustOwnDesk(cur.Previous().Address())
	require(dropkit.IsBoxPubKey(pubkey), "invalid pubkey")
	d.PubKey = pubkey
	chain.Emit("DeskKeyRotated", "handle", d.Handle)
}

// UpdateDeskBio changes the desk description.
func UpdateDeskBio(cur realm, bio string) {
	d := mustOwnDesk(cur.Previous().Address())
	cleanBio, ok := dropkit.CleanText(bio, dropkit.MaxBioLen)
	require(ok, "bio too long")
	d.Bio = cleanBio
}

// ---------------------------------------------------------------- drops

// SubmitDrop files an encrypted drop with a desk and returns its id.
//
//	desk         handle of the receiving desk
//	title        short public label (do not put secrets here)
//	contentHash  lowercase hex sha256 of the ENCRYPTED file
//	link         ipfs://, ar:// or https:// link to the encrypted file
//	commitment   hex sha256("sealeddrop/v1|"+secret+"|"+payoutAddress)
//	bountyID     bounty to file against, or 0
func SubmitDrop(cur realm, desk, title, contentHash, link, commitment string, bountyID int) int {
	caller := cur.Previous().Address()
	d := mustGetDesk(desk)
	require(dropkit.IsHex32(contentHash), "contentHash must be 64 lowercase hex chars (sha256 of the encrypted file)")
	require(dropkit.IsLink(link), "link must be ipfs://, ar:// or https:// with no spaces")
	require(dropkit.IsHex32(commitment), "commitment must be 64 lowercase hex chars")
	cleanTitle, ok := dropkit.CleanText(title, dropkit.MaxTitleLen)
	require(ok && cleanTitle != "", "title required, max 120 chars")

	now := time.Now()
	var b *Bounty
	if bountyID != 0 {
		b = mustGetBounty(bountyID)
		require(b.Desk == desk, "bounty belongs to another desk")
		require(b.Escrow.AcceptsDrops(now), "bounty is closed")
	}

	dropCount++
	id := dropCount
	r := dropkit.Receipt{
		DropID:      id,
		Desk:        desk,
		ContentHash: contentHash,
		Link:        link,
		Commitment:  commitment,
		Height:      runtime.ChainHeight(),
		Time:        now,
	}
	fp := r.Fingerprint()
	drops.Set(pad(id), &Drop{
		ID:          id,
		Desk:        desk,
		Title:       cleanTitle,
		ContentHash: contentHash,
		Link:        link,
		Commitment:  commitment,
		Submitter:   caller,
		BountyID:    bountyID,
		Status:      StatusPending,
		Receipt:     r,
		Fingerprint: fp,
	})
	byPrint.Set(fp, id)
	d.Drops++
	if b != nil {
		b.Drops = append(b.Drops, id)
	}
	chain.Emit("DropFiled", "id", strconv.Itoa(id), "desk", desk, "fingerprint", fp)
	return id
}

// VerifyDrop is called by the desk owner after decrypting and checking a
// drop. note is a short public comment (e.g. "authentic, story in progress").
func VerifyDrop(cur realm, id int, note string) {
	review(cur.Previous().Address(), id, StatusVerified, note)
}

// RejectDrop is called by the desk owner when a drop is fake, unreadable
// or off-topic. reason is public.
func RejectDrop(cur realm, id int, reason string) {
	review(cur.Previous().Address(), id, StatusRejected, reason)
}

func review(caller address, id int, status, note string) {
	dr := mustGetDrop(id)
	d := mustGetDesk(dr.Desk)
	require(d.Owner == caller, "only the desk owner can review its drops")
	require(dr.Status == StatusPending, "drop already reviewed")
	cleanNote, ok := dropkit.CleanText(note, dropkit.MaxNoteLen)
	require(ok, "note too long")
	dr.Status = status
	dr.Note = cleanNote
	dr.ReviewedAt = time.Now()
	if status == StatusVerified {
		d.Verified++
	} else {
		d.Rejected++
	}
	chain.Emit("DropReviewed", "id", strconv.Itoa(id), "status", status)
}

// ProveSource lets a source publicly prove they filed drop id, by
// revealing the secret from the payout address in their commitment. Use it
// to claim credit without a bounty. It cannot be undone.
func ProveSource(cur realm, id int, secret string) {
	caller := cur.Previous().Address()
	dr := mustGetDrop(id)
	require(!dr.Proven, "already proven")
	require(dropkit.CheckReveal(dr.Commitment, secret, caller), "secret does not open this drop's commitment for your address")
	dr.Proven = true
	dr.ProvenBy = caller
	chain.Emit("SourceProven", "id", strconv.Itoa(id), "by", caller.String())
}

// ---------------------------------------------------------------- bounties

// PostBounty opens a bounty on the caller's desk. Attach the reward with
// -send (ugnot only). days is how long drops are accepted (1-90). The desk
// then has 72h after the deadline to award, otherwise it can refund.
func PostBounty(cur realm, title, brief string, days int) int {
	require(cur.Previous().IsUserCall(), "only direct user calls can fund a bounty")
	caller := cur.Previous().Address()
	d := mustOwnDesk(caller)
	require(days >= MinBountyDays && days <= MaxBountyDays, "days must be between 1 and 90")
	cleanTitle, ok := dropkit.CleanText(title, dropkit.MaxTitleLen)
	require(ok && cleanTitle != "", "title required, max 120 chars")
	cleanBrief, ok := dropkit.CleanText(brief, dropkit.MaxBriefLen)
	require(ok, "brief too long")

	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == Denom, "attach the reward in ugnot with -send")
	amount := sent[0].Amount

	now := time.Now()
	e, err := dropkit.NewEscrow(caller, amount, now.Add(time.Duration(days)*24*time.Hour), now)
	require(err == nil, errStr(err))

	bountyCount++
	id := bountyCount
	bounties.Set(pad(id), &Bounty{
		ID:      id,
		Desk:    d.Handle,
		Title:   cleanTitle,
		Brief:   cleanBrief,
		Created: now,
		Escrow:  e,
	})
	escrowed += amount
	chain.Emit("BountyPosted", "id", strconv.Itoa(id), "desk", d.Handle, "amount", strconv.FormatInt(amount, 10))
	return id
}

// AwardBounty picks the winning drop. The drop must be filed against this
// bounty and already verified.
func AwardBounty(cur realm, bountyID, dropID int) {
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	dr := mustGetDrop(dropID)
	require(dr.BountyID == bountyID, "drop was not filed against this bounty")
	require(dr.Status == StatusVerified, "verify the drop before awarding it")
	err := b.Escrow.Award(caller, strconv.Itoa(dropID), time.Now())
	require(err == nil, errStr(err))
	chain.Emit("BountyAwarded", "id", strconv.Itoa(bountyID), "drop", strconv.Itoa(dropID))
}

// ClaimReward pays an awarded bounty to the caller, who must be the payout
// address inside the winning drop's commitment and must reveal the secret.
func ClaimReward(cur realm, bountyID int, secret string) {
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	require(b.Escrow.State == dropkit.EscrowAwarded, "bounty is not awaiting a claim")
	winner, _ := strconv.Atoi(b.Escrow.Winner)
	dr := mustGetDrop(winner)
	require(dropkit.CheckReveal(dr.Commitment, secret, caller), "secret does not open the winning commitment for your address")
	err := b.Escrow.Pay()
	require(err == nil, errStr(err))
	dr.Proven = true
	dr.ProvenBy = caller
	escrowed -= b.Escrow.Amount
	paidOut += b.Escrow.Amount
	send(cur, caller, b.Escrow.Amount)
	chain.Emit("RewardClaimed", "bounty", strconv.Itoa(bountyID), "to", caller.String())
}

// RefundBounty returns the reward to the funder when no drop was awarded
// within the deadline plus the 72h award window.
func RefundBounty(cur realm, bountyID int) {
	caller := cur.Previous().Address()
	b := mustGetBounty(bountyID)
	err := b.Escrow.Refund(caller, time.Now())
	require(err == nil, errStr(err))
	escrowed -= b.Escrow.Amount
	send(cur, caller, b.Escrow.Amount)
	chain.Emit("BountyRefunded", "id", strconv.Itoa(bountyID))
}

// ---------------------------------------------------------------- reads

// GetDeskKey returns the public key sources should encrypt to.
func GetDeskKey(handle string) string {
	return mustGetDesk(handle).PubKey
}

// DropStatus returns the review status of a drop.
func DropStatus(id int) string {
	return mustGetDrop(id).Status
}

// FindByFingerprint returns the drop id for a receipt fingerprint, or 0.
func FindByFingerprint(fp string) int {
	v := byPrint.Get(fp)
	if v == nil {
		return 0
	}
	return v.(int)
}

// ---------------------------------------------------------------- helpers

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{Denom, amount}})
}

func mustGetDesk(handle string) *Desk {
	v := desks.Get(handle)
	require(v != nil, "unknown desk")
	return v.(*Desk)
}

func mustOwnDesk(owner address) *Desk {
	h := deskOfOwner.Get(owner.String())
	require(h != nil, "you do not own a desk; call RegisterDesk first")
	return mustGetDesk(h.(string))
}

func mustGetDrop(id int) *Drop {
	v := drops.Get(pad(id))
	require(v != nil, "unknown drop")
	return v.(*Drop)
}

func mustGetBounty(id int) *Bounty {
	v := bounties.Get(pad(id))
	require(v != nil, "unknown bounty")
	return v.(*Bounty)
}

func pad(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func errStr(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}
