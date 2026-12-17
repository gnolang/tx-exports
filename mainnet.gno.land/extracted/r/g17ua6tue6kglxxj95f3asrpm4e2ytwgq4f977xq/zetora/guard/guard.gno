// Package guard holds the safety data the Zetora wallet reads before it signs.
//
// It stores two things:
//   - notes: public warnings and vouches people leave about an app or address
//   - rules: personal limits a wallet owner sets for their own account
//
// The realm never holds funds. Notes are opinions, not proof: anyone with an
// account can write one, so a wallet must show them as a signal only.
package guard

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxReason = 140
	maxTarget = 160
	pageSize  = 20
)

// Note is one person's current opinion about a target.
type Note struct {
	Warning bool
	Reason  string
	Height  int64
}

// Record collects every note about one target.
type Record struct {
	Warnings int
	Vouches  int
	notes    avl.Tree // author address -> Note
}

// Rules are the limits an owner asks their wallet to enforce.
type Rules struct {
	MaxSend     int64 // most ugnot one transaction may send, 0 means no limit
	BlockWarned bool  // refuse targets with more warnings than vouches
}

var (
	records avl.Tree // target -> *Record
	rules   avl.Tree // owner address -> Rules
	webPath string
)

func init(cur realm) {
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Warn publishes a warning about a target, replacing the caller's earlier note.
func Warn(cur realm, target, reason string) {
	runtime.AssertOriginCall()
	setNote(cur.Previous().Address(), target, reason, true)
}

// Vouch publishes support for a target, replacing the caller's earlier note.
func Vouch(cur realm, target, reason string) {
	runtime.AssertOriginCall()
	setNote(cur.Previous().Address(), target, reason, false)
}

// Withdraw removes the caller's note about a target.
func Withdraw(cur realm, target string) {
	runtime.AssertOriginCall()
	author := cur.Previous().Address().String()
	rec := getRecord(target)
	if rec == nil {
		panic("no notes for this target")
	}
	note, found := rec.notes.Get(author).(Note)
	if !found {
		panic("you have no note for this target")
	}
	rec.count(note.Warning, -1)
	rec.notes.Remove(author)
	if rec.notes.Size() == 0 {
		records.Remove(target)
	}
	chain.Emit("NoteWithdrawn", "target", target, "author", author)
}

// SetRules stores the caller's own spending rules.
func SetRules(cur realm, maxSend int64, blockWarned bool) {
	runtime.AssertOriginCall()
	if maxSend < 0 {
		panic("limit cannot be negative")
	}
	owner := cur.Previous().Address().String()
	rules.Set(owner, Rules{MaxSend: maxSend, BlockWarned: blockWarned})
	chain.Emit("RulesSet", "owner", owner, "maxSend", strconv.FormatInt(maxSend, 10), "blockWarned", strconv.FormatBool(blockWarned))
}

// ClearRules removes the caller's own spending rules.
func ClearRules(cur realm) {
	runtime.AssertOriginCall()
	owner := cur.Previous().Address().String()
	if _, removed := rules.Remove(owner); !removed {
		panic("you have no rules")
	}
	chain.Emit("RulesCleared", "owner", owner)
}

// Status returns "warnings,vouches" for a target.
func Status(target string) string {
	rec := getRecord(target)
	if rec == nil {
		return "0,0"
	}
	return strconv.Itoa(rec.Warnings) + "," + strconv.Itoa(rec.Vouches)
}

// RulesOf returns "maxSend,blockWarned" for an owner, or "" when none are set.
func RulesOf(owner string) string {
	r, found := rules.Get(owner).(Rules)
	if !found {
		return ""
	}
	return strconv.FormatInt(r.MaxSend, 10) + "," + strconv.FormatBool(r.BlockWarned)
}

func setNote(author address, target, reason string, warning bool) {
	assertTarget(target)
	reason = cleanReason(reason)
	rec := getRecord(target)
	if rec == nil {
		rec = &Record{}
		records.Set(target, rec)
	}
	key := author.String()
	if old, found := rec.notes.Get(key).(Note); found {
		rec.count(old.Warning, -1)
	}
	rec.notes.Set(key, Note{Warning: warning, Reason: reason, Height: runtime.ChainHeight()})
	rec.count(warning, 1)

	event := "Vouched"
	if warning {
		event = "Warned"
	}
	chain.Emit(event, "target", target, "author", key)
}

func (r *Record) count(warning bool, delta int) {
	if warning {
		r.Warnings += delta
	} else {
		r.Vouches += delta
	}
}

func getRecord(target string) *Record {
	rec, found := records.Get(target).(*Record)
	if !found {
		return nil
	}
	return rec
}

// assertTarget accepts a realm path or a g1 address, in lower case.
func assertTarget(target string) {
	if len(target) > maxTarget {
		panic("target is too long")
	}
	isRealm := strings.HasPrefix(target, "gno.land/r/") && len(target) > len("gno.land/r/")
	isAddress := strings.HasPrefix(target, "g1") && address(target).IsValid()
	if !isRealm && !isAddress {
		panic("target must be a gno.land/r/ path or a g1 address")
	}
	for _, c := range target {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '/' || c == '_' || c == '.' || c == '-'
		if !ok {
			panic("target has an invalid character")
		}
	}
}

// cleanReason keeps plain text only, so a note cannot inject links or markup.
func cleanReason(reason string) string {
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > maxReason {
		panic("reason must be 1 to 140 characters")
	}
	var b strings.Builder
	for _, c := range reason {
		plain := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || strings.ContainsRune(" .,?%'-", c)
		if plain {
			b.WriteRune(c)
		} else {
			b.WriteRune(' ')
		}
	}
	return b.String()
}
