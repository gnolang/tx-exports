// Package oracle is Vero, an oracle of proof for gno.land wallets.
//
// An attester posts one Merkle root per snapshot of every wallet's public history: on
// gnoland-1, and on AtomOne and the Cosmos Hub for the same key. Anyone brings a wallet's
// facts on chain with a proof against that root, and this realm turns them into two scores
// any realm can read: a person score (how costly the wallet would be to fake) and a
// contribution score (what it built and did). The oracle reports facts, never verdicts:
// the formula is in this code (score.gno).
package oracle

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/bech32"
	"crypto/merkle"
	"encoding/hex"
	"errors"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	keepRoots = 2   // proofs against the newest snapshot or the one before it pass
	maxAunts  = 64  // sibling hashes in one proof
	maxInputs = 200 // length of the link to a snapshot's published leaves

	// maxBlocksPerSecond is how fast a snapshot's gnoland-1 height may run ahead of the
	// last one, per second of this chain's clock (gnoland-1 makes about 0.3 a second).
	// One wild height, a typo or a hostile attester, then holds later snapshots back for
	// a while, never for good.
	maxBlocksPerSecond = 10
)

var (
	errNotAdmin    = errors.New("only the admin can do this")
	errNotOffered  = errors.New("the admin role is not offered to this address")
	errNotAttester = errors.New("only an attester can post a snapshot")
	errAddress     = errors.New("not a valid address")
	errRoot        = errors.New("root must be 32 bytes in hex")
	errSnapshot    = errors.New("a snapshot covers at least one wallet and is newer than the last")
	errHeightJump  = errors.New("a snapshot's height can be at most 10 blocks past the last one for each second since it was posted")
	errInputs      = errors.New("inputs link: up to 200 characters of a plain URL or IPFS path")
	errLeaf        = errors.New("leaf is not a v1 facts record")
	errProof       = errors.New("proof does not lead to a current snapshot")
	errNoSnapshot  = errors.New("no snapshot posted yet")
	errOlder       = errors.New("this wallet already has facts from a newer snapshot on chain")
	errRevoked     = errors.New("this root was revoked")
)

// Snapshot is one posting of the oracle: the root over every wallet's leaf.
type Snapshot struct {
	Root     []byte
	Total    int    // leaves in the tree
	Height   int64  // gnoland-1 height the facts were read at
	Inputs   string // where the leaves are published, so anyone can rebuild the root
	Attester address
	PostedAt int64 // this chain's height when it was posted
	PostedOn int64 // this chain's block time then, in Unix seconds
}

// adminKey is the vero key: it administers the attester list at deploy, and SetAdmin
// can hand that to a DAO realm later. It never writes facts or scores.
const adminKey = "g1dgtq2gkf0v4nehawcv8jew2jyaggf0p36823n5"

var (
	admin        = address(adminKey)
	offeredAdmin address // SetAdmin's offer, until that address takes it with AcceptAdmin
	selfPath     string
	attesters    = avl.NewTree() // address -> true
	snapshots    []*Snapshot     // newest last, at most keepRoots
	proven       = avl.NewTree() // address -> Facts, by value (see storedFacts)
	revoked      = avl.NewTree() // hex root -> true: roots the admin withdrew (RevokeRoot)
)

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
}

// AddAttester lets a key post snapshots. Admin only.
func AddAttester(cur realm, addr address) {
	assertAdmin(cur)
	if !isCanonical(addr) {
		panic(errAddress)
	}
	attesters.Set(addr.String(), true)
	chain.Emit("AttesterAdded", "attester", addr.String())
}

// RemoveAttester stops a key from posting snapshots. Admin only.
func RemoveAttester(cur realm, addr address) {
	assertAdmin(cur)
	attesters.Remove(addr.String())
	chain.Emit("AttesterRemoved", "attester", addr.String())
}

// SetAdmin offers the attester list to another key, or to a DAO realm's address. The role
// moves when that address calls AcceptAdmin, so a wrong address never locks the admin
// out; a new offer replaces the last one. Admin only.
func SetAdmin(cur realm, addr address) {
	assertAdmin(cur)
	if !isCanonical(addr) {
		panic(errAddress)
	}
	offeredAdmin = addr
	chain.Emit("AdminOffered", "admin", addr.String())
}

// AcceptAdmin takes the admin role SetAdmin offered to the caller.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if offeredAdmin == "" || caller != offeredAdmin {
		panic(errNotOffered)
	}
	admin, offeredAdmin = caller, ""
	chain.Emit("AdminChanged", "admin", caller.String())
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(errNotAdmin)
	}
}

// PostRoot publishes a snapshot: the root over every wallet's leaf as read at gnoland-1
// height `height`, how many leaves it has, and where the leaves are published. Heights
// only go up, at most maxBlocksPerSecond for each second since the last snapshot.
func PostRoot(cur realm, rootHex string, total int, height int64, inputs string) {
	caller := cur.Previous().Address()
	if attesters.Get(caller.String()) == nil {
		panic(errNotAttester)
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != 32 {
		panic(errRoot)
	}
	if revoked.Has(hex.EncodeToString(root)) {
		panic(errRevoked)
	}
	now := time.Now().Unix()
	if total < 1 || height < 1 {
		panic(errSnapshot)
	}
	if n := len(snapshots); n > 0 {
		last := snapshots[n-1]
		if height <= last.Height {
			panic(errSnapshot)
		}
		if height-last.Height > maxBlocksPerSecond*(now-last.PostedOn) {
			panic(errHeightJump)
		}
	}
	if !plainLink(inputs) {
		panic(errInputs)
	}
	if n := len(snapshots); n >= keepRoots {
		snapshots = append([]*Snapshot{}, snapshots[n-keepRoots+1:]...)
	}
	snapshots = append(snapshots, &Snapshot{
		Root:     root,
		Total:    total,
		Height:   height,
		Inputs:   inputs,
		Attester: caller,
		PostedAt: runtime.ChainHeight(),
		PostedOn: now,
	})
	chain.Emit("RootPosted", "root", rootHex, "total", strconv.Itoa(total), "height", strconv.FormatInt(height, 10))
}

// RevokeRoot withdraws a snapshot the oracle should never have posted: a wrong one, or one
// from an attester key that was stolen. Proofs against it stop passing at once, facts
// proven against it stop counting (a proof against a current root brings a wallet's real
// facts back), it can never be posted again, and the next snapshot only has to be newer
// than the ones left. Without it, a root posted after a quiet spell with a wild height
// would hold every later snapshot back for weeks, and its made-up facts would count for
// good. Admin only. Any 32-byte root may be named, one no longer kept included.
func RevokeRoot(cur realm, rootHex string) {
	assertAdmin(cur)
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != 32 {
		panic(errRoot)
	}
	key := hex.EncodeToString(root)
	kept := make([]*Snapshot, 0, len(snapshots))
	for _, s := range snapshots {
		if hex.EncodeToString(s.Root) != key {
			kept = append(kept, s)
		}
	}
	snapshots = kept
	revoked.Set(key, true)
	chain.Emit("RootRevoked", "root", key)
}

// Prove brings one wallet's facts on chain: its leaf exactly as published, its index in
// the snapshot, and the sibling hashes up to the root as one hex string. Anyone may prove
// any wallet, the facts being public; only a leaf the oracle put in the tree passes. Facts
// from an older snapshot never replace facts from a newer one, so nobody can roll a
// wallet back with a proof against the previous root.
func Prove(cur realm, leaf string, index int, aunts string) address {
	addr, f, s, err := verify(leaf, index, aunts)
	if err != nil {
		panic(err)
	}
	if old := storedFacts(addr); old != nil && old.Height > s.Height {
		panic(errOlder)
	}
	f.Root = hex.EncodeToString(s.Root)
	f.Height = s.Height
	proven.Set(addr.String(), *f)
	chain.Emit("FactsProven", "wallet", addr.String(), "root", f.Root)
	return addr
}

// Check verifies a leaf like Prove and stores nothing. A realm calls it inside its own
// transaction, for example an airdrop claim that carries the claimant's proof. Published
// proofs are public: the caller must compare wallet with its own caller
// (cur.Previous().Address()), or anyone could claim with another wallet's proof. When facts
// from a newer snapshot are already on chain for that wallet, it scores those: like
// Prove, it never goes back to older facts.
func Check(leaf string, index int, aunts string) (wallet address, person, contribution int, ok bool) {
	addr, f, s, err := verify(leaf, index, aunts)
	if err != nil {
		return "", 0, 0, false
	}
	if old := storedFacts(addr); old != nil && old.Height > s.Height {
		f = old
	}
	return addr, personTotal(addr, personScore(addr, f)), contributionScore(f), true
}

func verify(leaf string, index int, aunts string) (address, *Facts, *Snapshot, error) {
	if len(snapshots) == 0 {
		return "", nil, nil, errNoSnapshot
	}
	addr, f, err := parseLeaf(leaf)
	if err != nil {
		return "", nil, nil, err
	}
	if len(aunts) > maxAunts*64 {
		return "", nil, nil, errProof
	}
	sib, err := hex.DecodeString(aunts)
	if err != nil {
		return "", nil, nil, errProof
	}
	for i := len(snapshots) - 1; i >= 0; i-- {
		s := snapshots[i]
		if index >= 0 && index < s.Total && merkle.VerifySimpleProof(s.Root, []byte(leaf), index, s.Total, sib) {
			return addr, f, s, nil
		}
	}
	return "", nil, nil, errProof
}

// FactsOf returns a wallet's proven facts, and false when none were brought on chain.
func FactsOf(addr address) (Facts, bool) {
	f := storedFacts(addr)
	if f == nil {
		return Facts{}, false
	}
	return *f, true
}

// storedFacts is a copy of a wallet's proven facts, or nil, also when they were proven
// against a root the admin revoked. They are stored by value: a pointer costs one more
// stored object, about 360 of the 2,400 bytes a first Prove writes.
func storedFacts(addr address) *Facts {
	v := proven.Get(addr.String())
	if v == nil {
		return nil
	}
	f := v.(Facts)
	if revoked.Size() > 0 && revoked.Has(f.Root) {
		return nil
	}
	return &f
}

// PersonScore is 0 to 100: how costly the wallet would be to fake. It is the base score
// (proven facts and username) plus 5 for each voucher that counts, at most 15. A wallet
// with no proven facts scores from its username and vouches alone, at most 25. A
// registered agent scores 0 (see AgentOwner).
func PersonScore(addr address) int {
	return personTotal(addr, basePerson(addr))
}

// BasePersonScore is the person score without vouches, for a realm that wants to weigh
// only what the wallet did itself. A registered agent scores 0.
func BasePersonScore(addr address) int {
	return basePerson(addr)
}

// VouchPoints is what vouches add to the person score right now, 0 to 15.
func VouchPoints(addr address) int {
	return vouchPoints(addr)
}

// ContributionScore is 0 to 100: what the wallet built and did for gno.land.
func ContributionScore(addr address) int {
	f := storedFacts(addr)
	if f == nil {
		return 0
	}
	return contributionScore(f)
}

// IsHuman is the one-line gate: the wallet is not a registered agent and its person score,
// vouches included, is at least bar. A newcomer without proven facts can pass a low bar
// (at most 25) with a username and vouches from people who score well. A bar under 1
// counts as 1, so a wallet with no evidence at all never passes. Pass the caller's own
// address (cur.Previous().Address()), and check cur.Previous().IsUser() when only people
// should act: any address can be vouched for, a realm's included.
func IsHuman(addr address, bar int) bool {
	if bar < 1 {
		bar = 1
	}
	return !isAgent(addr) && PersonScore(addr) >= bar
}

// Latest is the newest snapshot: hex root, leaves, gnoland-1 height and the inputs link.
func Latest() (root string, total int, height int64, inputs string) {
	if len(snapshots) == 0 {
		return "", 0, 0, ""
	}
	s := snapshots[len(snapshots)-1]
	return hex.EncodeToString(s.Root), s.Total, s.Height, s.Inputs
}

func Admin() address               { return admin }
func IsAttester(addr address) bool { return attesters.Get(addr.String()) != nil }
func ProvenCount() int             { return proven.Size() } // facts from a revoked root included

// isCanonical tells whether addr is valid and in the one spelling the chain gives callers:
// small letters with the bech32 checksum. address.IsValid also takes capitals and the
// bech32m checksum, other spellings of the same key that would be other entries in this
// realm's trees, so every address a caller names for this realm to keep is checked here.
// It costs about 0.4M gas, where crypto/bech32's decode and encode cost about 7M.
func isCanonical(addr address) bool {
	s := string(addr)
	if len(s) != 40 || s[0] != 'g' || s[1] != '1' || !addr.IsValid() {
		return false
	}
	// The bech32 checksum over the prefix "g" and the 38 characters after "g1" leaves 1;
	// 0x8c07 is the state after the prefix. The bech32m checksum leaves another constant.
	chk := uint32(0x8c07)
	for i := 2; i < len(s); i++ {
		c := s[i]
		if c >= 128 || bech32Values[c] == 0 {
			return false
		}
		top := chk >> 25
		chk = (chk&0x1ffffff)<<5 ^ uint32(bech32Values[c]-1)
		if top&1 != 0 {
			chk ^= 0x3b6a57b2
		}
		if top&2 != 0 {
			chk ^= 0x26508e6d
		}
		if top&4 != 0 {
			chk ^= 0x1ea119fa
		}
		if top&8 != 0 {
			chk ^= 0x3d4233dd
		}
		if top&16 != 0 {
			chk ^= 0x2a1462b3
		}
	}
	return chk == 1
}

// bech32Values maps a bech32 character to its value plus one; 0 is not one.
var bech32Values = func() [128]byte {
	var t [128]byte
	for i, c := range "qpzry9x8gf2tvdw0s3jn54khce6mua7l" {
		t[c] = byte(i + 1)
	}
	return t
}()

// canonical is addr in that one spelling, for reads that show a wallet whatever way its
// address was written.
func canonical(addr address) (address, bool) {
	if isCanonical(addr) {
		return addr, true
	}
	if !addr.IsValid() {
		return "", false
	}
	_, raw, err := bech32.DecodeToBase256(string(addr))
	if err != nil {
		return "", false
	}
	s, err := bech32.EncodeFromBase256("g", raw)
	if err != nil {
		return "", false
	}
	return address(s), true
}

// plainLink keeps the inputs link to characters that cannot break the page around it.
func plainLink(s string) bool {
	if len(s) > maxInputs {
		return false
	}
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == ':' || r == '/' || r == '.' || r == '-' || r == '_' || r == '?' || r == '=' || r == '&' || r == '%':
		default:
			return false
		}
	}
	return true
}
