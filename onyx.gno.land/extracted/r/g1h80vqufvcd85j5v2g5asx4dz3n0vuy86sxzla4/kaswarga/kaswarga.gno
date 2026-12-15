// Package kaswarga is a transparent rotating-savings (arisan) escrow
// realm for neighborhood and community groups.
//
// In Indonesia, millions of people save through arisan: every member
// contributes a fixed amount each round, one member takes the whole
// pot, and the winner rotates until everyone has won once. Today the
// treasurer holds the cash and the records live in a notebook or a
// WhatsApp chat, so disputes are common and there is no audit trail.
//
// KasWarga puts the pot in this realm instead:
//   - the admin creates a group with a fixed contribution (ugnot),
//   - members join before the group starts,
//   - every round each member contributes exactly that amount,
//   - once everyone has paid, anyone can trigger Payout and the pot
//     goes to the next member in rotation who has not won this cycle,
//   - if a round stalls before everyone paid, the admin can refund
//     the round so no contribution is ever locked forever,
//   - Render shows every group, member, payment status and payout
//     history publicly, readable from a phone.
package kaswarga

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const maxMembers = 100

type group struct {
	id           int
	name         string
	admin        address
	contribution int64 // ugnot per member per round
	members      []address
	names        []string
	paid         []bool // paid in the current round
	won          []bool // already won in the current cycle
	started      bool
	cancelled    bool
	round        int
	cycle        int
	pot          int64 // ugnot currently escrowed for this group
	history      []string
}

var (
	groups []*group
	nextID = 1
)

// CreateGroup creates a new arisan group. The caller becomes the admin
// and the first member. contribution is in ugnot (1 GNOT = 1,000,000
// ugnot) and is fixed for the life of the group.
func CreateGroup(cur realm, name string, adminName string, contribution int64) int {
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	adminName = strings.TrimSpace(adminName)
	if name == "" || len(name) > 60 {
		panic("group name must be 1-60 characters")
	}
	if adminName == "" || len(adminName) > 40 {
		panic("admin name must be 1-40 characters")
	}
	if contribution <= 0 {
		panic("contribution must be positive (ugnot)")
	}
	g := &group{
		id:           nextID,
		name:         name,
		admin:        caller,
		contribution: contribution,
		members:      []address{caller},
		names:        []string{adminName},
		paid:         []bool{false},
		won:          []bool{false},
		round:        1,
		cycle:        1,
	}
	g.history = append(g.history, "group created by "+adminName)
	groups = append(groups, g)
	nextID++
	return g.id
}

// JoinGroup adds the caller as a member. Joining is only possible
// before the admin starts the group, so the rotation is fixed and
// fair for everyone.
func JoinGroup(cur realm, groupID int, memberName string) {
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	memberName = strings.TrimSpace(memberName)
	if memberName == "" || len(memberName) > 40 {
		panic("member name must be 1-40 characters")
	}
	if g.cancelled {
		panic("group is cancelled")
	}
	if g.started {
		panic("group already started, joining is closed")
	}
	if len(g.members) >= maxMembers {
		panic("group is full")
	}
	if g.memberIndex(caller) >= 0 {
		panic("already a member")
	}
	g.members = append(g.members, caller)
	g.names = append(g.names, memberName)
	g.paid = append(g.paid, false)
	g.won = append(g.won, false)
	g.history = append(g.history, memberName+" joined")
}

// LeaveGroup removes the caller before the group starts.
func LeaveGroup(cur realm, groupID int) {
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	if g.started {
		panic("cannot leave after the group started")
	}
	if caller == g.admin {
		panic("admin cannot leave; cancel the group instead")
	}
	i := g.memberIndex(caller)
	if i < 0 {
		panic("not a member")
	}
	g.history = append(g.history, g.names[i]+" left")
	g.members = append(g.members[:i], g.members[i+1:]...)
	g.names = append(g.names[:i], g.names[i+1:]...)
	g.paid = append(g.paid[:i], g.paid[i+1:]...)
	g.won = append(g.won[:i], g.won[i+1:]...)
}

// StartGroup locks the member list and opens round 1 contributions.
// Only the admin can start, and at least 2 members are required.
func StartGroup(cur realm, groupID int) {
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	if caller != g.admin {
		panic("only the admin can start the group")
	}
	if g.cancelled {
		panic("group is cancelled")
	}
	if g.started {
		panic("group already started")
	}
	if len(g.members) < 2 {
		panic("need at least 2 members to start")
	}
	g.started = true
	g.history = append(g.history, "started with "+strconv.Itoa(len(g.members))+" members, round 1 open")
}

// CancelGroup cancels a group that has not started yet. No funds are
// escrowed before start, so nothing needs to be refunded.
func CancelGroup(cur realm, groupID int) {
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	if caller != g.admin {
		panic("only the admin can cancel the group")
	}
	if g.started {
		panic("cannot cancel after start; use RefundRound for a stalled round")
	}
	g.cancelled = true
	g.history = append(g.history, "group cancelled by admin")
}

// Contribute pays the caller's fixed contribution for the current
// round. Send exactly the group contribution in ugnot with the call:
//
//	gnokey maketx call -pkgpath <realm> -func Contribute -args <groupID> -send <contribution>ugnot ...
func Contribute(cur realm, groupID int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	if g.cancelled {
		panic("group is cancelled")
	}
	if !g.started {
		panic("group not started yet")
	}
	i := g.memberIndex(caller)
	if i < 0 {
		panic("not a member")
	}
	if g.paid[i] {
		panic("already contributed this round")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != g.contribution {
		panic("send exactly " + strconv.FormatInt(g.contribution, 10) + "ugnot")
	}
	g.paid[i] = true
	g.pot += g.contribution
	g.history = append(g.history, "round "+strconv.Itoa(g.round)+": "+g.names[i]+" contributed "+strconv.FormatInt(g.contribution, 10)+"ugnot")
}

// Payout sends the full pot to the next member in rotation who has
// not won yet this cycle. Anyone can trigger it once every member
// has contributed, so the admin cannot hold the pot hostage.
func Payout(cur realm, groupID int) string {
	g := mustGroup(groupID)
	if g.cancelled {
		panic("group is cancelled")
	}
	if !g.started {
		panic("group not started yet")
	}
	for i := range g.members {
		if !g.paid[i] {
			panic("waiting for " + g.names[i] + " to contribute")
		}
	}
	winner := -1
	for i := range g.members {
		if !g.won[i] {
			winner = i
			break
		}
	}
	if winner < 0 {
		panic("cycle complete, this should not happen")
	}
	amount := g.pot
	if amount != g.contribution*int64(len(g.members)) {
		panic("pot mismatch, refusing to pay out")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), g.members[winner], chain.NewCoins(chain.NewCoin("ugnot", amount)))

	g.won[winner] = true
	g.pot = 0
	for i := range g.paid {
		g.paid[i] = false
	}
	msg := "round " + strconv.Itoa(g.round) + " (cycle " + strconv.Itoa(g.cycle) + "): pot " +
		strconv.FormatInt(amount, 10) + "ugnot paid to " + g.names[winner]
	g.history = append(g.history, msg)
	g.round++
	// Everyone won once: start a fresh cycle, rotation restarts.
	allWon := true
	for i := range g.won {
		if !g.won[i] {
			allWon = false
			break
		}
	}
	if allWon {
		for i := range g.won {
			g.won[i] = false
		}
		g.cycle++
		g.history = append(g.history, "cycle complete, cycle "+strconv.Itoa(g.cycle)+" begins")
	}
	return msg
}

// RefundRound returns this round's contributions to the members who
// already paid. Only the admin can refund, and only while the round
// is incomplete (once everyone paid, Payout is the only path). This
// guarantees contributions are never locked forever by a member who
// disappears.
func RefundRound(cur realm, groupID int) {
	caller := cur.Previous().Address()
	g := mustGroup(groupID)
	if caller != g.admin {
		panic("only the admin can refund a round")
	}
	if !g.started || g.cancelled {
		panic("group is not running")
	}
	paidCount := 0
	for i := range g.members {
		if g.paid[i] {
			paidCount++
		}
	}
	if paidCount == 0 {
		panic("nobody has contributed this round")
	}
	if paidCount == len(g.members) {
		panic("round is complete; call Payout instead")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i := range g.members {
		if g.paid[i] {
			banker_.SendCoins(cur.Address(), g.members[i],
				chain.NewCoins(chain.NewCoin("ugnot", g.contribution)))
			g.paid[i] = false
		}
	}
	g.history = append(g.history, "round "+strconv.Itoa(g.round)+": refunded "+strconv.FormatInt(g.pot, 10)+"ugnot to contributors")
	g.pot = 0
}

// GroupCount returns how many groups exist.
func GroupCount() int {
	return len(groups)
}

func mustGroup(id int) *group {
	for _, g := range groups {
		if g.id == id {
			return g
		}
	}
	panic("group not found")
}

func (g *group) memberIndex(addr address) int {
	for i, m := range g.members {
		if m == addr {
			return i
		}
	}
	return -1
}

func (g *group) status() string {
	if g.cancelled {
		return "cancelled"
	}
	if !g.started {
		return "open for members"
	}
	return "running"
}

// Render shows all groups, or one group when path is its id
// (for example Render("1")). This is the public ledger: anyone can
// audit members, payment status and payout history.
func Render(path string) string {
	path = strings.TrimSpace(strings.TrimPrefix(path, "/"))
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil {
			for _, g := range groups {
				if g.id == id {
					return g.renderDetail()
				}
			}
			return "# KasWarga\n\nGroup " + path + " not found."
		}
	}
	var b strings.Builder
	b.WriteString("# KasWarga — transparent arisan escrow\n\n")
	b.WriteString("Rotating savings (arisan) with the pot held by this realm, ")
	b.WriteString("not by a treasurer. Every contribution and payout is public.\n\n")
	if len(groups) == 0 {
		b.WriteString("No groups yet. Create the first one with `CreateGroup`.\n")
		return b.String()
	}
	for _, g := range groups {
		b.WriteString("- **#" + strconv.Itoa(g.id) + " " + g.name + "** — " + g.status() +
			", " + strconv.Itoa(len(g.members)) + " members, contribution " +
			strconv.FormatInt(g.contribution, 10) + "ugnot/round, round " +
			strconv.Itoa(g.round) + ", pot " + strconv.FormatInt(g.pot, 10) + "ugnot\n")
	}
	b.WriteString("\nOpen a group by its id, for example `Render(\"1\")`.\n")
	return b.String()
}

func (g *group) renderDetail() string {
	var b strings.Builder
	b.WriteString("# #" + strconv.Itoa(g.id) + " " + g.name + "\n\n")
	b.WriteString("- Status: " + g.status() + "\n")
	b.WriteString("- Admin: " + string(g.admin) + "\n")
	b.WriteString("- Contribution: " + strconv.FormatInt(g.contribution, 10) + "ugnot per member per round\n")
	b.WriteString("- Round: " + strconv.Itoa(g.round) + " (cycle " + strconv.Itoa(g.cycle) + ")\n")
	b.WriteString("- Pot escrowed now: " + strconv.FormatInt(g.pot, 10) + "ugnot\n\n")
	b.WriteString("## Members (rotation order)\n\n")
	for i := range g.members {
		line := strconv.Itoa(i+1) + ". " + g.names[i] + " (`" + string(g.members[i]) + "`)"
		if g.started && !g.cancelled {
			if g.paid[i] {
				line += " — paid this round"
			} else {
				line += " — not paid yet"
			}
			if g.won[i] {
				line += ", already won this cycle"
			}
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n## History\n\n")
	for _, h := range g.history {
		b.WriteString("- " + h + "\n")
	}
	return b.String()
}
