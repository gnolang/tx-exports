package graph

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
)

// Private affinity: a declaration that stays hidden until it is answered.
//
// Every edge is public, so a one-sided crush is visible to everyone. A
// private declaration is a COMMITMENT instead: an opaque tag stored under its
// author, which says nothing about whom it is for or how strong it is to
// anyone who does not hold the pair's key. The other person answers it with
// Reveal: they open the commitment, which only they (and its author) can,
// and sign their own side of the pair in the same call. Both edges appear,
// and from then on the pair is an ordinary mutual edge that Mutual, Suggest,
// clusters and matches see. Before that, none of them sees anything.
//
// Three hashes, each a domain-separated sha256 in lowercase hex:
//
//	pair = sha256("affinity/pair/v0\n" scope "\n" lo "\n" hi "\n" X25519(mine, theirs))   off chain
//	dir  = sha256("affinity/dir/v0\n" pair "\n" from "\n" to)                             DirKey
//	tag  = sha256("affinity/commit/v0\n" scope "\n" from "\n" to "\n" weight "\n" dir)     CommitTag
//
// lo and hi are the two addresses in byte order, so the pair key binds both
// people and the scope, and a key published for one pair or one scope opens
// no other. X25519 is symmetric, so each side computes the same pair key
// from its own private key and the other's published one (SetPublicKey),
// without talking first; the contract never sees it.
//
// The DIRECTION key is what makes a refused Reveal harmless: a reveal sends
// only the other side's direction key, never the pair key and never the
// revealer's own, because the revealer's signature is their consent. So a
// Reveal that fails (the commitment was withdrawn a block before) opens at
// most the other side's commitments toward the revealer, which the revealer
// could read anyway; it never opens the revealer's.
//
// What this hides, and from whom, is in DESIGN.md under "Private affinity".
// In one line: outsiders learn that somebody committed, when, and how often,
// never toward whom or how much; the person a commitment is FOR can read it,
// and can make it public at the price of declaring back.
//
// Rows, beside the graph's own three:
//
//	c/<scope>/<from>/<tag>  -> "<height>"   one pending commitment
//	k//<addr>               -> "<64 hex>"   addr's published X25519 key, global

const (
	// MaxCommits is how many commitments one person may hold per scope. It
	// bounds the scan that counts them and the storage a person can park.
	MaxCommits = 16
	// CommitTTL is how many blocks a commitment stays revealable: about a
	// week at 3 s a block. After that anybody may Sweep it, and the signer of
	// the sweep collects its storage deposit.
	CommitTTL = 200000

	tCommit = "c/"
	tKey    = "k/"
)

// Commitment is one pending private declaration, as its author sees it.
type Commitment struct {
	Tag    string
	Height int64
}

func commitPrefix(scope string, from address) string {
	return tCommit + scope + "/" + from.String() + "/"
}

func commitKey(scope string, from address, tag string) string {
	return commitPrefix(scope, from) + tag
}

func pubKey(a address) string { return tKey + "/" + a.String() }

// isHex32 accepts exactly 64 lowercase hex digits: one spelling per value, so
// a tag or key compares as a string.
func isHex32(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func sum(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

// DirKey is the key of from's commitments toward to, from the pair's key (64
// lowercase hex). Pure, like CommitTag: compute it locally.
func DirKey(pair string, from, to address) string {
	return sum("affinity/dir/v0\n" + pair + "\n" + from.String() + "\n" + to.String())
}

// CommitTag is the tag from commits for to, at weight, under dir, from's
// direction key toward to (DirKey). It is pure: a client computes it before
// Commit, and the contract recomputes it at Reveal. Computing it through a
// node (vm/qeval) shows the key to that node's operator: compute it locally.
func CommitTag(scope string, from, to address, weight int, dir string) string {
	return sum("affinity/commit/v0\n" + scope + "\n" + from.String() + "\n" +
		to.String() + "\n" + strconv.Itoa(weight) + "\n" + dir)
}

// lowOrder lists the X25519 public keys that force an all-zero shared secret
// whatever the other private key (RFC 7748 section 6.1), each with and
// without the top bit, which X25519 ignores: 0, 1, the two points of order 8,
// p-1, p and p+1. Published, one of them would make every pair key with its
// owner computable by anybody. Checked against Go's crypto/ecdh, which
// refuses all fourteen.
var lowOrder = []string{
	"0000000000000000000000000000000000000000000000000000000000000000",
	"0100000000000000000000000000000000000000000000000000000000000000",
	"e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
	"5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
	"ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
	"edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
	"eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f",
}

func isLowOrder(key string) bool {
	// Clear the top bit of the last byte: its high hex digit loses 8.
	last := key[62]
	if last >= '8' && last <= '9' {
		last -= 8
	} else if last >= 'a' && last <= 'f' {
		last = "234567"[last-'a']
	}
	norm := key[:62] + string(last) + key[63:]
	for _, l := range lowOrder {
		if norm == l {
			return true
		}
	}
	return false
}

// SetPublicKey publishes from's X25519 public key (64 lowercase hex), the half
// others need to derive a pair key with from; "" removes it. A low-order key,
// which would make every pair key with from public, is refused; a client
// must still abort when a shared secret comes out all zero. Global: only a
// graph whose prefix is "" stores keys, and a child reads its parent's.
func (g *Graph) SetPublicKey(from address, key string) error {
	if g.prefix != "" {
		return errors.New("graph: public keys are global; only a graph with prefix \"\" stores them, a child reads its parent's")
	}
	if !ValidAddress(from) {
		return errors.New("graph: invalid address (lowercase bech32 only)")
	}
	if key == "" {
		_, err := g.kv.Delete(pubKey(from))
		return err
	}
	if !isHex32(key) {
		return errors.New("graph: a public key is 64 lowercase hex digits (32 bytes, X25519)")
	}
	if isLowOrder(key) {
		return errors.New("graph: a low-order X25519 key would make every pair key with you public")
	}
	return g.kv.Set(pubKey(from), key)
}

// Commit stores a private declaration by from in scope, at block height.
// Committing a tag again renews it. Expired commitments of from's own in this
// scope are deleted on the way, so a full list frees itself as it ages.
//
// Nothing here can tell a real tag from 64 random hex digits, and that is
// on purpose: a decoy is as good as a declaration to anybody watching, so a
// person's commitment count is only an upper bound on their crushes.
func (g *Graph) Commit(scope string, from address, tag string, height int64) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	if !ValidAddress(from) {
		return errors.New("graph: invalid address (lowercase bech32 only)")
	}
	if !isHex32(tag) {
		return errors.New("graph: a commitment tag is 64 lowercase hex digits (CommitTag)")
	}
	// Only Commit adds a row, never past MaxCommits live ones, and it clears
	// the stale ones it sees, so this scan reads at most MaxCommits rows.
	live, stale, renew := 0, []string{}, false
	start, end := prefixRange(commitPrefix(scope, from))
	g.kv.Iterate(start, end, func(k, raw string) bool {
		if lastSegment(k).String() == tag {
			renew = true
		} else if expired(raw, height) {
			stale = append(stale, k)
		} else {
			live++
		}
		return false
	})
	if !renew && live >= MaxCommits {
		return errors.New("graph: " + strconv.Itoa(MaxCommits) +
			" commitments already pending in this scope; withdraw one or wait for one to expire")
	}
	for _, k := range stale {
		if _, err := g.kv.Delete(k); err != nil {
			return err
		}
	}
	return g.kv.Set(commitKey(scope, from, tag), strconv.FormatInt(height, 10))
}

func expired(raw string, height int64) bool {
	h, _ := strconv.ParseInt(raw, 10, 64)
	return height > h+CommitTTL
}

// Withdraw deletes one of from's own commitments.
func (g *Graph) Withdraw(scope string, from address, tag string) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	k := commitKey(scope, from, tag)
	if _, ok := g.kv.Get(k); !ok || !isHex32(tag) {
		return errors.New("graph: no such commitment")
	}
	_, err := g.kv.Delete(k)
	return err
}

// Sweep deletes somebody's commitment once it has expired. Anybody may: the
// row says nothing, its author let it lapse, and the storage deposit it frees
// goes to whoever signs the transaction (measured, DESIGN.md), which is the
// incentive to clean up and the reason to Withdraw your own in time.
func (g *Graph) Sweep(scope string, owner address, tag string, height int64) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	if !ValidAddress(owner) || !isHex32(tag) {
		return errors.New("graph: no such commitment")
	}
	k := commitKey(scope, owner, tag)
	raw, ok := g.kv.Get(k)
	if !ok {
		return errors.New("graph: no such commitment")
	}
	if !expired(raw, height) {
		h, _ := strconv.ParseInt(raw, 10, 64)
		return errors.New("graph: this commitment is revealable until block " + strconv.FormatInt(h+CommitTTL, 10))
	}
	_, err := g.kv.Delete(k)
	return err
}

// Revealed is what a reveal wrote: the edges it set (a side that already had a
// public edge for the other keeps it, and gets none), with what each changed.
type Revealed struct {
	Edges   []affinity.Edge
	Changes []Change
}

// Reveal answers to's commitment toward from: from signs and reveals. dir is
// to's direction key toward from (DirKey(pair, to, from)), toW the weight to
// committed (from finds it by trying 1..100 against to's rows, which is cheap
// with the key and impossible without it), fromW from's own answer, 1..100.
//
// It checks that CommitTag(scope, to, from, toW, dir) is a live commitment of
// to's, deletes it, and sets both edges at this height: to's at toW, from's at
// fromW. Writing to's edge in from's transaction is the one place a write is
// not the caller's own: to stored that tag under its own address, and nobody
// else could have. from needs no commitment: its signature is its consent. A
// commitment from made toward to stays, opaque, until from withdraws it, so a
// client withdraws it in the same transaction (the realm's Reveal takes it).
//
// A public edge wins over a commitment: a side that already declared
// something public about the other keeps it, and a public veto (negative) on
// either side refuses the reveal altogether. A client checks all of this
// locally before it broadcasts, never through a simulation on a node: a
// refused transaction is still on chain, arguments included, and a refused
// reveal shows to's commitments toward from to anybody.
func (g *Graph) Reveal(scope string, from, to address, dir string, toW, fromW int, height int64) (Revealed, error) {
	if err := g.checkScope(scope); err != nil {
		return Revealed{}, err
	}
	if err := checkPair(from, to); err != nil {
		return Revealed{}, err
	}
	if !isHex32(dir) {
		return Revealed{}, errors.New("graph: a direction key is 64 lowercase hex digits (DirKey)")
	}
	if fromW < 1 || fromW > affinity.MaxWeight || toW < 1 || toW > affinity.MaxWeight {
		return Revealed{}, errors.New("graph: a private declaration is an affinity, 1..100; a veto is public")
	}
	tk := commitKey(scope, to, CommitTag(scope, to, from, toW, dir))
	raw, ok := g.kv.Get(tk)
	if !ok {
		return Revealed{}, errors.New("graph: no matching commitment of theirs, or not at that weight")
	}
	if expired(raw, height) {
		return Revealed{}, errors.New("graph: their commitment has expired")
	}
	v := g.read()
	fe, fHas := v.edge(scope, from, to)
	te, tHas := v.edge(scope, to, from)
	if (fHas && fe.w < 0) || (tHas && te.w < 0) {
		return Revealed{}, errors.New("graph: a public veto stands between these two; the reveal is refused")
	}
	// Checked before anything is written, so a refusal leaves the
	// commitment in place even outside a reverting transaction.
	if (!fHas && v.person(scope, from).deg >= MaxOut) || (!tHas && v.person(scope, to).deg >= MaxOut) {
		return Revealed{}, errors.New("graph: one side already declared " + strconv.Itoa(MaxOut) +
			" edges in this scope; the reveal would not fit")
	}
	if _, err := g.kv.Delete(tk); err != nil {
		return Revealed{}, err
	}
	var out Revealed
	sides := []struct {
		a, b address
		w    int
		has  bool
	}{{to, from, toW, tHas}, {from, to, fromW, fHas}}
	for _, s := range sides {
		if s.has {
			continue
		}
		ch, err := g.Set(scope, s.a, s.b, s.w, height)
		if err != nil {
			return Revealed{}, err
		}
		out.Edges = append(out.Edges, affinity.Edge{From: s.a, To: s.b, Weight: s.w, Height: height, Scope: scope})
		out.Changes = append(out.Changes, ch)
	}
	return out, nil
}

// Commitments lists owner's pending commitments in scope, expired ones
// included (Sweep takes those), in tag order: at most MaxCommits.
func (v View) Commitments(scope string, owner address) []Commitment {
	var out []Commitment
	start, end := prefixRange(commitPrefix(scope, owner))
	v.kv.Iterate(start, end, func(k, raw string) bool {
		h, _ := strconv.ParseInt(raw, 10, 64)
		out = append(out, Commitment{Tag: lastSegment(k).String(), Height: h})
		return len(out) >= MaxCommits
	})
	return out
}

// PublicKey is a's published X25519 key, if any.
func (v View) PublicKey(a address) (string, bool) {
	return v.kv.Get(pubKey(a))
}

func (g *Graph) Commitments(scope string, owner address) []Commitment {
	return g.read().Commitments(scope, owner)
}
func (g *Graph) PublicKey(a address) (string, bool) { return g.read().PublicKey(a) }
