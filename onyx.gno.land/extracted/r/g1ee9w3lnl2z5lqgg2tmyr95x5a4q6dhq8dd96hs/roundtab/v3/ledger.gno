package roundtab

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// Every change to a tab appends a line to a hash chain: the line's hash covers
// the line's own fields and the hash of the line before it. Rewriting history
// would change every hash after it, so anyone can re-check a tab on chain with
// VerifyLedger.

const genesisHash = "genesis"

func appendEntry(t *Tab, kind string, refID int, actor, from address, amount int64, detail, note string) *Entry {
	prev := genesisHash
	if n := len(t.Entries); n > 0 {
		prev = t.Entries[n-1].Hash
	}
	e := &Entry{
		Seq:      len(t.Entries) + 1,
		Kind:     kind,
		RefID:    refID,
		Actor:    actor,
		From:     from,
		Amount:   amount,
		Detail:   detail,
		Note:     note,
		At:       time.Now(),
		PrevHash: prev,
	}
	e.Hash = hashEntry(t.ID, e)
	t.Entries = append(t.Entries, e)
	return e
}

// hashEntry is the canonical serialization of one entry, hashed with SHA-256.
func hashEntry(tabID int, e *Entry) string {
	var b strings.Builder
	b.WriteString("roundtab/v1|")
	b.WriteString(strconv.Itoa(tabID))
	b.WriteString("|")
	b.WriteString(strconv.Itoa(e.Seq))
	b.WriteString("|")
	b.WriteString(e.Kind)
	b.WriteString("|")
	b.WriteString(strconv.Itoa(e.RefID))
	b.WriteString("|")
	b.WriteString(e.Actor.String())
	b.WriteString("|")
	b.WriteString(e.From.String())
	b.WriteString("|")
	b.WriteString(strconv.FormatInt(e.Amount, 10))
	b.WriteString("|")
	b.WriteString(e.Detail)
	b.WriteString("|")
	b.WriteString(e.Note)
	b.WriteString("|")
	b.WriteString(strconv.FormatInt(e.At.UnixNano(), 10))
	b.WriteString("|")
	b.WriteString(e.PrevHash)
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

// VerifyLedger re-computes the whole receipt chain of a tab.
// It returns whether the chain is intact, how many entries were checked, and
// the first sequence number that fails, if any.
func VerifyLedger(t *Tab) (bool, int, int) {
	prev := genesisHash
	for i, e := range t.Entries {
		if e.Seq != i+1 {
			return false, i, e.Seq
		}
		if e.PrevHash != prev {
			return false, i, e.Seq
		}
		if hashEntry(t.ID, e) != e.Hash {
			return false, i, e.Seq
		}
		prev = e.Hash
	}
	return true, len(t.Entries), 0
}

// HeadHash is the hash of the newest receipt, a single fingerprint of the
// tab's history so far.
func HeadHash(t *Tab) string {
	if len(t.Entries) == 0 {
		return genesisHash
	}
	return t.Entries[len(t.Entries)-1].Hash
}

func shortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}
