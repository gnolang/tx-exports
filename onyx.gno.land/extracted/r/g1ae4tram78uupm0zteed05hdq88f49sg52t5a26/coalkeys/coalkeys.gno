// Package coalkeys registers new public keys under a coalseal seal.
//
// An account with a FINAL seal in coalseal signs, with ONE one-time Lamport key, a batch of 1 to 128 key
// entries "<algo>:<length>:<sha256 hex>:<keccak256 hex>". Only the digests go on chain, so the cost does
// not depend on the key size. Anyone may submit; the signature is the authority. The realm holds no coins,
// has no owner and no admin function. The signed payload carries the batch number, so a signature is
// useless for any other batch, and Revoke signs a different payload.
package coalkeys

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/keccak256"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

const (
	realmPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalkeys"
	maxBatch  = 128
	maxKeyLen = 1000000
	maxAlgo   = 32
	maxEntry  = maxAlgo + 1 + 7 + 1 + 64 + 1 + 64 // longest valid entry
	pageSize  = 10
	maxLive   = 16 // live batches per account; bounds what IsRegistered costs a realm that asks
)

type batch struct {
	entries             string
	height, epoch, leaf int64
	revoked             bool
}

// acct is the index of one account: how many batches it ever registered, and which are live.
// Keys have no index of their own: 64 entries cost about 1 GNOT of storage deposit as one string, and
// about 16 GNOT with a tree node per key.
type acct struct {
	n    int64   // batches registered, revoked ones included
	live []int64 // numbers of the live batches, oldest first, at most maxLive
	keys int64   // entries in the live batches (a key listed in two batches counts twice)
}

var (
	batches  = avl.NewTree() // addr|n -> *batch
	accts    = avl.NewTree() // addr -> *acct
	nBatches int64           // all accounts
	nRevoked int64
	nLive    int64 // entries in live batches, all accounts
)

func i(n int64) string { return strconv.FormatInt(n, 10) }

func bkey(addr address, n int64) string { return string(addr) + "|" + i(n) }

func get(addr address) *acct {
	if v := accts.Get(string(addr)); v != nil {
		return v.(*acct)
	}
	return nil
}

// noCoins: the realm takes no coins. Applies to direct user calls only (a realm that calls in may forward).
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins: send none")
	}
}

// ---------------------------------------------------------------- entry format

func isLowerHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for j := 0; j < 64; j++ {
		c := s[j]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func validAlgo(a string) bool {
	if len(a) < 1 || len(a) > maxAlgo {
		return false
	}
	for j := 0; j < len(a); j++ {
		c := a[j]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

// num parses a canonical decimal: 1 to 9 digits, no sign, no leading zero.
func num(s string) (int64, bool) {
	if len(s) < 1 || len(s) > 9 || s[0] == '0' {
		return 0, false
	}
	var v int64
	for j := 0; j < len(s); j++ {
		if s[j] < '0' || s[j] > '9' {
			return 0, false
		}
		v = v*10 + int64(s[j]-'0')
	}
	return v, true
}

func validEntry(e string) bool {
	if len(e) > maxEntry {
		return false
	}
	p := strings.Split(e, ":")
	if len(p) != 4 || !validAlgo(p[0]) || !isLowerHex64(p[2]) || !isLowerHex64(p[3]) {
		return false
	}
	l, ok := num(p[1])
	return ok && l <= maxKeyLen
}

// parse checks a whole batch and returns its entries. Any problem panics.
func parse(entries string) []string {
	if len(entries) == 0 || len(entries) > maxBatch*(maxEntry+1) {
		panic("entries: a batch is 1 to 128 entries")
	}
	list := strings.Split(entries, "\n")
	if len(list) > maxBatch {
		panic("entries: at most 128 per batch")
	}
	for j, e := range list {
		if !validEntry(e) {
			panic("entries: entry " + strconv.Itoa(j+1) + " is not <algo>:<length>:<sha256 hex>:<keccak256 hex> (lowercase, no spaces)")
		}
		if j > 0 && e <= list[j-1] {
			panic("entries: entry " + strconv.Itoa(j+1) + " is out of order or a duplicate: sort the lines, each once")
		}
	}
	return list
}

func sha(b []byte) string { s := sha256.Sum256(b); return hex.EncodeToString(s[:]) }

func kec(b []byte) string { s := keccak256.Sum256(b); return hex.EncodeToString(s[:]) }

// RegisterPayload is what the owner signs for batch n: "register:<n>:<sha256 hex of entries>:<keccak256 hex of entries>".
func RegisterPayload(n int64, entries string) string {
	return "register:" + i(n) + ":" + sha([]byte(entries)) + ":" + kec([]byte(entries))
}

func revokePayload(n int64) string { return "revoke:" + i(n) }

// ---------------------------------------------------------------- writes

// Register adds a batch of public key entries for addr (FINAL seal in coalseal) signed with one-time leaf
// `leaf` over RegisterPayload(n, entries), where n is the number this batch gets (BatchCount+1). Returns n.
// proof is 33,152 bytes. Entries are joined with "\n" in strictly ascending byte
// order (so each appears once), with no trailing newline.
func Register(cur realm, addr address, leaf int64, entries string, proof []byte) int64 {
	noCoins(cur)
	if !addr.IsValid() {
		panic("Register: invalid address")
	}
	count := int64(len(parse(entries)))
	n := BatchCount(addr) + 1
	ac := get(addr)
	if ac != nil && len(ac.live) >= maxLive {
		panic("Register: 16 live batches is the limit; revoke one first")
	}
	coalseal.Authorize(cross(cur), addr, leaf, RegisterPayload(n, entries), proof)
	a := string(addr)
	batches.Set(bkey(addr, n), &batch{entries: entries, height: runtime.ChainHeight(), epoch: coalseal.Epoch(addr), leaf: leaf})
	if ac == nil {
		ac = &acct{}
		accts.Set(a, ac)
	}
	ac.n = n
	ac.live = append(ac.live, n)
	ac.keys += count
	nBatches++
	nLive += count
	chain.Emit("Register", "addr", a, "batch", i(n), "count", i(count), "leaf", i(leaf))
	return n
}

// Revoke marks batch n of addr revoked for good, signed with one-time leaf `leaf` over "revoke:<n>".
func Revoke(cur realm, addr address, leaf, n int64, proof []byte) {
	noCoins(cur)
	raw := batches.Get(bkey(addr, n))
	if raw == nil {
		panic("Revoke: no such batch")
	}
	b := raw.(*batch)
	if b.revoked {
		panic("Revoke: batch already revoked")
	}
	coalseal.Authorize(cross(cur), addr, leaf, revokePayload(n), proof)
	b.revoked = true
	nRevoked++
	ac := get(addr)
	var left []int64
	for _, m := range ac.live {
		if m != n {
			left = append(left, m)
		}
	}
	ac.live = left
	count := entryCount(b.entries)
	ac.keys -= count
	nLive -= count
	chain.Emit("Revoke", "addr", string(addr), "batch", i(n), "leaf", i(leaf))
}

// ---------------------------------------------------------------- reads

// IsRegisteredDigest reports whether a live batch of addr holds the entry algo:length:sha:kec.
func IsRegisteredDigest(addr address, algo string, length int64, shaHex, kecHex string) bool {
	e := algo + ":" + i(length) + ":" + shaHex + ":" + kecHex
	if !addr.IsValid() || length < 1 || !validEntry(e) {
		return false
	}
	ac := get(addr)
	if ac == nil {
		return false
	}
	for j := len(ac.live) - 1; j >= 0; j-- { // newest first, at most maxLive
		if hasLine(batches.Get(bkey(addr, ac.live[j])).(*batch).entries, e) {
			return true
		}
	}
	return false
}

// hasLine reports whether e is one whole line of entries, by binary search: parse accepted the lines only in
// strictly ascending order. A search reads a few hundred bytes, whatever the batch holds.
func hasLine(entries, e string) bool {
	lo, hi := 0, len(entries) // whole lines: lo is a line start, hi a line end
	for lo < hi {
		mid := (lo + hi) / 2
		from, to := mid, mid
		for from > lo && entries[from-1] != '\n' {
			from--
		}
		for to < hi && entries[to] != '\n' {
			to++
		}
		line := entries[from:to]
		if line == e {
			return true
		}
		if e < line {
			hi = from - 1
		} else {
			lo = to + 1
		}
	}
	return false
}

func entryCount(entries string) int64 { return int64(strings.Count(entries, "\n") + 1) }

// IsRegistered hashes the raw key with SHA-256 and Keccak-256 and checks it as IsRegisteredDigest does.
func IsRegistered(addr address, algo string, key []byte) bool {
	if len(key) < 1 || len(key) > maxKeyLen {
		return false
	}
	return IsRegisteredDigest(addr, algo, int64(len(key)), sha(key), kec(key))
}

// BatchCount is the number of batches addr has registered (revoked ones included).
func BatchCount(addr address) int64 {
	if ac := get(addr); ac != nil {
		return ac.n
	}
	return 0
}

// KeyCount is the number of entries in addr's live batches (a key listed in two batches counts twice).
func KeyCount(addr address) int64 {
	if ac := get(addr); ac != nil {
		return ac.keys
	}
	return 0
}

// Batch returns batch n of addr; entries is "" when there is no such batch.
func Batch(addr address, n int64) (entries string, height, epoch int64, revoked bool) {
	if raw := batches.Get(bkey(addr, n)); raw != nil {
		b := raw.(*batch)
		return b.entries, b.height, b.epoch, b.revoked
	}
	return "", 0, 0, false
}

// ---------------------------------------------------------------- render

func link(sub string) string {
	p := realmPath[strings.Index(realmPath, "/"):]
	if sub == "" {
		return p
	}
	return p + ":" + sub
}

func short(s string) string { return s[:8] + "…" + s[len(s)-6:] }

const notFound = "# Not found\n\nThis page does not exist. Try [the overview](/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalkeys).\n"

// Render paths: "" (overview), ai (JSON), account/<addr>[/<page>], account/<addr>/batch/<n>.
// Lists are paged (10 batches) and a batch page shows at most 128 rows. No input is echoed.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if path == "ai" {
		return "{\"realm\":\"" + realmPath + "\",\"chain_id\":\"" + runtime.ChainID() + "\",\"height\":" + i(runtime.ChainHeight()) +
			",\"max_batch\":128,\"max_live_batches\":16,\"max_key_length\":1000000,\"order\":\"strictly ascending\",\"entry\":\"<algo>:<length>:<sha256 hex>:<keccak256 hex>\"" +
			",\"register_payload\":\"register:<n>:<sha256 hex of entries>:<keccak256 hex of entries>\",\"revoke_payload\":\"revoke:<n>\"" +
			",\"totals\":{\"batches\":" + i(nBatches) + ",\"revoked\":" + i(nRevoked) + ",\"live_keys\":" + i(nLive) + "}}"
	}
	p := strings.Split(path, "/")
	if len(p) < 2 || len(p) > 4 || p[0] != "account" {
		return notFound
	}
	a := address(p[1])
	if !a.IsValid() {
		return "# Not found\n\nThat is not a valid gno.land address.\n"
	}
	switch {
	case len(p) == 2:
		return renderAccount(a, 1)
	case len(p) == 3:
		if pg, ok := num(p[2]); ok {
			return renderAccount(a, pg)
		}
	case p[2] == "batch":
		if n, ok := num(p[3]); ok && n <= BatchCount(a) {
			return renderBatch(a, n)
		}
	}
	return notFound
}

func renderHome() string {
	return "# Register new public keys under a seal\n\nNetwork block " + i(runtime.ChainHeight()) + " (LIVE). An account with a FINAL seal in " +
		"[coalseal](/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal) registers 1 to 128 new public keys (any algorithm, any length) with ONE one-time quantum-safe signature. " +
		"Only SHA-256 and Keccak-256 digests of the keys go on chain. Anyone may submit; the signature is the authority. No coins are held here.\n\n" +
		"- batches: " + i(nBatches) + ", revoked: " + i(nRevoked) + ", live keys: " + i(nLive) + "\n\n" +
		"## How to import\n\nPut one key per line in a file: `<algo> <hex of the raw public key>`. With the Coalmine rescue tool: " +
		"`rescue keys --addr G --keys FILE --leaf L --batch N --epoch E --out tx.json` (N is `BatchCount+1`). " +
		"A realm checks a key with `coalkeys.IsRegistered(addr, algo, key)` or `IsRegisteredDigest`.\n\n" +
		"Entry: `<algo>:<length>:<sha256 hex>:<keccak256 hex>`, one per line, sorted, at most 16 live batches. Signed payload: `register:<n>:<sha256 of entries>:<keccak256 of entries>`; revoke: `revoke:<n>`.\n\n" +
		"Pages: `" + link("account/<g1 address>") + "`, [ai](" + link("ai") + "), [$help](" + link("") + "$help)\n"
}

func renderAccount(a address, pg int64) string {
	total := BatchCount(a)
	var b strings.Builder
	b.WriteString("# Keys of " + string(a) + "\n\nBatches: " + i(total) + ", live keys: " + i(KeyCount(a)) + ".\n\n")
	hi := total - (pg-1)*pageSize // newest first
	for n := hi; n >= 1 && n > hi-pageSize; n-- {
		e, h, ep, rev := Batch(a, n)
		st := "live"
		if rev {
			st = "REVOKED"
		}
		b.WriteString("- [batch " + i(n) + "](" + link("account/"+string(a)+"/batch/"+i(n)) + "): " + i(entryCount(e)) + " keys, block " + i(h) + ", epoch " + i(ep) + ", " + st + "\n")
	}
	if hi > pageSize {
		b.WriteString("\n[older](" + link("account/"+string(a)+"/"+i(pg+1)) + ")\n")
	}
	return b.String()
}

func renderBatch(a address, n int64) string {
	e, h, ep, rev := Batch(a, n)
	var b strings.Builder
	b.WriteString("# Batch " + i(n) + " of " + string(a) + "\n\nBlock " + i(h) + ", epoch " + i(ep))
	if rev {
		b.WriteString(", REVOKED")
	}
	b.WriteString("\n\n")
	for _, x := range strings.Split(e, "\n") {
		p := strings.Split(x, ":")
		b.WriteString("- " + p[0] + ", " + p[1] + " bytes, sha256 " + short(p[2]) + ", keccak256 " + short(p[3]) + "\n")
	}
	return b.String()
}
