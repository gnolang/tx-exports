// Package stampcard is a loyalty stamp card for small shops — the paper
// card that lives by the till ("buy 5 coffees, the 6th is free"), kept
// on-chain so it cannot be lost, forged, or quietly thrown away.
//
// A shop owner creates a program: a name, a reward description, and how
// many stamps earn the reward. A customer joins once with a nickname.
// Only the owner can award stamps, and only to customers who joined.
// When a card fills up it becomes redeemable and takes no more stamps
// until the customer redeems it, which resets the card and records the
// reward. Everything is public on the Render board: members, progress
// bars, who can redeem now, and program totals. No phone numbers, no
// paper, no app to install — just an address and a nickname.
package stampcard

import (
	"strconv"
	"strings"

	"chain"
)

const (
	maxNameLen     = 48
	maxRewardLen   = 80
	maxNicknameLen = 24
	minStamps      = 2
	maxStamps      = 20
	maxMembers     = 500
)

type member struct {
	customer        address
	nickname        string
	stamps          int // stamps on the current card
	lifetimeStamps  int // every stamp ever earned in this program
	rewardsRedeemed int
}

type program struct {
	id             int
	owner          address
	name           string
	reward         string
	stampsNeeded   int
	active         bool
	members        []*member
	stampsAwarded  int // total stamps ever awarded
	rewardsClaimed int // total rewards ever redeemed
}

var (
	programs    []*program
	memberByKey = map[string]*member{}
)

// CreateProgram opens a new loyalty program and returns its program ID.
// stampsNeeded must be between 2 and 20.
func CreateProgram(cur realm, name, reward string, stampsNeeded int) int {
	owner := caller(cur)
	name = clean(name, maxNameLen, "program name")
	reward = clean(reward, maxRewardLen, "reward description")
	if stampsNeeded < minStamps || stampsNeeded > maxStamps {
		panic("stamps needed must be between 2 and 20")
	}
	p := &program{
		id:           len(programs) + 1,
		owner:        owner,
		name:         name,
		reward:       reward,
		stampsNeeded: stampsNeeded,
		active:       true,
	}
	programs = append(programs, p)
	chain.Emit("ProgramCreated",
		"program", strconv.Itoa(p.id),
		"name", p.name,
		"stampsNeeded", strconv.Itoa(p.stampsNeeded))
	return p.id
}

// SetActive lets the owner pause or resume a program. While paused, new
// customers cannot join and no stamps can be awarded, but a customer
// holding a full card can still redeem it — pausing never strands a
// reward that was already earned.
func SetActive(cur realm, programID int, active bool) {
	p := mustProgram(programID)
	mustOwner(cur, p)
	p.active = active
	chain.Emit("ProgramActiveChanged",
		"program", strconv.Itoa(p.id),
		"active", strconv.FormatBool(active))
}

// Join enrolls the caller in a program with a nickname and returns the
// member count. Each address joins a program once; joining again is
// rejected rather than resetting the card. The owner cannot join their
// own program, so stamps cannot be self-awarded.
func Join(cur realm, programID int, nickname string) int {
	customer := caller(cur)
	p := mustProgram(programID)
	if !p.active {
		panic("program is paused")
	}
	if customer == p.owner {
		panic("the owner cannot join their own program")
	}
	nickname = clean(nickname, maxNicknameLen, "nickname")
	key := memberKey(p.id, customer)
	if memberByKey[key] != nil {
		panic("you already joined this program")
	}
	if len(p.members) >= maxMembers {
		panic("program is full")
	}
	m := &member{customer: customer, nickname: nickname}
	p.members = append(p.members, m)
	memberByKey[key] = m
	chain.Emit("MemberJoined",
		"program", strconv.Itoa(p.id),
		"customer", customer.String())
	return len(p.members)
}

// AwardStamp gives one stamp to a joined customer and returns their new
// stamp count. Only the program owner can award stamps. A full card
// takes no more stamps until it is redeemed, so stamps are never wasted
// past the cap and a redeemable card cannot be inflated.
func AwardStamp(cur realm, programID int, customer address) int {
	p := mustProgram(programID)
	mustOwner(cur, p)
	if !p.active {
		panic("program is paused")
	}
	if len(customer.String()) == 0 {
		panic("customer address is required")
	}
	m := memberByKey[memberKey(p.id, customer)]
	if m == nil {
		panic("customer has not joined this program")
	}
	if m.stamps >= p.stampsNeeded {
		panic("card is full; redeem it before earning more stamps")
	}
	m.stamps++
	m.lifetimeStamps++
	p.stampsAwarded++
	chain.Emit("StampAwarded",
		"program", strconv.Itoa(p.id),
		"customer", customer.String(),
		"stamps", strconv.Itoa(m.stamps))
	if m.stamps == p.stampsNeeded {
		chain.Emit("RewardReady",
			"program", strconv.Itoa(p.id),
			"customer", customer.String())
	}
	return m.stamps
}

// Redeem claims the reward on a full card and returns how many rewards
// the caller has redeemed in this program. The card resets to zero and
// can start collecting again; lifetime stamps and the redemption count
// are kept forever. Redeeming works even while the program is paused.
func Redeem(cur realm, programID int) int {
	customer := caller(cur)
	p := mustProgram(programID)
	m := memberByKey[memberKey(p.id, customer)]
	if m == nil {
		panic("you have not joined this program")
	}
	if m.stamps < p.stampsNeeded {
		panic("card is not full yet")
	}
	m.stamps = 0
	m.rewardsRedeemed++
	p.rewardsClaimed++
	chain.Emit("RewardRedeemed",
		"program", strconv.Itoa(p.id),
		"customer", customer.String(),
		"rewardsRedeemed", strconv.Itoa(m.rewardsRedeemed))
	return m.rewardsRedeemed
}

// ProgramCount returns how many programs exist.
func ProgramCount() int {
	return len(programs)
}

// Members returns how many customers joined a program.
func Members(programID int) int {
	return len(mustProgram(programID).members)
}

// StampsOf returns the stamps on a customer's current card, or 0 if the
// address has not joined the program.
func StampsOf(programID int, customer address) int {
	m := memberOf(programID, customer)
	if m == nil {
		return 0
	}
	return m.stamps
}

// IsRedeemable reports whether a customer's card is full and ready to
// redeem.
func IsRedeemable(programID int, customer address) bool {
	p := mustProgram(programID)
	m := memberByKey[memberKey(p.id, customer)]
	return m != nil && m.stamps >= p.stampsNeeded
}

// LifetimeStampsOf returns every stamp a customer ever earned in a
// program, across all of their cards, or 0 if they never joined.
func LifetimeStampsOf(programID int, customer address) int {
	m := memberOf(programID, customer)
	if m == nil {
		return 0
	}
	return m.lifetimeStamps
}

// RewardsRedeemedOf returns how many rewards a customer has claimed in
// a program, or 0 if they never joined.
func RewardsRedeemedOf(programID int, customer address) int {
	m := memberOf(programID, customer)
	if m == nil {
		return 0
	}
	return m.rewardsRedeemed
}

// Render shows the public board. With an empty path it lists every
// program; with a program ID as the path (for example "1") it shows
// only that program.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# StampCard\n\n")
	b.WriteString("Loyalty stamp cards for small shops, kept on-chain instead of on paper. ")
	b.WriteString("Join a program once, collect stamps from the shop, and redeem a full card for the reward.\n\n")
	if len(programs) == 0 {
		b.WriteString("No programs yet. A shop owner can create the first one with `CreateProgram`.\n")
		return b.String()
	}
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || id < 1 || id > len(programs) {
			b.WriteString("Program not found. Open the board without a path to see every program.\n")
			return b.String()
		}
		renderProgram(&b, programs[id-1])
		return b.String()
	}
	for _, p := range programs {
		renderProgram(&b, p)
	}
	return b.String()
}

func renderProgram(b *strings.Builder, p *program) {
	state := "active"
	if !p.active {
		state = "paused"
	}
	b.WriteString("## #" + strconv.Itoa(p.id) + " " + escape(p.name) + "\n\n")
	b.WriteString("- Reward: " + escape(p.reward) + "\n")
	b.WriteString("- Stamps to earn it: " + strconv.Itoa(p.stampsNeeded) + "\n")
	b.WriteString("- Status: " + state + "\n")
	b.WriteString("- Members: " + strconv.Itoa(len(p.members)) +
		" · Stamps awarded: " + strconv.Itoa(p.stampsAwarded) +
		" · Rewards redeemed: " + strconv.Itoa(p.rewardsClaimed) + "\n\n")

	redeemable := 0
	for _, m := range p.members {
		if m.stamps >= p.stampsNeeded {
			redeemable++
		}
	}
	if redeemable > 0 {
		b.WriteString("**Ready to redeem:**\n\n")
		for _, m := range p.members {
			if m.stamps >= p.stampsNeeded {
				b.WriteString("- " + escape(m.nickname) + " (" + shortAddress(m.customer) + ") — " +
					escape(p.reward) + "\n")
			}
		}
		b.WriteString("\n")
	}

	if len(p.members) == 0 {
		b.WriteString("No members yet. Join with `Join` and start collecting.\n\n")
		return
	}
	b.WriteString("| Member | Card | Progress | Lifetime stamps | Rewards |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, m := range p.members {
		status := strconv.Itoa(m.stamps) + "/" + strconv.Itoa(p.stampsNeeded)
		if m.stamps >= p.stampsNeeded {
			status += " — redeemable"
		}
		b.WriteString("| " + escape(m.nickname) + " (" + shortAddress(m.customer) + ") | " +
			progressBar(m.stamps, p.stampsNeeded) + " | " + status + " | " +
			strconv.Itoa(m.lifetimeStamps) + " | " + strconv.Itoa(m.rewardsRedeemed) + " |\n")
	}
	b.WriteString("\n")
}

// progressBar draws a card as filled and empty blocks, e.g. ███░░.
func progressBar(stamps, needed int) string {
	if stamps > needed {
		stamps = needed
	}
	if stamps < 0 {
		stamps = 0
	}
	return strings.Repeat("█", stamps) + strings.Repeat("░", needed-stamps)
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	return cur.Previous().Address()
}

func mustProgram(programID int) *program {
	if programID < 1 || programID > len(programs) {
		panic("program not found")
	}
	return programs[programID-1]
}

func mustOwner(cur realm, p *program) {
	if caller(cur) != p.owner {
		panic("only the program owner can do that")
	}
}

func memberOf(programID int, customer address) *member {
	p := mustProgram(programID)
	return memberByKey[memberKey(p.id, customer)]
}

func memberKey(programID int, customer address) string {
	return strconv.Itoa(programID) + ":" + customer.String()
}

func shortAddress(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func clean(value string, maxLen int, label string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		panic(label + " is required")
	}
	if len(value) > maxLen {
		panic(label + " is too long")
	}
	if strings.ContainsAny(value, "\n\r") {
		panic(label + " must be one line")
	}
	return value
}

func escape(value string) string {
	r := strings.NewReplacer("\\", "\\\\", "|", "\\|", "<", "&lt;", ">", "&gt;", "#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`")
	return r.Replace(value)
}
