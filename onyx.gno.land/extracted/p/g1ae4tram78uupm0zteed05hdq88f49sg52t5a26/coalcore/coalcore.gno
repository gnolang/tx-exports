// Package coalcore is the pure state machine behind the Coalmine vaults:
// "My key is public. My coins are not."
//
// It holds no coins. The realm that owns a *Vault moves ugnot only when a
// method returns a Payout with Pay == true, and checks that its bank balance
// covers Totals().Liabilities after every call.
//
// Rules (see SPEC.md):
//   - Deposit credits an account. Request reserves funds for an outflow that
//     can settle W blocks later. Settle pays it unless the account is bound or
//     the vault is tripped, in which case the outflow is voided (funds return).
//   - Commit(h) records the earliest height at which h was seen. h binds the
//     address, the new Lamport root, a salt and the digest of the secret.
//   - Claim (xpub) and Escalate (coin-level ancestor) bind an account to a
//     Lamport root. Both need a commit at least N blocks old (and strictly
//     older than the reveal). Pre-trip, Claim needs the account's own address
//     as caller and no session key (two-factor). Post-trip anyone may Claim.
//   - A binding is provisional for D2 blocks. Within D2 a competing reveal
//     whose commit is strictly earlier replaces it (ties keep the existing).
//     An ancestor reveal beats any xpub binding regardless of commit order;
//     an xpub reveal never replaces an ancestor binding. After D2 it is final.
//   - Binding voids every pending Request outflow of the account. A bound
//     account can never use Request; it spends only with SpendLamport, which
//     needs the binding to be FINAL, one unused leaf per spend.
//   - Attempt never moves coins and never panics: it records a published-key
//     withdrawal attempt in the Hall of Thieves.
//
// Never hand the *Vault pointer to another realm: /p/ methods called on a
// foreign receiver borrow the receiver's storage realm. Views are values.
package coalcore

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/bip32proof"
)

const maxInt64 = int64(9223372036854775807)

// LamportLeaves is the number of one-time leaves under one root.
const LamportLeaves = 64

// Vault is the state machine. Create with New; keep unexported in the realm.
type Vault struct {
	cfg        Config
	tripHeight int64

	accounts *avl.Tree // addr -> *account
	outflows *avl.Tree // key(id) -> *outflow
	commits  *avl.Tree // hex(h) -> *commitRec
	thieves  *avl.Tree // key(seq) -> *thiefRec
	rescues  *avl.Tree // key(seq) -> *rescueRec

	nextOut    uint64
	nextThief  uint64
	nextRescue uint64

	totBalance int64
	totPending int64
	totDeposit int64
	totPaid    int64
	nBound     int
	nPublished int
}

// New validates cfg and returns an empty vault.
func New(cfg Config) (*Vault, error) {
	if cfg.W < 1 || cfg.N < 1 || cfg.D2 < 1 {
		return nil, errors.New("W, N and D2 must be >= 1")
	}
	if cfg.MaxPending < 1 || cfg.MaxPending > 64 {
		return nil, errors.New("MaxPending must be in 1..64")
	}
	if cfg.Label == "" {
		return nil, errors.New("label required")
	}
	return &Vault{
		cfg:      cfg,
		accounts: avl.NewTree(),
		outflows: avl.NewTree(),
		commits:  avl.NewTree(),
		thieves:  avl.NewTree(),
		rescues:  avl.NewTree(),
	}, nil
}

// Config returns a copy of the configuration.
func (v *Vault) Config() Config { return v.cfg }

// ---------------------------------------------------------------- trip

// Trip records the trip height. One-way: the first non-zero height sticks.
// Returns true if this call set it.
func (v *Vault) Trip(height int64) bool {
	if height <= 0 || v.tripHeight != 0 {
		return false
	}
	v.tripHeight = height
	return true
}

// TripHeight returns the recorded trip height (0 = not tripped).
func (v *Vault) TripHeight() int64 { return v.tripHeight }

// Tripped reports whether the vault is tripped at height now.
func (v *Vault) Tripped(now int64) bool {
	return v.tripHeight > 0 && now >= v.tripHeight
}

// ---------------------------------------------------------------- deposit / request / settle

// Deposit credits amount to who. The realm must have received the coins.
func (v *Vault) Deposit(who address, amount int64, now int64) error {
	if !who.IsValid() {
		return errors.New("invalid address")
	}
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	if v.totBalance > maxInt64-amount-v.totPending || v.totDeposit > maxInt64-amount {
		return errors.New("amount overflow")
	}
	a := v.getOrCreate(who)
	a.balance += amount
	a.deposited += amount
	v.totBalance += amount
	v.totDeposit += amount
	return nil
}

// Request reserves amount from caller's free balance for an outflow to `to`
// that can settle at height now+W. Refused for session keys, bound accounts,
// tripped vaults, and when MaxPending outflows are already pending.
func (v *Vault) Request(caller address, isSession bool, to address, amount int64, now int64) (uint64, error) {
	if isSession {
		return 0, errors.New("session keys may not request withdrawals")
	}
	if !to.IsValid() {
		return 0, errors.New("invalid destination address")
	}
	if amount <= 0 {
		return 0, errors.New("amount must be positive")
	}
	if v.Tripped(now) {
		return 0, errors.New("vault is tripped: curve-key withdrawals are closed; claim and use SpendLamport")
	}
	a := v.get(caller)
	if a == nil {
		return 0, errors.New("no account")
	}
	if a.binding != nil {
		return 0, errors.New("account is bound to a hash key: use SpendLamport")
	}
	if len(a.pending) >= v.cfg.MaxPending {
		return 0, errors.New("too many pending outflows (max " + strconv.Itoa(v.cfg.MaxPending) + ")")
	}
	if amount > a.balance {
		return 0, errors.New("insufficient balance")
	}
	v.nextOut++
	o := &outflow{
		id:        v.nextOut,
		kind:      OutRequest,
		from:      caller,
		to:        to,
		amount:    amount,
		reqHeight: now,
		status:    StatusPending,
		leaf:      -1,
	}
	v.outflows.Set(idKey(o.id), o)
	a.balance -= amount
	a.pending = append(a.pending, o.id)
	v.totBalance -= amount
	v.totPending += amount
	return o.id, nil
}

// Settle closes a pending Request outflow. Anyone may call it.
//   - account bound, or vault tripped: the outflow is voided (funds return),
//     Payout{Voided: true}, nil error.
//   - not yet mature (now < req+W): error, nothing changes.
//   - otherwise: Payout{Pay: true}; the realm must send the coins.
func (v *Vault) Settle(id uint64, now int64) (Payout, error) {
	raw := v.outflows.Get(idKey(id))
	if raw == nil {
		return Payout{}, errors.New("unknown outflow")
	}
	o := raw.(*outflow)
	if o.status != StatusPending {
		return Payout{}, errors.New("outflow is already " + o.status)
	}
	a := v.get(o.from)
	if a == nil {
		return Payout{}, errors.New("internal: outflow without account")
	}
	if a.binding != nil {
		v.voidOne(a, o, "account bound", now)
		return Payout{ID: id, Voided: true, To: o.to, Amount: o.amount, Reason: "account bound"}, nil
	}
	if v.Tripped(now) {
		v.voidOne(a, o, "vault tripped at "+strconv.FormatInt(v.tripHeight, 10), now)
		return Payout{ID: id, Voided: true, To: o.to, Amount: o.amount, Reason: o.reason}, nil
	}
	if now < o.reqHeight+v.cfg.W {
		return Payout{}, errors.New("not settleable before height " + strconv.FormatInt(o.reqHeight+v.cfg.W, 10))
	}
	o.status = StatusSettled
	o.closedHeight = now
	a.pending = removeID(a.pending, id)
	a.settled += o.amount
	v.totPending -= o.amount
	v.totPaid += o.amount
	return Payout{ID: id, Pay: true, To: o.to, Amount: o.amount}, nil
}

func (v *Vault) voidOne(a *account, o *outflow, reason string, now int64) {
	o.status = StatusVoid
	o.reason = reason
	o.closedHeight = now
	a.pending = removeID(a.pending, o.id)
	a.balance += o.amount
	a.voided++
	v.totPending -= o.amount
	v.totBalance += o.amount
}

func (v *Vault) voidAll(a *account, reason string, now int64) int {
	ids := append([]uint64{}, a.pending...)
	for _, id := range ids {
		raw := v.outflows.Get(idKey(id))
		if raw == nil {
			continue
		}
		o := raw.(*outflow)
		if o.status == StatusPending {
			v.voidOne(a, o, reason, now)
		}
	}
	a.pending = nil
	return len(ids)
}

// ---------------------------------------------------------------- commit

// CommitHash computes h = sha256(addr || root32 || salt32 || digest32), where
// addr is the ASCII bech32 string ("g1..."), and digest = XpubDigest(...).
func CommitHash(addr address, root32, salt32, digest32 []byte) []byte {
	buf := make([]byte, 0, len(addr)+96)
	buf = append(buf, []byte(string(addr))...)
	buf = append(buf, root32...)
	buf = append(buf, salt32...)
	buf = append(buf, digest32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// XpubDigest = sha256(pub33 || chain32) of the ACCOUNT-level xpub. An ancestor
// reveal uses the digest of AccountXpubFromAncestor(k, c, account).
func XpubDigest(pub33, chain32 []byte) []byte {
	buf := make([]byte, 0, 65)
	buf = append(buf, pub33...)
	buf = append(buf, chain32...)
	s := sha256.Sum256(buf)
	return s[:]
}

// Commit records hHex (32 bytes, hex) at height now if unseen. A repeated
// commit keeps the earliest record and returns it with created == false.
// Anyone may commit; committer identity is informational only.
func (v *Vault) Commit(committer address, hHex string, now int64) (CommitView, bool, error) {
	h, err := decodeHexN(hHex, 32, "commit hash")
	if err != nil {
		return CommitView{}, false, err
	}
	key := hex.EncodeToString(h)
	if raw := v.commits.Get(key); raw != nil {
		return commitView(raw.(*commitRec)), false, nil
	}
	c := &commitRec{hHex: key, committer: committer, height: now}
	v.commits.Set(key, c)
	return commitView(c), true, nil
}

// GetCommit looks up a commit by hex hash.
func (v *Vault) GetCommit(hHex string) CommitView {
	h, err := decodeHexN(hHex, 32, "commit hash")
	if err != nil {
		return CommitView{}
	}
	raw := v.commits.Get(hex.EncodeToString(h))
	if raw == nil {
		return CommitView{}
	}
	return commitView(raw.(*commitRec))
}

func (v *Vault) agedCommit(h []byte, now int64) (*commitRec, error) {
	raw := v.commits.Get(hex.EncodeToString(h))
	if raw == nil {
		return nil, errors.New("no commit matches this reveal (commit sha256(addr||root||salt||digest) first)")
	}
	c := raw.(*commitRec)
	if c.height >= now || now-c.height < v.cfg.N {
		return nil, errors.New("commit too recent: reveal allowed from height " + strconv.FormatInt(c.height+v.cfg.N, 10))
	}
	return c, nil
}

// ---------------------------------------------------------------- claim (xpub)

// ClaimInput carries an account-level xpub reveal. Hex fields are lowercase or
// uppercase hex without 0x.
type ClaimInput struct {
	Caller    address
	IsSession bool
	Addr      address
	PubHex    string // 33-byte compressed account-level public key
	ChainHex  string // 32-byte account-level chain code
	Index     uint32 // address index under /0
	RootHex   string // 32-byte Lamport root to bind
	SaltHex   string // 32-byte salt used in the commit
}

// Claim binds Addr to RootHex using an xpub proof. See package doc for rules.
// Cheap checks run before the ~0.7G gas derivation.
func (v *Vault) Claim(in ClaimInput, now int64) (BindingView, error) {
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
	root, err := decodeHexN(in.RootHex, 32, "root")
	if err != nil {
		return BindingView{}, err
	}
	salt, err := decodeHexN(in.SaltHex, 32, "salt")
	if err != nil {
		return BindingView{}, err
	}
	if in.Index >= 0x80000000 {
		return BindingView{}, errors.New("index must be non-hardened (< 2^31)")
	}
	if !v.Tripped(now) {
		if in.IsSession {
			return BindingView{}, errors.New("pre-trip claims need the master key (session keys refused)")
		}
		if in.Caller != in.Addr {
			return BindingView{}, errors.New("pre-trip claims must be sent by the account itself (two-factor: key + xpub)")
		}
	}
	a := v.get(in.Addr)
	rootHex := hex.EncodeToString(root)
	if err := v.checkNotFinal(a, now); err != nil {
		return BindingView{}, err
	}
	digest := XpubDigest(pub, ch)
	h := CommitHash(in.Addr, root, salt, digest)
	c, err := v.agedCommit(h, now)
	if err != nil {
		return BindingView{}, err
	}
	if a != nil && a.binding != nil {
		b := a.binding
		if b.kind == KindAncestor {
			return BindingView{}, errors.New("an ancestor binding cannot be replaced by an xpub claim")
		}
		if b.rootHex == rootHex {
			return BindingView{}, errors.New("already bound to this root")
		}
		if c.height >= b.commitHeight {
			return BindingView{}, errors.New("existing binding has an earlier or equal commit (height " + strconv.FormatInt(b.commitHeight, 10) + ")")
		}
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("xpub proof failed: " + err.Error())
	}
	return v.bind(in.Addr, &binding{
		rootHex:      rootHex,
		kind:         KindXpub,
		commitHex:    c.hHex,
		commitHeight: c.height,
		bindHeight:   now,
		claimer:      in.Caller,
		digestHex:    hex.EncodeToString(digest),
		index:        in.Index,
	}, now), nil
}

// ---------------------------------------------------------------- escalate (ancestor)

// EscalateInput carries a coin-level (m/44'/118') extended private key reveal.
type EscalateInput struct {
	Caller  address
	Addr    address
	KHex    string // 32-byte coin-level private key
	CHex    string // 32-byte coin-level chain code
	Account uint32 // BIP-32 account (hardened step)
	Index   uint32 // address index under /0
	RootHex string
	SaltHex string
}

// Escalate binds Addr with an ancestor proof. Allowed while the account is
// unbound or its binding is provisional (inside D2). It beats any xpub
// binding regardless of commit order; against another ancestor binding the
// strictly earlier commit wins. No caller restriction: the proof is the deed.
func (v *Vault) Escalate(in EscalateInput, now int64) (BindingView, error) {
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
	root, err := decodeHexN(in.RootHex, 32, "root")
	if err != nil {
		return BindingView{}, err
	}
	salt, err := decodeHexN(in.SaltHex, 32, "salt")
	if err != nil {
		return BindingView{}, err
	}
	if in.Account >= 0x80000000 || in.Index >= 0x80000000 {
		return BindingView{}, errors.New("account and index must be < 2^31")
	}
	a := v.get(in.Addr)
	rootHex := hex.EncodeToString(root)
	if err := v.checkNotFinal(a, now); err != nil {
		return BindingView{}, err
	}
	if a != nil && a.binding != nil && a.binding.kind == KindAncestor && a.binding.rootHex == rootHex {
		return BindingView{}, errors.New("already bound to this root by an ancestor proof")
	}
	pub, ch, err := bip32proof.AccountXpubFromAncestor(k, cc, in.Account)
	if err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	digest := XpubDigest(pub, ch)
	h := CommitHash(in.Addr, root, salt, digest)
	c, err := v.agedCommit(h, now)
	if err != nil {
		return BindingView{}, err
	}
	if a != nil && a.binding != nil && a.binding.kind == KindAncestor {
		if c.height >= a.binding.commitHeight {
			return BindingView{}, errors.New("existing ancestor binding has an earlier or equal commit (height " + strconv.FormatInt(a.binding.commitHeight, 10) + ")")
		}
	}
	if err := bip32proof.VerifyXpub(pub, ch, in.Index, in.Addr); err != nil {
		return BindingView{}, errors.New("ancestor proof failed: " + err.Error())
	}
	return v.bind(in.Addr, &binding{
		rootHex:      rootHex,
		kind:         KindAncestor,
		commitHex:    c.hHex,
		commitHeight: c.height,
		bindHeight:   now,
		claimer:      in.Caller,
		digestHex:    hex.EncodeToString(digest),
		acct:         in.Account,
		index:        in.Index,
	}, now), nil
}

func (v *Vault) checkNotFinal(a *account, now int64) error {
	if a != nil && a.binding != nil && now >= a.binding.bindHeight+v.cfg.D2 {
		return errors.New("binding is final since height " + strconv.FormatInt(a.binding.bindHeight+v.cfg.D2, 10))
	}
	return nil
}

func (v *Vault) bind(addr address, b *binding, now int64) BindingView {
	a := v.getOrCreate(addr)
	replacedRoot, replacedKind := "", ""
	if a.binding != nil {
		replacedRoot = a.binding.rootHex
		replacedKind = a.binding.kind
		b.overrides = a.binding.overrides + 1
		if a.binding.rootHex != b.rootHex {
			a.leaves = 0
		}
	} else {
		v.nBound++
		a.leaves = 0
	}
	voided := v.voidAll(a, "account bound by "+b.kind+" proof", now)
	a.binding = b
	v.nextRescue++
	v.rescues.Set(idKey(v.nextRescue), &rescueRec{
		seq:          v.nextRescue,
		height:       now,
		addr:         addr,
		kind:         b.kind,
		rootHex:      b.rootHex,
		commitHeight: b.commitHeight,
		claimer:      b.claimer,
		replacedRoot: replacedRoot,
		replacedKind: replacedKind,
		voided:       voided,
	})
	return v.bindingView(b, now)
}

// ---------------------------------------------------------------- lamport

// LamportMessage is the exact text whose sha256 a Lamport leaf signs.
func LamportMessage(chainID, instance string, addr, to address, amount int64, leaf int) string {
	return "coalmine:lamport:" + chainID + ":" + instance + ":" + string(addr) + ":" + string(to) + ":" +
		strconv.FormatInt(amount, 10) + ":" + strconv.Itoa(leaf)
}

// SpendInput carries a Lamport spend. The leaf signs the bytes of
// LamportMessage(...) (lamport signs keccak256(sha256(msg))). Proof.Root*Hex
// must hash to the bound root: LamportRoot(rootSha, rootKec).
type SpendInput struct {
	Addr   address
	To     address
	Amount int64
	Leaf   int
	Proof  LamportProof
}

// SpendLamport pays Amount from a FINAL-bound account to To, authorised by a
// one-time Lamport signature under the bound root. Each leaf is usable once.
func (v *Vault) SpendLamport(in SpendInput, chainID string, now int64) (Payout, error) {
	if !in.To.IsValid() {
		return Payout{}, errors.New("invalid destination address")
	}
	if in.Amount <= 0 {
		return Payout{}, errors.New("amount must be positive")
	}
	if in.Leaf < 0 || in.Leaf >= LamportLeaves {
		return Payout{}, errors.New("leaf must be in 0..63")
	}
	a := v.get(in.Addr)
	if a == nil || a.binding == nil {
		return Payout{}, errors.New("account is not bound to a hash key")
	}
	if now < a.binding.bindHeight+v.cfg.D2 {
		return Payout{}, errors.New("binding is provisional until height " + strconv.FormatInt(a.binding.bindHeight+v.cfg.D2, 10))
	}
	if a.leaves&(uint64(1)<<uint(in.Leaf)) != 0 {
		return Payout{}, errors.New("leaf " + strconv.Itoa(in.Leaf) + " already used")
	}
	if in.Amount > a.balance {
		return Payout{}, errors.New("insufficient balance")
	}
	msg := []byte(LamportMessage(chainID, v.cfg.Instance, in.Addr, in.To, in.Amount, in.Leaf))
	if err := verifyLamport(a.binding.rootHex, in.Leaf, msg, in.Proof); err != nil {
		return Payout{}, errors.New("lamport signature rejected: " + err.Error())
	}
	a.leaves |= uint64(1) << uint(in.Leaf)
	a.balance -= in.Amount
	a.spent += in.Amount
	v.totBalance -= in.Amount
	v.totPaid += in.Amount
	v.nextOut++
	o := &outflow{
		id:           v.nextOut,
		kind:         OutLamport,
		from:         in.Addr,
		to:           in.To,
		amount:       in.Amount,
		reqHeight:    now,
		status:       StatusSettled,
		closedHeight: now,
		leaf:         in.Leaf,
	}
	v.outflows.Set(idKey(o.id), o)
	return Payout{ID: o.id, Pay: true, To: in.To, Amount: in.Amount}, nil
}

// ---------------------------------------------------------------- publish / attempt

// Publish marks addr as a published-key account (drill). pubHex must be a
// valid compressed key whose address is addr; privHex (64 hex chars) is kept
// for display only. Published keys are immutable.
func (v *Vault) Publish(addr address, pubHex, privHex string) error {
	if !addr.IsValid() {
		return errors.New("invalid address")
	}
	pub, err := decodeHexN(pubHex, 33, "pub")
	if err != nil {
		return err
	}
	if _, err := decodeHexN(privHex, 32, "private key"); err != nil {
		return err
	}
	if bip32proof.AddressFromPub(pub) != addr {
		return errors.New("pub does not derive addr")
	}
	a := v.getOrCreate(addr)
	if a.pubHex != "" {
		return errors.New("account already published")
	}
	a.pubHex = hex.EncodeToString(pub)
	a.privHex = strings.ToLower(privHex)
	v.nPublished++
	return nil
}

// AttemptMessage is the text a thief signs with the published key:
// "coalmine:withdraw:"+chainID+":"+addr+":"+to+":"+amount+":"+nonce.
func AttemptMessage(chainID string, addr, to address, amount, nonce int64) string {
	return "coalmine:withdraw:" + chainID + ":" + string(addr) + ":" + string(to) + ":" +
		strconv.FormatInt(amount, 10) + ":" + strconv.FormatInt(nonce, 10)
}

// Attempt records a withdrawal attempt signed with an account's published
// key. It never moves coins, never returns an error and never panics.
func (v *Vault) Attempt(caller address, addr, to address, amount, nonce int64, sigHex, chainID string, now int64) ThiefView {
	msg := sha256.Sum256([]byte(AttemptMessage(chainID, addr, to, amount, nonce)))
	r := &thiefRec{
		caller: caller,
		height: now,
		target: addr,
		to:     to,
		amount: amount,
		nonce:  nonce,
		msgHex: hex.EncodeToString(msg[:]),
	}
	var a *account
	if addr.IsValid() {
		a = v.get(addr)
	}
	switch {
	case a == nil || a.pubHex == "":
		r.verdict = VerdictNotPublished
	default:
		sig, err := hex.DecodeString(strings.TrimPrefix(sigHex, "0x"))
		if err != nil || len(sig) != 64 {
			r.verdict = VerdictMalformed
		} else {
			pub, _ := hex.DecodeString(a.pubHex)
			r.verdict = safeVerifyECDSA(pub, msg[:], sig)
		}
		a.attempts++
		if r.verdict == VerdictValidRefused {
			a.refused++
		}
	}
	v.nextThief++
	r.seq = v.nextThief
	v.thieves.Set(idKey(r.seq), r)
	return thiefView(r)
}

func safeVerifyECDSA(pub, hash, sig []byte) (verdict string) {
	defer func() {
		if rec := recover(); rec != nil {
			verdict = VerdictVerifierErr
		}
	}()
	if bip32proof.VerifyECDSA(pub, hash, sig) {
		return VerdictValidRefused
	}
	return VerdictBadSig
}

// ---------------------------------------------------------------- views

// Account returns a value view of addr (Exists=false if unknown).
func (v *Vault) Account(addr address, now int64) AccountView {
	a := v.get(addr)
	if a == nil {
		return AccountView{Addr: addr}
	}
	av := AccountView{
		Addr:      a.addr,
		Exists:    true,
		Balance:   a.balance,
		LeafMask:  a.leaves,
		Spent:     a.spent,
		Deposited: a.deposited,
		Settled:   a.settled,
		Voided:    a.voided,
		Published: a.pubHex != "",
		PubHex:    a.pubHex,
		PrivHex:   a.privHex,
		Attempts:  a.attempts,
		Refused:   a.refused,
	}
	for _, id := range a.pending {
		if raw := v.outflows.Get(idKey(id)); raw != nil {
			o := raw.(*outflow)
			av.Pending = append(av.Pending, v.outflowView(o))
			av.PendingSum += o.amount
		}
	}
	if a.binding != nil {
		av.Binding = v.bindingView(a.binding, now)
	}
	for i := 0; i < LamportLeaves; i++ {
		if a.leaves&(uint64(1)<<uint(i)) != 0 {
			av.LeavesUsed++
		}
	}
	return av
}

// Outflow returns a view of one outflow.
func (v *Vault) Outflow(id uint64) (OutflowView, bool) {
	raw := v.outflows.Get(idKey(id))
	if raw == nil {
		return OutflowView{}, false
	}
	return v.outflowView(raw.(*outflow)), true
}

// Totals returns the aggregate counters.
func (v *Vault) Totals() Totals {
	return Totals{
		Balances:    v.totBalance,
		Pending:     v.totPending,
		Liabilities: v.totBalance + v.totPending,
		Deposited:   v.totDeposit,
		PaidOut:     v.totPaid,
		Accounts:    v.accounts.Size(),
		Bound:       v.nBound,
		Outflows:    v.outflows.Size(),
		Commits:     v.commits.Size(),
		Thieves:     v.thieves.Size(),
		Rescues:     v.rescues.Size(),
		Published:   v.nPublished,
	}
}

// RecentOutflows returns up to n outflows, newest first.
func (v *Vault) RecentOutflows(n int) []OutflowView {
	var out []OutflowView
	v.outflows.ReverseIterate("", "", func(_ string, val any) bool {
		out = append(out, v.outflowView(val.(*outflow)))
		return len(out) >= n
	})
	return out
}

// RecentThieves returns up to n Hall of Thieves records, newest first.
func (v *Vault) RecentThieves(n int) []ThiefView {
	var out []ThiefView
	v.thieves.ReverseIterate("", "", func(_ string, val any) bool {
		out = append(out, thiefView(val.(*thiefRec)))
		return len(out) >= n
	})
	return out
}

// RecentRescues returns up to n binding events, newest first.
func (v *Vault) RecentRescues(n int) []RescueView {
	var out []RescueView
	v.rescues.ReverseIterate("", "", func(_ string, val any) bool {
		r := val.(*rescueRec)
		out = append(out, RescueView{
			Seq: r.seq, Height: r.height, Addr: r.addr, Kind: r.kind, RootHex: r.rootHex,
			CommitHeight: r.commitHeight, Claimer: r.claimer, ReplacedRoot: r.replacedRoot,
			ReplacedKind: r.replacedKind, Voided: r.voided,
		})
		return len(out) >= n
	})
	return out
}

// Accounts returns up to n account addresses in address order, starting at offset.
func (v *Vault) Accounts(offset, n int) []address {
	var out []address
	v.accounts.IterateByOffset(offset, n, func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// PublishedAccounts returns the addresses of published-key accounts.
func (v *Vault) PublishedAccounts() []address {
	var out []address
	v.accounts.Iterate("", "", func(k string, val any) bool {
		if val.(*account).pubHex != "" {
			out = append(out, address(k))
		}
		return false
	})
	return out
}

// CheckInvariants recomputes the aggregates from scratch (O(accounts +
// outflows)); returns an error describing the first violation.
func (v *Vault) CheckInvariants() error {
	var bal, pend int64
	bound := 0
	var err error
	v.accounts.Iterate("", "", func(_ string, val any) bool {
		a := val.(*account)
		if a.balance < 0 {
			err = errors.New("negative balance for " + string(a.addr))
			return true
		}
		bal += a.balance
		if a.binding != nil {
			bound++
			if len(a.pending) != 0 {
				err = errors.New("bound account with pending outflows: " + string(a.addr))
				return true
			}
		}
		if len(a.pending) > v.cfg.MaxPending {
			err = errors.New("pending cap exceeded: " + string(a.addr))
			return true
		}
		for _, id := range a.pending {
			raw := v.outflows.Get(idKey(id))
			if raw == nil || raw.(*outflow).status != StatusPending || raw.(*outflow).from != a.addr {
				err = errors.New("dangling pending id for " + string(a.addr))
				return true
			}
			pend += raw.(*outflow).amount
		}
		return false
	})
	if err != nil {
		return err
	}
	var pend2 int64
	v.outflows.Iterate("", "", func(_ string, val any) bool {
		o := val.(*outflow)
		if o.status == StatusPending {
			pend2 += o.amount
		}
		return false
	})
	if bal != v.totBalance {
		return errors.New("balance total mismatch")
	}
	if pend != v.totPending || pend2 != v.totPending {
		return errors.New("pending total mismatch")
	}
	if bound != v.nBound {
		return errors.New("bound count mismatch")
	}
	if v.totDeposit != v.totBalance+v.totPending+v.totPaid {
		return errors.New("conservation: deposited != balances + pending + paid")
	}
	return nil
}

// ---------------------------------------------------------------- helpers

func (v *Vault) get(addr address) *account {
	raw := v.accounts.Get(string(addr))
	if raw == nil {
		return nil
	}
	return raw.(*account)
}

func (v *Vault) getOrCreate(addr address) *account {
	if a := v.get(addr); a != nil {
		return a
	}
	a := &account{addr: addr}
	v.accounts.Set(string(addr), a)
	return a
}

func (v *Vault) bindingView(b *binding, now int64) BindingView {
	return BindingView{
		Bound:        true,
		Final:        now >= b.bindHeight+v.cfg.D2,
		RootHex:      b.rootHex,
		Kind:         b.kind,
		CommitHex:    b.commitHex,
		CommitHeight: b.commitHeight,
		BindHeight:   b.bindHeight,
		FinalHeight:  b.bindHeight + v.cfg.D2,
		Claimer:      b.claimer,
		DigestHex:    b.digestHex,
		Account:      b.acct,
		Index:        b.index,
		Overrides:    b.overrides,
	}
}

func (v *Vault) outflowView(o *outflow) OutflowView {
	sh := int64(0)
	if o.kind == OutRequest {
		sh = o.reqHeight + v.cfg.W
	}
	return OutflowView{
		ID: o.id, Kind: o.kind, From: o.from, To: o.to, Amount: o.amount,
		ReqHeight: o.reqHeight, SettleHeight: sh, Status: o.status, Reason: o.reason,
		ClosedHeight: o.closedHeight, Leaf: o.leaf,
	}
}

func commitView(c *commitRec) CommitView {
	return CommitView{Found: true, HHex: c.hHex, Committer: c.committer, Height: c.height}
}

func thiefView(r *thiefRec) ThiefView {
	return ThiefView{
		Seq: r.seq, Caller: r.caller, Height: r.height, Target: r.target, To: r.to,
		Amount: r.amount, Nonce: r.nonce, Verdict: r.verdict, MsgHex: r.msgHex,
	}
}

func removeID(ids []uint64, id uint64) []uint64 {
	out := make([]uint64, 0, len(ids))
	for _, x := range ids {
		if x != id {
			out = append(out, x)
		}
	}
	return out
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
