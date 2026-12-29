// Package pool is a testnet-only privacy pool with one fixed denomination.
// The proving keys come from a development setup: whoever ran it can forge
// withdrawals, so Deposit only accepts coins on onyx-1.
package pool

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	ChainID      = "onyx-1"
	Denomination = int64(10000000) // ugnot
	Capacity     = 1 << 16
	maxPage      = 500
)

type entry struct {
	commitment string
	root       string
}

var (
	entries     avl.Tree // padded index -> entry
	commitments avl.Tree
	nullifiers  avl.Tree
	nextIndex   int
	currentRoot = emptyRoot
)

// Deposit appends commitment to the tree. proof shows that replacing the empty
// leaf at index turns the current root into newRoot, so nothing is hashed here.
func Deposit(cur realm, index int, commitment, newRoot, proof string) {
	if runtime.ChainID() != ChainID {
		panic("deposits are only accepted on " + ChainID)
	}
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != Denomination {
		panic("must send exactly " + strconv.FormatInt(Denomination, 10) + "ugnot")
	}
	if nextIndex >= Capacity {
		panic("pool is full")
	}
	if index != nextIndex {
		panic("stale tree")
	}
	assertField(commitment)
	assertField(newRoot)
	if commitments.Has(commitment) {
		panic("commitment already deposited")
	}
	if !depositKey.verify(proof, currentRoot, newRoot, commitment, intField(index)) {
		panic("invalid deposit proof")
	}

	entries.Set(indexKey(index), entry{commitment, newRoot})
	commitments.Set(commitment, true)
	currentRoot = newRoot
	nextIndex++
	chain.Emit("Deposit", "index", strconv.Itoa(index), "commitment", commitment, "root", newRoot)
}

// Withdraw pays out one note. It has no chain check, so funds are never trapped.
func Withdraw(cur realm, rootIndex int, nullifierHash string, recipient, relayer address, fee int64, proof string) {
	v := entries.Get(indexKey(rootIndex))
	if v == nil {
		panic("unknown root")
	}
	// Curve scalars wrap at the group order, so x and x+r both verify. Accepting
	// only the canonical encoding is what makes the spent check sound.
	assertField(nullifierHash)
	if nullifiers.Has(nullifierHash) {
		panic("note already spent")
	}
	if !recipient.IsValid() {
		panic("invalid recipient")
	}
	if fee < 0 || fee > Denomination {
		panic("invalid fee")
	}
	if fee > 0 && !relayer.IsValid() {
		panic("invalid relayer")
	}
	ext := extDataHash(cur.PkgPath(), recipient, relayer, fee)
	if !withdrawKey.verify(proof, v.(entry).root, nullifierHash, ext) {
		panic("invalid withdrawal proof")
	}

	nullifiers.Set(nullifierHash, true)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if fee < Denomination {
		b.SendCoins(cur.Address(), recipient, chain.Coins{{"ugnot", Denomination - fee}})
	}
	if fee > 0 {
		b.SendCoins(cur.Address(), relayer, chain.Coins{{"ugnot", fee}})
	}
	chain.Emit("Withdrawal", "nullifierHash", nullifierHash, "recipient", recipient.String(),
		"relayer", relayer.String(), "fee", strconv.FormatInt(fee, 10))
}

// Size returns the number of deposits.
func Size() int { return nextIndex }

// Entries returns commitment+root, 128 hex characters per deposit.
func Entries(from, limit int) string {
	if from < 0 {
		from = 0
	}
	var sb strings.Builder
	for i := from; i < nextIndex && i < from+clamp(limit); i++ {
		e := entries.Get(indexKey(i)).(entry)
		sb.WriteString(e.commitment)
		sb.WriteString(e.root)
	}
	return sb.String()
}

// Nullifiers returns spent nullifier hashes in key order, starting after the
// given one. Clients download the list: asking about a single hash would tell
// the RPC node which note they hold.
func Nullifiers(after string, limit int) string {
	start := ""
	if after != "" {
		start = after + "0"
	}
	var sb strings.Builder
	n, max := 0, clamp(limit)
	nullifiers.Iterate(start, "", func(key string, _ any) bool {
		if n >= max {
			return true
		}
		sb.WriteString(key)
		n++
		return false
	})
	return sb.String()
}

func Render(path string) string {
	return "# Testnet privacy pool\n\n" +
		"**Testnet only.** The proving keys come from a development setup, so whoever ran it could forge withdrawals. " +
		"With few deposits, a withdrawal is easy to link to its deposit.\n\n" +
		"- Denomination: " + strconv.FormatInt(Denomination, 10) + "ugnot\n" +
		"- Deposits: " + strconv.Itoa(nextIndex) + " / " + strconv.Itoa(Capacity) + "\n" +
		"- Withdrawals: " + strconv.Itoa(nullifiers.Size()) + "\n"
}

func clamp(limit int) int {
	if limit < 0 {
		return 0
	}
	if limit > maxPage {
		return maxPage
	}
	return limit
}

func indexKey(i int) string {
	s := strconv.Itoa(i)
	if i < 0 || len(s) > 5 {
		return s
	}
	return strings.Repeat("0", 5-len(s)) + s
}

// extDataHash binds a proof to this realm and payout. 31 bytes always fit the field.
func extDataHash(pkgPath string, recipient, relayer address, fee int64) string {
	sum := sha256.Sum256([]byte(pkgPath + "|" + recipient.String() + "|" + relayer.String() + "|" + strconv.FormatInt(fee, 10)))
	return "00" + hex.EncodeToString(sum[:31])
}
