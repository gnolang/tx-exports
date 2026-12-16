// Package sealcore is the registry logic of Coalmine v4: tiered, seed-anchored
// seals of an account to two Lamport Merkle roots (SHA-256 and Keccak-256),
// the replacement rules, rotation, and Authorize.
//
// One click seals; the seed is the court of appeal. A normal seal is one
// transaction from the wallet and reveals nothing about the seed. Only when a
// thief sealed first does the owner prove the seed, and that proof overturns
// the hostile seal.
//
// Tiers (evidence, who may send it, window until the seal is final):
//
//	0 key       the account itself, master key only        K blocks
//	1 xpub      the account itself, account xpub + commit  D2 blocks
//	2 ancestor  any caller, hardened m/44'/118' key+commit D2 blocks
//
// Rules, as tested:
//
//	R1 SealWithKey works only when the account has no binding.
//	R2 Only a strictly HIGHER tier replaces a binding that is not final, with
//	   one exception: within tier 2 (ancestor) a binding that is not final is
//	   replaced by an ancestor proof whose commit is STRICTLY EARLIER than the
//	   commit of the current binding. A tie keeps the existing binding.
//	R3 Within tier 0 and tier 1 the first binding stands. A seal is therefore
//	   replaced at most twice by tier, and every replacement restarts the window.
//	R4 Every replacement restarts the window of the new tier.
//	R5 After a binding is final nothing replaces it, the seed included.
//	R6 Rotate needs a one-time signature (leaf 63, reserved for it) under the
//	   current FINAL roots; the new roots are final at once and must never have
//	   been used by this account, the leaf map is cleared, tier and heights stay.
//	   Anyone may relay it: the signature is the authority.
//	R7 A provisional binding blocks curve-key withdrawals (the vault checks
//	   IsBound) but cannot be used to Authorize: Authorize needs a final one.
//	R8 Every signed message names the chain, the registry, the consumer realm,
//	   the address, the current rootSha and rootKec, the rotation epoch and the leaf.
//	R9 Commits are per tier. The xpub commit binds the xpub. The ancestor commit
//	   binds the ancestor secret (k, c) and the roots, the address and the salt; it
//	   does not bind the BIP-32 account or index, so a retry with a corrected
//	   account or index reuses the same commit.
//	R10 Calls that take no coins are refused by the realms when a DIRECT user
//	   call attaches coins. A realm that charges a fee and then calls in is not
//	   refused: no coins reach the registry from it.
//	R11 A root belongs to the address that holds it in a FINAL binding, and to
//	   no other address ever after. A seal or Rotate is refused when another
//	   address holds one of its roots in a final binding, or when a Rotate
//	   retired the root. A provisional binding of another address blocks
//	   nothing: roots are public in a pending transaction, so a copy by a
//	   stranger cannot burn them. An account never returns to a root it left
//	   (Rotate, R6).
//
// The registry holds no coins. Never hand the *Registry to another realm.
package sealcore

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/bip32proof"
	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/lamport2"
)

// Leaves is the number of one-time keys under one root pair.
const Leaves = lamport2.Leaves

// Seal tiers.
const (
	TierKey      = 0
	TierXpub     = 1
	TierAncestor = 2
)

// Kind names of the tiers.
const (
	KindKey      = "key"
	KindXpub     = "xpub"
	KindAncestor = "ancestor"
)

// MaxPayload is the longest payload Authorize accepts, in bytes.
const MaxPayload = 1024

// RotateLeaf is the one-time leaf reserved for Rotate. Authorize refuses it and
// NextLeaf never offers it, so a rotation is always possible.
const RotateLeaf = Leaves - 1

// EscalateWarning must be shown wherever Escalate is offered.
const EscalateWarning = "Escalate publishes the hardened coin-type-118 key m/44'/118' of this seed. Afterwards every other account of the " +
	"same seed, gno.land addresses included and Cosmos Hub, Osmosis and the rest too, can be sealed by strangers and drained, so move the coins " +
	"out of all of them FIRST. Use it only to beat a hostile seal."

// KindName returns the kind of a tier ("" for an unknown tier).
func KindName(tier int) string {
	switch tier {
	case TierKey:
		return KindKey
	case TierXpub:
		return KindXpub
	case TierAncestor:
		return KindAncestor
	}
	return ""
}

// Params are the per-chain timing parameters, in blocks.
type Params struct {
	K  int64 // window of a tier 0 (key) seal
	D2 int64 // window of a tier 1 or 2 seal
	W  int64 // vault settle delay
}

// testnetIDs are the only chain ids that get the short windows. EVERY other
// id (gnoland-1, anything new) gets the long mainnet windows: the safe failure.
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

// ChainParams: test and local chains K=40, D2=20, W=30; every other chain id,
// mainnet included, K=21600 (about 24 h), D2=1200 (about 80 min), W=1200.
func ChainParams(chainID string) Params {
	if IsTestnet(chainID) {
		return Params{K: 40, D2: 20, W: 30}
	}
	return Params{K: 21600, D2: 1200, W: 1200}
}

// Config is the registry configuration.
type Config struct {
	Instance string // realm path of the registry, bound into every message
	ChainID  string // bound into every message
	N        int64  // minimum commit age before a reveal (blocks)
	K        int64  // tier 0 window
	D2       int64  // tier 1 and 2 window
}

type binding struct {
	rootSha      string // hex of the SHA-256 Merkle root
	rootKec      string // hex of the Keccak-256 Merkle root
	tier         int
	commitHex    string // "" for tier 0
	commitHeight int64  // 0 for tier 0
	bindHeight   int64  // start of the current window
	claimer      address
	overrides    int    // replacements of this binding
	epoch        int    // rotations done; part of every signed message
	leaves       uint64 // used one-time leaves under the current roots
}

type commitRec struct {
	hHex      string
	committer address
	height    int64
}

type eventRec struct {
	seq          uint64
	height       int64
	addr         address
	kind         string // "key" | "xpub" | "ancestor" | "rotate"
	rootSha      string
	commitHeight int64
	claimer      address
	replacedKind string
	replacedRoot string
}

// Registry is the state. Create with New; keep unexported in the realm.
type Registry struct {
	cfg       Config
	commits   *avl.Tree // hex(h) -> *commitRec
	binds     *avl.Tree // addr -> *binding
	events    *avl.Tree // idKey(seq) -> *eventRec
	hist      *avl.Tree // addr+"/sha/"+root, addr+"/kec/"+root: roots this account was ever bound to
	rootOwners *avl.Tree // "sha/"+root+"/"+addr, "kec/"+root+"/"+addr: every address that ever bound the root; "retired/sha/"+root, "retired/kec/"+root: roots a Rotate gave up
	nextEvent uint64
	nUsed     int // leaves burned by Authorize
	nRotate   int
}

// New validates cfg and returns an empty registry.
func New(cfg Config) (*Registry, error) {
	if cfg.N < 1 || cfg.K < 1 || cfg.D2 < 1 {
		return nil, errors.New("N, K and D2 must be >= 1")
	}
	if cfg.Instance == "" || cfg.ChainID == "" {
		return nil, errors.New("instance and chain id required")
	}
	return &Registry{cfg: cfg, commits: avl.NewTree(), binds: avl.NewTree(), events: avl.NewTree(), hist: avl.NewTree(), rootOwners: avl.NewTree()}, nil
}

// Config returns a copy of the configuration.
func (r *Registry) Config() Config { return r.cfg }

// ---------------------------------------------------------------- views

// BindingView is a value copy of a binding.
type BindingView struct {
	Bound        bool
	Final        bool
	Tier         int
	Kind         string
	RootShaHex   string
	RootKecHex   string
	CommitHex    string
	CommitHeight int64
	BindHeight   int64
	FinalHeight  int64
	Claimer      address
	Overrides    int
	Epoch        int
	LeafMask     uint64
	LeavesUsed   int
}

// CommitView is a value copy of a commit.
type CommitView struct {
	Found     bool
	HHex      string
	Committer address
	Height    int64
}

// EventView is a value copy of a seal event.
type EventView struct {
	Seq          uint64
	Height       int64
	Addr         address
	Kind         string
	RootShaHex   string
	CommitHeight int64
	Claimer      address
	ReplacedKind string
	ReplacedRoot string
}

// Totals are the aggregate counters.
type Totals struct {
	Sealed     int // addresses with a binding (provisional or final)
	Commits    int
	Events     int
	LeavesUsed int
	Rotations  int
}

// ---------------------------------------------------------------- commit

// CommitHashXpub h = sha256("coalseal:commit:v4:xpub:" || addr_ascii ||
// rootSha32 || rootKec32 || salt32 || digest32), digest32 = XpubDigest.
func CommitHashXpub(addr address, rootSha, rootKec, salt32, digest32 []byte) []byte {
	buf := make([]byte, 0, len(addr)+190)
	buf = append(buf, []byte("coalseal:commit:v4:xpub:")...)
	buf = append(buf, []byte(string(addr))...)
	buf = append(buf, rootSha...)
	buf = append(buf, rootKec...)
	buf = append(buf, salt32...)
	buf = append(buf, digest32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// CommitHashAncestor h = sha256("coalseal:commit:v4:ancestor:" || addr_ascii ||
// rootSha32 || rootKec32 || salt32 || k32 || c32). It binds the ancestor secret
// (k, c), so only someone who already holds k and c can make a commit that an
// Escalate will accept. The BIP-32 account and index are not bound (R9).
func CommitHashAncestor(addr address, rootSha, rootKec, salt32, k32, c32 []byte) []byte {
	buf := make([]byte, 0, len(addr)+228)
	buf = append(buf, []byte("coalseal:commit:v4:ancestor:")...)
	buf = append(buf, []byte(string(addr))...)
	buf = append(buf, rootSha...)
	buf = append(buf, rootKec...)
	buf = append(buf, salt32...)
	buf = append(buf, k32...)
	buf = append(buf, c32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// XpubDigest = sha256(pub33 || chain32) of the ACCOUNT-level xpub m/44'/118'/a'.
func XpubDigest(pub33, chain32 []byte) []byte {
	buf := make([]byte, 0, 65)
	buf = append(buf, pub33...)
	buf = append(buf, chain32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// Commit records hHex (64 hex chars) at height now if unseen; a repeat keeps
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
		return nil, errors.New("no commit matches this reveal (call Commit with the hash first)")
	}
	c := raw.(*commitRec)
	if c.height >= now || now-c.height < r.cfg.N {
		return nil, errors.New("commit too recent: reveal allowed from height " + strconv.FormatInt(c.height+r.cfg.N, 10))
	}
	return c, nil
}

// ---------------------------------------------------------------- tier 0: key

// KeyInput is a SealWithKey request. The account is the caller.
type KeyInput struct {
	Caller     address
	IsSession  bool
	RootShaHex string
	RootKecHex string
}

// SealWithKey (R1) binds the caller's account to the roots, with no seed
// evidence, only when the account has no binding at all. It never replaces
// anything. The seal is final after K blocks; until then an xpub or ancestor
// proof overturns it.
func (r *Registry) SealWithKey(in KeyInput, now int64) (BindingView, error) {
	if in.IsSession {
		return BindingView{}, errors.New("sealing needs the master key (session keys refused)")
	}
	if !in.Caller.IsValid() {
		return BindingView{}, errors.New("invalid caller address")
	}
	rs, rk, err := decodeRoots(in.RootShaHex, in.RootKecHex)
	if err != nil {
		return BindingView{}, err
	}
	if b := r.get(in.Caller); b != nil {
		return BindingView{}, errors.New("this account already has a seal (" + KindName(b.tier) +
			"); a key seal never replaces anything. Only an xpub or ancestor proof can replace a seal that is not final yet")
	}
	if err := r.checkRoots(in.Caller, hex.EncodeToString(rs), hex.EncodeToString(rk), now); err != nil {
		return BindingView{}, err
	}
	return r.bind(in.Caller, &binding{
		rootSha: hex.EncodeToString(rs), rootKec: hex.EncodeToString(rk), tier: TierKey, bindHeight: now, claimer: in.Caller,
	}, now), nil
}

// ---------------------------------------------------------------- tier 1: xpub

// XpubInput carries an account-level xpub reveal. Hex without 0x.
type XpubInput struct {
	Caller     address
	IsSession  bool
	Addr       address
	PubHex     string // 33-byte compressed account-level public key
	ChainHex   string // 32-byte account-level chain code
	Index      uint32 // address index under /0
	RootShaHex string
	RootKecHex string
	SaltHex    string // 32-byte salt used in the commit
}

func decodeRoots(shaHex, kecHex string) (rs, rk []byte, err error) {
	if rs, err = decodeHexN(shaHex, 32, "rootSha"); err != nil {
		return
	}
	rk, err = decodeHexN(kecHex, 32, "rootKec")
	return
}

func decodeRootsSalt(shaHex, kecHex, saltHex string) (rs, rk, salt []byte, err error) {
	if rs, rk, err = decodeRoots(shaHex, kecHex); err != nil {
		return
	}
	salt, err = decodeHexN(saltHex, 32, "salt")
	return
}

// SealWithXpub binds Addr to the roots with an xpub proof (tier 1). The caller
// must be the account itself and not a session key (key AND seed). Needs a
// commit at least N blocks old. Cheap checks run before the expensive derivation.
func (r *Registry) SealWithXpub(in XpubInput, now int64) (BindingView, error) {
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
	rs, rk, salt, err := decodeRootsSalt(in.RootShaHex, in.RootKecHex, in.SaltHex)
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
	if b := r.get(in.Addr); b != nil && r.isFinal(b, now) { // R5: a final seal refuses everything, before any lookup
		return BindingView{}, errors.New("seal is final since height " + strconv.FormatInt(r.finalHeight(b), 10))
	}
	digest := XpubDigest(pub, ch)
	c, err := r.agedCommit(CommitHashXpub(in.Addr, rs, rk, salt, digest), now)
	if err != nil {
		return BindingView{}, err
	}
	shaHex, kecHex := hex.EncodeToString(rs), hex.EncodeToString(rk)
	if err := r.checkReplace(in.Addr, TierXpub, c.height, now); err != nil {
		return BindingView{}, err
	}
	if err := r.checkRoots(in.Addr, shaHex, kecHex, now); err != nil {
		return BindingView{}, err
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("xpub proof failed: " + err.Error())
	}
	return r.bind(in.Addr, &binding{
		rootSha: shaHex, rootKec: kecHex, tier: TierXpub, commitHex: c.hHex, commitHeight: c.height,
		bindHeight: now, claimer: in.Caller,
	}, now), nil
}

// ---------------------------------------------------------------- tier 2: ancestor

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

// Escalate binds Addr with an ancestor proof (tier 2). No caller restriction:
// the proof is the deed. It reveals the coin-level hardened key.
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
	rs, rk, salt, err := decodeRootsSalt(in.RootShaHex, in.RootKecHex, in.SaltHex)
	if err != nil {
		return BindingView{}, err
	}
	if in.Account >= 0x80000000 || in.Index >= 0x80000000 {
		return BindingView{}, errors.New("account and index must be < 2^31")
	}
	shaHex, kecHex := hex.EncodeToString(rs), hex.EncodeToString(rk)
	if b := r.get(in.Addr); b != nil && r.isFinal(b, now) { // R5: a final seal refuses everything, before any lookup
		return BindingView{}, errors.New("seal is final since height " + strconv.FormatInt(r.finalHeight(b), 10))
	}
	// the commit binds the ancestor secret itself, so it is looked up BEFORE the expensive derivation
	c, err := r.agedCommit(CommitHashAncestor(in.Addr, rs, rk, salt, k, cc), now)
	if err != nil {
		return BindingView{}, err
	}
	if err := r.checkReplace(in.Addr, TierAncestor, c.height, now); err != nil {
		return BindingView{}, err
	}
	if err := r.checkRoots(in.Addr, shaHex, kecHex, now); err != nil {
		return BindingView{}, err
	}
	pub, ch, err := bip32proof.AccountXpubFromAncestor(k, cc, in.Account)
	if err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	return r.bind(in.Addr, &binding{
		rootSha: shaHex, rootKec: kecHex, tier: TierAncestor, commitHex: c.hHex, commitHeight: c.height,
		bindHeight: now, claimer: in.Caller,
	}, now), nil
}

// checkReplace applies R2, R3 and R5 to a new binding of tier whose commit was
// first seen at commitHeight. Nothing replaces a final binding. Only a strictly
// higher tier replaces one that is not final, and the one exception is a tier 2
// binding replaced by a tier 2 proof with a STRICTLY EARLIER ancestor commit
// (ties keep the existing one). Tier 0 and tier 1 never replace their own tier.
// It changes nothing.
func (r *Registry) checkReplace(addr address, tier int, commitHeight, now int64) error {
	b := r.get(addr)
	if b == nil {
		return nil
	}
	if r.isFinal(b, now) { // R5
		return errors.New("seal is final since height " + strconv.FormatInt(r.finalHeight(b), 10))
	}
	if tier > b.tier { // R2
		return nil
	}
	if tier == TierAncestor && b.tier == TierAncestor && commitHeight < b.commitHeight { // R2: earlier ancestor commit
		return nil
	}
	if tier == TierAncestor && b.tier == TierAncestor {
		return errors.New("the existing ancestor seal can only be replaced by a higher tier, or by an ancestor commit made earlier than its own (this commit is not earlier)")
	}
	return errors.New("the existing " + KindName(b.tier) + " seal can only be replaced by a higher tier than " + KindName(b.tier))
}

// checkRoots applies R11: a root is refused only when another address holds it in a FINAL binding
// (or held it in a final binding that a Rotate has since retired). A provisional binding of another
// address never blocks: a stranger who copies roots out of a pending transaction cannot burn them.
// It changes nothing.
func (r *Registry) checkRoots(addr address, rootSha, rootKec string, now int64) error {
	if r.heldByOther(addr, "sha/"+rootSha, now) {
		return errors.New("this SHA-256 root was already used by another account: one root set belongs to one address, ever")
	}
	if r.heldByOther(addr, "kec/"+rootKec, now) {
		return errors.New("this Keccak-256 root was already used by another account: one root set belongs to one address, ever")
	}
	return nil
}

// heldByOther reports whether key ("sha/<root>" or "kec/<root>") is taken against addr: retired by a
// Rotate (of any account, addr's own retired roots included: an account never goes back to a root it
// left), or held by another address in a binding that is FINAL at height now.
func (r *Registry) heldByOther(addr address, key string, now int64) bool {
	if r.rootOwners.Has("retired/" + key) {
		return true
	}
	tree, root := key[:3], key[4:]
	held := false
	r.rootOwners.Iterate(key+"/", key+"/~", func(k string, _ any) bool {
		o := address(k[len(key)+1:])
		if o == addr {
			return false
		}
		b := r.get(o)
		if b == nil || !r.isFinal(b, now) {
			return false
		}
		if (tree == "sha" && b.rootSha == root) || (tree == "kec" && b.rootKec == root) {
			held = true
			return true
		}
		return false
	})
	return held
}

// RootUsed reports whether root (64 hex characters, either tree) was ever bound by a seal or a
// Rotate, by any address (provisional holders included; this is a statistic, not the R11 test).
func (r *Registry) RootUsed(root string) bool {
	return r.rootOwners.Has("retired/sha/"+root) || r.rootOwners.Has("retired/kec/"+root) || r.anyHolder("sha/"+root) || r.anyHolder("kec/"+root)
}

func (r *Registry) anyHolder(key string) bool {
	found := false
	r.rootOwners.Iterate(key+"/", key+"/~", func(string, any) bool { found = true; return true })
	return found
}

// bind stores nb for addr (R4: its window starts now) and logs the event.
func (r *Registry) bind(addr address, nb *binding, now int64) BindingView {
	replacedKind, replacedRoot := "", ""
	if old := r.get(addr); old != nil {
		replacedKind, replacedRoot = KindName(old.tier), old.rootSha
		nb.overrides = old.overrides + 1
	}
	r.binds.Set(string(addr), nb)
	r.remember(addr, nb.rootSha, nb.rootKec)
	r.logEvent(&eventRec{
		height: now, addr: addr, kind: KindName(nb.tier), rootSha: nb.rootSha, commitHeight: nb.commitHeight,
		claimer: nb.claimer, replacedKind: replacedKind, replacedRoot: replacedRoot,
	})
	return r.view(nb, now)
}

// remember records roots this account was bound to (Rotate refuses them forever,
// R6) and the owner of each root, globally (R11).
func (r *Registry) remember(addr address, rootSha, rootKec string) {
	r.hist.Set(string(addr)+"/sha/"+rootSha, "")
	r.hist.Set(string(addr)+"/kec/"+rootKec, "")
	r.rootOwners.Set("sha/"+rootSha+"/"+string(addr), "")
	r.rootOwners.Set("kec/"+rootKec+"/"+string(addr), "")
}

func (r *Registry) logEvent(e *eventRec) {
	r.nextEvent++
	e.seq = r.nextEvent
	r.events.Set(idKey(e.seq), e)
}

// ---------------------------------------------------------------- authorize and rotate

// AuthMessage is the exact text whose digest a leaf signs (R8):
//
//	coalseal:authorize:v4:<chain_id>:<registry path>:<consumer realm path>:<addr>:<rootSha hex>:<rootKec hex>:<epoch>:<leaf>:<payload>
//
// The payload is last; every earlier field has a fixed alphabet without ':'
// ambiguity, so one message has one reading.
func AuthMessage(chainID, registry, consumer string, addr address, rootShaHex, rootKecHex string, epoch, leaf int, payload string) string {
	return "coalseal:authorize:v4:" + chainID + ":" + registry + ":" + consumer + ":" + string(addr) + ":" +
		rootShaHex + ":" + rootKecHex + ":" + strconv.Itoa(epoch) + ":" + strconv.Itoa(leaf) + ":" + payload
}

// RotatePayload is the payload a rotation signs (the consumer is the registry itself).
func RotatePayload(newShaHex, newKecHex string) string {
	return "rotate:" + newShaHex + ":" + newKecHex
}

// Authorize verifies one dual-tree Lamport signature of addr's FINAL binding
// over AuthMessage(consumer, payload) and burns the leaf. Leaf 63 is reserved
// for Rotate and refused here. On any error nothing changes. Cheap checks run
// before the signature check.
func (r *Registry) Authorize(addr address, leaf int, consumer, payload string, proof []byte, now int64) error {
	if leaf == RotateLeaf {
		return errors.New("leaf 63 is reserved for Rotate")
	}
	return r.authorize(addr, leaf, consumer, payload, proof, now)
}

func (r *Registry) authorize(addr address, leaf int, consumer, payload string, proof []byte, now int64) error {
	if leaf < 0 || leaf >= Leaves {
		return errors.New("leaf must be in 0..63")
	}
	if len(payload) > MaxPayload {
		return errors.New("payload too long (max " + strconv.Itoa(MaxPayload) + " bytes)")
	}
	b := r.get(addr)
	if b == nil {
		return errors.New("account is not sealed")
	}
	if !r.isFinal(b, now) {
		return errors.New("seal is provisional until height " + strconv.FormatInt(r.finalHeight(b), 10))
	}
	if b.leaves&(uint64(1)<<uint(leaf)) != 0 {
		return errors.New("leaf " + strconv.Itoa(leaf) + " already used")
	}
	rs, err := hex.DecodeString(b.rootSha)
	if err != nil {
		return errors.New("internal: bad stored root")
	}
	rk, err := hex.DecodeString(b.rootKec)
	if err != nil {
		return errors.New("internal: bad stored root")
	}
	msg := AuthMessage(r.cfg.ChainID, r.cfg.Instance, consumer, addr, b.rootSha, b.rootKec, b.epoch, leaf, payload)
	if err := lamport2.Check([]byte(msg), leaf, proof, rs, rk); err != nil {
		return errors.New("lamport signature rejected: " + err.Error())
	}
	b.leaves |= uint64(1) << uint(leaf)
	r.nUsed++
	return nil
}

// RotateInput is a Rotate request. Anyone may relay it, session keys included:
// the signature is the authority.
type RotateInput struct {
	Caller    address
	Addr      address
	NewShaHex string
	NewKecHex string
	Leaf      int // must be RotateLeaf (63)
	Proof     []byte
}

// Rotate (R6) replaces the roots of a FINAL binding by new ones, authorised by
// a one-time signature of leaf 63 of the current roots over RotatePayload. The
// new roots are final at once, must never have been used by this account (either
// tree, R6) and must never have been bound to any other account (R11). The leaf
// map is cleared and the epoch advances, so no older signature can be replayed
// (R8). Tier, bindHeight and commit stay.
func (r *Registry) Rotate(in RotateInput, now int64) (BindingView, error) {
	if !in.Addr.IsValid() {
		return BindingView{}, errors.New("invalid address")
	}
	if in.Leaf != RotateLeaf {
		return BindingView{}, errors.New("Rotate must be signed with leaf 63, the leaf reserved for it")
	}
	ns, nk, err := decodeRoots(in.NewShaHex, in.NewKecHex)
	if err != nil {
		return BindingView{}, err
	}
	newSha, newKec := hex.EncodeToString(ns), hex.EncodeToString(nk)
	b := r.get(in.Addr)
	if b == nil {
		return BindingView{}, errors.New("account is not sealed")
	}
	if r.hist.Has(string(in.Addr)+"/sha/"+newSha) || r.hist.Has(string(in.Addr)+"/kec/"+newKec) {
		return BindingView{}, errors.New("this account has already used one of these roots: a rotation needs two brand-new roots (new recovery words)")
	}
	if err := r.checkRoots(in.Addr, newSha, newKec, now); err != nil {
		return BindingView{}, err
	}
	if err := r.authorize(in.Addr, in.Leaf, r.cfg.Instance, RotatePayload(newSha, newKec), in.Proof, now); err != nil {
		return BindingView{}, err
	}
	oldSha, oldKec := b.rootSha, b.rootKec
	r.rootOwners.Set("retired/sha/"+oldSha, string(in.Addr))
	r.rootOwners.Set("retired/kec/"+oldKec, string(in.Addr))
	b.rootSha, b.rootKec = newSha, newKec
	b.leaves = 0
	b.epoch++
	b.overrides++
	r.nRotate++
	r.remember(in.Addr, newSha, newKec)
	r.logEvent(&eventRec{
		height: now, addr: in.Addr, kind: "rotate", rootSha: newSha, commitHeight: b.commitHeight,
		claimer: in.Caller, replacedKind: KindName(b.tier), replacedRoot: oldSha,
	})
	return r.view(b, now), nil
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
	return b != nil && r.isFinal(b, now)
}

// LeafUsed reports whether a leaf was burned.
func (r *Registry) LeafUsed(addr address, leaf int) bool {
	b := r.get(addr)
	return b != nil && leaf >= 0 && leaf < Leaves && b.leaves&(uint64(1)<<uint(leaf)) != 0
}

// NextLeaf is the lowest unused leaf 0..62 of addr's binding (63 is reserved for Rotate), or -1 if none is bound
// or all 63 usable ones are used.
func (r *Registry) NextLeaf(addr address) int {
	b := r.get(addr)
	if b == nil {
		return -1
	}
	for i := 0; i < RotateLeaf; i++ {
		if b.leaves&(uint64(1)<<uint(i)) == 0 {
			return i
		}
	}
	return -1
}

// Totals returns the aggregate counters (O(1)).
func (r *Registry) Totals() Totals {
	return Totals{Sealed: r.binds.Size(), Commits: r.commits.Size(), Events: r.events.Size(), LeavesUsed: r.nUsed, Rotations: r.nRotate}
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

// Events returns up to n seal events, newest first, skipping offset (paged).
func (r *Registry) Events(offset, n int) []EventView {
	var out []EventView
	r.events.ReverseIterateByOffset(offset, n, func(_ string, val any) bool {
		x := val.(*eventRec)
		out = append(out, EventView{
			Seq: x.seq, Height: x.height, Addr: x.addr, Kind: x.kind, RootShaHex: x.rootSha, CommitHeight: x.commitHeight,
			Claimer: x.claimer, ReplacedKind: x.replacedKind, ReplacedRoot: x.replacedRoot,
		})
		return false
	})
	return out
}

// CheckInvariants walks every binding (O(n); tests only) and returns the first violation.
func (r *Registry) CheckInvariants(now int64) error {
	var err error
	used := 0
	r.binds.Iterate("", "", func(k string, val any) bool {
		b := val.(*binding)
		if b.tier < TierKey || b.tier > TierAncestor {
			err = errors.New("bad tier for " + k)
			return true
		}
		if len(b.rootSha) != 64 || len(b.rootKec) != 64 {
			err = errors.New("bad roots for " + k)
			return true
		}
		if b.tier == TierKey && (b.commitHeight != 0 || b.commitHex != "") {
			err = errors.New("key tier with a commit: " + k)
			return true
		}
		if b.tier != TierKey && b.commitHex == "" {
			err = errors.New("seed tier without a commit: " + k)
			return true
		}
		if b.leaves != 0 && !r.isFinal(b, now) {
			err = errors.New("leaves used on a provisional binding: " + k)
			return true
		}
		if b.bindHeight <= 0 || b.bindHeight > now {
			err = errors.New("bind height out of range: " + k)
			return true
		}
		for i := 0; i < Leaves; i++ {
			if b.leaves&(uint64(1)<<uint(i)) != 0 {
				used++
			}
		}
		return false
	})
	_ = used
	return err
}

// ---------------------------------------------------------------- helpers

func (r *Registry) get(addr address) *binding {
	raw := r.binds.Get(string(addr))
	if raw == nil {
		return nil
	}
	return raw.(*binding)
}

func (r *Registry) window(tier int) int64 {
	if tier == TierKey {
		return r.cfg.K
	}
	return r.cfg.D2
}

func (r *Registry) finalHeight(b *binding) int64 { return b.bindHeight + r.window(b.tier) }

func (r *Registry) isFinal(b *binding, now int64) bool { return now >= r.finalHeight(b) }

func (r *Registry) view(b *binding, now int64) BindingView {
	used := 0
	for i := 0; i < Leaves; i++ {
		if b.leaves&(uint64(1)<<uint(i)) != 0 {
			used++
		}
	}
	return BindingView{
		Bound: true, Final: r.isFinal(b, now), Tier: b.tier, Kind: KindName(b.tier), RootShaHex: b.rootSha, RootKecHex: b.rootKec,
		CommitHex: b.commitHex, CommitHeight: b.commitHeight, BindHeight: b.bindHeight, FinalHeight: r.finalHeight(b),
		Claimer: b.claimer, Overrides: b.overrides, Epoch: b.epoch, LeafMask: b.leaves, LeavesUsed: used,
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

// decodeHexN decodes exactly 2n hex characters (either case, no prefix, no spaces).
func decodeHexN(s string, n int, what string) ([]byte, error) {
	if len(s) != 2*n {
		return nil, errors.New(what + " must be " + strconv.Itoa(n) + " bytes (" + strconv.Itoa(2*n) + " hex chars)")
	}
	b, err := hex.DecodeString(s)
	if err != nil {
		return nil, errors.New(what + ": invalid hex")
	}
	return b, nil
}
