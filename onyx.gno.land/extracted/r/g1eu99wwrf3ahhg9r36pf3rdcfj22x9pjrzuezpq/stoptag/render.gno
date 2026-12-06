package stoptag

import (
	"strconv"
	"strings"
	"time"
)

// assetPathPrefix starts the render path of an asset status page. The QR
// label on an asset links to <gnoweb>/r/<namespace>/stoptag:asset/<LABEL>.
const assetPathPrefix = "asset/"

// frameworkNotice tells visitors that writes are not live yet. Delete it once
// the lifecycle entry points are implemented.
const frameworkNotice = "> Framework build: the lifecycle calls are declared and reject every " +
	"transaction until they are implemented. Role grants work.\n\n"

// Render serves the walletless pages gnoweb shows:
//
//	""             index: every asset, its status and revision, and the staff
//	"asset/LABEL"  status page of one asset (the QR target)
//
// Any other path gets a not-found page. Render only reads state.
func Render(path string) string {
	switch {
	case path == "":
		return renderIndex()
	case strings.HasPrefix(path, assetPathPrefix):
		return renderAsset(strings.TrimPrefix(path, assetPathPrefix))
	default:
		return renderNotFound()
	}
}

// realmLink is the gnoweb path of this realm, e.g. "/r/<namespace>/stoptag".
func realmLink() string {
	return strings.TrimPrefix(pkgPath, "gno.land")
}

// assetLink is the gnoweb path of an asset status page.
func assetLink(label string) string {
	return realmLink() + ":" + assetPathPrefix + label
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# StopTag\n\n")
	b.WriteString("**A fault blocks checkout until a different, authorized inspector clears that exact repair revision.**\n\n")
	b.WriteString(frameworkNotice)

	b.WriteString("## Assets\n\n")
	if len(assets) == 0 {
		b.WriteString("No assets registered yet.\n\n")
	} else {
		b.WriteString("| Asset | Status | Checkout | Revision | Updated (UTC) |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for _, a := range assets {
			b.WriteString("| [" + a.Label + "](" + assetLink(a.Label) + ") | " +
				statusBadge(a.Status) + " | " + checkoutText(a) + " | " +
				strconv.FormatUint(a.Rev, 10) + " | " + formatTime(a.UpdatedAt) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Staff\n\n")
	b.WriteString("| Address | Roles |\n|---|---|\n")
	b.WriteString("| `" + adminAddress.String() + "` | " + rolesOf(adminAddress).String() + " |\n")
	for _, m := range staff {
		if m.Addr == adminAddress {
			continue
		}
		b.WriteString("| `" + m.Addr.String() + "` | " + m.Roles.String() + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Rules\n\n")
	b.WriteString("1. The desk issues an AVAILABLE asset to a borrower's address.\n")
	b.WriteString("2. The borrower returns it, or reports a fault at return: the asset is HELD.\n")
	b.WriteString("3. A maintainer records the repair: REPAIR_RECORDED. Checkout is still refused.\n")
	b.WriteString("4. An inspector who did not record that repair clears that exact revision: AVAILABLE.\n")
	b.WriteString("5. A new fault before clearance puts the asset back on HELD and voids the pending repair.\n")
	return b.String()
}

func renderAsset(label string) string {
	if !validLabel(label) {
		return renderNotFound()
	}
	a := findAsset(label)
	if a == nil {
		return "# Unknown asset\n\nNo asset is registered under " + label + ".\n\n[All assets](" + realmLink() + ")\n"
	}

	var b strings.Builder
	b.WriteString("# " + a.Label + "\n\n")
	b.WriteString(statusBadge(a.Status) + " · " + checkoutText(a) + "\n\n")
	b.WriteString(frameworkNotice)

	b.WriteString("| Field | Value |\n|---|---|\n")
	b.WriteString("| Revision | " + strconv.FormatUint(a.Rev, 10) + " |\n")
	b.WriteString("| Updated | " + formatTime(a.UpdatedAt) + " UTC · block " + strconv.FormatInt(a.UpdatedHeight, 10) + " |\n")
	b.WriteString("| Borrower | " + formatAddr(a.Borrower) + " |\n")
	b.WriteString("| Fault | " + a.Fault.String() + " |\n")
	b.WriteString("| Pending repair | " + formatRepair(a.Repair) + " |\n")
	b.WriteString("| Last clearance | " + formatClearance(a.LastCleared) + " |\n\n")

	b.WriteString("## Recent transitions\n\n")
	if len(a.History) == 0 {
		b.WriteString("No transitions recorded.\n\n")
	} else {
		b.WriteString("Newest first; at most " + strconv.Itoa(MaxHistory) + " are kept, older ones remain in transaction events.\n\n")
		b.WriteString("| Rev | Action | Status | Signer | Code | Block | Time (UTC) |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		for i := len(a.History) - 1; i >= 0; i-- {
			t := a.History[i]
			b.WriteString("| " + strconv.FormatUint(t.Rev, 10) + " | " + t.Action.String() + " | " +
				t.From.String() + " → " + t.To.String() + " | " + formatAddr(t.Actor) + " | " +
				transitionCode(t) + " | " + strconv.FormatInt(t.Height, 10) + " | " + formatTime(t.Time) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("[All assets](" + realmLink() + ")\n")
	return b.String()
}

func renderNotFound() string {
	return "# Not found\n\nOpen the [index](" + realmLink() + ") or an asset page at `" +
		realmLink() + ":" + assetPathPrefix + "<LABEL>`.\n"
}

// statusBadge is the status with a colour marker, readable at a glance on a phone.
func statusBadge(s AssetStatus) string {
	switch s {
	case StatusAvailable:
		return "🟢 **AVAILABLE**"
	case StatusCheckedOut:
		return "🔵 **CHECKED_OUT**"
	case StatusHeld:
		return "🔴 **HELD**"
	case StatusRepairRecorded:
		return "🟡 **REPAIR_RECORDED**"
	default:
		return "**" + s.String() + "**"
	}
}

// checkoutText says whether the asset can be issued now, and why not.
func checkoutText(a *Asset) string {
	switch a.Status {
	case StatusAvailable:
		return "available for checkout"
	case StatusCheckedOut:
		return "checked out"
	case StatusHeld:
		return "checkout blocked: waiting for a recorded repair"
	case StatusRepairRecorded:
		if a.Repair != nil {
			return "checkout blocked: repair rev " + strconv.FormatUint(a.Repair.Rev, 10) +
				" waits for an independent inspector"
		}
		return "checkout blocked: repair waits for an independent inspector"
	default:
		return "not registered"
	}
}

// transitionCode renders the fault or repair code stored on a transition.
func transitionCode(t Transition) string {
	switch t.Action {
	case ActionReportFault, ActionHold:
		return FaultCode(t.Code).String()
	case ActionRecordRepair:
		return RepairCode(t.Code).String()
	default:
		return "—"
	}
}

func formatRepair(r *RepairRevision) string {
	if r == nil {
		return "—"
	}
	return "rev " + strconv.FormatUint(r.Rev, 10) + " · " + r.Code.String() +
		" · recorded by " + formatAddr(r.Maintainer) + " · " + formatTime(r.RecordedAt) + " UTC"
}

func formatClearance(r *RepairRevision) string {
	if r == nil {
		return "—"
	}
	return "repair rev " + strconv.FormatUint(r.Rev, 10) + " · recorded by " + formatAddr(r.Maintainer) +
		" · cleared by " + formatAddr(r.Inspector) + " · " + formatTime(r.ClearedAt) + " UTC"
}

func formatAddr(a address) string {
	if a == "" {
		return "—"
	}
	return "`" + a.String() + "`"
}

// formatTime renders a unix-seconds block time; 0 means never.
func formatTime(sec int64) string {
	if sec == 0 {
		return "—"
	}
	return time.Unix(sec, 0).UTC().Format("2006-01-02 15:04")
}
