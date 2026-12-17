package cutover2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	pcut "gno.land/p/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover2"
)

const maxAuditEntries = 64

type VersionSlot struct {
	Ver       pcut.Version
	RealmAddr address // Unforgeable GnoVM realm address captured from cur.Previous().Address()
}

type AuditEntry struct {
	Seq     int
	Action  string // REGISTERED, STAGED, PROMOTED, REJECTED, ROLLED_BACK, EXECUTED
	FromVer string
	ToVer   string
	Actor   address
	Height  int64
	Summary string
}

type App struct {
	ID         string
	Owner      address
	PublicDemo bool
	Active     VersionSlot
	Prev       *VersionSlot
	Staged     map[string]VersionSlot
	StagedList []string
	Rules      []pcut.Rule
	AuditLog   []AuditEntry
	LastReport *pcut.Report
	ExecCount  int64
}

var (
	apps     = make(map[string]*App)
	appOrder []string
)

func mustGetApp(appID string) *App {
	app, ok := apps[appID]
	if !ok {
		panic("cutover2: app not found: " + appID)
	}
	return app
}

func assertAuthorized(cur realm, app *App) address {
	caller := cur.Previous().Address()
	if !app.PublicDemo && caller != app.Owner {
		panic("cutover2: unauthorized caller (owner only)")
	}
	return caller
}

func readBankerCoins(addr address) map[string]int64 {
	res := make(map[string]int64)
	if !addr.IsValid() {
		return res
	}
	b := banker.NewReadonlyBanker()
	coins := b.GetCoins(addr)
	for _, c := range coins {
		res[c.Denom] = c.Amount
	}
	return res
}

func appendAudit(app *App, action, fromVer, toVer string, actor address, summary string) {
	if len(app.AuditLog) >= maxAuditEntries {
		app.AuditLog = app.AuditLog[1:]
	}
	app.AuditLog = append(app.AuditLog, AuditEntry{
		Seq:     len(app.AuditLog) + 1,
		Action:  action,
		FromVer: fromVer,
		ToVer:   toVer,
		Actor:   actor,
		Height:  runtime.ChainHeight(),
		Summary: summary,
	})
}

// RegisterApp registers a new Blue/Green routed app.
// The initial Blue realm's unforgeable address is captured directly from cur.Previous().Address().
func RegisterApp(cur realm, appID string, blue pcut.Version, rules []pcut.Rule, publicDemo bool) {
	appID = strings.TrimSpace(appID)
	if appID == "" || strings.Contains(appID, "/") || strings.Contains(appID, " ") {
		panic("cutover2: invalid appID")
	}
	if _, exists := apps[appID]; exists {
		panic("cutover2: app already exists: " + appID)
	}
	if blue == nil || strings.TrimSpace(blue.VersionID()) == "" {
		panic("cutover2: initial blue version cannot be nil or empty")
	}

	caller := cur.Previous().Address()
	app := &App{
		ID:         appID,
		Owner:      caller,
		PublicDemo: publicDemo,
		Active:     VersionSlot{Ver: blue, RealmAddr: caller},
		Staged:     make(map[string]VersionSlot),
		Rules:      rules,
	}
	appendAudit(app, "REGISTERED", "none", blue.VersionID(), caller, "Initial Blue version registered ("+caller.String()+")")
	apps[appID] = app
	appOrder = append(appOrder, appID)

	chain.Emit("CutoverRegistered",
		"app", appID,
		"version", blue.VersionID(),
		"realm_addr", caller.String(),
	)
}

// StageVersion registers a candidate Green version and binds its unforgeable GnoVM realm address.
func StageVersion(cur realm, appID string, green pcut.Version) {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)
	if green == nil || strings.TrimSpace(green.VersionID()) == "" {
		panic("cutover2: green version cannot be nil or empty")
	}

	verID := green.VersionID()
	if _, exists := app.Staged[verID]; !exists {
		app.StagedList = append(app.StagedList, verID)
	}
	app.Staged[verID] = VersionSlot{Ver: green, RealmAddr: caller}
	appendAudit(app, "STAGED", app.Active.Ver.VersionID(), verID, caller, "Staged Green candidate "+verID+" ("+caller.String()+")")

	chain.Emit("CutoverStaged", "app", appID, "version", verID, "realm_addr", caller.String())
}

// CheckCandidate runs a read-only shadow + unforgeable banker invariant check.
func CheckCandidate(appID string, versionID string) pcut.Report {
	app := mustGetApp(appID)
	green, ok := app.Staged[versionID]
	if !ok {
		panic("cutover2: staged version not found: " + versionID)
	}
	blueCoins := readBankerCoins(app.Active.RealmAddr)
	greenCoins := readBankerCoins(green.RealmAddr)
	return pcut.VerifyWithCoins(app.Active.Ver, green.Ver, blueCoins, greenCoins, app.Rules)
}

// Promote verifies Active (Blue) vs staged Green using both reported invariants
// AND unforgeable on-chain banker balances read from each version's GnoVM realm address.
func Promote(cur realm, appID string, versionID string) string {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)

	green, ok := app.Staged[versionID]
	if !ok {
		panic("cutover2: staged version not found: " + versionID)
	}

	blueCoins := readBankerCoins(app.Active.RealmAddr)
	greenCoins := readBankerCoins(green.RealmAddr)
	report := pcut.VerifyWithCoins(app.Active.Ver, green.Ver, blueCoins, greenCoins, app.Rules)
	app.LastReport = &report
	formatted := pcut.FormatReport(report)

	if !report.Passed {
		appendAudit(app, "REJECTED", report.FromVersion, report.ToVersion, caller,
			"BLOCKED: "+strconv.Itoa(len(report.Violations))+" invariant violation(s)")
		chain.Emit("CutoverRejected",
			"app", appID,
			"from", report.FromVersion,
			"to", report.ToVersion,
			"violations", strconv.Itoa(len(report.Violations)),
		)
		return formatted
	}

	prevCopy := app.Active
	app.Prev = &prevCopy
	app.Active = green
	appendAudit(app, "PROMOTED", prevCopy.Ver.VersionID(), green.Ver.VersionID(), caller,
		"ATOMIC CUTOVER: all "+strconv.Itoa(report.CheckedRules)+" shadow + banker invariants passed")

	chain.Emit("CutoverPromoted", "app", appID, "from", prevCopy.Ver.VersionID(), "to", green.Ver.VersionID())
	return formatted
}

// Rollback restores the previous verified version atomically in 1 transaction.
func Rollback(cur realm, appID string) string {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)
	if app.Prev == nil {
		panic("cutover2: no previous version available for rollback")
	}

	fromID := app.Active.Ver.VersionID()
	toID := app.Prev.Ver.VersionID()
	prevSlot := *app.Prev
	oldActive := app.Active
	app.Active = prevSlot
	app.Prev = &oldActive
	appendAudit(app, "ROLLED_BACK", fromID, toID, caller, "1-tx atomic rollback to "+toID)

	chain.Emit("CutoverRolledBack", "app", appID, "from", fromID, "to", toID)
	return "ROLLED_BACK: " + fromID + " -> " + toID
}

// Exec forwards a real state-changing write call to whichever version is currently active.
// External users and contracts call one permanent router address for both reads and writes.
func Exec(cur realm, appID string, action string, arg string) string {
	app := mustGetApp(appID)
	caller := cur.Previous().Address()
	res := app.Active.Ver.Exec(cross(cur), caller, action, arg)
	app.ExecCount++
	verID := app.Active.Ver.VersionID()
	appendAudit(app, "EXECUTED", verID, verID, caller, "Exec("+action+"): "+res)
	chain.Emit("CutoverExecuted",
		"app", appID,
		"version", verID,
		"action", action,
		"caller", caller.String(),
	)
	return res
}

func ActiveVersion(appID string) string {
	return mustGetApp(appID).Active.Ver.VersionID()
}

func ActiveRealmAddress(appID string) address {
	return mustGetApp(appID).Active.RealmAddr
}

// Render serves the permanent gnoweb router:
// - ""                       -> Control Plane Dashboard
// - "app/<id>"               -> Active version's Render("")
// - "app/<id>/<route>"       -> Active version's Render("<route>")
// - "audit/<id>"             -> Immutable audit & refusal ledger
// - "check/<id>/<versionID>" -> Live shadow + banker invariant preview
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderDashboard()
	}

	parts := strings.SplitN(path, "/", 3)
	switch parts[0] {
	case "app":
		if len(parts) < 2 {
			return "# Groot (cutover2)\n\nSpecify an app: `app/<appID>`"
		}
		app, ok := apps[parts[1]]
		if !ok {
			return "# 404\n\nApp `" + pcut.EscapeMarkdown(parts[1]) + "` not registered on Groot."
		}
		sub := ""
		if len(parts) == 3 {
			sub = parts[2]
		}
		activeCoins := readBankerCoins(app.Active.RealmAddr)
		ugnotBal := activeCoins["ugnot"]
		return app.Active.Ver.Render(sub) +
			"\n\n---\n*Routed via Groot (`cutover2`) · Active: `" + pcut.EscapeMarkdown(app.Active.Ver.VersionID()) +
			"` · On-Chain Banker Balance: `" + strconv.FormatInt(ugnotBal, 10) + " ugnot`" +
			" · Routed Writes: `" + strconv.FormatInt(app.ExecCount, 10) +
			"` · [Control Plane](.) · [Audit Log](audit/" + pcut.EscapeMarkdown(app.ID) + ")*\n"

	case "audit":
		if len(parts) < 2 {
			return "# Groot Audit\n\nSpecify an app: `audit/<appID>`"
		}
		app, ok := apps[parts[1]]
		if !ok {
			return "# 404\n\nApp `" + pcut.EscapeMarkdown(parts[1]) + "` not found."
		}
		return renderAudit(app)

	case "check":
		if len(parts) < 3 {
			return "# Groot Check\n\nSpecify `check/<appID>/<versionID>`"
		}
		app, ok := apps[parts[1]]
		if !ok {
			return "# 404\n\nApp `" + pcut.EscapeMarkdown(parts[1]) + "` not found."
		}
		if _, ok := app.Staged[parts[2]]; !ok {
			return "# 404\n\nStaged version `" + pcut.EscapeMarkdown(parts[2]) + "` not found."
		}
		rep := CheckCandidate(parts[1], parts[2])
		return "# Groot Live Verification: `" + pcut.EscapeMarkdown(parts[1]) + "` -> `" + pcut.EscapeMarkdown(parts[2]) + "`\n\n" +
			pcut.FormatReport(rep)

	default:
		return "# 404\n\nUnknown Groot path `" + pcut.EscapeMarkdown(path) + "`. [Back to Dashboard](.)"
	}
}

func renderDashboard() string {
	var b strings.Builder
	b.WriteString("# Groot (`cutover2`) — Blue/Green Upgrade Router & Banker Safety Gate\n\n")
	b.WriteString("One permanent `gnoweb` URL and one permanent `Exec()` write entrypoint. Unforgeable `chain/banker` balance checks + shadow invariants block lying or broken `v2` upgrades and flip verified releases live in 1 transaction.\n\n")

	if len(appOrder) == 0 {
		b.WriteString("*No apps registered yet.*\n")
		return b.String()
	}

	b.WriteString("## Registered Apps\n\n")
	b.WriteString("| App | Active (Live) | Banker Balance | Routed Writes | Rollback Target | Permanent Route | Audit |\n")
	b.WriteString("| :--- | :--- | :---: | :---: | :--- | :--- | :--- |\n")
	for _, id := range appOrder {
		app := apps[id]
		prev := "none"
		if app.Prev != nil {
			prev = "`" + pcut.EscapeMarkdown(app.Prev.Ver.VersionID()) + "`"
		}
		bal := readBankerCoins(app.Active.RealmAddr)["ugnot"]
		b.WriteString("| `" + pcut.EscapeMarkdown(app.ID) + "` | **`" + pcut.EscapeMarkdown(app.Active.Ver.VersionID()) + "`** | `" + strconv.FormatInt(bal, 10) + " ugnot` | " + strconv.FormatInt(app.ExecCount, 10) + " | " + prev + " | [Open App](app/" + pcut.EscapeMarkdown(app.ID) + ") | [Audit](audit/" + pcut.EscapeMarkdown(app.ID) + ") |\n")
	}

	if demo, ok := apps["treasury"]; ok {
		b.WriteString("\n## 10-Second Live Test (`treasury`)\n\n")
		b.WriteString("- **Brake (Lying v2):** [Promote Lying/Broken v2]($help&func=Promote&appID=treasury&versionID=v2.0.0-broken) — caught by unforgeable `chain/banker` balance check + route check.\n")
		b.WriteString("- **Accelerator:** [Promote Valid v2]($help&func=Promote&appID=treasury&versionID=v2.0.0-valid) — atomic 1-tx cutover on the same permanent URL.\n")
		b.WriteString("- **Write Routing:** [Exec Write via Router]($help&func=Exec&appID=treasury&action=note&arg=Verified+on+gnoland-1) — forwards a real state-mutating write to the active realm.\n")
		b.WriteString("- **Rollback:** [Rollback 1-Tx]($help&func=Rollback&appID=treasury) — instant restore to previous verified version.\n")
		if demo.LastReport != nil {
			b.WriteString("\n### Latest Verification Receipt (`treasury`)\n\n")
			b.WriteString(pcut.FormatReport(*demo.LastReport))
		}
	}
	return b.String()
}

func renderAudit(app *App) string {
	var b strings.Builder
	b.WriteString("# Groot Audit Ledger: `" + pcut.EscapeMarkdown(app.ID) + "`\n\n")
	b.WriteString("**Active Version:** `" + pcut.EscapeMarkdown(app.Active.Ver.VersionID()) + "` · **Routed Writes:** `" + strconv.FormatInt(app.ExecCount, 10) + "` · [Open Live App](app/" + pcut.EscapeMarkdown(app.ID) + ") · [Control Plane](.)\n\n")
	b.WriteString("| # | Action | Transition | Block | Summary |\n")
	b.WriteString("| :---: | :--- | :--- | :---: | :--- |\n")
	for i := len(app.AuditLog) - 1; i >= 0; i-- {
		e := app.AuditLog[i]
		b.WriteString("| " + strconv.Itoa(e.Seq) + " | `" + e.Action + "` | `" + pcut.EscapeMarkdown(e.FromVer) + " -> " + pcut.EscapeMarkdown(e.ToVer) + "` | " + strconv.FormatInt(e.Height, 10) + " | " + pcut.EscapeMarkdown(e.Summary) + " |\n")
	}
	if app.LastReport != nil {
		b.WriteString("\n## Last Shadow & Banker Report\n\n")
		b.WriteString(pcut.FormatReport(*app.LastReport))
	}
	return b.String()
}
