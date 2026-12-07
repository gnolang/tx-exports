// Package suiteseal is a public registry of verified test seals for packages
// deployed on Gno.land.
//
// A sealer fetches a package's source from the chain, re-runs its tests
// against that exact code, and records the result here as a seal: the
// package path, a digest of its on-chain source, the number of passing tests
// and the toolchain used. Other people repeat the check and confirm the seal,
// or dispute it when they cannot reproduce it. Anyone can request a seal for a
// package they depend on.
//
// Other realms can import this realm and gate on the result:
//
//	if !suiteseal.IsConfirmed("gno.land/p/someone/lib/v0", 1) {
//		panic("dependency is not independently verified")
//	}
package suiteseal

import (
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxPkgPathLength   = 200
	MaxToolchainLength = 64
	MaxNoteLength      = 280
	MaxTestCount       = 100000
	MaxFileCount       = 1000
	MaxVotesPerSeal    = 64
	MaxSealsPerPackage = 16
	MaxRequesters      = 64
	MaxHomepageLength  = 200
)

const (
	StatusUnsealed  = "unsealed"
	StatusSealed    = "sealed"
	StatusConfirmed = "confirmed"
	StatusDisputed  = "disputed"
	StatusWithdrawn = "withdrawn"
)

const (
	ErrInvalidPkgPath    = "suiteseal: package path must look like gno.land/p/name/pkg or gno.land/r/name/pkg"
	ErrInvalidSourceHash = "suiteseal: source hash must be a 64 character lowercase hex digest"
	ErrInvalidToolchain  = "suiteseal: toolchain must be 1 to 64 printable characters"
	ErrInvalidTestCount  = "suiteseal: test count must be between 1 and 100000"
	ErrInvalidFileCount  = "suiteseal: file count must be between 1 and 1000"
	ErrInvalidNote       = "suiteseal: note must be at most 280 printable characters"
	ErrInvalidReason     = "suiteseal: a dispute needs a reason of 1 to 280 printable characters"
	ErrUnknownSeal       = "suiteseal: unknown seal"
	ErrSealWithdrawn     = "suiteseal: seal is withdrawn"
	ErrAlreadySealed     = "suiteseal: this source is already sealed, confirm the existing seal instead"
	ErrTooManySeals      = "suiteseal: this package has reached its seal limit"
	ErrOwnSeal           = "suiteseal: you cannot confirm or dispute your own seal"
	ErrAlreadyVoted      = "suiteseal: you already confirmed or disputed this seal"
	ErrHashMismatch      = "suiteseal: your source hash differs from the seal, dispute it instead"
	ErrCountMismatch     = "suiteseal: your test count differs from the seal, dispute it instead"
	ErrTooManyVotes      = "suiteseal: this seal has reached its vote limit"
	ErrNotSealer         = "suiteseal: only the sealer can withdraw a seal"
	ErrPackageConfirmed  = "suiteseal: this package is already confirmed"
	ErrAlreadyRequested  = "suiteseal: you already requested a seal for this package"
	ErrNotAdmin          = "suiteseal: only the admin can set the homepage"
	ErrInvalidHomepage   = "suiteseal: homepage must be an https URL of at most 200 characters"
)

// Vote is one confirmation or dispute of a seal.
type Vote struct {
	Voter     address
	Toolchain string
	TestCount int
	Note      string
	Height    int64
	Time      int64
}

// SealRecord records that a package's on-chain source passed its tests.
type SealRecord struct {
	ID            int
	PkgPath       string
	SourceHash    string
	Toolchain     string
	TestCount     int
	FileCount     int
	Note          string
	Sealer        address
	Height        int64
	Time          int64
	Withdrawn     bool
	Confirmations []Vote
	Disputes      []Vote
}

// RequestRecord asks verifiers to seal or confirm a package.
type RequestRecord struct {
	PkgPath    string
	Note       string
	Requesters []address
	Count      int
	Height     int64
	Time       int64
}

// Verifier counts what one address contributed.
type Verifier struct {
	Address       address
	Seals         int
	Confirmations int
	Disputes      int
	Requests      int
	LastHeight    int64
}

type packageIndex struct {
	IDs []int
}

var (
	admin             address
	homepage          = ""
	realmPath         = ""
	seals             = avl.NewTree()
	packages          = avl.NewTree()
	requests          = avl.NewTree()
	verifiers         = avl.NewTree()
	nextSealID        = 1
	confirmationCount = 0
	disputeCount      = 0
	closedRequests    = 0
)

func init(cur realm) {
	realmPath = cur.PkgPath()
	admin = cur.Previous().Address()
}

// Seal records that the package at pkgPath, whose on-chain source digests to
// sourceHash, passed testCount tests with the given toolchain. It returns the
// new seal's id.
func Seal(cur realm, pkgPath string, sourceHash string, toolchain string, testCount int, fileCount int, note string) int {
	assertPkgPath(pkgPath)
	assertSourceHash(sourceHash)
	assertToolchain(toolchain)
	assertTestCount(testCount)
	if fileCount < 1 || fileCount > MaxFileCount {
		panic(ErrInvalidFileCount)
	}
	assertNote(note)

	index := indexOf(pkgPath)
	if index != nil {
		for _, id := range index.IDs {
			existing := mustSeal(id)
			if !existing.Withdrawn && existing.SourceHash == sourceHash {
				panic(ErrAlreadySealed)
			}
		}
		if len(index.IDs) >= MaxSealsPerPackage {
			panic(ErrTooManySeals)
		}
	}

	sealer := cur.Previous().Address()
	id := nextSealID
	nextSealID++
	seal := &SealRecord{
		ID:         id,
		PkgPath:    pkgPath,
		SourceHash: sourceHash,
		Toolchain:  toolchain,
		TestCount:  testCount,
		FileCount:  fileCount,
		Note:       note,
		Sealer:     sealer,
		Height:     runtime.ChainHeight(),
		Time:       time.Now().Unix(),
	}
	seals.Set(sealKey(id), seal)
	if index == nil {
		index = &packageIndex{}
		packages.Set(pkgPath, index)
	}
	index.IDs = append(index.IDs, id)

	verifier := verifierOf(sealer)
	verifier.Seals++
	verifier.LastHeight = seal.Height
	chain.Emit("SealCreated", "id", strconv.Itoa(id), "pkgPath", pkgPath, "sealer", sealer.String())
	return id
}

// Confirm records that the caller re-ran the tests of a seal's package and got
// the same source hash and test count.
func Confirm(cur realm, id int, sourceHash string, toolchain string, testCount int, note string) {
	assertSourceHash(sourceHash)
	assertToolchain(toolchain)
	assertTestCount(testCount)
	assertNote(note)
	seal := mustActiveSeal(id)
	voter := cur.Previous().Address()
	assertCanVote(seal, voter)
	if sourceHash != seal.SourceHash {
		panic(ErrHashMismatch)
	}
	if testCount != seal.TestCount {
		panic(ErrCountMismatch)
	}

	vote := Vote{
		Voter:     voter,
		Toolchain: toolchain,
		TestCount: testCount,
		Note:      note,
		Height:    runtime.ChainHeight(),
		Time:      time.Now().Unix(),
	}
	seal.Confirmations = append(seal.Confirmations, vote)
	confirmationCount++
	verifier := verifierOf(voter)
	verifier.Confirmations++
	verifier.LastHeight = vote.Height
	closeRequestIfConfirmed(seal.PkgPath)
	chain.Emit("SealConfirmed", "id", strconv.Itoa(id), "pkgPath", seal.PkgPath, "voter", voter.String())
}

// Dispute records that the caller could not reproduce a seal.
func Dispute(cur realm, id int, reason string) {
	if strings.TrimSpace(reason) == "" || len(reason) > MaxNoteLength || !isPrintable(reason) {
		panic(ErrInvalidReason)
	}
	seal := mustActiveSeal(id)
	voter := cur.Previous().Address()
	assertCanVote(seal, voter)

	vote := Vote{
		Voter:  voter,
		Note:   reason,
		Height: runtime.ChainHeight(),
		Time:   time.Now().Unix(),
	}
	seal.Disputes = append(seal.Disputes, vote)
	disputeCount++
	verifier := verifierOf(voter)
	verifier.Disputes++
	verifier.LastHeight = vote.Height
	chain.Emit("SealDisputed", "id", strconv.Itoa(id), "pkgPath", seal.PkgPath, "voter", voter.String())
}

// Withdraw lets a sealer take back their own seal. Withdrawing twice is a no-op.
func Withdraw(cur realm, id int) {
	seal := mustSeal(id)
	if cur.Previous().Address() != seal.Sealer {
		panic(ErrNotSealer)
	}
	if seal.Withdrawn {
		return
	}
	seal.Withdrawn = true
	chain.Emit("SealWithdrawn", "id", strconv.Itoa(id), "pkgPath", seal.PkgPath)
}

// Request asks verifiers to seal or confirm a package. A request stays open
// until the package is confirmed.
func Request(cur realm, pkgPath string, note string) {
	assertPkgPath(pkgPath)
	assertNote(note)
	if Status(pkgPath) == StatusConfirmed {
		panic(ErrPackageConfirmed)
	}
	requester := cur.Previous().Address()
	height := runtime.ChainHeight()

	raw := requests.Get(pkgPath)
	if raw == nil {
		requests.Set(pkgPath, &RequestRecord{
			PkgPath:    pkgPath,
			Note:       note,
			Requesters: []address{requester},
			Count:      1,
			Height:     height,
			Time:       time.Now().Unix(),
		})
	} else {
		request := raw.(*RequestRecord)
		for _, existing := range request.Requesters {
			if existing == requester {
				panic(ErrAlreadyRequested)
			}
		}
		if len(request.Requesters) < MaxRequesters {
			request.Requesters = append(request.Requesters, requester)
		}
		request.Count++
	}

	verifier := verifierOf(requester)
	verifier.Requests++
	verifier.LastHeight = height
	chain.Emit("SealRequested", "pkgPath", pkgPath, "requester", requester.String())
}

// SetHomepage sets the link to the SuiteSeal web app shown on the realm
// pages. It is the only admin action and it cannot touch seals.
func SetHomepage(cur realm, url string) {
	if cur.Previous().Address() != admin {
		panic(ErrNotAdmin)
	}
	if url != "" && !isHomepage(url) {
		panic(ErrInvalidHomepage)
	}
	homepage = url
	chain.Emit("HomepageSet", "url", url)
}

// Status returns the verification status of a package: unsealed, sealed,
// confirmed or disputed.
func Status(pkgPath string) string {
	best := bestSeal(pkgPath)
	if best == nil {
		return StatusUnsealed
	}
	return best.status()
}

// IsSealed reports whether a package has an active seal that is not disputed.
func IsSealed(pkgPath string) bool {
	status := Status(pkgPath)
	return status == StatusSealed || status == StatusConfirmed
}

// IsConfirmed reports whether a package has an active, undisputed seal with at
// least minConfirmations independent confirmations.
func IsConfirmed(pkgPath string, minConfirmations int) bool {
	best := bestSeal(pkgPath)
	if best == nil || best.status() == StatusDisputed {
		return false
	}
	return len(best.Confirmations) >= minConfirmations
}

// GetSeal returns a copy of one seal and whether it exists.
func GetSeal(id int) (SealRecord, bool) {
	raw := seals.Get(sealKey(id))
	if raw == nil {
		return SealRecord{}, false
	}
	return raw.(*SealRecord).snapshot(), true
}

// BestSeal returns the active seal that decides a package's status.
func BestSeal(pkgPath string) (SealRecord, bool) {
	best := bestSeal(pkgPath)
	if best == nil {
		return SealRecord{}, false
	}
	return best.snapshot(), true
}

// SealIDs returns the ids of every seal recorded for a package, oldest first.
func SealIDs(pkgPath string) []int {
	index := indexOf(pkgPath)
	if index == nil {
		return nil
	}
	ids := make([]int, len(index.IDs))
	copy(ids, index.IDs)
	return ids
}

// SealCount returns the number of seals ever recorded.
func SealCount() int {
	return seals.Size()
}

// PackageCount returns the number of packages with at least one seal.
func PackageCount() int {
	return packages.Size()
}

// OpenRequestCount returns the number of packages waiting for verification.
func OpenRequestCount() int {
	return requests.Size()
}

// ConfirmationCount returns the number of confirmations ever recorded.
func ConfirmationCount() int {
	return confirmationCount
}

// DisputeCount returns the number of disputes ever recorded.
func DisputeCount() int {
	return disputeCount
}

// Admin returns the address allowed to set the homepage link.
func Admin() address {
	return admin
}

// Homepage returns the link to the SuiteSeal web app, or "" when unset.
func Homepage() string {
	return homepage
}

// RealmPath returns the path this realm is deployed at.
func RealmPath() string {
	return realmPath
}

func (s *SealRecord) status() string {
	if s.Withdrawn {
		return StatusWithdrawn
	}
	if len(s.Disputes) > len(s.Confirmations) {
		return StatusDisputed
	}
	if len(s.Confirmations) > 0 {
		return StatusConfirmed
	}
	return StatusSealed
}

func (s *SealRecord) score() int {
	return len(s.Confirmations) - len(s.Disputes)
}

func (s *SealRecord) snapshot() SealRecord {
	out := *s
	out.Confirmations = make([]Vote, len(s.Confirmations))
	copy(out.Confirmations, s.Confirmations)
	out.Disputes = make([]Vote, len(s.Disputes))
	copy(out.Disputes, s.Disputes)
	return out
}

func (s *SealRecord) hasVoted(voter address) bool {
	for _, vote := range s.Confirmations {
		if vote.Voter == voter {
			return true
		}
	}
	for _, vote := range s.Disputes {
		if vote.Voter == voter {
			return true
		}
	}
	return false
}

func bestSeal(pkgPath string) *SealRecord {
	index := indexOf(pkgPath)
	if index == nil {
		return nil
	}
	var best *SealRecord
	for _, id := range index.IDs {
		candidate := mustSeal(id)
		if candidate.Withdrawn {
			continue
		}
		if best == nil || candidate.score() > best.score() {
			best = candidate
		}
	}
	return best
}

func indexOf(pkgPath string) *packageIndex {
	raw := packages.Get(pkgPath)
	if raw == nil {
		return nil
	}
	return raw.(*packageIndex)
}

func mustSeal(id int) *SealRecord {
	raw := seals.Get(sealKey(id))
	if raw == nil {
		panic(ErrUnknownSeal)
	}
	return raw.(*SealRecord)
}

func mustActiveSeal(id int) *SealRecord {
	seal := mustSeal(id)
	if seal.Withdrawn {
		panic(ErrSealWithdrawn)
	}
	return seal
}

func assertCanVote(seal *SealRecord, voter address) {
	if voter == seal.Sealer {
		panic(ErrOwnSeal)
	}
	if seal.hasVoted(voter) {
		panic(ErrAlreadyVoted)
	}
	if len(seal.Confirmations)+len(seal.Disputes) >= MaxVotesPerSeal {
		panic(ErrTooManyVotes)
	}
}

func closeRequestIfConfirmed(pkgPath string) {
	if Status(pkgPath) != StatusConfirmed {
		return
	}
	if _, removed := requests.Remove(pkgPath); removed {
		closedRequests++
	}
}

func verifierOf(addr address) *Verifier {
	raw := verifiers.Get(addr.String())
	if raw != nil {
		return raw.(*Verifier)
	}
	verifier := &Verifier{Address: addr}
	verifiers.Set(addr.String(), verifier)
	return verifier
}

func sealKey(id int) string {
	digits := strconv.Itoa(id)
	if len(digits) >= 10 {
		return digits
	}
	return strings.Repeat("0", 10-len(digits)) + digits
}

func assertPkgPath(pkgPath string) {
	if !isPkgPath(pkgPath) {
		panic(ErrInvalidPkgPath)
	}
}

func assertSourceHash(sourceHash string) {
	if !isSourceHash(sourceHash) {
		panic(ErrInvalidSourceHash)
	}
}

func assertToolchain(toolchain string) {
	if strings.TrimSpace(toolchain) == "" || len(toolchain) > MaxToolchainLength || !isPrintable(toolchain) {
		panic(ErrInvalidToolchain)
	}
}

func assertTestCount(testCount int) {
	if testCount < 1 || testCount > MaxTestCount {
		panic(ErrInvalidTestCount)
	}
}

func assertNote(note string) {
	if len(note) > MaxNoteLength || !isPrintable(note) {
		panic(ErrInvalidNote)
	}
}

func isPkgPath(pkgPath string) bool {
	if len(pkgPath) == 0 || len(pkgPath) > MaxPkgPathLength {
		return false
	}
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 {
		return false
	}
	if !isDomain(parts[0]) {
		return false
	}
	if parts[1] != "p" && parts[1] != "r" {
		return false
	}
	for _, part := range parts[2:] {
		if !isPathSegment(part) {
			return false
		}
	}
	return true
}

func isDomain(domain string) bool {
	if !strings.Contains(domain, ".") || strings.HasPrefix(domain, ".") || strings.HasSuffix(domain, ".") {
		return false
	}
	for index := 0; index < len(domain); index++ {
		char := domain[index]
		if !isLowerAlnum(char) && char != '-' && char != '.' {
			return false
		}
	}
	return !strings.Contains(domain, "..")
}

func isPathSegment(segment string) bool {
	if segment == "" {
		return false
	}
	for index := 0; index < len(segment); index++ {
		char := segment[index]
		if !isLowerAlnum(char) && char != '-' && char != '_' {
			return false
		}
	}
	return true
}

func isLowerAlnum(char byte) bool {
	return (char >= 'a' && char <= 'z') || (char >= '0' && char <= '9')
}

func isSourceHash(value string) bool {
	if len(value) != 64 {
		return false
	}
	for index := 0; index < len(value); index++ {
		char := value[index]
		if !(char >= '0' && char <= '9') && !(char >= 'a' && char <= 'f') {
			return false
		}
	}
	return true
}

func isHomepage(url string) bool {
	if !strings.HasPrefix(url, "https://") || len(url) <= len("https://") || len(url) > MaxHomepageLength {
		return false
	}
	for index := 0; index < len(url); index++ {
		char := url[index]
		if char <= ' ' || char >= 0x7f || strings.IndexByte("\\\"'<>()[]`{}|^", char) >= 0 {
			return false
		}
	}
	return true
}

func isPrintable(value string) bool {
	for _, char := range value {
		if char < 0x20 || char == 0x7f {
			return false
		}
	}
	return true
}
