package fossil

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"gno.land/p/nt/avl/v0"
	"strconv"
	"time"
)

const (
	StatusRegistered        = "REGISTERED"
	StatusResolved          = "RESOLVED"
	ResultTrue              = "TRUE"
	ResultFalse             = "FALSE"
	ResultTie               = "TIE"
	ResultCancelled         = "CANCELLED"
	StakeDenom              = "ugnot"
	MinStake         int64  = 2_000_000
	MaxPageSize      uint64 = 50
	CommitSeconds    int64  = 72 * 60 * 60
	RevealSeconds    int64  = 48 * 60 * 60
	RealmPath               = "gno.land/r/g1xng0aea0kw87vcppm8r4dw0qydg0sxwu577ph7/fossil/v1"
	commitDomain            = "FOSSIL-COMMIT-V1"
)

type Claim struct {
	ID              uint64
	Proposer        address
	Title           string
	Description     string
	Category        string
	CreatedAt       int64
	CommitEnd       int64
	RevealEnd       int64
	ChainID         string
	Commits         uint64
	VotesTrue       uint64
	VotesFalse      uint64
	Status          string
	Result          string
	Stake           int64
	PoolRemaining   int64
	Winners         uint64
	RewardPerWinner int64
	WinnerPayout    int64
	ProposerPayout  int64
	ClaimsPaid      uint64
	BonusCutoff     address // D-th winning address; empty when no unit bonus
}

type VoteRecord struct {
	Commitment string // Empty after Reveal or owner-only cleanup.
	Revealed   bool
	Vote       bool // significatif seulement quand Revealed est vrai
	Claimed    bool
}

var claims = avl.NewTree()
var claimCount uint64
var lockedTotal int64

// expectedID protège le proposant d'une course sur le compteur d'affirmations.
func Submit(cur realm, expectedID uint64, title, description, category, commitment string, stake int64) uint64 {
	caller := directCaller(cur)
	if stake < MinStake {
		panic("stake below 2 GNOT minimum")
	}
	if !validTitle(title) {
		panic("title length must be 1..140 bytes")
	}
	if !validDescription(description) {
		panic("description length must be 1..2000 bytes")
	}
	if !validCategory(category) {
		panic("invalid category")
	}
	validateHex32(commitment)
	id := nextID(claimCount)
	if expectedID != id {
		panic("unexpected claim id")
	}
	now := time.Now().Unix()
	commitEnd, revealEnd := deadlines(now)
	newLocked := checkedAdd(lockedTotal, stake)
	acceptStake(cur, caller, stake)
	claim := Claim{
		ID: id, Proposer: caller, Title: title, Description: description,
		Category: category, CreatedAt: now, CommitEnd: commitEnd,
		RevealEnd: revealEnd, ChainID: runtime.ChainID(),
		Commits: 1, Status: StatusRegistered, Stake: stake, PoolRemaining: stake,
	}
	if claims.Set(claimKey(id), claim) {
		panic("duplicate claim id")
	}
	if books.Set(claimKey(id), &book{root: insert(nil, caller, commitment)}) {
		panic("duplicate book")
	}
	claimCount = id
	lockedTotal = newLocked
	return id
}

func Commit(cur realm, id uint64, commitment string) {
	caller := directCaller(cur)
	claim := mustGet(id)
	if time.Now().Unix() >= claim.CommitEnd {
		panic("commit phase ended")
	}
	validateHex32(commitment)
	b := ledger(id)
	if b.find(caller) != nil {
		panic("already committed")
	}
	if claim.Commits == ^uint64(0) {
		panic("commit count exhausted")
	}
	newPool := checkedAdd(claim.PoolRemaining, claim.Stake)
	newLocked := checkedAdd(lockedTotal, claim.Stake)
	acceptStake(cur, caller, claim.Stake)
	b.root = insert(b.root, caller, commitment)
	claim.Commits++
	claim.PoolRemaining = newPool
	claims.Set(claimKey(id), claim)
	lockedTotal = newLocked
}

func Reveal(cur realm, id uint64, vote bool, saltHex string) {
	caller := directCaller(cur)
	requireNoPayment()
	claim := mustGet(id)
	now := time.Now().Unix()
	if now < claim.CommitEnd || now >= claim.RevealEnd {
		panic("not in reveal phase")
	}
	b := ledger(id)
	participant := b.find(caller)
	if participant == nil {
		panic("no commitment for caller")
	}
	record := participant.record()
	if record.Revealed {
		panic("already revealed")
	}
	if Commitment(claim.ChainID, id, caller, vote, saltHex) != record.Commitment {
		panic("commitment mismatch")
	}
	if vote {
		if claim.VotesTrue == ^uint64(0) {
			panic("vote count exhausted")
		}
		claim.VotesTrue++
	} else {
		if claim.VotesFalse == ^uint64(0) {
			panic("vote count exhausted")
		}
		claim.VotesFalse++
	}
	value := "F"
	if vote {
		value = "T"
	}
	archiveVote(b.root, caller, value)
	claims.Set(claimKey(id), claim)
}

// Resolve conserve définitivement l'une des quatre issues du vote.
func Resolve(cur realm, id uint64) string {
	caller := directCaller(cur)
	requireNoPayment()
	claim := mustGet(id)
	if time.Now().Unix() < claim.RevealEnd {
		panic("reveal phase not ended")
	}
	if claim.Status == StatusResolved {
		panic("already resolved")
	}
	if claim.VotesTrue == 0 && claim.VotesFalse == 0 {
		claim.Result = ResultCancelled
	} else if claim.VotesTrue == claim.VotesFalse {
		claim.Result = ResultTie
	} else if claim.VotesTrue > claim.VotesFalse {
		claim.Result = ResultTrue
	} else {
		claim.Result = ResultFalse
	}
	resolveEconomy(cur, &claim)
	// Storage released by a message benefits its caller. Never compact a
	// different wallet. CANCELLED keeps the digest until its owner claims.
	if claim.Result != ResultCancelled {
		b := ledger(id)
		if own := b.find(caller); own != nil && len(own.payload) == 64 {
			archiveVote(b.root, caller, "")
		}
	}
	claim.Status = StatusResolved
	claims.Set(claimKey(id), claim)
	return claim.Result
}

func directCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid realm context")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct wallet call required")
	}
	return prev.Address()
}

// Commitment : champs texte longueur décimale ":" contenu, ID uint64 big-endian,
// vote 1=VRAI ou 0=FAUX, puis 32 octets de sel. Résultat SHA-256 hex minuscule.
func Commitment(chainID string, id uint64, voter address, vote bool, saltHex string) string {
	salt := decodeHex32(saltHex)
	data := []byte{}
	data = appendField(data, commitDomain)
	data = appendField(data, chainID)
	data = appendField(data, RealmPath)
	for shift := uint(56); ; shift -= 8 {
		data = append(data, byte(id>>shift))
		if shift == 0 {
			break
		}
	}
	data = appendField(data, string(voter))
	if vote {
		data = append(data, 1)
	} else {
		data = append(data, 0)
	}
	data = append(data, salt...)
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func appendField(dst []byte, s string) []byte {
	dst = append(dst, []byte(strconv.Itoa(len(s)))...)
	dst = append(dst, ':')
	return append(dst, []byte(s)...)
}

func decodeHex32(s string) []byte {
	if len(s) != 64 {
		panic("expected 32-byte lowercase hex")
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("expected 32-byte lowercase hex")
		}
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		panic("expected 32-byte lowercase hex")
	}
	return b
}

func validateHex32(s string) { decodeHex32(s) }

func nextID(count uint64) uint64 {
	if count == ^uint64(0) {
		panic("claim id exhausted")
	}
	return count + 1
}

func deadlines(now int64) (int64, int64) {
	if now < 0 || now > int64(^uint64(0)>>1)-CommitSeconds-RevealSeconds {
		panic("invalid block time")
	}
	return now + CommitSeconds, now + CommitSeconds + RevealSeconds
}

func claimKey(id uint64) string { return strconv.FormatUint(id, 10) }

func validCategory(category string) bool {
	return category == "Science" || category == "Economics" ||
		category == "Politics" || category == "Society" || category == "Technology"
}

func validTitle(title string) bool { return len(title) > 0 && len(title) <= 140 }

func validDescription(description string) bool {
	return len(description) > 0 && len(description) <= 2000
}

func validPageSize(limit uint64) bool { return limit <= MaxPageSize }

func Count() uint64 { return claimCount }

func Get(id uint64) (Claim, bool) {
	if id == 0 || id > claimCount {
		return Claim{}, false
	}
	claim, ok := claims.Get(claimKey(id)).(Claim)
	return claim, ok
}

func mustGet(id uint64) Claim {
	claim, ok := Get(id)
	if !ok {
		panic("claim not found")
	}
	return claim
}

func GetVote(id uint64, voter address) (VoteRecord, bool) {
	if _, ok := Get(id); !ok {
		return VoteRecord{}, false
	}
	p := ledger(id).find(voter)
	if p == nil {
		return VoteRecord{}, false
	}
	return p.record(), true
}

func Phase(id uint64) string {
	claim := mustGet(id)
	if claim.Status == StatusResolved {
		return StatusResolved
	}
	now := time.Now().Unix()
	if now < claim.CommitEnd {
		return "COMMIT"
	}
	if now < claim.RevealEnd {
		return "REVEAL"
	}
	return "PENDING_RESULT"
}

func List(afterID, limit uint64) []Claim {
	if !validPageSize(limit) {
		panic("page size exceeds maximum")
	}
	page := []Claim{}
	if limit == 0 || afterID >= claimCount {
		return page
	}
	remaining := claimCount - afterID
	if limit < remaining {
		remaining = limit
	}
	for offset := uint64(1); offset <= remaining; offset++ {
		claim, ok := Get(afterID + offset)
		if !ok {
			panic("claim index inconsistent")
		}
		page = append(page, claim)
	}
	return page
}

func Render(path string) string {
	if path == "" {
		return "# Fossil\n\nAffirmations enregistrées : " + strconv.FormatUint(Count(), 10)
	}
	return "Consultez Get(id) pour lire une affirmation."
}

// One private AVL per claim. Empty payload = archived absence. A pending digest is
// always 64 lowercase hex characters. No salt, no extra list of addresses.
type entry struct {
	who              address
	payload          string
	paid             bool
	yes, no, pending uint64
	height           int
	left, right      *entry
}
type book struct{ root *entry }

var books = avl.NewTree()

func ledger(id uint64) *book { return books.Get(claimKey(id)).(*book) }

func (b *book) find(who address) *entry {
	for p := b.root; p != nil; {
		if who == p.who {
			return p
		}
		if who < p.who {
			p = p.left
		} else {
			p = p.right
		}
	}
	return nil
}

func (p *entry) record() VoteRecord {
	v := VoteRecord{Claimed: p.paid}
	if len(p.payload) == 64 {
		v.Commitment = p.payload
	} else if p.payload == "T" || p.payload == "F" {
		v.Revealed = true
		v.Vote = p.payload == "T"
	} else if p.payload != "" {
		panic("invalid archive payload")
	}
	return v
}

func height(p *entry) int {
	if p == nil {
		return 0
	}
	return p.height
}

// Recompute after changing a child or finishing a pending vote.
func refresh(p *entry) *entry {
	p.height = height(p.left)
	if height(p.right) > p.height {
		p.height = height(p.right)
	}
	p.height++
	p.yes, p.no, p.pending = 0, 0, 0
	if p.payload == "T" {
		p.yes++
	} else if p.payload == "F" {
		p.no++
	} else if len(p.payload) == 64 {
		p.pending++
	}
	if p.left != nil {
		p.yes += p.left.yes
		p.no += p.left.no
		p.pending += p.left.pending
	}
	if p.right != nil {
		p.yes += p.right.yes
		p.no += p.right.no
		p.pending += p.right.pending
	}
	return p
}

func rotateLeft(p *entry) *entry {
	q := p.right
	p.right = q.left
	q.left = refresh(p)
	return refresh(q)
}

func rotateRight(p *entry) *entry {
	q := p.left
	p.left = q.right
	q.right = refresh(p)
	return refresh(q)
}

// Rotations occur only during Commit. Reveal never changes the ordering.
func insert(p *entry, who address, hash string) *entry {
	if p == nil {
		return &entry{who: who, payload: hash, pending: 1, height: 1}
	}
	if who == p.who {
		panic("duplicate")
	}
	if who < p.who {
		p.left = insert(p.left, who, hash)
	} else {
		p.right = insert(p.right, who, hash)
	}
	if height(p.left)-height(p.right) > 1 {
		if who > p.left.who {
			p.left = rotateLeft(p.left)
		}
		return rotateRight(p)
	}
	if height(p.right)-height(p.left) > 1 {
		if who < p.right.who {
			p.right = rotateRight(p.right)
		}
		return rotateLeft(p)
	}
	return refresh(p)
}

func archiveVote(p *entry, who address, value string) {
	if p == nil {
		panic("missing entry")
	}
	if who == p.who {
		if value != "" && value != "T" && value != "F" {
			panic("invalid archive value")
		}
		if len(p.payload) != 64 {
			panic("no digest")
		}
		p.payload = value
	} else if who < p.who {
		archiveVote(p.left, who, value)
	} else {
		archiveVote(p.right, who, value)
	}
	refresh(p)
}

func rankCount(p *entry, side string) uint64 {
	if p == nil {
		return 0
	}
	if side == ResultTrue {
		return p.yes
	}
	if side == ResultFalse {
		return p.no
	}
	if side == ResultTie {
		return p.yes + p.no
	}
	panic("bad side")
}

// One-based lexical rank. For TIE both revealed sides count.
func selectWinner(p *entry, side string, k uint64) address {
	if k == 0 || k > rankCount(p, side) {
		panic("bad rank")
	}
	for p != nil {
		n := rankCount(p.left, side)
		if k <= n {
			p = p.left
			continue
		}
		k -= n
		if (p.payload == "T" && side != ResultFalse) || (p.payload == "F" && side != ResultTrue) {
			if k == 1 {
				return p.who
			}
			k--
		}
		p = p.right
	}
	panic("missing rank")
}
