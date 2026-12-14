// Package flick lets anyone send GNOT by link or to a social handle
// (Discord or Telegram; "x:" handles are reserved for a future X adapter,
// not built yet). Funds only ever sit in this realm: the relay and the admin
// can't move them anywhere except to the recipient the sender chose, or back
// to the sender. The bot's attester key can link a chat account that has no
// receiving address yet, within on-chain daily caps.
//
// Files: link.gno (CreateLink/ClaimLink), handle.gno (SendToHandle, Bind,
// ClaimPending, Rebind, probation caps), refund.gno (Cancel/Refund),
// pay.gno ("pay me"), admin.gno (bounded admin), query.gno (JSON views),
// render.gno (gnoweb page), store.gno (deposit-efficient storage),
// validate.gno (input checks).
//
// Invariant: realm balance >= sum of amount+fee over open envelopes (equal
// unless someone sends GNOT to the realm address directly).
package flick

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"
	gnot  = int64(1_000_000)

	// Hard caps: the admin can tune limits, but never above these.
	capMaxAmount        = 5_000 * gnot
	capMinFee           = 1 * gnot
	capExpiryHours      = int64(30 * 24)
	capPendingPerHandle = 5_000 * gnot
	capBindDaily        = 10_000 * gnot
	capBindingDaily     = 10_000 * gnot
	capBindsPerDay      = int64(2_000)

	maxPendingCount  = 100 // envelopes waiting per handle
	maxPayoutBatch   = 20  // envelopes paid per ClaimPending call
	bindPayoutBatch  = 5   // envelopes paid by Bind itself (the rest via ClaimPending)
	maxPayoutScan    = 20  // waiting envelopes looked at per payout call
	maxMemoLen       = 140 // bytes
	maxRefLen        = 64
	intentIDLen      = 32 // hex characters (16 bytes)
	maxListed        = 50
	maxOpenPerSender = 100 // open envelopes per sender

	day        = int64(24 * 60 * 60)
	intentTTL  = day      // intents are kept at least a day
	paymentTTL = 90 * day // "pay me" records at least 90 days

	// Attesters added after the bootstrap period become active only after
	// attesterDelay, so a stolen admin key cannot quickly install its own
	// attester; the AttesterAdded event announces it in advance.
	bootstrapPeriod = 3 * day
	attesterDelay   = 2 * day
	// Payouts to bindings younger than this are capped per day.
	bindingProbation = 7 * day
	// GNOT that waited before a binding counts toward the global cap only in
	// the binding's first days; after that it uses the per-binding cap, so
	// nobody can hold up everyone else's deliveries for long.
	globalCapPeriod = 2 * day

	kindLink   = "link"
	kindHandle = "handle"

	// Length of every rolling daily window (bind caps, per-attester
	// counters), in seconds. Same value as day; kept separate so the window
	// reads as its own setting.
	bindWindow = int64(24 * 60 * 60)
)

// Limits are the tunable bounds. All amounts are in ugnot.
type Limits struct {
	MaxAmount           int64 // per envelope
	MinAmount           int64 // per envelope
	MinFee              int64 // relay fee for envelopes that must be claimed later
	DefaultExpiryHours  int64
	MaxExpiryHours      int64
	MaxPendingPerHandle int64 // total waiting for one unbound handle
	BindDailyCap        int64 // GNOT waiting before a binding that new bindings may receive per 24h (all handles)
	BindingDailyCap     int64 // GNOT sent after binding that one binding on probation may receive per 24h
	BindsPerDay         int64 // bindings one attester may make per 24h
}

// Envelope is GNOT locked in the realm until claimed, cancelled or refunded.
type Envelope struct {
	ID      int64
	Kind    string // kindLink or kindHandle
	Sender  address
	Amount  int64  // paid to the recipient
	Fee     int64  // paid to whoever relays the claim
	Created int64  // unix seconds
	Expires int64  // unix seconds
	Key     string // link public key (hex) or handle
	Memo    string
}

type pendingList struct {
	IDs   []int64
	Total int64
}

// Intent records what a bot-initiated SendToHandle did, keyed by the bot's
// intent ID, so the bot can match the transaction to the chat message.
type Intent struct {
	Sender     address
	Handle     string
	Amount     int64
	EnvelopeID int64 // 0 when delivered directly to a bound address
	At         int64 // unix seconds
}

// Payment aggregates "pay me" payments to one recipient under one reference.
type Payment struct {
	Total     int64
	Count     int64
	LastPayer address
	LastAt    int64 // unix seconds
}

var (
	admin        address
	pendingAdmin address
	deployedAt   int64
	attesters    avl.Tree // address -> activation time (unix seconds, int64)
	paused       bool
	appURL       string
	selfPath     string

	limits = Limits{
		MaxAmount:           500 * gnot,
		MinAmount:           gnot / 10,
		MinFee:              30_000, // 0.03 GNOT: covers a relayed claim with margin
		DefaultExpiryHours:  7 * 24,
		MaxExpiryHours:      30 * 24,
		MaxPendingPerHandle: 500 * gnot,
		BindDailyCap:        1_000 * gnot,
		BindingDailyCap:     1_000 * gnot,
		BindsPerDay:         500,
	}

	lastID        int64
	envelopes     envStore           // id -> envelope
	senders       hashStore          // sender -> ids of open envelopes (removed when it has none, so it never grows with history)
	pending       hashStore          // handle -> "<total>;<ids>" of envelopes waiting for it
	bindings      = hashStore{n: 64} // handle -> binding record (only grows, so more buckets)
	attesterBinds hashStore          // attester -> "<window start>|<binds in window>"
	intents       hashStore          // intent ID -> Intent
	payments      hashStore          // recipient + "/" + ref -> Payment

	bindWindowStart int64 // unix seconds
	bindWindowTotal int64

	// Public counters for Render.
	statEnvelopes  int64 // envelopes created
	statDelivered  int64 // ugnot delivered to recipients (claims, direct sends, payments)
	statDeliveries int64
)

func init() {
	// Under the inert code policy, init runs when the package is enabled,
	// with the origin caller set to the package's creator (the deployer).
	admin = unsafe.OriginCaller()
	selfPath = unsafe.CurrentRealm().PkgPath()
	deployedAt = now()
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func atoi(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil {
		panic("corrupt record")
	}
	return n
}

func idKey(id int64) string {
	s := itoa(id)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func getEnvelope(id int64) *Envelope { return envelopes.get(id) }

func mustEnvelope(id int64) *Envelope {
	env := getEnvelope(id)
	if env == nil {
		panic("no such envelope (already claimed, cancelled or refunded?)")
	}
	return env
}

func assertOpen() {
	if paused {
		panic("new envelopes are paused; claims, cancels and refunds still work")
	}
}

// receiveUgnot returns the ugnot attached to a direct user call.
func receiveUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls may attach coins")
	}
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic("only ugnot is accepted")
		}
		amt += c.Amount
	}
	if amt <= 0 {
		panic("attach ugnot to this call")
	}
	return amt
}

// splitFee validates the relay fee and returns the recipient's amount.
func splitFee(sent, fee int64) int64 {
	if fee < limits.MinFee {
		panic("relay fee below minimum: " + strconv.FormatInt(limits.MinFee, 10) + "ugnot")
	}
	if fee > capMinFee {
		panic("relay fee too high")
	}
	if fee >= sent {
		panic("attach more ugnot than the relay fee")
	}
	amount := sent - fee
	checkAmount(amount)
	return amount
}

func checkAmount(amount int64) {
	if amount < limits.MinAmount {
		panic("amount below minimum: " + strconv.FormatInt(limits.MinAmount, 10) + "ugnot")
	}
	if amount > limits.MaxAmount {
		panic("amount above maximum: " + strconv.FormatInt(limits.MaxAmount, 10) + "ugnot")
	}
}

func now() int64 { return time.Now().Unix() }

func expiryFor(hours int64) int64 {
	if hours == 0 {
		hours = limits.DefaultExpiryHours
	}
	if hours < 1 || hours > limits.MaxExpiryHours {
		panic("expiry must be between 1 and " + strconv.FormatInt(limits.MaxExpiryHours, 10) + " hours")
	}
	return now() + hours*3600
}

func newEnvelope(kind string, sender address, amount, fee, expiryHours int64, key, memo string) *Envelope {
	ids, _ := senders.get(sender.String())
	if countIDs(ids) >= maxOpenPerSender {
		panic("too many open envelopes; cancel or wait for some to be claimed")
	}
	lastID++
	env := &Envelope{
		ID:      lastID,
		Kind:    kind,
		Sender:  sender,
		Amount:  amount,
		Fee:     fee,
		Created: now(),
		Expires: expiryFor(expiryHours),
		Key:     key,
		Memo:    mustMemo(memo),
	}
	envelopes.set(env)
	senders.set(sender.String(), addID(ids, env.ID))
	statEnvelopes++
	chain.Emit("Created",
		"id", itoa(env.ID),
		"kind", kind,
		"sender", sender.String(),
		"amount", itoa(amount),
		"fee", itoa(fee),
	)
	return env
}

// unlink deletes an envelope and drops it from its sender's list. Handle
// pending lists are maintained by the callers.
func unlink(env *Envelope) {
	envelopes.remove(env.ID)
	if v, ok := senders.get(env.Sender.String()); ok {
		if rest := removeID(v, env.ID); rest == "" {
			senders.remove(env.Sender.String())
		} else {
			senders.set(env.Sender.String(), rest)
		}
	}
}

// removeEnvelope deletes an envelope and every index that points to it.
func removeEnvelope(env *Envelope) {
	unlink(env)
	if env.Kind != kindHandle {
		return
	}
	total, ids, ok := pendingRaw(env.Key)
	if !ok {
		return
	}
	setPendingRaw(env.Key, total-env.Amount, removeID(ids, env.ID))
}

// Pending lists are stored as "<total>;<id>,<id>,…" and edited as strings,
// without decoding every id (parsing is the expensive part in gas).

func pendingRaw(handle string) (total int64, ids string, ok bool) {
	v, found := pending.get(handle)
	if !found {
		return 0, "", false
	}
	i := strings.IndexByte(v, ';')
	return atoi(v[:i]), v[i+1:], true
}

// setPendingRaw saves a pending list, deleting it when empty.
func setPendingRaw(handle string, total int64, ids string) {
	if ids == "" {
		pending.remove(handle)
		return
	}
	pending.set(handle, itoa(total)+";"+ids)
}

// firstID splits the first id off an id list.
func firstID(ids string) (int64, string) {
	i := strings.IndexByte(ids, ',')
	if i < 0 {
		return atoi(ids), ""
	}
	return atoi(ids[:i]), ids[i+1:]
}

// getPending decodes a whole pending list (queries and tests).
func getPending(handle string) *pendingList {
	v, ok := pending.get(handle)
	if !ok {
		return nil
	}
	return decodePending(v)
}

// send pays out of the realm. Callers must update state before calling it.
func send(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amt}})
}

func noteDelivery(amt int64) {
	statDelivered += amt
	statDeliveries++
}

// rejectSession refuses calls signed by a session key: sessions are meant for
// app actions, not for moving bindings or admin powers.
func rejectSession() {
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("not allowed from a session key")
	}
}

func isActiveAttester(a address) bool {
	v := attesters.Get(a.String())
	return v != nil && now() >= v.(int64)
}

func mustRecipient(cur realm, to address) {
	if !to.IsValid() {
		panic("invalid recipient address")
	}
	if to == cur.Address() {
		panic("recipient cannot be this realm")
	}
}
