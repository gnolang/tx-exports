// Package alpha is the Coblyn Alpha Pioneer roll: one soulbound badge for
// every wallet that played the Coblyn Alpha Season on the Onyx testnet.
//
// A badge is a record in this realm, bound to its address. There is no
// transfer, sale or burn: the badge stays with the wallet that played.
//
// The admin writes the roll from the Alpha Season's public record on Onyx
// (each entry keeps the Onyx block of the player's Join, so anyone can
// check it) and then calls Seal. Seal is one way: after it nobody, the
// admin included, can add, change or remove a badge.
package alpha

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	// AlphaSeason describes where the Alpha Season was played.
	AlphaSeason = "Coblyn Alpha Season · Onyx testnet (onyx-1) · 3 Dec 2026 → 31 Dec 2026 15:00 UTC"
	// MaxBadgeBytes bounds the recorded Alpha result badge name.
	MaxBadgeBytes = 16
)

var (
	admin        = address("g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06")
	pendingAdmin address

	roll    avl.Tree // address string -> *Pioneer
	order   []address
	sealed  bool
	sealedH int64 // block height of Seal
)

// Pioneer is one Alpha Pioneer badge.
type Pioneer struct {
	No        int     // 1, 2, 3 … in the order the roll was written
	Addr      address // the wallet that played; the badge never leaves it
	JoinBlock int64   // Onyx block of the player's first Join in the Alpha Season
	Result    string  // final Alpha Season badge (Copper … Diamond), "" for none
	Granted   int64   // block height of the grant on this chain
}

func onlyAdmin(caller address) {
	if caller != admin {
		panic("admin only")
	}
}

func notSealed() {
	if sealed {
		panic("the roll is sealed")
	}
}

// Grant writes addr onto the roll, or corrects its entry, before Seal.
// joinBlock is the Onyx block of addr's first Alpha Season Join; result is
// its final Alpha badge name ("" for none, at most MaxBadgeBytes letters).
// Admin only.
func Grant(cur realm, addr address, joinBlock int64, result string) {
	onlyAdmin(cur.Previous().Address())
	notSealed()
	if !addr.IsValid() {
		panic("invalid address")
	}
	if joinBlock <= 0 {
		panic("joinBlock: the Onyx block of the Join")
	}
	if len(result) > MaxBadgeBytes {
		panic("result: at most 16 bytes")
	}
	for i := 0; i < len(result); i++ {
		c := result[i]
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z') {
			panic("result: letters only")
		}
	}
	key := addr.String()
	if v := roll.Get(key); v != nil {
		p := v.(*Pioneer)
		p.JoinBlock = joinBlock
		p.Result = result
		chain.Emit("Corrected", "pioneer", key, "no", strconv.Itoa(p.No))
		return
	}
	p := &Pioneer{No: len(order) + 1, Addr: addr, JoinBlock: joinBlock, Result: result, Granted: runtime.ChainHeight()}
	roll.Set(key, p)
	order = append(order, addr)
	chain.Emit("Granted", "pioneer", key, "no", strconv.Itoa(p.No))
}

// Revoke takes addr off the roll before Seal (to fix a mistake). The
// numbers of the other badges stay as they are. Admin only.
func Revoke(cur realm, addr address) {
	onlyAdmin(cur.Previous().Address())
	notSealed()
	key := addr.String()
	if roll.Get(key) == nil {
		panic("not on the roll")
	}
	roll.Remove(key)
	for i, a := range order {
		if a == addr {
			order = append(order[:i:i], order[i+1:]...)
			break
		}
	}
	chain.Emit("Revoked", "pioneer", key)
}

// Seal closes the roll for good. Admin only, once.
func Seal(cur realm) {
	onlyAdmin(cur.Previous().Address())
	notSealed()
	if len(order) == 0 {
		panic("the roll is empty")
	}
	sealed = true
	sealedH = runtime.ChainHeight()
	chain.Emit("Sealed", "pioneers", strconv.Itoa(len(order)))
}

// ProposeAdmin names the next admin; AcceptAdmin by that address completes
// the hand-over. Admin only.
func ProposeAdmin(cur realm, addr address) {
	onlyAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	pendingAdmin = addr
	chain.Emit("AdminProposed", "admin", admin.String(), "proposed", addr.String())
}

// AcceptAdmin makes the caller the admin; only the proposed address may
// call it.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("not the proposed admin")
	}
	prev := admin
	admin = caller
	pendingAdmin = ""
	chain.Emit("AdminChanged", "from", prev.String(), "to", caller.String())
}

// Has reports whether addr holds an Alpha Pioneer badge.
func Has(addr address) bool { return roll.Has(addr.String()) }

// Count is the number of Alpha Pioneer badges.
func Count() int { return len(order) }

// Sealed reports whether the roll is closed for good.
func Sealed() bool { return sealed }

// Admin is the current admin address.
func Admin() address { return admin }

// Badge returns addr's badge as JSON {"no","address","onyxJoinBlock",
// "alphaResult","sealed"}, "" for an address without one.
func Badge(addr address) string {
	v := roll.Get(addr.String())
	if v == nil {
		return ""
	}
	p := v.(*Pioneer)
	return `{"no":` + strconv.Itoa(p.No) +
		`,"address":"` + p.Addr.String() +
		`","onyxJoinBlock":` + strconv.FormatInt(p.JoinBlock, 10) +
		`,"alphaResult":"` + p.Result +
		`","sealed":` + strconv.FormatBool(sealed) + `}`
}

// Render shows the roll (path "") or one badge (path "<address>").
func Render(path string) string {
	if path != "" {
		return renderOne(path)
	}
	var b strings.Builder
	b.WriteString("# Coblyn Alpha Pioneers\n\n")
	b.WriteString("One soulbound badge for every wallet that played the first Coblyn season. " +
		"A badge lives in this realm, bound to its address: it cannot be sent, sold or burned.\n\n")
	b.WriteString("**" + AlphaSeason + "**\n\n")
	if sealed {
		b.WriteString("The roll is **sealed** (block " + strconv.FormatInt(sealedH, 10) + "): it is final, nobody can add, change or remove a badge.\n\n")
	} else {
		b.WriteString("The roll is **open**: it is written from the Alpha Season's public record and sealed for good after the season ends.\n\n")
	}
	if len(order) == 0 {
		b.WriteString("No badges yet.\n")
		return b.String()
	}
	b.WriteString("| No | Pioneer | Alpha result | Onyx Join block |\n|---:|---|---|---:|\n")
	for _, a := range order {
		p := roll.Get(a.String()).(*Pioneer)
		res := p.Result
		if res == "" {
			res = "—"
		}
		b.WriteString("| " + strconv.Itoa(p.No) + " | [" + short(a.String()) + "](" + selfLink() + ":" + a.String() + ") | " +
			res + " | " + strconv.FormatInt(p.JoinBlock, 10) + " |\n")
	}
	b.WriteString("\n" + strconv.Itoa(len(order)) + " Alpha Pioneers. Check any of them with `Has(address)` or `Badge(address)`.\n")
	return b.String()
}

func renderOne(path string) string {
	addr := address(path)
	if !addr.IsValid() {
		return "# Not found\n\nNot an address.\n"
	}
	v := roll.Get(addr.String())
	if v == nil {
		return "# " + short(path) + "\n\nNo Alpha Pioneer badge.\n\n[All Alpha Pioneers](" + selfLink() + ")\n"
	}
	p := v.(*Pioneer)
	var b strings.Builder
	b.WriteString("# Alpha Pioneer #" + strconv.Itoa(p.No) + "\n\n")
	b.WriteString("`" + p.Addr.String() + "`\n\n")
	b.WriteString("- Played: " + AlphaSeason + "\n")
	b.WriteString("- First Join on Onyx: block " + strconv.FormatInt(p.JoinBlock, 10) + "\n")
	if p.Result != "" {
		b.WriteString("- Alpha result: " + p.Result + " badge\n")
	}
	b.WriteString("- Soulbound: bound to this address for good\n")
	if sealed {
		b.WriteString("- The roll is sealed: this badge is final\n")
	}
	b.WriteString("\n[All Alpha Pioneers](" + selfLink() + ")\n")
	return b.String()
}

func selfLink() string { return "/r/g1jz6j9hj6rdf5ltl2kcrpa4jwtdh3w30z0yul06/coblyn/alpha" }

func short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
