package sightline_guard_demo

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3"
)

type CheckIn struct {
	Caller      address
	Message     string
	TrustStatus string
	TrustScore  int64
	VoteWeight  int64
	BlockHeight int64
}

var checkIns []*CheckIn

// assertSafeCaller checks both the direct caller realm/address and the original tx signer
// against Sightline v3 so a High Risk user cannot bypass the guard through a proxy realm.
func assertSafeCaller() (address, address) {
	origin := unsafe.OriginCaller()
	prev := runtime.PreviousRealm().Address()
	if sightline_v3.IsRisky(origin) {
		panic("blocked by Sightline: origin caller is flagged High Risk")
	}
	if prev.IsValid() && sightline_v3.IsRisky(prev) {
		panic("blocked by Sightline: previous realm/caller is flagged High Risk")
	}
	return origin, prev
}

// ProtectedCheckIn is a sample guarded entrypoint that only non-risky addresses can call.
func ProtectedCheckIn(cur realm, message string) {
	origin, _ := assertSafeCaller()

	clean := strings.TrimSpace(message)
	if len(clean) == 0 || len(clean) > 120 {
		panic("message must be between 1 and 120 characters")
	}

	checkIns = append(checkIns, &CheckIn{
		Caller:      origin,
		Message:     clean,
		TrustStatus: sightline_v3.TrustStatus(origin),
		TrustScore:  sightline_v3.TrustScore(origin),
		VoteWeight:  sightline_v3.VoteWeight(origin),
		BlockHeight: runtime.ChainHeight(),
	})
}

// SimulateGuard performs a read-only Sightline risk check for any address.
func SimulateGuard(target address) string {
	if !target.IsValid() {
		return "INVALID ADDRESS"
	}
	status := sightline_v3.TrustStatus(target)
	score := strconv.FormatInt(sightline_v3.TrustScore(target), 10)
	cat := sightline_v3.GetCategory(target)
	if cat == "" {
		cat = "Unlabeled"
	}
	if sightline_v3.IsRisky(target) {
		return "BLOCKED — " + status + " (score " + score + ", category: " + cat + ")"
	}
	return "ALLOWED — " + status + " (score " + score + ", category: " + cat + ")"
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Sightline On-Chain Guard Demo\n\n")
	b.WriteString("This standalone realm imports **`gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3`** directly on-chain to block addresses flagged as `High Risk` via `IsRisky()`.\n\n")
	b.WriteString("[Open Sightline v3 Dashboard](/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3) | ")
	b.WriteString("[Call ProtectedCheckIn](/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_guard_demo$help&func=ProtectedCheckIn)\n\n")

	b.WriteString("## Live On-Chain Guard Checks\n\n")
	b.WriteString("| Address | Role | Live Result from `sightline_v3.IsRisky()` |\n")
	b.WriteString("| --- | --- | --- |\n")

	riskyAddr := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	safeAddr := address("g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48")

	b.WriteString("| `" + riskyAddr.String() + "` | Public Dev Key (`test1`) | **" + SimulateGuard(riskyAddr) + "** |\n")
	b.WriteString("| `" + safeAddr.String() + "` | Sightline Core Builder | **" + SimulateGuard(safeAddr) + "** |\n\n")

	b.WriteString("## Verified Check-Ins (Passed Sightline Guard)\n\n")
	if len(checkIns) == 0 {
		b.WriteString("_No check-ins recorded yet._\n")
	} else {
		b.WriteString("| Block | Caller | Status (Score) | Vote Power | Message |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for i := len(checkIns) - 1; i >= 0; i-- {
			c := checkIns[i]
			b.WriteString("| #")
			b.WriteString(strconv.FormatInt(c.BlockHeight, 10))
			b.WriteString(" | `")
			b.WriteString(c.Caller.String())
			b.WriteString("` | ")
			b.WriteString(c.TrustStatus)
			b.WriteString(" (")
			b.WriteString(strconv.FormatInt(c.TrustScore, 10))
			b.WriteString(") | ")
			b.WriteString(strconv.FormatInt(c.VoteWeight, 10))
			b.WriteString("x | ")
			b.WriteString(c.Message)
			b.WriteString(" |\n")
		}
	}
	return b.String()
}