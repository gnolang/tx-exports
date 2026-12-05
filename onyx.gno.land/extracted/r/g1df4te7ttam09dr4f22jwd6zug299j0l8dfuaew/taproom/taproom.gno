// Package taproom is a demo realm whose admin powers belong to a
// Strongroom safe instead of a single key. Every privileged change must be
// proposed, approved by the safe's owners and survive the timelock; the
// taproom then redeems it with one call to strongroom.Consume.
package taproom

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/r/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom"
)

var (
	deployer address
	safeID   uint64 // governing safe; 0 until bound
	price    int64  = 5
	special         = "Mushroom ale"
	history  []string
)

func init() {
	deployer = unsafe.OriginCaller()
}

// Bind hands the taproom to a safe. Only the deployer, only once: after
// this no single key controls the taproom.
func Bind(cur realm, id uint64) {
	if cur.Previous().Address() != deployer {
		panic("taproom: only the deployer can bind")
	}
	if safeID != 0 {
		panic("taproom: already governed by safe " + strconv.FormatUint(safeID, 10))
	}
	safeID = id
}

// SetPrice applies an approved "set-price" proposal (arg: price in GNOT).
func SetPrice(cur realm, proposalID uint64) {
	arg := strongroom.Consume(cross(cur), mustSafe(), proposalID, "set-price")
	p, err := strconv.ParseInt(arg, 10, 64)
	if err != nil || p <= 0 {
		panic("taproom: bad price " + arg)
	}
	price = p
	history = append(history, "price -> "+arg+" GNOT (proposal #"+strconv.FormatUint(proposalID, 10)+")")
}

// SetSpecial applies an approved "set-special" proposal (arg: the dish).
func SetSpecial(cur realm, proposalID uint64) {
	arg := strongroom.Consume(cross(cur), mustSafe(), proposalID, "set-special")
	special = arg
	history = append(history, "special -> "+arg+" (proposal #"+strconv.FormatUint(proposalID, 10)+")")
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# The Taproom\n\nGoverned by a Strongroom safe: no single key can change this page.\n\n")
	b.WriteString("- **Ale:** " + strconv.FormatInt(price, 10) + " GNOT\n")
	b.WriteString("- **Special:** " + strings.NewReplacer("[", "", "]", "", "<", "", ">", "").Replace(special) + "\n")
	if safeID == 0 {
		b.WriteString("- **Governor:** not bound yet\n")
	} else {
		b.WriteString("- **Governor:** [safe " + strconv.FormatUint(safeID, 10) + "](/r/g1df4te7ttam09dr4f22jwd6zug299j0l8dfuaew/strongroom:safe/" + strconv.FormatUint(safeID, 10) + ")\n")
	}
	if len(history) > 0 {
		b.WriteString("\n## Changes\n\n")
		for i := len(history) - 1; i >= 0; i-- {
			b.WriteString("- " + history[i] + "\n")
		}
	}
	return b.String()
}

func mustSafe() uint64 {
	if safeID == 0 {
		panic("taproom: not bound to a safe yet")
	}
	return safeID
}
