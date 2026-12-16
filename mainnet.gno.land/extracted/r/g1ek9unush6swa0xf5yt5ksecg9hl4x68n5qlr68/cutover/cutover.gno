package cutover

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	pcut "gno.land/p/g1ek9unush6swa0xf5yt5ksecg9hl4x68n5qlr68/cutover"
)

const maxAuditEntries = 64 // shortcut: cap log size in RAM, migrate to avl.Tree if >64 upgrades per app

type AuditEntry struct {
	Seq     int
	Action  string // REGISTERED, STAGED, PROMOTED, REJECTED, ROLLED_BACK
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
	Active     pcut.Version
	Prev       pcut.Version
	Staged     map[string]pcut.Version
	StagedList []string
	Rules      []pcut.Rule
	AuditLog   []AuditEntry
	LastReport *pcut.Report
}

var (
	apps     = make(map[string]*App)
	appOrder []string
)

func mustGetApp(appID string) *App {
	app, ok := apps[appID]
	if !ok {
		panic("cutover: app not found: " + appID)
	}
	return app
}

func assertAuthorized(cur realm, app *App) address {
	caller := cur.Previous().Address()
	if !app.PublicDemo && caller != app.Owner {
		panic("cutover: unauthorized caller (owner only)")
	}
	return caller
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

// RegisterApp registers a new Blue/Green routed app with its initial Blue version and shadow-invariant rules.
func RegisterApp(cur realm, appID string, blue pcut.Version, rules []pcut.Rule, publicDemo bool) {
	appID = strings.TrimSpace(appID)
	if appID == "" || strings.Contains(appID, "/") || strings.Contains(appID, " ") {
		panic("cutover: invalid appID")
	}
	if _, exists := apps[appID]; exists {
		panic("cutover: app already exists: " + appID)
	}
	if blue == nil || strings.TrimSpace(blue.VersionID()) == "" {
		panic("cutover: initial blue version cannot be nil or empty")
	}

	caller := cur.Previous().Address()
	app := &App{
		ID:         appID,
		Owner:      caller,
		PublicDemo: publicDemo,
		Active:     blue,
		Staged:     make(map[string]pcut.Version),
		Rules:      rules,
	}
	appendAudit(app, "REGISTERED", "none", blue.VersionID(), caller, "Initial Blue version registered")
	apps[appID] = app
	appOrder = append(appOrder, appID)

	chain.Emit("CutoverRegistered",
		"app", appID,
		"version", blue.VersionID(),
		"owner", caller.String(),
	)
}

// StageVersion registers a candidate Green version for deterministic verification.
func StageVersion(cur realm, appID string, green pcut.Version) {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)
	if green == nil || strings.TrimSpace(green.VersionID()) == "" {
		panic("cutover: green version cannot be nil or empty")
	}

	verID := green.VersionID()
	if _, exists := app.Staged[verID]; !exists {
		app.StagedList = append(app.StagedList, verID)
	}
	app.Staged[verID] = green
	appendAudit(app, "STAGED", app.Active.VersionID(), verID, caller, "Staged Green candidate "+verID)

	chain.Emit("CutoverStaged", "app", appID, "version", verID)
}

// Promote verifies Active (Blue) vs staged Green.
// BRAKE: blocks promotion on any invariant violation and logs the refusal receipt on-chain.
// ACCELERATOR: flips Active -> Green atomically in 1 transaction when all checks pass.
func Promote(cur realm, appID string, versionID string) string {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)

	green, ok := app.Staged[versionID]
	if !ok {
		panic("cutover: staged version not found: " + versionID)
	}

	report := pcut.Verify(app.Active, green, app.Rules)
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

	prev := app.Active
	app.Prev = prev
	app.Active = green
	appendAudit(app, "PROMOTED", prev.VersionID(), green.VersionID(), caller,
		"ATOMIC CUTOVER: all "+strconv.Itoa(report.CheckedRules)+" invariants passed")

	chain.Emit("CutoverPromoted", "app", appID, "from", prev.VersionID(), "to", green.VersionID())
	return formatted
}

// Rollback restores the previous verified version atomically in 1 transaction.
func Rollback(cur realm, appID string) string {
	app := mustGetApp(appID)
	caller := assertAuthorized(cur, app)
	if app.Prev == nil {
		panic("cutover: no previous version available for rollback")
	}

	fromID := app.Active.VersionID()
	toID := app.Prev.VersionID()
	app.Active, app.Prev = app.Prev, app.Active
	appendAudit(app, "ROLLED_BACK", fromID, toID, caller, "1-tx atomic rollback to "+toID)

	chain.Emit("CutoverRolledBack", "app", appID, "from", fromID, "to", toID)
	return "ROLLED_BACK: " + fromID + " -> " + toID
}

func ActiveVersion(appID string) string {
	return mustGetApp(appID).Active.VersionID()
}

// Render serves the permanent gnoweb router:
// - ""                 -> Control Plane Dashboard
// - "app/<id>"         -> Active version's Render("")
// - "app/<id>/<route>" -> Active version's Render("<route>")
// - "audit/<id>"       -> Immutable audit & refusal ledger
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderDashboard()
	}

	parts := strings.SplitN(path, "/", 3)
	switch parts[0] {
	case "app":
		if len(parts) < 2 {
			return "# Cutover\n\nSpecify an app: `app/<appID>`"
		}
		app, ok := apps[parts[1]]
		if !ok {
			return "# 404\n\nApp `" + pcut.EscapeMarkdown(parts[1]) + "` not registered on Cutover."
		}
		sub := ""
		if len(parts) == 3 {
			sub = parts[2]
		}
		return app.Active.Render(sub) +
			"\n\n---\n*Routed via Cutover · Active: `" + pcut.EscapeMarkdown(app.Active.VersionID()) +
			"` · [Control Plane](.) · [Audit Log](audit/" + pcut.EscapeMarkdown(app.ID) + ")*\n"

	case "audit":
		if len(parts) < 2 {
			return "# Cutover Audit\n\nSpecify an app: `audit/<appID>`"
		}
		app, ok := apps[parts[1]]
		if !ok {
			return "# 404\n\nApp `" + pcut.EscapeMarkdown(parts[1]) + "` not found."
		}
		return renderAudit(app)

	default:
		return "# 404\n\nUnknown Cutover path `" + pcut.EscapeMarkdown(path) + "`. [Back to Dashboard](.)"
	}
}

func renderDashboard() string {
	var b strings.Builder
	b.WriteString("# Cutover — Zero-Downtime Blue/Green Upgrades for Immutable Realms\n\n")
	b.WriteString("One permanent `gnoweb` URL. Deterministic shadow-invariant checks block broken upgrades and flip valid `v1 -> v2` releases atomically in 1 transaction.\n\n")

	if len(appOrder) == 0 {
		b.WriteString("*No apps registered yet.*\n")
		return b.String()
	}

	b.WriteString("## Registered Apps\n\n")
	b.WriteString("| App | Active (Live) | Rollback Target | Staged Candidates | Rules | Permanent Route | Audit |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :---: | :--- | :--- |\n")
	for _, id := range appOrder {
		app := apps[id]
		prev := "none"
		if app.Prev != nil {
			prev = "`" + pcut.EscapeMarkdown(app.Prev.VersionID()) + "`"
		}
		staged := "none"
		if len(app.StagedList) > 0 {
			staged = strings.Join(app.StagedList, ", ")
		}
		b.WriteString("| `" + pcut.EscapeMarkdown(app.ID) + "` | **`" + pcut.EscapeMarkdown(app.Active.VersionID()) + "`** | " + prev + " | " + pcut.EscapeMarkdown(staged) + " | " + strconv.Itoa(len(app.Rules)) + " | [Open App](app/" + pcut.EscapeMarkdown(app.ID) + ") | [Audit](audit/" + pcut.EscapeMarkdown(app.ID) + ") |\n")
	}

	if demo, ok := apps["treasury"]; ok {
		b.WriteString("\n## 10-Second Live Test (`treasury`)\n\n")
		b.WriteString("- **Brake:** [Promote Broken v2]($help&func=Promote&appID=treasury&versionID=v2.0.0-broken) — blocked on-chain with 4 exact invariant violations.\n")
		b.WriteString("- **Accelerator:** [Promote Valid v2]($help&func=Promote&appID=treasury&versionID=v2.0.0-valid) — atomic 1-tx cutover on the same permanent URL.\n")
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
	b.WriteString("# Cutover Audit Ledger: `" + pcut.EscapeMarkdown(app.ID) + "`\n\n")
	b.WriteString("**Active Version:** `" + pcut.EscapeMarkdown(app.Active.VersionID()) + "` · [Open Live App](app/" + pcut.EscapeMarkdown(app.ID) + ") · [Control Plane](.)\n\n")
	b.WriteString("| # | Action | Transition | Block | Summary |\n")
	b.WriteString("| :---: | :--- | :--- | :---: | :--- |\n")
	for i := len(app.AuditLog) - 1; i >= 0; i-- {
		e := app.AuditLog[i]
		b.WriteString("| " + strconv.Itoa(e.Seq) + " | `" + e.Action + "` | `" + pcut.EscapeMarkdown(e.FromVer) + " -> " + pcut.EscapeMarkdown(e.ToVer) + "` | " + strconv.FormatInt(e.Height, 10) + " | " + pcut.EscapeMarkdown(e.Summary) + " |\n")
	}
	if app.LastReport != nil {
		b.WriteString("\n## Last Shadow-Invariant Report\n\n")
		b.WriteString(pcut.FormatReport(*app.LastReport))
	}
	return b.String()
}
