// Package registry (deployed as r/clarion/registry) is Clarion's
// adoption dashboard: every realm that actually calls into beacon or
// oracle gets logged here, live. Deploy this realm before beacon and
// oracle — both import it, so it must exist on-chain first.
package registry

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1sp8hfpueqz79vydmjya3kzk5rx7pen2pu5nwt0/clarion/types"
	"gno.land/p/nt/avl/v0"
)

var (
	admin     address
	recorders avl.Tree // key: pkgPath -> true — see Record's doc comment
	stats     avl.Tree // key: consumer pkg path -> *types.ConsumerStat
)

func init() {
	// No AssertOriginCall guard: init() runs during package registration
	// (MsgAddPackage), and AssertOriginCall's check only matches a MsgCall
	// frame (confirmed in gnovm/stdlibs/chain/runtime/native.go) — pairing
	// them here would panic on every real deploy. OriginCaller alone still
	// correctly captures the deployer: there's no exported path that lets
	// anyone else trigger init() again.
	admin = unsafe.OriginCaller()
	// recorders starts empty: beacon and resolver's on-chain paths aren't
	// known until after they're deployed (they import this realm, so this
	// realm must exist first — a deploy-order chicken-and-egg). Call
	// AddRecorder as admin once every realm is deployed; see README.
}

// AddRecorder lets the admin extend the allowlist of realms trusted to
// vouch for a consumerPkg on someone else's behalf.
func AddRecorder(cur realm, pkgPath string) {
	assertIsAdmin(cur)
	recorders.Set(pkgPath, true)
}

// Admin is a free, public read. Publishing who the admin is costs nothing:
// every transaction is public on-chain anyway, and this only lets a
// consumer realm's own tests set up a matching caller instead of guessing.
func Admin() address {
	return admin
}

func assertIsAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/registry: spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("clarion/registry: admin only")
	}
}

// Record logs one call from consumerPkg. kind is "beacon" or "oracle".
//
// consumerPkg is an explicit parameter rather than derived from
// cur.Previous() for a deliberate reason: beacon credits the realm that
// originally called Request, which may differ from whoever's call to
// Fulfill triggered this (a keeper bot, say) — the thing worth recording
// is who asked, not who happened to settle it.
//
// That design only stays honest because Record is gated: only an
// allowlisted recorder (added via AddRecorder) can make it actually write
// anything. Without that gate, consumerPkg would be a textbook Class-2
// designation-forgery hole (docs.gno.land/resources/gno-security
// "designation-forgery": any caller could claim to be any project) —
// anyone could call Record(cross(cur), "someone-elses-project", "beacon")
// directly and inflate a rival's adoption numbers.
//
// An unauthorized call is a silent no-op, not a panic. beacon.Fulfill and
// resolver.Resolve call this as their last step, and this registry is
// adoption bookkeeping, not the thing either of them exists to do — a
// missed AddRecorder step (say, right after a fresh deploy, before the
// admin gets to it) should cost a line on a leaderboard, never block a
// consumer's actual randomness or price data. Panicking here was this
// realm's own first draft, and it was a real bug: it meant beacon could
// get permanently stuck fulfilling requests until an unrelated admin
// action happened on a different realm.
func Record(cur realm, consumerPkg string, kind string) {
	if !cur.IsCurrent() {
		panic("clarion/registry: spoofed realm")
	}
	callerPkg := cur.Previous().PkgPath()
	if !recorders.Has(callerPkg) {
		return
	}

	height := runtime.ChainHeight()
	var stat *types.ConsumerStat
	if v := stats.Get(consumerPkg); v != nil {
		stat = v.(*types.ConsumerStat)
	} else {
		stat = &types.ConsumerStat{PkgPath: consumerPkg}
	}

	switch kind {
	case "beacon":
		stat.BeaconCalls++
	case "oracle":
		stat.OracleCalls++
	}
	stat.LastSeen = height
	stats.Set(consumerPkg, stat)
}

// TopConsumers returns every tracked consumer, for programmatic use by an
// indexer or another realm. Returns values, not pointers into state — see
// the security guide's §5.1 on why a getter must never alias internal
// mutable state.
func TopConsumers() []types.ConsumerStat {
	var out []types.ConsumerStat
	stats.Iterate("", "", func(_ string, val interface{}) bool {
		out = append(out, *val.(*types.ConsumerStat))
		return false
	})
	return out
}

// Render is the single most important page for proving real adoption: it
// lists every realm that has actually called into Clarion, live, not a
// claim made in a README.
func Render(path string) string {
	out := "# Clarion Registry\n\n"
	out += "Realms that have called into Clarion's beacon or oracle, live:\n\n"
	out += "| consumer | beacon calls | oracle calls | last seen (block) |\n"
	out += "|---|---|---|---|\n"

	empty := true
	stats.Iterate("", "", func(_ string, val interface{}) bool {
		empty = false
		s := val.(*types.ConsumerStat)
		out += "| `" + s.PkgPath + "` | " +
			strconv.FormatInt(s.BeaconCalls, 10) + " | " +
			strconv.FormatInt(s.OracleCalls, 10) + " | " +
			strconv.FormatInt(s.LastSeen, 10) + " |\n"
		return false
	})
	if empty {
		out += "| _none yet_ | | | |\n"
	}
	return out
}
