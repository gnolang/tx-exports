package spike

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

type Entry struct {
	ID         int
	Author     address
	HashHex    string
	ByteLen    int
	RuneLen    int
	Height     int64
	TimeUnix   int64
	Label      string
	PayloadLen int
}

type Summary struct {
	Operator string
	Count    int
	LastHash string
}

var (
	entries  avl.Tree // zero-padded id -> *Entry
	payloads avl.Tree // zero-padded id -> string
	nextID   int
	router   *mux.Router
)

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("about", renderAbout)
}

func requireOperator(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if !rlm.Previous().IsUserCall() {
		panic("direct user call only")
	}
	caller := rlm.Previous().Address()
	if caller != operator {
		panic("operator only")
	}
	return caller
}

// ComputeSHA256Hex returns the lowercase 64-char hex SHA-256 hash of s.
func ComputeSHA256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// StorePayload stores a payload string in realm state, computes its SHA-256 hex digest,
// emits a chain event, and returns the entry ID. Operator EOA only.
func StorePayload(cur realm, label string, payload string) int {
	caller := requireOperator(0, cur)
	trimmedLabel := strings.TrimSpace(label)
	if trimmedLabel == "" || utf8.RuneCountInString(trimmedLabel) > 64 {
		panic("invalid label")
	}
	if len(payload) == 0 || len(payload) > 16384 {
		panic("invalid payload size")
	}

	nextID++
	id := nextID
	key := padID(id)
	hashHex := ComputeSHA256Hex(payload)

	entry := &Entry{
		ID:         id,
		Author:     caller,
		HashHex:    hashHex,
		ByteLen:    len(payload),
		RuneLen:    utf8.RuneCountInString(payload),
		Height:     runtime.ChainHeight(),
		TimeUnix:   time.Now().Unix(),
		Label:      trimmedLabel,
		PayloadLen: len(payload),
	}
	entries.Set(key, entry)
	payloads.Set(key, payload)

	chain.Emit(
		"SpikeStored",
		"id", strconv.Itoa(id),
		"hash", hashHex,
		"bytes", strconv.Itoa(len(payload)),
	)
	return id
}

// ClearPayload removes the stored payload string for an entry to test storage deposit refund.
func ClearPayload(cur realm, id int) {
	requireOperator(0, cur)
	key := padID(id)
	if !payloads.Has(key) {
		panic("payload not found")
	}
	payloads.Remove(key)
	chain.Emit("SpikeCleared", "id", strconv.Itoa(id))
}

// GetSummary returns a value copy suitable for vm/qeval_json queries.
func GetSummary() Summary {
	lastHash := ""
	if nextID > 0 {
		if raw := entries.Get(padID(nextID)); raw != nil {
			e := raw.(*Entry)
			lastHash = e.HashHex
		}
	}
	return Summary{
		Operator: operator.String(),
		Count:    nextID,
		LastHash: lastHash,
	}
}

func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Imposter Inn Day-1 Spike\n\n")
	b.WriteString("Operator: `" + sanitize.InlineText(operator.String()) + "`\n\n")
	b.WriteString("Entries stored: " + strconv.Itoa(nextID) + "\n\n")
	b.WriteString("| ID | Label | Bytes | Runes | Height | SHA-256 (prefix) |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	entries.Iterate("", "", func(_ string, val any) bool {
		e := val.(*Entry)
		shortHash := e.HashHex
		if len(shortHash) > 16 {
			shortHash = shortHash[:16]
		}
		b.WriteString("| " + strconv.Itoa(e.ID) +
			" | " + sanitize.TableCell(e.Label) +
			" | " + strconv.Itoa(e.ByteLen) +
			" | " + strconv.Itoa(e.RuneLen) +
			" | " + strconv.FormatInt(e.Height, 10) +
			" | `" + shortHash + "` |\n")
		return false
	})
	res.Write(b.String())
}

func renderAbout(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write("# Spike About\n\nDay-1 verification realm for Imposter Inn on onyx-1.\n")
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
