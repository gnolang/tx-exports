package callsign

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/xid"
)

// Read-only API for other realms. Import this realm and call these directly:
//
//	import "gno.land/r/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/callsign/v1"
//	if !callsign.IsVerified(caller, 90) { panic("X account older than 90 days required") }

// Resolve returns the address linked to "alice@x", "@alice" or "alice".
func Resolve(name string) address {
	name = strings.TrimSuffix(strings.TrimSpace(name), "@x")
	return AddressOf(name)
}

// AddressOf returns the address linked to an X handle, or "" if none.
func AddressOf(handle string) address {
	h, err := xid.NormalizeHandle(handle)
	if err != nil {
		return ""
	}
	v, ok := get(byHandle, h)
	if !ok {
		return ""
	}
	id, ok := get(byUID, v.(string))
	if !ok {
		return ""
	}
	return id.(*Identity).Addr
}

// HandleOf returns the X handle linked to addr, or "".
func HandleOf(addr address) string {
	id := identityOf(addr)
	if id == nil {
		return ""
	}
	return id.Handle
}

// NameOf returns the namespaced name of addr, e.g. "alice@x", or "".
func NameOf(addr address) string {
	h := HandleOf(addr)
	if h == "" {
		return ""
	}
	return xid.Name(h)
}

// UIDOf returns the permanent X user id linked to addr, or "".
func UIDOf(addr address) string {
	v, ok := get(byAddr, addr.String())
	if !ok {
		return ""
	}
	return v.(string)
}

// IsLinked reports whether addr has a linked X account.
func IsLinked(addr address) bool {
	return byAddr.Has(addr.String())
}

// AccountCreatedAt returns the unix time the linked X account was created,
// computed from its id. 0 if not linked.
func AccountCreatedAt(addr address) int64 {
	uid := UIDOf(addr)
	if uid == "" {
		return 0
	}
	n, _ := xid.ParseID(uid)
	return xid.CreatedAt(n)
}

// AccountAgeDays returns the age in days of the X account linked to addr,
// or -1 if not linked.
func AccountAgeDays(addr address) int64 {
	uid := UIDOf(addr)
	if uid == "" {
		return -1
	}
	n, _ := xid.ParseID(uid)
	return xid.AgeDays(n, time.Now().Unix())
}

// IsVerified reports whether addr is linked to an X account at least
// minAgeDays old. A simple sybil filter any realm can use.
func IsVerified(addr address, minAgeDays int64) bool {
	return AccountAgeDays(addr) >= minAgeDays && minAgeDays >= 0 && IsLinked(addr)
}

// IsBlue reports whether the linked account had X's verified badge at its
// last attestation.
func IsBlue(addr address) bool {
	id := identityOf(addr)
	return id != nil && id.Blue
}

// Held returns how many tips and how much ugnot wait for X account uid.
func Held(uid string) (count int, total int64) {
	prefix := uid + "/"
	held.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		t := mustTip(tipIDFromHeldKey(k))
		count++
		total += t.Amount
		return false
	})
	return
}

// TipInfo returns a tip as "id|from|uid|handle|amount|status|createdAt|expiresAt|memo".
func TipInfo(id uint64) string {
	v, ok := get(tips, tipKey(id))
	if !ok {
		return ""
	}
	t := v.(Tip)
	return strings.Join([]string{
		strconv.FormatUint(t.ID, 10), t.From.String(), t.UID, t.Handle,
		strconv.FormatInt(t.Amount, 10), t.Status.String(),
		strconv.FormatInt(t.CreatedAt, 10), strconv.FormatInt(t.ExpiresAt, 10), t.Memo,
	}, "|")
}

// PendingMove returns the address an account is moving to and when the move
// can finish, or "" and 0.
func PendingMove(uid string) (to address, readyAt int64) {
	v, ok := get(moves, uid)
	if !ok {
		return "", 0
	}
	m := v.(*Move)
	return m.To, m.ReadyAt
}

// Attestors returns the trusted attestor keys and the signature threshold.
func Attestors() (keys []string, n int) {
	attestors.Iterate("", "", func(k string, _ any) bool {
		keys = append(keys, k)
		return false
	})
	return keys, threshold
}

// Admin returns the address that manages attestors.
func Admin() address { return admin }

// Stats returns totals for the home page and for dashboards.
func Stats() (linked int, tipCount int64, tipValue int64) {
	return linkCount, totalTips, totalValue
}

func identityOf(addr address) *Identity {
	uid := UIDOf(addr)
	if uid == "" {
		return nil
	}
	v, ok := get(byUID, uid)
	if !ok {
		return nil
	}
	return v.(*Identity)
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}
