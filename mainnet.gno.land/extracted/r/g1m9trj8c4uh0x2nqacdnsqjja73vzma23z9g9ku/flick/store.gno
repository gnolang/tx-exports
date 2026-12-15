package flick

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Storage layout.
//
// Every byte a transaction adds to realm state is paid for by its signer as a
// storage deposit (100 ugnot per byte). A plain avl.Tree entry costs about
// 1-3 KB because each entry adds several persisted objects (nodes, value
// struct). Flick keeps records as compact strings inside small bucket maps,
// so a new envelope costs only its own few hundred bytes and each write
// rewrites a single small bucket. When a record is deleted, its bytes are
// refunded to the transaction that deleted it.

// store is a string -> string map split into buckets.
type store struct {
	buckets avl.Tree // bucket key -> *bucket
	size    int
}

type bucket struct {
	m map[string]string
}

func (s *store) get(bk, k string) (string, bool) {
	v := s.buckets.Get(bk)
	if v == nil {
		return "", false
	}
	val, ok := v.(*bucket).m[k]
	return val, ok
}

func (s *store) set(bk, k, val string) {
	var b *bucket
	if v := s.buckets.Get(bk); v != nil {
		b = v.(*bucket)
	} else {
		b = &bucket{m: map[string]string{}}
		s.buckets.Set(bk, b)
	}
	if _, ok := b.m[k]; !ok {
		s.size++
	}
	b.m[k] = val
}

// remove deletes k. An emptied bucket is deleted only if dropEmpty is set:
// hash stores have a fixed number of buckets, so keeping them means each
// bucket's one-time cost (~3 KB of deposit) is paid once, not again every
// time traffic refills it.
func (s *store) remove(bk, k string, dropEmpty bool) bool {
	v := s.buckets.Get(bk)
	if v == nil {
		return false
	}
	b := v.(*bucket)
	if _, ok := b.m[k]; !ok {
		return false
	}
	delete(b.m, k)
	s.size--
	if dropEmpty && len(b.m) == 0 {
		s.buckets.Remove(bk)
	}
	return true
}

// hashStore buckets keys by their sha256: 16 buckets by default (64 for
// bindings), which are never deleted once created.
type hashStore struct {
	s       store
	pruneAt int // rotating start for setPruning scans
	n       int // number of buckets: 16 when zero; bindings (which only grow) use 64
}

// maxPruneScan bounds the cleanup work done by one write.
const maxPruneScan = 16

// setPruning stores k=v after inspecting up to maxPruneScan entries of the
// same bucket and deleting those for which stale returns true. Map iteration
// follows insertion order, so the oldest records are inspected first. Stores
// that anyone can grow (intents, payments) use it so buckets stay small and
// writes stay cheap; the freed storage deposit goes to the writer. Records
// of these stores start with their unix timestamp (see leadingInt).
func (h *hashStore) setPruning(k, v string, stale func(v string) bool) {
	bk := h.bucketOf(k)
	if b := h.s.buckets.Get(bk); b != nil {
		m := b.(*bucket).m
		// Start at a rotating offset so that entries kept fresh at the front
		// of the map can't stall pruning of the rest.
		start := 0
		if len(m) > maxPruneScan {
			start = h.pruneAt % len(m)
		}
		h.pruneAt += maxPruneScan
		old := []string{}
		i, seen := 0, 0
		for key, val := range m {
			if i < start {
				i++
				continue
			}
			if seen >= maxPruneScan {
				break
			}
			seen++
			if key != k && stale(val) {
				old = append(old, key)
			}
		}
		for _, key := range old {
			h.s.remove(bk, key, false)
		}
	}
	h.s.set(bk, k, v)
}

// leadingInt parses the integer before the first "|" of a record.
func leadingInt(s string) int64 {
	i := strings.IndexByte(s, '|')
	if i < 0 {
		i = len(s)
	}
	return atoi(s[:i])
}

func hashBucket(k string) string {
	h := sha256.Sum256([]byte(k))
	return hex.EncodeToString(h[:1])[:1]
}

func (h *hashStore) bucketOf(k string) string {
	if h.n <= 16 {
		return hashBucket(k)
	}
	sum := sha256.Sum256([]byte(k))
	return itoa(int64(sum[0]) % int64(h.n))
}

func (h *hashStore) get(k string) (string, bool) { return h.s.get(h.bucketOf(k), k) }
func (h *hashStore) has(k string) bool           { _, ok := h.get(k); return ok }
func (h *hashStore) set(k, v string)             { h.s.set(h.bucketOf(k), k, v) }
func (h *hashStore) remove(k string) bool        { return h.s.remove(h.bucketOf(k), k, false) }
func (h *hashStore) size() int                   { return h.s.size }

// envStore keeps envelopes in buckets of 16 consecutive ids, so listing in
// id order is cheap.
type envStore struct{ s store }

const envBucketSize = 16

func envBucket(id int64) string { return idKey(id / envBucketSize) }

func (e *envStore) get(id int64) *Envelope {
	v, ok := e.s.get(envBucket(id), itoa(id))
	if !ok {
		return nil
	}
	return decodeEnvelope(id, v)
}

func (e *envStore) set(env *Envelope)    { e.s.set(envBucket(env.ID), itoa(env.ID), encodeEnvelope(env)) }
func (e *envStore) remove(id int64) bool { return e.s.remove(envBucket(id), itoa(id), true) }
func (e *envStore) size() int            { return e.s.size }

// each calls fn for envelopes with id > afterID in id order until fn
// returns true.
func (e *envStore) each(afterID int64, fn func(env *Envelope) bool) {
	e.s.buckets.Iterate(envBucket(afterID+1), "", func(_ string, v any) bool {
		b := v.(*bucket)
		ids := []int64{}
		for k := range b.m {
			id := atoi(k)
			if id > afterID {
				ids = append(ids, id)
			}
		}
		sortIDs(ids)
		for _, id := range ids {
			if fn(decodeEnvelope(id, b.m[itoa(id)])) {
				return true
			}
		}
		return false
	})
}

// Record encodings. Fields are joined by "|"; only the last field (memo)
// may contain "|", so it is split with SplitN.

func encodeEnvelope(env *Envelope) string {
	return env.Kind + "|" + env.Sender.String() + "|" + itoa(env.Amount) + "|" + itoa(env.Fee) + "|" +
		itoa(env.Created) + "|" + itoa(env.Expires) + "|" + env.Key + "|" + env.Memo
}

func decodeEnvelope(id int64, s string) *Envelope {
	f := strings.SplitN(s, "|", 8)
	return &Envelope{
		ID:      id,
		Kind:    f[0],
		Sender:  address(f[1]),
		Amount:  atoi(f[2]),
		Fee:     atoi(f[3]),
		Created: atoi(f[4]),
		Expires: atoi(f[5]),
		Key:     f[6],
		Memo:    f[7],
	}
}

// Id lists are stored as "1,2,3" and edited as strings: cheap even for the
// longest lists (100 ids).

func countIDs(s string) int {
	if s == "" {
		return 0
	}
	return strings.Count(s, ",") + 1
}

func addID(s string, id int64) string {
	if s == "" {
		return itoa(id)
	}
	return s + "," + itoa(id)
}

func removeID(s string, id int64) string {
	t := "," + s + ","
	i := strings.Index(t, ","+itoa(id)+",")
	if i < 0 {
		return s
	}
	t = t[:i] + t[i+len(itoa(id))+1:]
	return strings.Trim(t, ",")
}

// id lists: "1,2,3".
func decodeIDs(s string) []int64 {
	if s == "" {
		return []int64{}
	}
	parts := strings.Split(s, ",")
	ids := make([]int64, len(parts))
	for i, p := range parts {
		ids[i] = atoi(p)
	}
	return ids
}

// pending: "<total>;<ids>"
func decodePending(s string) *pendingList {
	i := strings.Index(s, ";")
	return &pendingList{Total: atoi(s[:i]), IDs: decodeIDs(s[i+1:])}
}

func encodeIntent(in Intent) string {
	return itoa(in.At) + "|" + in.Sender.String() + "|" + in.Handle + "|" + itoa(in.Amount) + "|" + itoa(in.EnvelopeID)
}

func decodeIntent(s string) Intent {
	f := strings.Split(s, "|")
	return Intent{At: atoi(f[0]), Sender: address(f[1]), Handle: f[2], Amount: atoi(f[3]), EnvelopeID: atoi(f[4])}
}

func encodePayment(p Payment) string {
	return itoa(p.LastAt) + "|" + itoa(p.Total) + "|" + itoa(p.Count) + "|" + p.LastPayer.String()
}

func decodePayment(s string) Payment {
	f := strings.Split(s, "|")
	return Payment{LastAt: atoi(f[0]), Total: atoi(f[1]), Count: atoi(f[2]), LastPayer: address(f[3])}
}

// sortIDs sorts a short id slice in place (insertion sort; envelope buckets
// hold at most envBucketSize = 16 ids).
func sortIDs(ids []int64) {
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && ids[j] < ids[j-1]; j-- {
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}
}
