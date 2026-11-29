// Package clearring_coop is a composable cross-realm Builder Guild Settlement
// Cooperative demonstrating how any external Gno DAO or guild realm can bind
// its own treasury obligations into ClearRing and trigger zero-liquidity
// multilateral cycle clearing in a few lines of Gno.
package clearring_coop

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/ringsvg"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring"
)

const (
	defaultClearRingRelPath = "/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring"
	defaultSelfRelPath      = "/r/g16wh83std72ctxjw5srhkl5dvzle9hvn73v5tar/clearring_coop"
	maxPageSize             = 25
)

// CoopPayable logs a guild treasury payable registered on ClearRing.
type CoopPayable struct {
	id           uint64
	obligationID uint64
	creditor     address
	amount       int64
	memo         string
	blockHeight  int64
}

var (
	steward           address
	coopRingID        uint64
	coopName          string
	payables          *avl.Tree // keyU64(localID) -> *CoopPayable
	nextPayableID     uint64
	coopRoundsRun     int
	coopCyclesCleared int
	coopGrossCleared  int64
)

func init() {
	payables = avl.NewTree()
}

func keyU64(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

// SetupCoopRing initializes the cooperative's multilateral clearing ring on
// ClearRing and labels this realm's treasury as "Guild Coop".
func SetupCoopRing(cur realm, name string) uint64 {
	if coopRingID != 0 {
		panic("clearring_coop: cooperative ring already initialized")
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("clearring_coop: invalid caller address")
	}
	cleanName := strings.TrimSpace(name)
	if cleanName == "" || len(cleanName) > 64 {
		panic("clearring_coop: name must be 1..64 characters")
	}

	// Cross-realm setup on ClearRing: this realm becomes a labeled ring participant.
	ringID := clearring.CreateRing(cross(cur), cleanName)
	clearring.RegisterMemberLabel(cross(cur), ringID, "Guild Coop")

	steward = caller
	coopRingID = ringID
	coopName = cleanName

	chain.Emit(
		"CoopRingInitialized",
		"ringID", strconv.FormatUint(ringID, 10),
		"steward", caller.String(),
		"name", cleanName,
	)
	return ringID
}

// TransferSteward rotates cooperative stewardship so privileged payable issuance
// is never permanently tied to a single EOA key.
func TransferSteward(cur realm, newSteward address) {
	if coopRingID == 0 {
		panic("clearring_coop: cooperative not initialized")
	}
	if cur.Previous().Address() != steward {
		panic("clearring_coop: only steward can transfer stewardship")
	}
	if !newSteward.IsValid() || newSteward == steward {
		panic("clearring_coop: invalid newSteward address")
	}
	old := steward
	steward = newSteward
	chain.Emit("CoopStewardTransferred", "oldSteward", old.String(), "newSteward", newSteward.String())
}

// RecordGuildPayable commits this cooperative realm's address as debtor owing
// creditor amount ugnot inside the cooperative's ClearRing ring.
func RecordGuildPayable(cur realm, creditor address, amount int64, memo string) uint64 {
	if coopRingID == 0 {
		panic("clearring_coop: cooperative not initialized")
	}
	if cur.Previous().Address() != steward {
		panic("clearring_coop: only steward can bind guild treasury payables")
	}

	// Composable cross-realm debt registration: ClearRing binds cur.Previous().Address()
	// (this cooperative realm's address) cleanly and unforgeably!
	obID := clearring.RegisterCrossRealmDebt(cross(cur), coopRingID, creditor, amount, memo)

	nextPayableID++
	p := &CoopPayable{
		id:           nextPayableID,
		obligationID: obID,
		creditor:     creditor,
		amount:       amount,
		memo:         strings.TrimSpace(memo),
		blockHeight:  runtime.ChainHeight(),
	}
	payables.Set(keyU64(p.id), p)

	chain.Emit(
		"CoopPayableRecorded",
		"obligationID", strconv.FormatUint(obID, 10),
		"creditor", creditor.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return obID
}

// RunCoopClearing permissionlessly triggers atomic multilateral cycle clearing
// across the cooperative's ring, cancelling circular debts with 0 ugnot cash.
func RunCoopClearing(cur realm) (int, int64) {
	if coopRingID == 0 {
		panic("clearring_coop: cooperative not initialized")
	}
	cycles, gross := clearring.ClearCycles(cross(cur), coopRingID)
	if cycles > 0 {
		coopRoundsRun++
		coopCyclesCleared += cycles
		coopGrossCleared += gross
		chain.Emit(
			"CoopCyclesCleared",
			"ringID", strconv.FormatUint(coopRingID, 10),
			"cycles", strconv.Itoa(cycles),
			"grossCleared", strconv.FormatInt(gross, 10),
		)
	}
	return cycles, gross
}

// CoopRingID returns the linked ClearRing ring ID (0 if uninitialized).
func CoopRingID() uint64 {
	return coopRingID
}

// CoopSteward returns the current steward address.
func CoopSteward() address {
	return steward
}

// CoopStats returns (ringID, roundsRun, cyclesCleared, grossClearedUGNOT).
func CoopStats() (uint64, int, int, int64) {
	return coopRingID, coopRoundsRun, coopCyclesCleared, coopGrossCleared
}

func safeCell(s string) string {
	return strings.ReplaceAll(sanitize.TableCell(s), "$", `\$`)
}

func safeInline(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "$", `\$`)
}

func realmPaths() (string, string) {
	pkg := unsafe.CurrentRealm().PkgPath()
	if strings.HasPrefix(pkg, "gno.land/") {
		rel := strings.TrimPrefix(pkg, "gno.land")
		idx := strings.LastIndex(rel, "/")
		if idx > 0 {
			return rel, rel[:idx] + "/clearring"
		}
		return rel, defaultClearRingRelPath
	}
	return defaultSelfRelPath, defaultClearRingRelPath
}

// Render serves a gnoweb v1.6+ status dashboard for the Builder Guild Settlement
// Cooperative, linking directly to its live ClearRing graph dashboard.
func Render(path string) string {
	selfBase, crBase := realmPaths()

	var b strings.Builder
	b.Grow(3072)

	b.WriteString("# ClearRing Coop — Builder Guild Settlement Cooperative\n\n")
	if coopRingID == 0 {
		b.WriteString("<gno-button href=\"" + crBase + "\" label=\"Open ClearRing Clearinghouse\" variant=\"outline\" />\n\n")
		b.WriteString("_Cooperative clearing ring not initialized yet. Call `SetupCoopRing(name)` to link this guild realm with ClearRing._\n\n")
		b.WriteString("<gno-frame>\n")
		b.WriteString("<gno-form exec=\"SetupCoopRing\">\n")
		b.WriteString("<gno-input name=\"name\" type=\"text\" placeholder=\"Cooperative Ring Name (e.g. Builder Guild Coop)\" required=\"true\" />\n")
		b.WriteString("</gno-form>\n")
		b.WriteString("</gno-frame>\n")
		return b.String()
	}

	ridStr := strconv.FormatUint(coopRingID, 10)
	ringSnap := clearring.GetRing(coopRingID)

	b.WriteString("<gno-button href=\"" + crBase + ":ring/" + ridStr + "\" label=\"Open Live Clearing Graph (Ring #" + ridStr + ")\" variant=\"success\" /> ")
	b.WriteString("<gno-button href=\"" + selfBase + "$help&func=RunCoopClearing\" label=\"Run Zero-Cash Cycle Clearing\" variant=\"outline\" />\n\n")
	b.WriteString("Composable cross-realm demonstration (**" + safeInline(coopName) + "**): guild treasuries bind contributor payables via `clearring.RegisterCrossRealmDebt(cross(cur), ...)` and cancel circular member invoices with **`0 ugnot` cash**.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Linked Ring\n\n")
	b.WriteString("[Ring #" + ridStr + "](" + crBase + ":ring/" + ridStr + ") · **" + strconv.Itoa(ringSnap.MemberCount) + "** members\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Cycle-Cleared (0 Cash)\n\n")
	b.WriteString("**" + ringsvg.FormatUGNOT(ringSnap.TotalCycleCleared) + "** (**" + ringsvg.FormatBpsPct(ringSnap.LiquiditySavedBps) + "** saved)\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("<gno-frame>\n")
	b.WriteString("### Coop Triggers\n\n")
	b.WriteString("**" + strconv.Itoa(coopCyclesCleared) + "** cycles across **" + strconv.Itoa(coopRoundsRun) + "** runs\n")
	b.WriteString("</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Guild Treasury Payables Registered on ClearRing\n\n")
	if payables.Size() == 0 {
		b.WriteString("_No guild payables recorded yet._\n\n")
	} else {
		b.WriteString("| # | ClearRing Obligation | Creditor | Original | Cycle-Cleared | Remaining | Status | Memo |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- | --- |\n")
		shown := 0
		payables.ReverseIterate("", "", func(_ string, val any) bool {
			if shown >= maxPageSize {
				return true
			}
			p, ok := val.(*CoopPayable)
			if !ok {
				return false
			}
			ob := clearring.GetObligation(p.obligationID)
			oidStr := strconv.FormatUint(p.obligationID, 10)
			b.WriteString("| " + strconv.FormatUint(p.id, 10) +
				" | [#" + oidStr + "](" + crBase + ":obligation/" + oidStr + ")" +
				" | `" + ringsvg.ShortAddr(p.creditor.String()) + "`" +
				" | " + ringsvg.FormatUGNOT(ob.OriginalAmount) +
				" | **" + ringsvg.FormatUGNOT(ob.CycleReducedAmount) + "**" +
				" | " + ringsvg.FormatUGNOT(ob.RemainingAmount) +
				" | `" + ob.Status + "`" +
				" | " + safeCell(p.memo) + " |\n")
			shown++
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Cross-Realm Composition Pattern\n\n")
	b.WriteString("```go\n// 1. Bind guild realm treasury as debtor on ClearRing:\nobID := clearring.RegisterCrossRealmDebt(cross(cur), coopRingID, creditor, amount, memo)\n\n// 2. Cancel every closed obligation loop with 0 ugnot cash:\ncycles, grossCleared := clearring.ClearCycles(cross(cur), coopRingID)\n```\n")

	return b.String()
}
