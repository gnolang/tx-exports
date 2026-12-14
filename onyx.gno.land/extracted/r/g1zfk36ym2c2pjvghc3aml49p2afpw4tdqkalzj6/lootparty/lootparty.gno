// Package lootparty is a party-formation and fair loot-split realm.
//
// A leader opens a party and locks a loot pool (ugnot) in this realm.
// Adventurers join while the party is open. Anyone may top up the pool.
// The leader locks the roster, then pays out: the pool is split equally
// between every member, with the indivisible remainder distributed
// 1 ugnot at a time to the earliest joiners (deterministic, documented).
// Cancelling before payout refunds every contributor exactly what they
// put in. No admin, no fees, no owner key: the realm only ever holds
// the sum of unpaid party pools.
//
// Built for the Gnome Tavern Hackathon (Gno.land, DoraHacks).
package lootparty

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

const (
	// Denom is the only coin this realm accepts.
	Denom = "ugnot"
	// MinPool is the smallest loot pool / top-up, in ugnot (0.001 GNOT).
	MinPool int64 = 1000
	// MaxMembers caps a party roster (keeps payout loops bounded).
	MaxMembers int64 = 12
	// MaxTitle / MaxNote bound stored text (storage-deposit hygiene).
	MaxTitle = 80
	MaxNote  = 280
)

const (
	statusOpen   = "open"
	statusLocked = "locked"
	statusPaid   = "paid"
	statusClosed = "cancelled"
)

type contribution struct {
	who    address
	amount int64
}

type party struct {
	id       int64
	title    string
	note     string
	leader   address
	pool     int64
	max      int64
	status   string
	members  []address
	contribs []contribution
}

type adventurer struct {
	who       address
	completed int64
	earned    int64
	led       int64
}

var (
	parties     []*party
	roster      []address
	stats       = make(map[address]*adventurer)
	totalEscrow int64
	totalPaid   int64
)

// ---- payable / non-payable guards ---------------------------------------

// attachedUgnot returns the ugnot attached to this call. The IsUserCall
// check MUST come first and stay paired with reading OriginSend:
// OriginSend reports the original transaction envelope, so an
// intermediary realm (or a maketx-run script) could otherwise present
// coins it kept for itself as if this realm had received them.
// See docs.gno.land "Verifying inbound Coin payments".
func attachedUgnot(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("lootparty: payable calls must come directly from a user (maketx call), not via another realm or maketx run")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != Denom || coins[0].Amount <= 0 {
		panic("lootparty: attach exactly one coin, ugnot, with -send <amount>ugnot")
	}
	return coins[0].Amount
}

// rejectCoins stops stray -send coins being stranded in the realm by
// functions that take no payment.
func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && !unsafe.OriginSend().IsZero() {
		panic("lootparty: this function takes no coins; do not attach -send")
	}
}

func caller(cur realm) address {
	return cur.Previous().Address()
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\n', '\r', '`', '<', '>', '[', ']', '(', ')', '#', '*', '_', '|', '\\':
			b.WriteRune(' ')
		default:
			b.WriteRune(r)
		}
	}
	out := strings.TrimSpace(b.String())
	if len(out) > max {
		out = out[:max]
	}
	return out
}

func mustParty(id int64) *party {
	if id < 1 || id > int64(len(parties)) {
		panic("lootparty: no such party")
	}
	return parties[id-1]
}

func isMember(p *party, who address) bool {
	for _, m := range p.members {
		if m == who {
			return true
		}
	}
	return false
}

func addContribution(p *party, who address, amount int64) {
	for i := range p.contribs {
		if p.contribs[i].who == who {
			p.contribs[i].amount += amount
			return
		}
	}
	p.contribs = append(p.contribs, contribution{who: who, amount: amount})
}

func touch(who address) *adventurer {
	if a, ok := stats[who]; ok {
		return a
	}
	a := &adventurer{who: who}
	stats[who] = a
	roster = append(roster, who)
	return a
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// ---- crossing functions (the public API) --------------------------------

// CreateParty opens a party and locks the attached ugnot as its loot
// pool. The caller becomes leader and first member. Returns the party id.
// Example: -send 3000000ugnot with title "Dragon raid", maxMembers 4.
func CreateParty(cur realm, title string, note string, maxMembers int64) int64 {
	amount := attachedUgnot(cur)
	if amount < MinPool {
		panic("lootparty: loot pool below minimum 1000ugnot")
	}
	title = clean(title, MaxTitle)
	if title == "" {
		panic("lootparty: title is required")
	}
	if maxMembers < 2 || maxMembers > MaxMembers {
		panic("lootparty: maxMembers must be between 2 and 12")
	}
	leader := caller(cur)
	p := &party{
		id:      int64(len(parties)) + 1,
		title:   title,
		note:    clean(note, MaxNote),
		leader:  leader,
		pool:    amount,
		max:     maxMembers,
		status:  statusOpen,
		members: []address{leader},
	}
	addContribution(p, leader, amount)
	parties = append(parties, p)
	totalEscrow += amount
	touch(leader)
	chain.Emit("PartyCreated", "id", strconv.FormatInt(p.id, 10),
		"leader", leader.String(), "pool", strconv.FormatInt(amount, 10))
	return p.id
}

// AddLoot tops up a party pool with the attached ugnot. Anyone may
// contribute while the party is open or locked (not after payout/cancel).
// Contributions are remembered so a cancel refunds each contributor.
func AddLoot(cur realm, id int64) int64 {
	amount := attachedUgnot(cur)
	if amount < MinPool {
		panic("lootparty: top-up below minimum 1000ugnot")
	}
	p := mustParty(id)
	if p.status != statusOpen && p.status != statusLocked {
		panic("lootparty: party is finished; loot can no longer be added")
	}
	who := caller(cur)
	addContribution(p, who, amount)
	p.pool += amount
	totalEscrow += amount
	touch(who)
	chain.Emit("LootAdded", "id", strconv.FormatInt(id, 10),
		"from", who.String(), "amount", strconv.FormatInt(amount, 10),
		"pool", strconv.FormatInt(p.pool, 10))
	return p.pool
}

// JoinParty joins an open party. No coins are taken.
func JoinParty(cur realm, id int64) int64 {
	rejectCoins(cur)
	p := mustParty(id)
	if p.status != statusOpen {
		panic("lootparty: party is not open for joining")
	}
	who := caller(cur)
	if isMember(p, who) {
		panic("lootparty: already a member of this party")
	}
	if int64(len(p.members)) >= p.max {
		panic("lootparty: party is full")
	}
	p.members = append(p.members, who)
	touch(who)
	chain.Emit("PartyJoined", "id", strconv.FormatInt(id, 10), "member", who.String())
	return int64(len(p.members))
}

// LeaveParty leaves an open party. The leader cannot leave; the leader
// cancels instead (which refunds every contributor).
func LeaveParty(cur realm, id int64) int64 {
	rejectCoins(cur)
	p := mustParty(id)
	if p.status != statusOpen {
		panic("lootparty: roster is frozen; cannot leave now")
	}
	who := caller(cur)
	if who == p.leader {
		panic("lootparty: leader cannot leave; cancel the party instead")
	}
	for i, m := range p.members {
		if m == who {
			p.members = append(p.members[:i], p.members[i+1:]...)
			chain.Emit("PartyLeft", "id", strconv.FormatInt(id, 10), "member", who.String())
			return int64(len(p.members))
		}
	}
	panic("lootparty: not a member of this party")
}

// LockParty freezes the roster. Leader only; needs at least 2 members.
// After locking, nobody can join or leave, so the split is predictable.
func LockParty(cur realm, id int64) string {
	rejectCoins(cur)
	p := mustParty(id)
	if caller(cur) != p.leader {
		panic("lootparty: only the leader can lock the party")
	}
	if p.status != statusOpen {
		panic("lootparty: party is not open")
	}
	if len(p.members) < 2 {
		panic("lootparty: need at least 2 members to lock")
	}
	p.status = statusLocked
	chain.Emit("PartyLocked", "id", strconv.FormatInt(id, 10),
		"members", strconv.Itoa(len(p.members)))
	return p.status
}

// PayoutLoot splits the whole pool equally between all members.
// Leader only, roster must be locked. Remainder ugnot go 1 each to the
// earliest joiners. Returns the per-member base share.
func PayoutLoot(cur realm, id int64) int64 {
	rejectCoins(cur)
	p := mustParty(id)
	if caller(cur) != p.leader {
		panic("lootparty: only the leader can pay out the loot")
	}
	if p.status != statusLocked {
		panic("lootparty: lock the party before payout")
	}
	n := int64(len(p.members))
	share := p.pool / n
	remainder := p.pool % n
	// Effects before interactions: mark paid and settle accounting
	// first, so no re-entry or repeat call can pay twice.
	pool := p.pool
	p.pool = 0
	p.status = statusPaid
	totalEscrow -= pool
	totalPaid += pool
	for i, m := range p.members {
		amt := share
		if int64(i) < remainder {
			amt++
		}
		a := touch(m)
		a.completed++
		a.earned += amt
		pay(cur, m, amt)
	}
	touch(p.leader).led++
	chain.Emit("LootPaid", "id", strconv.FormatInt(id, 10),
		"pool", strconv.FormatInt(pool, 10),
		"members", strconv.FormatInt(n, 10),
		"share", strconv.FormatInt(share, 10))
	return share
}

// CancelParty refunds every contributor exactly their contribution.
// Leader only, any time before payout.
func CancelParty(cur realm, id int64) int64 {
	rejectCoins(cur)
	p := mustParty(id)
	if caller(cur) != p.leader {
		panic("lootparty: only the leader can cancel the party")
	}
	if p.status != statusOpen && p.status != statusLocked {
		panic("lootparty: party is already finished")
	}
	pool := p.pool
	contribs := p.contribs
	p.pool = 0
	p.status = statusClosed
	totalEscrow -= pool
	for _, c := range contribs {
		pay(cur, c.who, c.amount)
	}
	chain.Emit("PartyCancelled", "id", strconv.FormatInt(id, 10),
		"refunded", strconv.FormatInt(pool, 10))
	return pool
}

// ---- read-only getters ---------------------------------------------------

// PartyCount returns how many parties have ever been created.
func PartyCount() int64 { return int64(len(parties)) }

// EscrowTotal returns ugnot currently locked across unfinished parties.
// Invariant: this equals the realm bank balance (minus stray sends,
// which every entry point rejects).
func EscrowTotal() int64 { return totalEscrow }

// TotalPaid returns ugnot paid out to members over the realm lifetime.
func TotalPaid() int64 { return totalPaid }

// GetParty returns a party summary: title, leader, pool, member count,
// max members, status.
func GetParty(id int64) (string, address, int64, int64, int64, string) {
	p := mustParty(id)
	return p.title, p.leader, p.pool, int64(len(p.members)), p.max, p.status
}

// IsMember reports whether who is on the party roster.
func IsMember(id int64, who address) bool {
	return isMember(mustParty(id), who)
}

// StatsOf returns completed parties, total earned ugnot, parties led.
func StatsOf(who address) (int64, int64, int64) {
	if a, ok := stats[who]; ok {
		return a.completed, a.earned, a.led
	}
	return 0, 0, 0
}

// ---- Render (gnoweb UI) --------------------------------------------------

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func partyLine(p *party) string {
	return "- **#" + strconv.FormatInt(p.id, 10) + " " + p.title + "** — " +
		gnot(p.pool) + " loot, " + strconv.Itoa(len(p.members)) + "/" +
		strconv.FormatInt(p.max, 10) + " members, " + p.status +
		", leader `" + short(p.leader) + "` — [open](:party/" +
		strconv.FormatInt(p.id, 10) + ")\n"
}

// Render serves the tavern board: home, party/<id>, leaderboard, help.
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "" || path == "home":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "party/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "party/"), 10, 64)
		if err != nil || id < 1 || id > int64(len(parties)) {
			return "# LootParty\n\nNo such party. [Back to the board](:)\n"
		}
		return renderParty(parties[id-1])
	default:
		return "# LootParty\n\nUnknown page. [Back to the board](:)\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# LootParty\n\n")
	b.WriteString("**Form a party. Lock the loot. Split it fairly — on-chain.**\n\n")
	b.WriteString("A leader opens a party and escrows a loot pool in ugnot. " +
		"Adventurers join, anyone can top up the pool, the leader locks the " +
		"roster and pays out: every member gets an equal share, automatically. " +
		"Cancel before payout and every contributor is refunded exactly.\n\n")
	b.WriteString("Parties created: **" + strconv.Itoa(len(parties)) +
		"** · Loot in escrow: **" + gnot(totalEscrow) +
		"** · Loot paid out: **" + gnot(totalPaid) +
		"** · Adventurers: **" + strconv.Itoa(len(roster)) + "**\n\n")
	b.WriteString("[Leaderboard](:leaderboard) · [How it works](:help)\n\n")
	b.WriteString("## Open parties\n\n")
	open := 0
	for i := len(parties) - 1; i >= 0 && open < 20; i-- {
		if parties[i].status == statusOpen {
			b.WriteString(partyLine(parties[i]))
			open++
		}
	}
	if open == 0 {
		b.WriteString("No open parties right now. Be the first leader: call " +
			"`CreateParty` from the Actions tab with `-send` loot attached.\n")
	}
	b.WriteString("\n## Recent parties\n\n")
	shown := 0
	for i := len(parties) - 1; i >= 0 && shown < 10; i-- {
		b.WriteString(partyLine(parties[i]))
		shown++
	}
	if shown == 0 {
		b.WriteString("Nothing here yet.\n")
	}
	return b.String()
}

func renderParty(p *party) string {
	var b strings.Builder
	b.WriteString("# Party #" + strconv.FormatInt(p.id, 10) + ": " + p.title + "\n\n")
	if p.note != "" {
		b.WriteString(p.note + "\n\n")
	}
	b.WriteString("- Status: **" + p.status + "**\n")
	b.WriteString("- Loot pool: **" + gnot(p.pool) + "** (" +
		strconv.FormatInt(p.pool, 10) + " ugnot)\n")
	b.WriteString("- Leader: `" + p.leader.String() + "`\n")
	b.WriteString("- Roster: " + strconv.Itoa(len(p.members)) + "/" +
		strconv.FormatInt(p.max, 10) + "\n")
	if len(p.members) > 0 && p.pool > 0 {
		b.WriteString("- Equal share if paid now: **" +
			gnot(p.pool/int64(len(p.members))) + "** each\n")
	}
	b.WriteString("\n## Members (join order)\n\n")
	for i, m := range p.members {
		b.WriteString(strconv.Itoa(i+1) + ". `" + m.String() + "`")
		if m == p.leader {
			b.WriteString(" (leader)")
		}
		b.WriteString("\n")
	}
	b.WriteString("\n## Contributors\n\n")
	for _, c := range p.contribs {
		b.WriteString("- `" + short(c.who) + "` — " + gnot(c.amount) + "\n")
	}
	b.WriteString("\n[Back to the board](:) · [How it works](:help)\n")
	return b.String()
}

func renderLeaderboard() string {
	// Insertion sort a copy of the roster by earned desc, address asc.
	// Roster sizes here are small; deterministic order matters more.
	sorted := make([]address, len(roster))
	copy(sorted, roster)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0; j-- {
			a, c := stats[sorted[j-1]], stats[sorted[j]]
			if c.earned > a.earned ||
				(c.earned == a.earned && sorted[j] < sorted[j-1]) {
				sorted[j-1], sorted[j] = sorted[j], sorted[j-1]
			} else {
				break
			}
		}
	}
	var b strings.Builder
	b.WriteString("# Adventurer leaderboard\n\n")
	if len(sorted) == 0 {
		b.WriteString("No adventurers yet. [Back to the board](:)\n")
		return b.String()
	}
	b.WriteString("| Rank | Adventurer | Earned | Parties done | Parties led |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for i, who := range sorted {
		if i >= 25 {
			break
		}
		a := stats[who]
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + short(who) + "` | " +
			gnot(a.earned) + " | " + strconv.FormatInt(a.completed, 10) +
			" | " + strconv.FormatInt(a.led, 10) + " |\n")
	}
	b.WriteString("\n[Back to the board](:)\n")
	return b.String()
}

func renderHelp() string {
	return "# How LootParty works\n\n" +
		"1. **CreateParty(title, note, maxMembers)** with `-send <amount>ugnot` — " +
		"you are leader + first member, the coins are escrowed in this realm.\n" +
		"2. **JoinParty(id)** — anyone joins while open (max 12). " +
		"**AddLoot(id)** with `-send` tops up the pool; contributors are remembered.\n" +
		"3. **LockParty(id)** — leader freezes the roster (needs 2+ members). " +
		"Nobody can join or leave after this, so the split is predictable.\n" +
		"4. **PayoutLoot(id)** — leader pays out. Equal shares for everyone; " +
		"indivisible remainder ugnot go 1 each to the earliest joiners.\n" +
		"5. **CancelParty(id)** — leader cancels before payout; every " +
		"contributor is refunded exactly what they put in.\n\n" +
		"Rules that protect you: payable calls must come directly from a user " +
		"wallet (`maketx call`), never through another realm, so the attached " +
		"coins are guaranteed received. Non-payable calls reject attached coins " +
		"so nothing gets stranded. There is no admin and no fee: the realm " +
		"balance always equals the sum of unpaid party pools.\n\n" +
		"Use the **Actions** tab to call any function from your wallet, or " +
		"`gnokey maketx call` from the CLI (see the repo README).\n\n" +
		"[Back to the board](:)\n"
}
