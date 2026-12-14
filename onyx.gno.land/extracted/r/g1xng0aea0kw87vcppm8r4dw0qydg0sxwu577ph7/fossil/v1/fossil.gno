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
	StatusRegistered             = "REGISTERED"
	StatusResolved               = "RESOLVED"
	ResultTrue                   = "TRUE"
	ResultFalse                  = "FALSE"
	ResultTie                    = "TIE"
	ResultCancelled              = "CANCELLED"
	StakeDenom                   = "ugnot"
	MinStakeForLocalTests int64  = 1
	MaxPageSize           uint64 = 50
	CommitSeconds         int64  = 72 * 60 * 60
	RevealSeconds         int64  = 48 * 60 * 60
	RealmPath                    = "gno.land/r/g1xng0aea0kw87vcppm8r4dw0qydg0sxwu577ph7/fossil/v1"
	commitDomain                 = "FOSSIL-COMMIT-V1"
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
	Commitment string
	Revealed   bool
	Vote       bool // significatif seulement quand Revealed est vrai
	Claimed    bool
}

var claims = avl.NewTree()
var votes = avl.NewTree()
// Private per-claim ordered sets. Reveal inserts into the chosen side and All;
// Resolve selects the D-th winning address without scanning voters.
type revealIndex struct {
	True  avl.Tree
	False avl.Tree
	All   avl.Tree
}

var revealIndexes = avl.NewTree()
var claimCount uint64
var lockedTotal int64

// expectedID protège le proposant d'une course sur le compteur d'affirmations.
func Submit(cur realm, expectedID uint64, title, description, category, commitment string, stake int64) uint64 {
	caller := directCaller(cur)
	if stake < MinStakeForLocalTests {
		panic("stake below local minimum")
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
	if votes.Set(voteKey(id, caller), VoteRecord{Commitment: commitment}) {
		panic("duplicate proposer vote")
	}
	if revealIndexes.Set(claimKey(id), &revealIndex{}) {
		panic("duplicate reveal index")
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
	key := voteKey(id, caller)
	if _, ok := votes.Get(key).(VoteRecord); ok {
		panic("already committed")
	}
	if claim.Commits == ^uint64(0) {
		panic("commit count exhausted")
	}
	newPool := checkedAdd(claim.PoolRemaining, claim.Stake)
	newLocked := checkedAdd(lockedTotal, claim.Stake)
	acceptStake(cur, caller, claim.Stake)
	if votes.Set(key, VoteRecord{Commitment: commitment}) {
		panic("already committed")
	}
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
	key := voteKey(id, caller)
	record, ok := votes.Get(key).(VoteRecord)
	if !ok {
		panic("no commitment for caller")
	}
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
	index, ok := revealIndexes.Get(claimKey(id)).(*revealIndex)
	if !ok {
		panic("reveal index missing")
	}
	if index.All.Set(string(caller), true) {
		panic("duplicate indexed reveal")
	}
	if vote {
		if index.True.Set(string(caller), true) {
			panic("duplicate indexed vote")
		}
	} else if index.False.Set(string(caller), true) {
		panic("duplicate indexed vote")
	}
	record.Revealed = true
	record.Vote = vote
	votes.Set(key, record)
	claims.Set(claimKey(id), claim)
}

// Resolve conserve définitivement l'une des quatre issues du vote.
func Resolve(cur realm, id uint64) string {
	directCaller(cur)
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
func claimKey(id uint64) string               { return strconv.FormatUint(id, 10) }
func voteKey(id uint64, voter address) string { return claimKey(id) + ":" + string(voter) }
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
	record, ok := votes.Get(voteKey(id, voter)).(VoteRecord)
	return record, ok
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
