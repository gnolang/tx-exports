package molt

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
)

// Importer is how a Sink stores records in the realm that holds it. The
// realm implements it over its own storage, in its own data model.
type Importer interface {
	// Put stores one record handed over by the predecessor.
	Put(key, value string)
	// Get rebuilds a stored record in the predecessor's encoding, from what
	// the realm stored. The Sink digests what Get returns, so the final
	// check covers the realm's storage, not just the transfer.
	Get(key string) (value string, ok bool)
	// Escrow is the ugnot the realm now owes its users.
	Escrow() int64
}

// SinkState is where a Sink is in its life.
type SinkState int

const (
	Pending SinkState = iota
	Importing
	Open
)

func (s SinkState) String() string {
	switch s {
	case Pending:
		return "pending"
	case Importing:
		return "importing"
	case Open:
		return "open"
	}
	return "unknown"
}

// Sink is the new version's half of a migration. Create it in the realm's
// init and keep it in a package variable.
type Sink struct {
	home        string
	predecessor string
	imp         Importer

	state    SinkState
	count    int
	digest   string
	prepared bool
	before   int64
	coins    int64
	openedAt int64
}

// NewSink creates the Sink for the realm whose cur is rlm, importing from
// the realm at predecessor.
func NewSink(_ int, rlm realm, predecessor string, imp Importer) *Sink {
	if !rlm.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if imp == nil || predecessor == "" || predecessor == rlm.PkgPath() {
		panic(ErrBadConfig)
	}
	return &Sink{
		home:        rlm.PkgPath(),
		predecessor: predecessor,
		imp:         imp,
		digest:      seed(predecessor, rlm.PkgPath()),
	}
}

// Ingest stores a batch returned by the predecessor's Export, reads every
// record back, and adds it to the digest. It returns how many records the
// batch held.
func (k *Sink) Ingest(_ int, rlm realm, batch string) int {
	mustHome(k.home, rlm)
	if k.state == Open {
		panic(ErrState)
	}
	recs := decode(batch)
	for _, r := range recs {
		if _, exists := k.imp.Get(r.key); exists {
			panic(ErrDuplicateKey)
		}
		k.imp.Put(r.key, r.value)
		got, ok := k.imp.Get(r.key)
		if !ok {
			// Not stored: left out of the count and the digest, so Finish
			// refuses with a count mismatch.
			continue
		}
		k.digest = fold(k.digest, r.key, got)
		k.count++
	}
	if len(recs) > 0 {
		k.state = Importing
	}
	return len(recs)
}

// Prepare records the realm's balance. Call it just before the
// predecessor's Seal, in the same transaction, so Finish can measure what
// Seal sent.
func (k *Sink) Prepare(_ int, rlm realm) {
	mustHome(k.home, rlm)
	if k.state == Open {
		panic(ErrState)
	}
	k.before = balance(rlm.Address())
	k.prepared = true
}

// Finish opens the realm if it holds exactly what the predecessor sealed:
// the same number of records, the same digest, and the same coins, all
// credited to its users. Otherwise it panics and the transaction, Seal
// included, is undone.
func (k *Sink) Finish(_ int, rlm realm, count int, digest string, coins int64) {
	mustHome(k.home, rlm)
	if k.state == Open {
		panic(ErrState)
	}
	if !k.prepared {
		panic(ErrNotPrepared)
	}
	if count != k.count {
		panic(ErrCountMismatch.Error() + ": sealed " + strconv.Itoa(count) + ", stored " + strconv.Itoa(k.count))
	}
	if digest != hexOf(k.digest) {
		panic(ErrDigestMismatch.Error() + ": sealed " + digest + ", stored " + hexOf(k.digest))
	}
	got := balance(rlm.Address()) - k.before
	if got != coins {
		panic(ErrCoinsMismatch.Error() + ": sealed " + strconv.FormatInt(coins, 10) + ", received " + strconv.FormatInt(got, 10))
	}
	if owed := k.imp.Escrow(); owed != coins {
		panic(ErrEscrowMismatch.Error() + ": received " + strconv.FormatInt(coins, 10) + ", owed " + strconv.FormatInt(owed, 10))
	}
	k.state = Open
	k.coins = coins
	k.openedAt = runtime.ChainHeight()
	k.prepared = false
	chain.Emit("MoltOpened",
		"predecessor", k.predecessor,
		"records", strconv.Itoa(k.count),
		"digest", hexOf(k.digest),
		"coins", strconv.FormatInt(coins, 10))
}

// AssertLive panics until Finish has run. Call it at the top of every
// function that lets users change state.
func (k *Sink) AssertLive() {
	if k.state != Open {
		panic(ErrNotLive)
	}
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf(Denom)
}

func (k *Sink) State() SinkState    { return k.state }
func (k *Sink) Predecessor() string { return k.predecessor }
func (k *Sink) Count() int          { return k.count }
func (k *Sink) Coins() int64        { return k.coins }
func (k *Sink) OpenedAt() int64     { return k.openedAt }
func (k *Sink) Digest() string      { return hexOf(k.digest) }
