// Package proofpass_demo shows how a third-party realm gates an action on a
// ProofPass credential. It trusts exactly one issuer for one credential kind,
// reads ProofPass state directly on-chain (no backend), and re-checks the
// credential on every call, so a revocation takes effect immediately.
package proofpass_demo

import (
	"chain"
	"chain/markdown"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1s0dcam0gtd9mm9dkwnrrdrn7lz72wj6g7ga733/proofpass"
)

const (
	ErrNotOwner      = "proofpass_demo: caller is not the demo owner"
	ErrNoPolicy      = "proofpass_demo: no trusted issuer configured"
	ErrNoCredential  = "proofpass_demo: access denied, no valid credential"
	ErrMessage       = "proofpass_demo: message must be 1-140 characters without line breaks"
	ErrInvalidPolicy = "proofpass_demo: invalid issuer address or kind"
	maxMessage       = 140
	maxShown         = 20
)

type Entry struct {
	Seq     int
	Holder  address
	Message string
	At      int64
	Record  uint64 // ProofPass record that granted access
}

var (
	owner         address
	trustedIssuer address
	requiredKind  = "hackathon.builder"
	entries       avl.Tree // zero-padded seq -> *Entry
	seq           int
)

func init() {
	owner = unsafe.OriginCaller()
}

// SetPolicy chooses which issuer and kind this realm trusts. Owner only.
// Verifiers decide whom to trust; ProofPass does not decide for them.
func SetPolicy(cur realm, issuer address, kind string) {
	if cur.Previous().Address() != owner {
		panic(ErrNotOwner)
	}
	if !issuer.IsValid() || kind == "" || len(kind) > 64 {
		panic(ErrInvalidPolicy)
	}
	trustedIssuer = issuer
	requiredKind = kind
	chain.Emit("PolicySet", "issuer", issuer.String(), "kind", kind)
}

// CanEnter reports whether addr may use the gated action right now.
func CanEnter(addr address) (ok bool, reason string, recordID uint64) {
	if trustedIssuer == "" {
		return false, "no_policy", 0
	}
	return proofpass.CheckCredential(addr, trustedIssuer, requiredKind)
}

// SignGuestbook is the restricted action: only holders of a currently valid
// credential from the trusted issuer may sign the builders' guestbook.
func SignGuestbook(cur realm, message string) int {
	caller := cur.Previous().Address()
	if trustedIssuer == "" {
		panic(ErrNoPolicy)
	}
	ok, reason, rid := proofpass.CheckCredential(caller, trustedIssuer, requiredKind)
	if !ok {
		panic(ErrNoCredential + " (" + reason + ")")
	}
	message = strings.TrimSpace(message)
	if n := utf8.RuneCountInString(message); n == 0 || n > maxMessage || strings.ContainsAny(message, "\r\n") {
		panic(ErrMessage)
	}
	seq++
	entries.Set(pad(seq), &Entry{Seq: seq, Holder: caller, Message: message, At: time.Now().Unix(), Record: rid})
	chain.Emit("GuestbookSigned", "holder", caller.String(), "record", strconv.FormatUint(rid, 10))
	return seq
}

// Policy returns the current trust policy.
func Policy() (issuer address, kind string, demoOwner address) {
	return trustedIssuer, requiredKind, owner
}

// PolicyJSON returns {"owner","issuer","kind","entries"}.
func PolicyJSON() string {
	return `{"owner":"` + owner.String() + `","issuer":"` + trustedIssuer.String() +
		`","kind":"` + requiredKind + `","entries":` + strconv.Itoa(seq) + `}`
}

// CanEnterJSON returns {"allowed":bool,"reason":"...","record":N}.
func CanEnterJSON(addr address) string {
	ok, reason, rid := CanEnter(addr)
	return `{"allowed":` + strconv.FormatBool(ok) + `,"reason":"` + reason + `","record":` + strconv.FormatUint(rid, 10) + `}`
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Builders' Lounge\n\n")
	b.WriteString("A demo verifier realm. Only addresses holding a **valid** ProofPass credential can sign this guestbook. ")
	b.WriteString("The check runs on-chain in this realm on every call (`proofpass.CheckCredential`), so revocation, expiry or issuer suspension closes the door immediately.\n\n")
	if trustedIssuer == "" {
		b.WriteString("Policy: _not configured yet_\n\n")
	} else {
		b.WriteString("Policy: kind `" + requiredKind + "` issued by `" + trustedIssuer.String() + "`\n\n")
	}
	if seq == 0 {
		b.WriteString("_The guestbook is empty._\n")
		return b.String()
	}
	b.WriteString("## Guestbook\n\n")
	shown := 0
	entries.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*Entry)
		msg := strings.ReplaceAll(markdown.EscapeInline(markdown.StripBidiAndZeroWidth(e.Message)), "|", "\\|")
		b.WriteString("- " + msg + " — `" + e.Holder.String() + "` · " +
			time.Unix(e.At, 0).UTC().Format("2006-01-02 15:04 UTC") + " · record #" + strconv.FormatUint(e.Record, 10) + "\n")
		shown++
		return shown >= maxShown
	})
	return b.String()
}

func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
