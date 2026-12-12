// The dashboard.
//
// gnoweb calls Render(path) for this realm's URL, and it is the product's
// visible half: the urgency of a vault is meant to be readable at a glance,
// not decoded from timestamps. Everything Render shows is derived on read,
// so the page never disagrees with the state machine it describes.
//
// Paths:
//
//	""    every vault, newest urgency first
//	"<n>" one vault in detail
//	anything else  a short how-to
package vault2

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// RealmPath is this realm's package path, used for cross-links from the
// dashboard and available to consuming realms.
const RealmPath = "gno.land/r/nym-deadswitch001/vault2"

// Render is the gnoweb entry point.
func Render(path string) string {
	path = strings.TrimSpace(path)
	switch {
	case path == "":
		return renderHome()
	case isDigits(path):
		return renderVault(path)
	}
	return renderGuide()
}

// --- home ---

func renderHome() string {
	now := time.Now()
	ids := sortedVaultIDs()

	lines := []string{
		"# Dead Man's Switch",
		"",
		"An inheritance vault that must be kept alive. The owner pings on a",
		"schedule; a vault that stops pinging ages in public and becomes",
		"claimable by its registered heirs.",
		"",
	}

	if len(ids) == 0 {
		lines = append(lines, "No vaults yet.", "")
		return strings.Join(lines, "\n")
	}

	counts := [4]int{}
	for _, id := range ids {
		st := mustVault(id).Status(now)
		if st >= StatePing && st <= StateClaimable {
			counts[st]++
		}
	}
	lines = append(lines, ufmt.Sprintf(
		"**%s** ??? %s ?? %s ?? %s ?? %s",
		vaultCount(len(ids)),
		badge(StatePing, counts[0]),
		badge(StateAging, counts[1]),
		badge(StateGrace, counts[2]),
		badge(StateClaimable, counts[3]),
	), "")

	for _, id := range ids {
		lines = append(lines, "- "+vaultSummary(id, now))
	}
	lines = append(lines, "")
	return strings.Join(lines, "\n")
}

// vaultSummary is one dashboard row: link, state, owner, countdown, funds.
func vaultSummary(id int, now time.Time) string {
	v := mustVault(id)
	st := v.Status(now)

	parts := []string{
		ufmt.Sprintf("[#%d](/r/%s:%d)", id, strings.TrimPrefix(RealmPath, "gno.land/r/"), id),
		badge(st, -1),
		ufmt.Sprintf("`%s`", string(v.owner)),
	}

	if dl, ok := v.deadlineFor(now); ok {
		parts = append(parts, ufmt.Sprintf("%s in %s", deadlineName(st), human(dl.Sub(now))))
	}
	if !st.terminal() {
		parts = append(parts, ufmt.Sprintf("%d ugnot", v.gnot))
	}

	return strings.Join(parts, " ?? ")
}

// --- detail ---

func renderVault(rawID string) string {
	id, err := strconv.Atoi(rawID)
	if err != nil {
		return renderGuide()
	}
	raw := vaults.Get(strconv.Itoa(id))
	if raw == nil {
		return "# Vault not found\n\nNo vault is registered under id " + rawID + ".\n"
	}

	v := raw.(*Vault)
	now := time.Now()
	st := v.Status(now)

	lines := []string{
		ufmt.Sprintf("# Vault %d", id),
		"",
		ufmt.Sprintf("**State:** %s", badge(st, -1)),
		"",
		"## Clock",
		"- **Owner:** `" + string(v.owner) + "`",
		"- **Liveness:** " + livenessWord(v.Live(now), st),
		"- **Created:** " + stamp(v.createdAt),
		"- **Last ping:** " + stamp(v.lastPing),
		ufmt.Sprintf("- **Check-in every:** %s", human(v.checkIn)),
		ufmt.Sprintf("- **Aging window:** %s", human(v.agingWindow)),
		ufmt.Sprintf("- **Grace window:** %s", human(v.graceWindow)),
		ufmt.Sprintf("- **Claim window:** %s", human(v.claimWindow)),
	}

	if dl, ok := v.deadlineFor(now); ok {
		lines = append(lines, ufmt.Sprintf("- **Next deadline:** %s in %s",
			deadlineName(st), human(dl.Sub(now))))
		lines = append(lines, "- **At:** "+stamp(dl))
	}

	lines = append(lines, "", "## Timeline")
	for _, row := range v.timeline(now) {
		lines = append(lines, row)
	}

	if v.words != "" {
		lines = append(lines, "", "## Last words", "", "> "+v.words)
	}

	lines = append(lines, "", "## Funds")
	lines = append(lines, ufmt.Sprintf("- **ugnot:** %d", v.gnot))
	if v.gnotBase > 0 {
		lines = append(lines, ufmt.Sprintf("- **snapshotted at first claim:** %d", v.gnotBase))
	}
	if len(v.tokenKeys) == 0 {
		lines = append(lines, "- no GRC20 deposits")
	}
	for _, key := range v.tokenKeys {
		p := v.peekPot(key)
		if p == nil {
			continue
		}
		lines = append(lines, ufmt.Sprintf("- **%s:** %d", key, p.balance))
	}

	lines = append(lines, "", "## Guardians")
	// Quorum is size/2+1, which would read "1 of 0" on a guardianless
	// vault: a majority of nothing is not a quorum worth printing.
	if v.guardians.Size() == 0 {
		lines = append(lines,
			"Guardians move the clock, never the money.",
			"- none registered ??? the vault runs on the timeout alone")
	} else {
		lines = append(lines, ufmt.Sprintf(
			"Quorum is a strict majority: **%d of %d**. Guardians move the clock, never the money.",
			v.Quorum(), v.guardians.Size()))
		v.guardians.Iterate("", "", func(_ string, val any) bool {
			g := val.(*Guardian)
			mark := "pending"
			if g.attested {
				mark = "attested"
			}
			lines = append(lines, "- `"+string(g.addr)+"` ??? "+mark)
			return false
		})
	}
	if v.vetoed {
		lines = append(lines, "- **retired by owner veto**")
	} else if !v.openedAt.IsZero() {
		lines = append(lines, ufmt.Sprintf(
			"- **quorum opened the vault**, claimable %s unless the owner pings",
			human(v.openedAt.Sub(now))))
	}

	lines = append(lines, "", "## Heirs")
	if v.heirs.Size() == 0 {
		lines = append(lines, "- none registered")
	} else {
		v.heirs.Iterate("", "", func(_ string, val any) bool {
			h := val.(*Heir)
			mark := "waiting"
			if h.claimed {
				mark = "**claimed**"
			}
			lines = append(lines, ufmt.Sprintf("- `%s` ??? %s ??? %s",
				string(h.addr), percent(h.share), mark))
			return false
		})
	}

	lines = append(lines, "")
	return strings.Join(lines, "\n")
}

// --- guide ---

func renderGuide() string {
	return strings.Join([]string{
		"# Dead Man's Switch",
		"",
		"An inheritance vault that must be kept alive.",
		"",
		"## Paths",
		"",
		"- [`/r/" + strings.TrimPrefix(RealmPath, "gno.land/r/") + "`](/r/" +
			strings.TrimPrefix(RealmPath, "gno.land/r/") + ") ??? every vault",
		"- `:<id>` ??? one vault in detail, e.g. `/r/" +
			strings.TrimPrefix(RealmPath, "gno.land/r/") + ":1`",
		"",
		"## How a vault ages",
		"",
		"1. **ping** ???? ??? the owner has checked in inside the window",
		"2. **aging** ???? ??? a check-in was missed; the clock is visibly running out",
		"3. **grace** ???? ??? last chance; registered guardians may attest, and a",
		"   quorum opens the vault early ??? but never before the owner's veto window",
		"4. **claimable** ???? ??? heirs claim their registered shares; the owner is out",
		"",
		"Until claimable, one `Ping` from the owner revives the vault from any",
		"state. Nothing is ever forfeited: an unclaimed share re-opens the window.",
		"",
	}, "\n")
}

// --- helpers ---

// badge renders the state as a status dot with its name. A count at or above
// zero prints the tally too (the home page wants "???? 1 ping" and equally wants
// an honest "???? 0 grace" when the column is empty); a negative count prints
// the state alone for the detail pages.
func badge(st State, count int) string {
	dot, name := "", st.String()
	switch st {
	case StatePing:
		dot = "????"
	case StateAging:
		dot = "????"
	case StateGrace:
		dot = "????"
	case StateClaimable:
		dot = "????"
	case StateClosed:
		dot = "???"
	case StateCancelled:
		dot = "????"
	default:
		dot = "???"
	}
	if count >= 0 {
		return ufmt.Sprintf("%s %d %s", dot, count, name)
	}
	return dot + " " + name
}

// vaultCount pluralises the header tally: "**1 vault**" or "**42 vaults**".
func vaultCount(n int) string {
	if n == 1 {
		return "1 vault"
	}
	return ufmt.Sprintf("%d vaults", n)
}

func livenessWord(live bool, st State) string {
	if st.terminal() {
		return "settled ??? no obligation outstanding"
	}
	if live {
		return "**live** ??? check-in is current"
	}
	return "**not live** ??? the owner has missed a check-in"
}

// deadlineFor is the moment this vault is waiting on next.
func (v *Vault) deadlineFor(now time.Time) (time.Time, bool) {
	switch v.Status(now) {
	case StatePing:
		return v.pingDeadline(), true
	case StateAging:
		return v.agingDeadline(), true
	case StateGrace:
		return v.graceDeadline(), true
	case StateClaimable:
		return v.ClaimExpiry(now), true
	}
	return time.Time{}, false
}

// timeline lists the state changes still ahead of a vault, one row per tier
// with its date and its countdown. This is the honest version of an alarm:
// nothing is predicted, every row is a deadline the state machine has already
// committed to, and a settled vault reports that instead of showing times
// that have stopped mattering.
func (v *Vault) timeline(now time.Time) []string {
	switch v.Status(now) {
	case StateClosed:
		return []string{"- the switch has fired ??? every share has been paid out"}
	case StateCancelled:
		return []string{"- the vault was cancelled by its owner ??? no deadlines remain"}
	}
	// Each tier starts when the previous one runs out: aging starts at the
	// ping deadline, grace at the aging deadline, claimability at the grace
	// deadline. Binding each row to its own accessor matters ??? the labels
	// shifted by one stage would still look plausible and be wrong.
	steps := []struct {
		at    time.Time
		label string
		dot   string
	}{
		{v.pingDeadline(), "aging begins", "????"},
		{v.agingDeadline(), "grace begins", "????"},
		{v.claimableAt(), "claimable", "????"},
	}
	rows := []string{}
	for _, s := range steps {
		if s.at.After(now) {
			rows = append(rows, ufmt.Sprintf("- %s **%s** %s ??? in %s",
				s.dot, s.label, stamp(s.at), human(s.at.Sub(now))))
		}
	}
	if v.Status(now) == StateClaimable {
		exp := v.ClaimExpiry(now)
		rows = append(rows, ufmt.Sprintf("- ???? **claim window re-opens** %s ??? in %s",
			stamp(exp), human(exp.Sub(now))))
	}
	// A non-terminal vault always has something here: either a deadline
	// still ahead, or ??? when it is already claimable ??? the rolling window.
	return rows
}

func deadlineName(st State) string {
	switch st {
	case StatePing:
		return "next ping due"
	case StateAging:
		return "grace opens"
	case StateGrace:
		return "claimable"
	case StateClaimable:
		return "claim window re-opens"
	}
	return "deadline"
}

// human turns a duration into "42d 3h" style text without pulling in a
// formatting library the realm doesn't have.
func human(d time.Duration) string {
	if d <= 0 {
		return "due now"
	}
	secs := int64(d / time.Second)
	days := secs / 86400
	hours := (secs % 86400) / 3600
	mins := (secs % 3600) / 60
	switch {
	case days > 0:
		return ufmt.Sprintf("%dd %dh", days, hours)
	case hours > 0:
		return ufmt.Sprintf("%dh %dm", hours, mins)
	default:
		return ufmt.Sprintf("%dm", mins)
	}
}

func stamp(t time.Time) string {
	if t.IsZero() {
		return "???"
	}
	return t.Format("2006-01-02 15:04") + " UTC"
}

// percent formats basis points as "60.00%". Written out by hand because
// ufmt drops the zero-padding flag in "%02d", and a share that reads "40.0%"
// is a share nobody should have to squint at.
func percent(share int64) string {
	whole, frac := share/100, share%100
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d%%", whole, frac)
	}
	return ufmt.Sprintf("%d.%d%%", whole, frac)
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// sortedVaultIDs lists every vault id numerically ??? AVL iteration is
// lexicographic, which would place #10 before #2.
func sortedVaultIDs() []int {
	ids := []int{}
	vaults.Iterate("", "", func(_ string, val any) bool {
		ids = append(ids, val.(*Vault).id)
		return false
	})
	sort.Ints(ids)
	return ids
}
