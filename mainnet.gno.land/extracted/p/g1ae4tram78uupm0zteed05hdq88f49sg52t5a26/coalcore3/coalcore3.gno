// Package coalcore3 is the pure state machine behind the Coalmine vaults:
// "My key is public. My coins are not."
//
// It holds no coins and no seal logic. The realm that owns a *Vault moves
// ugnot only when a method returns a Payout with Pay == true, and checks that
// its bank balance covers Totals().Liabilities after every call. Who is sealed
// (Quantum Recovery Commit) is decided by the coalqrc realm; the vault realm
// passes that fact in.
//
// Rules:
//   - Deposit credits an account. Request reserves funds for an outflow that can
//     settle W blocks later. Settle pays it unless the account is sealed or the
//     vault is tripped, in which case the outflow is voided (funds return).
//   - A sealed account, or a tripped vault, never moves coins by curve key. The
//     realm records such a Request in the Hall of Thieves (RecordRefusal) and
//     the tx succeeds without moving anything.
//   - Spend debits an account after the realm got a coalqrc Authorize for it.
//   - Attempt never moves coins and never panics: it records a published-key
//     withdrawal attempt (a valid message is counted once).
//
// Never hand the *Vault pointer to another realm: /p/ methods called on a
// foreign receiver borrow the receiver's storage realm. Views are values.
package coalcore3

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

// PageSize is the number of rows of every paged Render list.
const PageSize = 25

// Vault is the state machine. Create with New; keep unexported in the realm.
type Vault struct {
	cfg        Config
	tripHeight int64

	accounts  *avl.Tree // addr -> *account
	outflows  *avl.Tree // idKey(id) -> *outflow
	thieves   *avl.Tree // idKey(seq) -> *thiefRec
	published *avl.Tree // addr -> "" (published-key accounts only; deployer-bounded)
	validSeen *avl.Tree // msgHex -> "" (valid Attempt messages already recorded)

	nextOut   uint64
	nextThief uint64

	totBalance int64
	totPending int64
	totDeposit int64
	totPaid    int64
}

// New validates cfg and returns an empty vault.
func New(cfg Config) (*Vault, error) {
	if cfg.W < 1 {
		return nil, errors.New("W must be >= 1")
	}
	if cfg.MaxPending < 1 || cfg.MaxPending > 64 {
		return nil, errors.New("MaxPending must be in 1..64")
	}
	if cfg.Label == "" {
		return nil, errors.New("label required")
	}
	return &Vault{
		cfg: cfg, accounts: avl.NewTree(), outflows: avl.NewTree(), thieves: avl.NewTree(),
		published: avl.NewTree(), validSeen: avl.NewTree(),
	}, nil
}

// Config returns a copy of the configuration.
func (v *Vault) Config() Config { return v.cfg }

// ---------------------------------------------------------------- trip

// Trip records the trip height. One-way: the first non-zero height sticks.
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
// that can settle at height now+W. Refused for session keys, tripped vaults,
// and when MaxPending outflows are already pending. (A sealed caller never gets
// here: the realm calls RecordRefusal instead.)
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
		return 0, errors.New("vault is tripped: curve-key withdrawals are closed; seal in coalqrc and use SpendLamport")
	}
	a := v.get(caller)
	if a == nil {
		return 0, errors.New("no account")
	}
	if len(a.pending) >= v.cfg.MaxPending {
		return 0, errors.New("too many pending outflows (max " + strconv.Itoa(v.cfg.MaxPending) + ")")
	}
	if amount > a.balance {
		return 0, errors.New("insufficient balance")
	}
	v.nextOut++
	o := &outflow{
		id: v.nextOut, kind: OutRequest, from: caller, to: to, amount: amount,
		reqHeight: now, status: StatusPending, leaf: -1,
	}
	v.outflows.Set(idKey(o.id), o)
	a.balance -= amount
	a.pending = append(a.pending, o.id)
	v.totBalance -= amount
	v.totPending += amount
	return o.id, nil
}

// RecordRefusal logs a curve-key Request that was refused because the account
// is sealed or the vault is tripped. It moves nothing and never fails.
func (v *Vault) RecordRefusal(caller, to address, amount int64, reason string, now int64) ThiefView {
	msg := sha256.Sum256([]byte("coalmine:request-refused:" + string(caller) + ":" + string(to) + ":" +
		strconv.FormatInt(amount, 10) + ":" + strconv.FormatInt(now, 10) + ":" + strconv.FormatUint(v.nextThief, 10)))
	r := &thiefRec{
		kind: KindRequest, caller: caller, height: now, target: caller, to: to, amount: amount,
		verdict: reason, msgHex: hex.EncodeToString(msg[:]),
	}
	if a := v.get(caller); a != nil {
		a.attempts++
		a.refused++
	}
	v.nextThief++
	r.seq = v.nextThief
	v.thieves.Set(idKey(r.seq), r)
	return thiefView(r)
}

// Settle closes a pending Request outflow. Anyone may call it.
//   - sealed (the realm passes coalqrc's answer) or vault tripped: voided
//     (funds return), Payout{Voided: true}, nil error.
//   - not yet mature (now < req+W): error, nothing changes.
//   - otherwise: Payout{Pay: true}; the realm must send the coins.
func (v *Vault) Settle(id uint64, now int64, sealed bool) (Payout, error) {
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
	if sealed {
		v.voidOne(a, o, "account sealed in coalqrc", now)
		return Payout{ID: id, Voided: true, To: o.to, Amount: o.amount, Reason: o.reason}, nil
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

// CheckSpend validates a Lamport spend before the realm asks coalqrc to
// authorize it (so a leaf is never burned for a spend that cannot happen).
func (v *Vault) CheckSpend(addr, to address, amount int64) error {
	if !to.IsValid() {
		return errors.New("invalid destination address")
	}
	if amount <= 0 {
		return errors.New("amount must be positive")
	}
	a := v.get(addr)
	if a == nil {
		return errors.New("no account")
	}
	if amount > a.balance {
		return errors.New("insufficient balance")
	}
	return nil
}

// Spend debits amount from addr after coalqrc authorized the spend with leaf.
func (v *Vault) Spend(addr, to address, amount int64, leaf int, now int64) (Payout, error) {
	if err := v.CheckSpend(addr, to, amount); err != nil {
		return Payout{}, err
	}
	a := v.get(addr)
	a.balance -= amount
	a.spent += amount
	v.totBalance -= amount
	v.totPaid += amount
	v.nextOut++
	o := &outflow{
		id: v.nextOut, kind: OutLamport, from: addr, to: to, amount: amount, reqHeight: now,
		status: StatusSettled, closedHeight: now, leaf: leaf,
	}
	v.outflows.Set(idKey(o.id), o)
	return Payout{ID: o.id, Pay: true, To: to, Amount: amount}, nil
}

// SpendPayload is the payload coalqrc binds into the Lamport message of a spend.
func SpendPayload(to address, amount int64) string {
	return "spend:" + string(to) + ":" + strconv.FormatInt(amount, 10)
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
	v.published.Set(string(addr), "")
	return nil
}

// AttemptMessage is the text a thief signs with the published key:
// "coalmine:withdraw:"+chainID+":"+addr+":"+to+":"+amount+":"+nonce.
func AttemptMessage(chainID string, addr, to address, amount, nonce int64) string {
	return "coalmine:withdraw:" + chainID + ":" + string(addr) + ":" + string(to) + ":" +
		strconv.FormatInt(amount, 10) + ":" + strconv.FormatInt(nonce, 10)
}

// Attempt records a withdrawal attempt signed with an account's published key.
// It never moves coins, never returns an error and never panics. A message
// whose valid signature was already recorded is not stored or counted again
// (Duplicate = true, verdict VerdictDuplicate, no claim about the new signature),
// and its ECDSA check is skipped.
func (v *Vault) Attempt(caller address, addr, to address, amount, nonce int64, sigHex, chainID string, now int64) ThiefView {
	msg := sha256.Sum256([]byte(AttemptMessage(chainID, addr, to, amount, nonce)))
	msgHex := hex.EncodeToString(msg[:])
	if v.validSeen.Has(msgHex) {
		return ThiefView{Kind: KindAttempt, Caller: caller, Height: now, Target: addr, To: to, Amount: amount, Nonce: nonce,
			Verdict: VerdictDuplicate, MsgHex: msgHex, Duplicate: true}
	}
	r := &thiefRec{kind: KindAttempt, caller: caller, height: now, target: addr, to: to, amount: amount, nonce: nonce, msgHex: msgHex}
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
			v.validSeen.Set(msgHex, "")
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
func (v *Vault) Account(addr address) AccountView {
	a := v.get(addr)
	if a == nil {
		return AccountView{Addr: addr}
	}
	av := AccountView{
		Addr: a.addr, Exists: true, Balance: a.balance, Spent: a.spent, Deposited: a.deposited,
		Settled: a.settled, Voided: a.voided, Published: a.pubHex != "", PubHex: a.pubHex, PrivHex: a.privHex,
		Attempts: a.attempts, Refused: a.refused,
	}
	for _, id := range a.pending {
		if raw := v.outflows.Get(idKey(id)); raw != nil {
			o := raw.(*outflow)
			av.Pending = append(av.Pending, v.outflowView(o))
			av.PendingSum += o.amount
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

// Totals returns the aggregate counters (O(1)).
func (v *Vault) Totals() Totals {
	return Totals{
		Balances: v.totBalance, Pending: v.totPending, Liabilities: v.totBalance + v.totPending,
		Deposited: v.totDeposit, PaidOut: v.totPaid, Accounts: v.accounts.Size(), Outflows: v.outflows.Size(),
		Thieves: v.thieves.Size(), Published: v.published.Size(),
	}
}

// Outflows returns up to n outflows, newest first, skipping offset (paged).
func (v *Vault) Outflows(offset, n int) []OutflowView {
	var out []OutflowView
	v.outflows.ReverseIterateByOffset(offset, n, func(_ string, val any) bool {
		out = append(out, v.outflowView(val.(*outflow)))
		return false
	})
	return out
}

// Thieves returns up to n Hall of Thieves records, newest first, skipping offset (paged).
func (v *Vault) Thieves(offset, n int) []ThiefView {
	var out []ThiefView
	v.thieves.ReverseIterateByOffset(offset, n, func(_ string, val any) bool {
		out = append(out, thiefView(val.(*thiefRec)))
		return false
	})
	return out
}

// Accounts returns up to n account addresses in address order, starting at offset (paged).
func (v *Vault) Accounts(offset, n int) []address {
	var out []address
	v.accounts.IterateByOffset(offset, n, func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// PublishedAccounts returns up to n published-key accounts from offset (paged).
func (v *Vault) PublishedAccounts(offset, n int) []address {
	var out []address
	v.published.IterateByOffset(offset, n, func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// CheckInvariants recomputes the aggregates from scratch (O(accounts +
// outflows); tests only) and returns the first violation.
func (v *Vault) CheckInvariants() error {
	var bal, pend int64
	var err error
	v.accounts.Iterate("", "", func(_ string, val any) bool {
		a := val.(*account)
		if a.balance < 0 {
			err = errors.New("negative balance for " + string(a.addr))
			return true
		}
		bal += a.balance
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

func thiefView(r *thiefRec) ThiefView {
	return ThiefView{
		Seq: r.seq, Kind: r.kind, Caller: r.caller, Height: r.height, Target: r.target, To: r.to,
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
