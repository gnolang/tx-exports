package ledger

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

// Status describes the selected callsite and target import in one receipt.
type Status string

const (
	COMPATIBLE        Status = "COMPATIBLE"
	BREAKING          Status = "BREAKING"
	INSUFFICIENT_DATA Status = "INSUFFICIENT_DATA"
)

type SourceFile struct {
	Path, Name, SHA256 string
}

type SignatureChange struct {
	Symbol, Old, New string
}

type Caller struct {
	ID, Label, Path, File              string
	ImportLine, CallLine, CallbackLine int
	Status                             Status
	Reason                             string
}

type Receipt struct {
	ID, Title, ChainID, BlockID string
	Height                      int
	OldPath, NewPath            string
	Files                       []SourceFile
	Changes                     []SignatureChange
	Callers                     []Caller
}

type entry struct {
	key, publisher string
	official       bool
	confirmed      map[string]bool
	data           Receipt
	fingerprint    string
}

var entries = make(map[string]entry)
var order []string

// JSON strings in a receipt use UTF-8 and JSON escaping. Go debug quoting
// also escapes printable Unicode in some cases and is not a JSON serializer.
func quote(s string) string {
	plain := true
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == '"' || s[i] == '\\' {
			plain = false
			break
		}
	}
	if plain {
		return "\"" + s + "\""
	}
	var b strings.Builder
	b.WriteString("\"")
	for _, ch := range s {
		switch ch {
		case '\\':
			b.WriteString("\\\\")
		case '"':
			b.WriteString("\\\"")
		case '\b':
			b.WriteString("\\b")
		case '\f':
			b.WriteString("\\f")
		case '\n':
			b.WriteString("\\n")
		case '\r':
			b.WriteString("\\r")
		case '\t':
			b.WriteString("\\t")
		default:
			if ch < 0x20 {
				const digits = "0123456789abcdef"
				b.WriteString("\\u00")
				b.WriteByte(digits[ch>>4])
				b.WriteByte(digits[ch&15])
			} else {
				b.WriteRune(ch)
			}
		}
	}
	b.WriteString("\"")
	return b.String()
}

// canonical emits the receipt format in lexicographic key order. The claim's
// fingerprint field is external to the bytes that are hashed.
func canonical(r Receipt) string {
	files := make([]string, len(r.Files))
	for i, f := range r.Files {
		files[i] = "{\"name\":" + quote(f.Name) + ",\"path\":" + quote(f.Path) + ",\"sha256\":" + quote(f.SHA256) + "}"
	}
	changes := make([]string, len(r.Changes))
	for i, c := range r.Changes {
		changes[i] = "{\"new\":" + quote(c.New) + ",\"old\":" + quote(c.Old) + ",\"symbol\":" + quote(c.Symbol) + "}"
	}
	callers := make([]string, len(r.Callers))
	for i, c := range r.Callers {
		callers[i] = "{\"callLine\":" + strconv.Itoa(c.CallLine) + ",\"callbackLine\":" + strconv.Itoa(c.CallbackLine) +
			",\"file\":" + quote(c.File) + ",\"id\":" + quote(c.ID) + ",\"importLine\":" + strconv.Itoa(c.ImportLine) +
			",\"label\":" + quote(c.Label) + ",\"path\":" + quote(c.Path) + ",\"reason\":" + quote(c.Reason) +
			",\"status\":" + quote(string(c.Status)) + "}"
	}
	return "{\"blockId\":" + quote(r.BlockID) + ",\"callers\":[" + strings.Join(callers, ",") +
		"],\"chainId\":" + quote(r.ChainID) + ",\"changes\":[" + strings.Join(changes, ",") +
		"],\"files\":[" + strings.Join(files, ",") + "],\"height\":" + strconv.Itoa(r.Height) +
		",\"id\":" + quote(r.ID) + ",\"newPath\":" + quote(r.NewPath) +
		",\"oldPath\":" + quote(r.OldPath) + ",\"title\":" + quote(r.Title) + "}"
}

func copied(r Receipt) Receipt {
	r.Files = append([]SourceFile(nil), r.Files...)
	r.Changes = append([]SignatureChange(nil), r.Changes...)
	r.Callers = append([]Caller(nil), r.Callers...)
	return r
}

func validID(id string) bool {
	if len(id) < 1 || len(id) > 80 {
		return false
	}
	for _, ch := range id {
		if (ch < 'a' || ch > 'z') && (ch < '0' || ch > '9') && ch != '-' {
			return false
		}
	}
	return true
}

func isDigest(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, ch := range s {
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

func register(key, publisher string, official bool, r Receipt, expected string) string {
	r.BlockID = strings.ToLower(r.BlockID)
	if _, used := entries[key]; used || !validID(r.ID) {
		panic("receipt ID unavailable")
	}
	if r.ChainID != "onyx-1" || r.Height < 1 || !isDigest(r.BlockID) ||
		!strings.HasPrefix(r.OldPath, "gno.land/") || !strings.HasPrefix(r.NewPath, "gno.land/") || len(r.Files) == 0 {
		panic("incomplete source identity")
	}
	seenFiles := make(map[string]bool)
	for _, f := range r.Files {
		key := f.Path + "/" + f.Name
		if seenFiles[key] || !isDigest(f.SHA256) {
			panic("invalid file identity")
		}
		seenFiles[key] = true
	}
	seenCallers := make(map[string]bool)
	for _, c := range r.Callers {
		if seenCallers[c.ID] || !validID(c.ID) || c.ImportLine < 0 || c.CallLine < 0 || c.CallbackLine < 0 {
			panic("invalid caller identity")
		}
		if c.Status != BREAKING && c.Status != COMPATIBLE && c.Status != INSUFFICIENT_DATA {
			panic("unknown decision")
		}
		if c.Status != INSUFFICIENT_DATA && (!seenFiles[c.Path+"/"+c.File] || c.CallLine == 0) {
			panic("decision requires a source callsite")
		}
		seenCallers[c.ID] = true
	}
	sum := sha256.Sum256([]byte(canonical(r)))
	digest := hex.EncodeToString(sum[:])
	if digest != expected {
		panic("receipt fingerprint mismatch")
	}
	entries[key] = entry{key: key, publisher: publisher, official: official, confirmed: make(map[string]bool), data: copied(r), fingerprint: digest}
	order = append(order, key)
	return digest
}

// Publish appends an immutable receipt in the immediate caller's namespace.
// Its local ID remains part of the canonical, portable source receipt.
func Publish(cur realm, r Receipt, expected string) string {
	publisher := string(cur.Previous().Address())
	return register(publisher+":"+r.ID, publisher, false, r, expected)
}

// Confirm records one attestation per distinct signing address.
// The signer is responsible for independently reproducing the fingerprint.
func Confirm(cur realm, id string, fingerprint string) bool {
	prev := cur.Previous()
	if !prev.IsUser() {
		return false
	}
	signer := string(prev.Address())
	e, ok := entries[id]
	if !ok || fingerprint != e.fingerprint || signer == e.publisher || e.confirmed[signer] {
		return false
	}
	if e.official {
		parts := strings.Split(cur.PkgPath(), "/")
		if len(parts) >= 4 && signer == parts[2] {
			return false
		}
	}
	e.confirmed[signer] = true
	return true
}

func Confirmations(id string) int { return len(entries[id].confirmed) }

func HasConfirmed(id, signer string) bool { return entries[id].confirmed[signer] }

func ReceiptOf(id string) (Receipt, bool) {
	e, ok := entries[id]
	return copied(e.data), ok
}

func FingerprintOf(id string) string { return entries[id].fingerprint }

// PayloadOf returns exactly the UTF-8 bytes hashed for this ID.
func PayloadOf(id string) string {
	e, ok := entries[id]
	if !ok {
		return ""
	}
	return canonical(e.data)
}

func StatusOf(id, callerID string) Status {
	for _, c := range entries[id].data.Callers {
		if c.ID == callerID {
			return c.Status
		}
	}
	return INSUFFICIENT_DATA
}

// A false MustMigrate alone does not authorize a switch. Require COMPATIBLE.
func MustMigrate(id, callerID string) bool { return StatusOf(id, callerID) == BREAKING }
