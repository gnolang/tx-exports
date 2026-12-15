// Package qrc is the seed-anchored Quantum Recovery Commit registry logic.
//
// An account (a secp256k1 address) is SEALED by binding two Merkle roots of 64
// one-time Lamport keys, one built with SHA-256 and one with Keccak-256 (the
// "Quantum Recovery Commit" of the Gno laws). The bind is anchored to the
// SEED, not to the key: it needs a proof that the address derives from a BIP-32
// xpub (Seal) or from a hardened ancestor key (Escalate). A thief who only has
// the leaked private key of the address cannot produce either proof, so it
// cannot register first.
//
// Rules:
//   - Commit(h) records the first height at which h was seen. h hides the roots,
//     the salt and the proof digest, so a revealed proof cannot be front-run.
//   - Seal (xpub proof) and Escalate (ancestor proof) need a commit at least N
//     blocks old. Seal must be sent by the account itself (key AND xpub).
//   - A binding is provisional for D2 blocks. Inside D2 a competing reveal whose
//     commit is strictly earlier replaces it (ties keep the existing). An
//     ancestor proof beats any xpub binding regardless of commit order; an xpub
//     proof never replaces an ancestor binding. After D2 the binding is final.
//   - Authorize verifies one Lamport one-time signature of the final binding and
//     burns the leaf, so a signature can never be replayed.
//
// The Registry holds no coins. Never hand the *Registry to another realm.
package qrc

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/bip32proof"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport"
)

// Leaves is the number of one-time keys under one root pair (LAWS: at least 64).
const Leaves = lamport.Leaves

// Binding kinds.
const (
	KindXpub     = "xpub"     // account-level xpub (pub33 + chain32): public-ish data
	KindAncestor = "ancestor" // coin-level hardened key m/44'/118' (k32 + c32): a secret
)

// EscalateWarning must be shown wherever Escalate is offered.
const EscalateWarning = "Escalate reveals the hardened coin-type-118 key m/44'/118' of this seed: every Cosmos-family " +
	"account of the same seed (Cosmos Hub, Osmosis, ...) is exposed. Use it only to beat a hostile xpub seal, then migrate those accounts."

// Params are the per-chain timing parameters.
type Params struct {
	W  int64 // vault settle delay (blocks)
	D2 int64 // dispute window (blocks)
}

// testnetIDs are the only chain ids that get the short windows. EVERY other id
// (gnoland-1, anything new) gets the long mainnet windows: the safe failure.
var testnetIDs = []string{"onyx-1", "dev", "test", "test3", "test4", "test5", "staging", "portal-loop", "tendermint_test"}

// IsTestnet reports whether chainID is a known test or local chain.
func IsTestnet(chainID string) bool {
	for _, id := range testnetIDs {
		if id == chainID {
			return true
		}
	}
	return false
}

// ChainParams: testnet W=30, D2=20; everything else (mainnet) W=1200, D2=1200
// (about 70 min at 3.5 s per block).
func ChainParams(chainID string) Params {
	if IsTestnet(chainID) {
		return Params{W: 30, D2: 20}
	}
	return Params{W: 1200, D2: 1200}
}

// Config is the registry configuration.
type Config struct {
	Instance string // realm path, bound into every Authorize message
	N        int64  // minimum commit age before a reveal
	D2       int64  // dispute window
}

type binding struct {
	rootSha      string // hex of the SHA-256 Merkle root
	rootKec      string // hex of the Keccak-256 Merkle root
	kind         string
	commitHex    string
	commitHeight int64
	bindHeight   int64
	claimer      address
	digestHex    string
	acct         uint32
	index        uint32
	overrides    int
	leaves       uint64 // used one-time leaves under the current roots
}

type commitRec struct {
	hHex      string
	committer address
	height    int64
}

type rescueRec struct {
	seq          uint64
	height       int64
	addr         address
	kind         string
	rootSha      string
	commitHeight int64
	claimer      address
	replacedRoot string
	replacedKind string
}

// Registry is the state. Create with New; keep unexported in the realm.
type Registry struct {
	cfg        Config
	commits    *avl.Tree // hex(h) -> *commitRec
	binds      *avl.Tree // addr -> *binding
	rescues    *avl.Tree // idKey(seq) -> *rescueRec
	nextRescue uint64
	nUsed      int // leaves burned by Authorize
}

// New validates cfg and returns an empty registry.
func New(cfg Config) (*Registry, error) {
	if cfg.N < 1 || cfg.D2 < 1 {
		return nil, errors.New("N and D2 must be >= 1")
	}
	if cfg.Instance == "" {
		return nil, errors.New("instance required")
	}
	return &Registry{cfg: cfg, commits: avl.NewTree(), binds: avl.NewTree(), rescues: avl.NewTree()}, nil
}

// Config returns a copy of the configuration.
func (r *Registry) Config() Config { return r.cfg }

// ---------------------------------------------------------------- views

type BindingView struct {
	Bound        bool
	Final        bool
	RootShaHex   string
	RootKecHex   string
	Kind         string
	CommitHex    string
	CommitHeight int64
	BindHeight   int64
	FinalHeight  int64
	Claimer      address
	DigestHex    string
	Account      uint32
	Index        uint32
	Overrides    int
	LeafMask     uint64
	LeavesUsed   int
}

type CommitView struct {
	Found     bool
	HHex      string
	Committer address
	Height    int64
}

type RescueView struct {
	Seq          uint64
	Height       int64
	Addr         address
	Kind         string
	RootShaHex   string
	CommitHeight int64
	Claimer      address
	ReplacedRoot string
	ReplacedKind string
}

type Totals struct {
	Sealed   int // addresses with a binding (provisional or final)
	Commits  int
	Rescues  int // binding events, overrides included
	LeavesUsed int
}

// Proof is a Lamport one-time signature in the byte format of p/lamport (hex).
type Proof struct {
	SigHex     string // 256*32 bytes: revealed preimages
	OtherHex   string // 256*32 bytes: unrevealed public elements
	PathShaHex string // 6*32 bytes
	PathKecHex string // 6*32 bytes
}

// ---------------------------------------------------------------- commit

// CommitHash h = sha256(addr_ascii || rootSha32 || rootKec32 || salt32 || digest32).
func CommitHash(addr address, rootSha, rootKec, salt32, digest32 []byte) []byte {
	buf := make([]byte, 0, len(addr)+160)
	buf = append(buf, []byte(string(addr))...)
	buf = append(buf, rootSha...)
	buf = append(buf, rootKec...)
	buf = append(buf, salt32...)
	buf = append(buf, digest32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// XpubDigest = sha256(pub33 || chain32) of the ACCOUNT-level xpub m/44'/118'/a'.
// An ancestor reveal uses the digest of AccountXpubFromAncestor(k, c, a).
func XpubDigest(pub33, chain32 []byte) []byte {
	buf := make([]byte, 0, 65)
	buf = append(buf, pub33...)
	buf = append(buf, chain32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// Commit records hHex (32 bytes, hex) at height now if unseen; a repeat keeps
// the earliest record (created == false). Anyone may commit.
func (r *Registry) Commit(committer address, hHex string, now int64) (CommitView, bool, error) {
	h, err := decodeHexN(hHex, 32, "commit hash")
	if err != nil {
		return CommitView{}, false, err
	}
	key := hex.EncodeToString(h)
	if raw := r.commits.Get(key); raw != nil {
		return commitView(raw.(*commitRec)), false, nil
	}
	c := &commitRec{hHex: key, committer: committer, height: now}
	r.commits.Set(key, c)
	return commitView(c), true, nil
}

// GetCommit looks up a commit by hex hash.
func (r *Registry) GetCommit(hHex string) CommitView {
	h, err := decodeHexN(hHex, 32, "commit hash")
	if err != nil {
		return CommitView{}
	}
	raw := r.commits.Get(hex.EncodeToString(h))
	if raw == nil {
		return CommitView{}
	}
	return commitView(raw.(*commitRec))
}

func (r *Registry) agedCommit(h []byte, now int64) (*commitRec, error) {
	raw := r.commits.Get(hex.EncodeToString(h))
	if raw == nil {
		return nil, errors.New("no commit matches this reveal (commit sha256(addr||rootSha||rootKec||salt||digest) first)")
	}
	c := raw.(*commitRec)
	if c.height >= now || now-c.height < r.cfg.N {
		return nil, errors.New("commit too recent: reveal allowed from height " + strconv.FormatInt(c.height+r.cfg.N, 10))
	}
	return c, nil
}

// ---------------------------------------------------------------- seal (xpub)

// SealInput carries an account-level xpub reveal. Hex without 0x.
type SealInput struct {
	Caller     address
	IsSession  bool
	Addr       address
	PubHex     string // 33-byte compressed account-level public key
	ChainHex   string // 32-byte account-level chain code
	Index      uint32 // address index under /0
	RootShaHex string // 32-byte SHA-256 Merkle root
	RootKecHex string // 32-byte Keccak-256 Merkle root
	SaltHex    string // 32-byte salt used in the commit
}

func decodeRoots(shaHex, kecHex, saltHex string) (rs, rk, salt []byte, err error) {
	if rs, err = decodeHexN(shaHex, 32, "rootSha"); err != nil {
		return
	}
	if rk, err = decodeHexN(kecHex, 32, "rootKec"); err != nil {
		return
	}
	salt, err = decodeHexN(saltHex, 32, "salt")
	return
}

// Seal binds Addr to the dual Lamport roots using an xpub proof. The caller
// must be the account itself and not a session key (two-factor: the key signs
// the tx, the seed supplies the xpub). Cheap checks run before the ~0.5G gas
// derivation.
func (r *Registry) Seal(in SealInput, now int64) (BindingView, error) {
	if !in.Addr.IsValid() {
		return BindingView{}, errors.New("invalid address")
	}
	pub, err := decodeHexN(in.PubHex, 33, "pub")
	if err != nil {
		return BindingView{}, err
	}
	ch, err := decodeHexN(in.ChainHex, 32, "chain code")
	if err != nil {
		return BindingView{}, err
	}
	rs, rk, salt, err := decodeRoots(in.RootShaHex, in.RootKecHex, in.SaltHex)
	if err != nil {
		return BindingView{}, err
	}
	if in.Index >= 0x80000000 {
		return BindingView{}, errors.New("index must be non-hardened (< 2^31)")
	}
	if in.IsSession {
		return BindingView{}, errors.New("sealing needs the master key (session keys refused)")
	}
	if in.Caller != in.Addr {
		return BindingView{}, errors.New("an xpub seal must be sent by the account itself (key + xpub); a relayer or third party can only Escalate")
	}
	b := r.get(in.Addr)
	shaHex, kecHex := hex.EncodeToString(rs), hex.EncodeToString(rk)
	if err := r.checkNotFinal(b, now); err != nil {
		return BindingView{}, err
	}
	digest := XpubDigest(pub, ch)
	c, err := r.agedCommit(CommitHash(in.Addr, rs, rk, salt, digest), now)
	if err != nil {
		return BindingView{}, err
	}
	if b != nil {
		if b.kind == KindAncestor {
			return BindingView{}, errors.New("an ancestor binding cannot be replaced by an xpub seal")
		}
		if b.rootSha == shaHex && b.rootKec == kecHex {
			return BindingView{}, errors.New("already sealed to these roots")
		}
		if c.height >= b.commitHeight {
			return BindingView{}, errors.New("the existing seal has an earlier or equal commit (height " + strconv.FormatInt(b.commitHeight, 10) +
				"); only Escalate can override it. " + EscalateWarning)
		}
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("xpub proof failed: " + err.Error())
	}
	return r.bind(in.Addr, &binding{
		rootSha: shaHex, rootKec: kecHex, kind: KindXpub, commitHex: c.hHex, commitHeight: c.height,
		bindHeight: now, claimer: in.Caller, digestHex: hex.EncodeToString(digest), index: in.Index,
	}, now), nil
}

// ---------------------------------------------------------------- escalate (ancestor)

// EscalateInput carries a coin-level (m/44'/118') extended private key reveal.
// WARNING: see EscalateWarning.
type EscalateInput struct {
	Caller     address
	Addr       address
	KHex       string // 32-byte coin-level private key
	CHex       string // 32-byte coin-level chain code
	Account    uint32 // BIP-32 account (hardened step)
	Index      uint32 // address index under /0
	RootShaHex string
	RootKecHex string
	SaltHex    string
}

// Escalate binds Addr with an ancestor proof. Allowed while the account is
// unsealed or its binding is provisional (inside D2). It beats any xpub
// binding regardless of commit order; against another ancestor binding the
// strictly earlier commit wins. No caller restriction: the proof is the deed.
// It reveals the coin-level hardened key (EscalateWarning).
func (r *Registry) Escalate(in EscalateInput, now int64) (BindingView, error) {
	if !in.Addr.IsValid() {
		return BindingView{}, errors.New("invalid address")
	}
	k, err := decodeHexN(in.KHex, 32, "k")
	if err != nil {
		return BindingView{}, err
	}
	cc, err := decodeHexN(in.CHex, 32, "c")
	if err != nil {
		return BindingView{}, err
	}
	rs, rk, salt, err := decodeRoots(in.RootShaHex, in.RootKecHex, in.SaltHex)
	if err != nil {
		return BindingView{}, err
	}
	if in.Account >= 0x80000000 || in.Index >= 0x80000000 {
		return BindingView{}, errors.New("account and index must be < 2^31")
	}
	b := r.get(in.Addr)
	shaHex, kecHex := hex.EncodeToString(rs), hex.EncodeToString(rk)
	if err := r.checkNotFinal(b, now); err != nil {
		return BindingView{}, err
	}
	if b != nil && b.kind == KindAncestor && b.rootSha == shaHex && b.rootKec == kecHex {
		return BindingView{}, errors.New("already sealed to these roots by an ancestor proof")
	}
	pub, ch, err := bip32proof.AccountXpubFromAncestor(k, cc, in.Account)
	if err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	digest := XpubDigest(pub, ch)
	c, err := r.agedCommit(CommitHash(in.Addr, rs, rk, salt, digest), now)
	if err != nil {
		return BindingView{}, err
	}
	if b != nil && b.kind == KindAncestor && c.height >= b.commitHeight {
		return BindingView{}, errors.New("the existing ancestor seal has an earlier or equal commit (height " + strconv.FormatInt(b.commitHeight, 10) + ")")
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	return r.bind(in.Addr, &binding{
		rootSha: shaHex, rootKec: kecHex, kind: KindAncestor, commitHex: c.hHex, commitHeight: c.height,
		bindHeight: now, claimer: in.Caller, digestHex: hex.EncodeToString(digest), acct: in.Account, index: in.Index,
	}, now), nil
}

func (r *Registry) checkNotFinal(b *binding, now int64) error {
	if b != nil && now >= b.bindHeight+r.cfg.D2 {
		return errors.New("seal is final since height " + strconv.FormatInt(b.bindHeight+r.cfg.D2, 10))
	}
	return nil
}

func (r *Registry) bind(addr address, nb *binding, now int64) BindingView {
	replacedRoot, replacedKind := "", ""
	if old := r.get(addr); old != nil {
		replacedRoot, replacedKind = old.rootSha, old.kind
		nb.overrides = old.overrides + 1
		if old.rootSha == nb.rootSha && old.rootKec == nb.rootKec {
			nb.leaves = old.leaves
		}
	}
	r.binds.Set(string(addr), nb)
	r.nextRescue++
	r.rescues.Set(idKey(r.nextRescue), &rescueRec{
		seq: r.nextRescue, height: now, addr: addr, kind: nb.kind, rootSha: nb.rootSha,
		commitHeight: nb.commitHeight, claimer: nb.claimer, replacedRoot: replacedRoot, replacedKind: replacedKind,
	})
	return r.view(nb, now)
}

// ---------------------------------------------------------------- authorize

// AuthMessage is the exact text whose Lamport digest a leaf signs:
// "coalqrc:authorize:v1:<chain_id>:<registry path>:<consumer realm path>:<addr>:<leaf>:<payload>".
// Binding the consumer realm and the registry makes a signature useless anywhere else.
func AuthMessage(chainID, registry, consumer string, addr address, leaf int, payload string) string {
	return "coalqrc:authorize:v1:" + chainID + ":" + registry + ":" + consumer + ":" + string(addr) + ":" +
		strconv.Itoa(leaf) + ":" + payload
}

// Authorize verifies the Lamport signature of msg at leaf under the FINAL
// roots of addr and burns the leaf. On any error nothing changes.
func (r *Registry) Authorize(addr address, leaf int, msg []byte, p Proof, now int64) error {
	if leaf < 0 || leaf >= Leaves {
		return errors.New("leaf must be in 0..63")
	}
	b := r.get(addr)
	if b == nil {
		return errors.New("account is not sealed")
	}
	if now < b.bindHeight+r.cfg.D2 {
		return errors.New("seal is provisional until height " + strconv.FormatInt(b.bindHeight+r.cfg.D2, 10))
	}
	if b.leaves&(uint64(1)<<uint(leaf)) != 0 {
		return errors.New("leaf " + strconv.Itoa(leaf) + " already used")
	}
	sig, err := decodeHexN(p.SigHex, lamport.SigLen, "sig")
	if err != nil {
		return err
	}
	other, err := decodeHexN(p.OtherHex, lamport.OtherLen, "other")
	if err != nil {
		return err
	}
	ps, err := decodeHexN(p.PathShaHex, lamport.PathLen, "pathSha")
	if err != nil {
		return err
	}
	pk, err := decodeHexN(p.PathKecHex, lamport.PathLen, "pathKec")
	if err != nil {
		return err
	}
	rs, _ := hex.DecodeString(b.rootSha)
	rk, _ := hex.DecodeString(b.rootKec)
	if err := lamport.Check(msg, uint8(leaf), sig, other, ps, pk, rs, rk); err != nil {
		return errors.New("lamport signature rejected: " + err.Error())
	}
	b.leaves |= uint64(1) << uint(leaf)
	r.nUsed++
	return nil
}

// ---------------------------------------------------------------- reads

// Binding returns the value view of addr's binding (Bound=false if none).
func (r *Registry) Binding(addr address, now int64) BindingView {
	b := r.get(addr)
	if b == nil {
		return BindingView{}
	}
	return r.view(b, now)
}

// IsBound reports any binding (provisional or final).
func (r *Registry) IsBound(addr address) bool { return r.get(addr) != nil }

// IsSealed reports a FINAL binding at height now.
func (r *Registry) IsSealed(addr address, now int64) bool {
	b := r.get(addr)
	return b != nil && now >= b.bindHeight+r.cfg.D2
}

// LeafUsed reports whether a leaf was burned.
func (r *Registry) LeafUsed(addr address, leaf int) bool {
	b := r.get(addr)
	return b != nil && leaf >= 0 && leaf < Leaves && b.leaves&(uint64(1)<<uint(leaf)) != 0
}

// Totals returns the aggregate counters (O(1)).
func (r *Registry) Totals() Totals {
	return Totals{Sealed: r.binds.Size(), Commits: r.commits.Size(), Rescues: r.rescues.Size(), LeavesUsed: r.nUsed}
}

// Sealed returns up to n bound addresses in address order from offset (paged).
func (r *Registry) Sealed(offset, n int) []address {
	var out []address
	r.binds.IterateByOffset(offset, n, func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// Rescues returns up to n binding events, newest first, skipping offset (paged).
func (r *Registry) Rescues(offset, n int) []RescueView {
	var out []RescueView
	r.rescues.ReverseIterateByOffset(offset, n, func(_ string, val any) bool {
		x := val.(*rescueRec)
		out = append(out, RescueView{
			Seq: x.seq, Height: x.height, Addr: x.addr, Kind: x.kind, RootShaHex: x.rootSha,
			CommitHeight: x.commitHeight, Claimer: x.claimer, ReplacedRoot: x.replacedRoot, ReplacedKind: x.replacedKind,
		})
		return false
	})
	return out
}

// ---------------------------------------------------------------- helpers

func (r *Registry) get(addr address) *binding {
	raw := r.binds.Get(string(addr))
	if raw == nil {
		return nil
	}
	return raw.(*binding)
}

func (r *Registry) view(b *binding, now int64) BindingView {
	used := 0
	for i := 0; i < Leaves; i++ {
		if b.leaves&(uint64(1)<<uint(i)) != 0 {
			used++
		}
	}
	return BindingView{
		Bound: true, Final: now >= b.bindHeight+r.cfg.D2, RootShaHex: b.rootSha, RootKecHex: b.rootKec, Kind: b.kind,
		CommitHex: b.commitHex, CommitHeight: b.commitHeight, BindHeight: b.bindHeight, FinalHeight: b.bindHeight + r.cfg.D2,
		Claimer: b.claimer, DigestHex: b.digestHex, Account: b.acct, Index: b.index, Overrides: b.overrides,
		LeafMask: b.leaves, LeavesUsed: used,
	}
}

func commitView(c *commitRec) CommitView {
	return CommitView{Found: true, HHex: c.hHex, Committer: c.committer, Height: c.height}
}

// idKey is a fixed-width decimal key so avl order equals numeric order.
func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) < 20 {
		s = strings.Repeat("0", 20-len(s)) + s
	}
	return s
}

func decodeHexN(s string, n int, what string) ([]byte, error) {
	s = strings.TrimPrefix(strings.TrimSpace(s), "0x")
	if len(s) != 2*n {
		return nil, errors.New(what + " must be " + strconv.Itoa(n) + " bytes (" + strconv.Itoa(2*n) + " hex chars)")
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, errors.New(what + ": invalid hex")
	}
	return b, nil
}

