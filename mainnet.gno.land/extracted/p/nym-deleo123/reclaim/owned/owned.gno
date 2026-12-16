// Package owned is a drop-in store for user data that keeps storage deposits fair.
//
// On Gno.land, the refund for freed bytes goes to whoever signs the transaction
// that frees them — not to whoever paid. So the rule here is simple:
//
//	Only the owner (or a rule the owner agreed to before writing) can free a
//	record's bytes. Everyone else can only change its visibility.
//
// The store never touches coins and never imports chain/banker. The chain moves
// deposits; this package only decides who is allowed to free bytes.
//
// Methods take the caller's address explicitly. Realms pass cur.Previous().Address()
// from their crossing functions:
//
//	var posts = owned.New(terms.Fair())
//
//	func Post(cur realm, text string) string {
//		return posts.Put(cur.Previous().Address(), "", text)
//	}
//	func Release(cur realm, id string) {
//		posts.Release(cur.Previous().Address(), id)
//	}
package owned

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/size"
	"gno.land/p/nym-deleo123/reclaim/terms"
)

// Event types emitted by the store. The Reclaim indexer uses them for exact,
// per-record attribution (PRD §6.3 Path A).
const (
	EventPut          = "ReclaimRecordPut"
	EventUpdated      = "ReclaimRecordUpdated"
	EventReleased     = "ReclaimRecordReleased"
	EventHidden       = "ReclaimRecordHidden"
	EventUnhidden     = "ReclaimRecordUnhidden"
	EventEvicted      = "ReclaimRecordEvicted"
	EventSwept        = "ReclaimRecordSwept"
	EventExpirySet    = "ReclaimRecordExpirySet"
	EventTermsUpdated = "ReclaimTermsUpdated"
)

// DefaultMaxBatch bounds every loop the store runs in one call.
const DefaultMaxBatch = 100

// Errors (panics) the store raises.
const (
	ErrNotFound     = "owned: record not found"
	ErrNotOwner     = "owned: only the record's owner can do this"
	ErrNoModeration = "owned: these Deposit Terms do not allow moderation"
	ErrNoEviction   = "owned: these Deposit Terms do not allow eviction"
	ErrNoOwnerExp   = "owned: these Deposit Terms do not let owners set an expiry"
	ErrPastExpiry   = "owned: expiry must be in the future"
	ErrTermsVersion = "owned: new terms must use the next version number"
	ErrOwnerRelease = "owned: Deposit Terms must let owners release their own data"
	ErrAdminDelete  = "owned: this package never lets admins delete user data"
	ErrEmptyOwner   = "owned: owner address is empty"
	ErrBadMax       = "owned: max must be between 1 and DefaultMaxBatch"
)

// Record is one piece of user data and the facts about who paid for it.
type Record struct {
	ID           string
	Key          string // optional realm-defined key (e.g. a profile field name)
	Owner        address
	Value        any
	EstBytes     int64 // estimated bytes this record holds in storage
	Created      int64 // unix seconds (int64 is far cheaper to store than time.Time)
	Expires      int64 // unix seconds, 0 = never
	Evicted      int64 // unix seconds, 0 = not evicted
	TermsVersion int   // terms this record was written under (immutable)
	Hidden       bool
	HiddenBy     address
	HiddenReason string
}

// CreatedAt returns the creation time.
func (r *Record) CreatedAt() time.Time { return unixTime(r.Created) }

// ExpiresAt returns the expiry time (zero = never).
func (r *Record) ExpiresAt() time.Time { return unixTime(r.Expires) }

// EvictedAt returns the eviction time (zero = not evicted).
func (r *Record) EvictedAt() time.Time { return unixTime(r.Evicted) }

// IsEvicted reports whether a moderator evicted the record.
func (r *Record) IsEvicted() bool { return r.Evicted != 0 }

func unixTime(u int64) time.Time {
	if u == 0 {
		return time.Time{}
	}
	return time.Unix(u, 0)
}

// RecordInfo is the public, value-only view of a record.
type RecordInfo struct {
	ID           string
	Key          string
	Owner        address
	EstBytes     int64
	CreatedAt    time.Time
	ExpiresAt    time.Time
	TermsVersion int
	Hidden       bool
	Evicted      bool
	SweepableAt  time.Time // zero = never sweepable
}

// OwnedStore holds records keyed by id, indexed by owner and by sweep time.
type OwnedStore struct {
	records    *avl.Tree // id -> *Record
	byOwner    *avl.Tree // owner + "/" + id -> est bytes (flat index; each avl node costs ~1 KB on chain)
	sweepable  *avl.Tree // sweepKey(at, id) -> id
	owners     int       // distinct owners
	nextID    uint64
	history   []terms.Terms // history[v-1] is version v
	liveBytes int64
}

// New creates a store with the given Deposit Terms (version 1 if unset).
func New(t terms.Terms) *OwnedStore {
	if t.Version == 0 {
		t.Version = 1
	}
	mustAccept(t)
	return &OwnedStore{
		records:    avl.NewTree(),
		byOwner:    avl.NewTree(),
		sweepable:  avl.NewTree(),
		history:    []terms.Terms{t},
	}
}

func mustAccept(t terms.Terms) {
	if err := t.Validate(); err != nil {
		panic(err.Error())
	}
	if !t.OwnerCanRelease {
		panic(ErrOwnerRelease)
	}
	if t.AdminCanDelete {
		panic(ErrAdminDelete)
	}
}

// ---------------------------------------------------------------- terms

// Terms returns the current Deposit Terms.
func (s *OwnedStore) Terms() terms.Terms { return s.history[len(s.history)-1] }

// TermsAt returns the terms of a given version.
func (s *OwnedStore) TermsAt(version int) (terms.Terms, bool) {
	if version < 1 || version > len(s.history) {
		return terms.Terms{}, false
	}
	return s.history[version-1], true
}

// TermsHistory returns every version, oldest first.
func (s *OwnedStore) TermsHistory() []terms.Terms {
	out := make([]terms.Terms, len(s.history))
	copy(out, s.history)
	return out
}

// SetTerms publishes a new version for future records. Existing records keep
// the version they were written under. The calling realm decides who may call it.
func (s *OwnedStore) SetTerms(t terms.Terms) {
	if t.Version != len(s.history)+1 {
		panic(ErrTermsVersion)
	}
	mustAccept(t)
	s.history = append(s.history, t)
	chain.Emit(EventTermsUpdated, "version", strconv.Itoa(t.Version), "terms", t.Encode())
}

// ---------------------------------------------------------------- write path

// Put stores value as a new record owned by owner, who pays its deposit.
func (s *OwnedStore) Put(owner address, key string, value any) string {
	if owner == "" {
		panic(ErrEmptyOwner)
	}
	t := s.Terms()
	now := time.Now()
	s.nextID++
	id := padID(s.nextID)
	r := &Record{
		ID:           id,
		Key:          key,
		Owner:        owner,
		Value:        value,
		Created:      now.Unix(),
		TermsVersion: t.Version,
	}
	if t.Expiry == terms.ExpiryFixed {
		r.Expires = now.Add(t.DefaultTTL).Unix()
	}
	r.EstBytes = estimate(r)
	s.records.Set(id, r)
	s.ownerAdd(owner, id, r.EstBytes)
	s.liveBytes += r.EstBytes
	s.indexSweep(r)
	chain.Emit(EventPut,
		"id", id,
		"owner", owner.String(),
		"key", key,
		"est_bytes", strconv.FormatInt(r.EstBytes, 10),
		"terms_version", strconv.Itoa(r.TermsVersion),
	)
	return id
}

// Update replaces the value of a record. Only the owner may update.
func (s *OwnedStore) Update(caller address, id string, value any) {
	r := s.mustGet(id)
	if r.Owner != caller {
		panic(ErrNotOwner)
	}
	old := r.EstBytes
	r.Value = value
	r.EstBytes = estimate(r)
	s.ownerBytesSet(r.Owner, id, r.EstBytes)
	s.liveBytes += r.EstBytes - old
	chain.Emit(EventUpdated,
		"id", id,
		"owner", caller.String(),
		"est_bytes", strconv.FormatInt(r.EstBytes, 10),
		"est_bytes_delta", strconv.FormatInt(r.EstBytes-old, 10),
	)
}

// ---------------------------------------------------------------- release (owner signs, owner refunded)

// Release deletes a record. Only the owner may release, so the chain refunds the owner.
// Hidden and evicted records can always be released by their owner.
func (s *OwnedStore) Release(caller address, id string) {
	r := s.mustGet(id)
	if r.Owner != caller {
		panic(ErrNotOwner)
	}
	s.remove(r)
	chain.Emit(EventReleased,
		"id", id,
		"owner", r.Owner.String(),
		"by", caller.String(),
		"est_bytes", strconv.FormatInt(r.EstBytes, 10),
	)
}

// ReleaseN releases up to max of the caller's records. Returns how many were
// released and their estimated bytes.
func (s *OwnedStore) ReleaseN(caller address, max int) (int, int64) {
	if max < 1 || max > DefaultMaxBatch {
		panic(ErrBadMax)
	}
	ids := s.ownerIDs(caller, 0, max)
	var bytes int64
	for _, id := range ids {
		r := s.mustGet(id)
		bytes += r.EstBytes
		s.Release(caller, id)
	}
	return len(ids), bytes
}

// ReleaseAll releases up to DefaultMaxBatch of the caller's records. Call again
// while it returns DefaultMaxBatch.
func (s *OwnedStore) ReleaseAll(caller address) int {
	n, _ := s.ReleaseN(caller, DefaultMaxBatch)
	return n
}

// ---------------------------------------------------------------- moderation (never frees bytes)

// Hide hides a record from Render. Bytes stay, the owner can still release.
// The calling realm decides who counts as a moderator.
func (s *OwnedStore) Hide(moderator address, id string, reason string) {
	r := s.mustGet(id)
	if s.termsOf(r).ModerationMode == terms.ModerationNone {
		panic(ErrNoModeration)
	}
	r.Hidden = true
	r.HiddenBy = moderator
	r.HiddenReason = clip(reason, 280)
	chain.Emit(EventHidden, "id", id, "owner", r.Owner.String(), "by", moderator.String(), "reason", r.HiddenReason)
}

// Unhide reverses Hide (not an eviction).
func (s *OwnedStore) Unhide(moderator address, id string) {
	r := s.mustGet(id)
	if s.termsOf(r).ModerationMode == terms.ModerationNone {
		panic(ErrNoModeration)
	}
	r.Hidden = false
	r.HiddenBy = ""
	r.HiddenReason = ""
	chain.Emit(EventUnhidden, "id", id, "owner", r.Owner.String(), "by", moderator.String())
}

// Evict hides a record and starts the owner's release window. Only allowed when
// the record's terms use evict-owner-release. After the window, the record either
// stays hidden (owner can still release) or, if the terms allow sweeping, becomes
// sweepable as a disclosed cleanup reward.
func (s *OwnedStore) Evict(moderator address, id string, reason string) {
	r := s.mustGet(id)
	t := s.termsOf(r)
	if t.ModerationMode != terms.ModerationEvict {
		panic(ErrNoEviction)
	}
	s.unindexSweep(r)
	r.Hidden = true
	r.HiddenBy = moderator
	r.HiddenReason = clip(reason, 280)
	r.Evicted = time.Now().Unix()
	s.indexSweep(r)
	chain.Emit(EventEvicted,
		"id", id,
		"owner", r.Owner.String(),
		"by", moderator.String(),
		"reason", r.HiddenReason,
		"window_ends", strconv.FormatInt(r.EvictedAt().Add(t.EvictionWindow).Unix(), 10),
	)
}

// IsHidden reports whether a record is hidden (or doesn't exist).
func (s *OwnedStore) IsHidden(id string) bool {
	r, ok := s.get(id)
	return !ok || r.Hidden
}

// ---------------------------------------------------------------- expiry and sweep

// SetExpiry lets the owner set an expiry, if the record's terms allow it.
func (s *OwnedStore) SetExpiry(caller address, id string, at time.Time) {
	r := s.mustGet(id)
	if r.Owner != caller {
		panic(ErrNotOwner)
	}
	if s.termsOf(r).Expiry != terms.ExpiryOwnerSet {
		panic(ErrNoOwnerExp)
	}
	if !at.After(time.Now()) {
		panic(ErrPastExpiry)
	}
	s.unindexSweep(r)
	r.Expires = at.Unix()
	s.indexSweep(r)
	chain.Emit(EventExpirySet, "id", id, "owner", caller.String(), "expires_at", strconv.FormatInt(at.Unix(), 10))
}

// SweepableAt returns when a record becomes sweepable (zero = never).
func (s *OwnedStore) SweepableAt(r *Record) time.Time {
	t := s.termsOf(r)
	if !t.SweepAllowed {
		return time.Time{}
	}
	var at time.Time
	if r.Expires != 0 {
		at = r.ExpiresAt().Add(t.GracePeriod)
	}
	if r.IsEvicted() {
		ev := r.EvictedAt().Add(t.EvictionWindow)
		if at.IsZero() || ev.Before(at) {
			at = ev
		}
	}
	return at
}

// Sweep frees up to max records that are past their sweep time. The sweeper
// signs, so the sweeper receives the refund: this is only possible when the
// record's terms (shown to its owner before writing) say SweepAllowed.
func (s *OwnedStore) Sweep(caller address, max int) int {
	if max < 1 || max > DefaultMaxBatch {
		panic(ErrBadMax)
	}
	now := time.Now()
	end := sweepKey(now.Add(time.Second), "")
	var due []string
	s.sweepable.Iterate("", end, func(_ string, v any) bool {
		due = append(due, v.(string))
		return len(due) >= max
	})
	n := 0
	for _, id := range due {
		r, ok := s.get(id)
		if !ok {
			continue
		}
		at := s.SweepableAt(r)
		if at.IsZero() || at.After(now) {
			continue
		}
		s.remove(r)
		n++
		chain.Emit(EventSwept,
			"id", id,
			"owner", r.Owner.String(),
			"by", caller.String(),
			"est_bytes", strconv.FormatInt(r.EstBytes, 10),
		)
	}
	return n
}

// ---------------------------------------------------------------- introspection

// Get returns a copy of a record.
func (s *OwnedStore) Get(id string) (Record, bool) {
	r, ok := s.get(id)
	if !ok {
		return Record{}, false
	}
	return *r, true
}

// Info returns the public view of a record.
func (s *OwnedStore) Info(id string) (RecordInfo, bool) {
	r, ok := s.get(id)
	if !ok {
		return RecordInfo{}, false
	}
	return s.info(r), true
}

// OwnedBy lists an owner's records (page is 0-based; size is capped at DefaultMaxBatch).
func (s *OwnedStore) OwnedBy(owner address, page, size int) []RecordInfo {
	if size < 1 || size > DefaultMaxBatch {
		size = DefaultMaxBatch
	}
	if page < 0 {
		page = 0
	}
	ids := s.ownerIDs(owner, page*size, size)
	out := make([]RecordInfo, 0, len(ids))
	for _, id := range ids {
		if r, ok := s.get(id); ok {
			out = append(out, s.info(r))
		}
	}
	return out
}

// MaxOwnerScan bounds per-owner scans (counts and byte totals are computed,
// not stored, because every stored counter would cost its owner ~1 KB of deposit).
const MaxOwnerScan = 10000

// CountOwnedBy returns how many records an owner holds (capped at MaxOwnerScan).
func (s *OwnedStore) CountOwnedBy(owner address) int {
	n, _ := s.ownerTotals(owner)
	return n
}

// EstimatedBytes returns the estimated bytes an owner holds.
func (s *OwnedStore) EstimatedBytes(owner address) int64 {
	_, b := s.ownerTotals(owner)
	return b
}

func (s *OwnedStore) ownerTotals(owner address) (int, int64) {
	k := owner.String()
	n := 0
	var b int64
	s.byOwner.Iterate(k+"/", k+"0", func(_ string, v any) bool {
		n++
		b += v.(int64)
		return n >= MaxOwnerScan
	})
	return n, b
}

// Size returns the number of live records.
func (s *OwnedStore) Size() int { return s.records.Size() }

// LiveBytes returns the estimated bytes of all live records.
func (s *OwnedStore) LiveBytes() int64 { return s.liveBytes }

// Owners returns the number of distinct owners.
func (s *OwnedStore) Owners() int { return s.owners }

// Iterate walks records newest-first. Hidden records are skipped unless includeHidden.
func (s *OwnedStore) Iterate(offset, limit int, includeHidden bool, cb func(r Record) bool) {
	if limit < 1 || limit > DefaultMaxBatch {
		limit = DefaultMaxBatch
	}
	skipped, seen := 0, 0
	s.records.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Record)
		if r.Hidden && !includeHidden {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		seen++
		if cb(*r) {
			return true
		}
		return seen >= limit
	})
}

// ---------------------------------------------------------------- internals

func (s *OwnedStore) get(id string) (*Record, bool) {
	v := s.records.Get(id)
	ok := v != nil
	if !ok {
		return nil, false
	}
	return v.(*Record), true
}

func (s *OwnedStore) mustGet(id string) *Record {
	r, ok := s.get(id)
	if !ok {
		panic(ErrNotFound)
	}
	return r
}

func (s *OwnedStore) termsOf(r *Record) terms.Terms {
	t, _ := s.TermsAt(r.TermsVersion)
	return t
}

func (s *OwnedStore) info(r *Record) RecordInfo {
	return RecordInfo{
		ID:           r.ID,
		Key:          r.Key,
		Owner:        r.Owner,
		EstBytes:     r.EstBytes,
		CreatedAt:    r.CreatedAt(),
		ExpiresAt:    r.ExpiresAt(),
		TermsVersion: r.TermsVersion,
		Hidden:       r.Hidden,
		Evicted:      r.IsEvicted(),
		SweepableAt:  s.SweepableAt(r),
	}
}

func (s *OwnedStore) remove(r *Record) {
	s.unindexSweep(r)
	s.records.Remove(r.ID)
	s.ownerRemove(r.Owner, r.ID, r.EstBytes)
	s.liveBytes -= r.EstBytes
}

func (s *OwnedStore) ownerAdd(a address, id string, bytes int64) {
	k := a.String()
	if !s.hasAny(k) {
		s.owners++
	}
	s.byOwner.Set(k+"/"+id, bytes)
}

func (s *OwnedStore) ownerBytesSet(a address, id string, bytes int64) {
	s.byOwner.Set(a.String()+"/"+id, bytes)
}

func (s *OwnedStore) ownerRemove(a address, id string, bytes int64) {
	k := a.String()
	if _, ok := s.byOwner.Remove(k + "/" + id); ok && !s.hasAny(k) {
		s.owners--
	}
}

func (s *OwnedStore) hasAny(ownerKey string) bool {
	found := false
	s.byOwner.Iterate(ownerKey+"/", ownerKey+"0", func(string, any) bool {
		found = true
		return true
	})
	return found
}

// ownerIDs lists an owner's record ids in id order. "/" + 1 == "0", so the
// range [owner/, owner0) covers exactly this owner's keys.
func (s *OwnedStore) ownerIDs(a address, offset, limit int) []string {
	k := a.String()
	prefix := k + "/"
	var ids []string
	skipped := 0
	s.byOwner.Iterate(prefix, k+"0", func(key string, _ any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		ids = append(ids, key[len(prefix):])
		return len(ids) >= limit
	})
	return ids
}

func (s *OwnedStore) indexSweep(r *Record) {
	if at := s.SweepableAt(r); !at.IsZero() {
		s.sweepable.Set(sweepKey(at, r.ID), r.ID)
	}
}

func (s *OwnedStore) unindexSweep(r *Record) {
	if at := s.SweepableAt(r); !at.IsZero() {
		s.sweepable.Remove(sweepKey(at, r.ID))
	}
}

func sweepKey(at time.Time, id string) string {
	u := at.Unix()
	if u < 0 {
		u = 0
	}
	k := strconv.FormatInt(u, 10)
	for len(k) < 20 {
		k = "0" + k
	}
	return k + ":" + id
}

// padID formats sequential ids so they sort chronologically ("0000001").
func padID(n uint64) string {
	k := strconv.FormatUint(n, 10)
	for len(k) < 7 {
		k = "0" + k
	}
	return k
}

// estimate models what one record costs on chain: its node in records, its
// node in byOwner, and the Record object (calibrated in p/reclaim/size).
func estimate(r *Record) int64 {
	return size.AvlEntry(r.ID, 0) +
		size.AvlEntry(r.Owner.String()+"/"+r.ID, size.NumberSize) +
		size.ObjectOverhead +
		size.String(r.Key) +
		size.Of(r.Value)
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
