// Package circlepot implements an on-chain Ajo / Esusu / ROSCA (Rotating
// Savings and Credit Association) with bond-backed collateral, human-readable
// payout schedules, and deterministic credit scoring.
package circlepot_v2

import (
	"chain"
	"chain/banker"
	"chain/markdown"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1pqdalu3ajmldwcd7jt67g03uwwaku8xmz0t56e/creditscore"
	"gno.land/p/nt/avl/v0"
)

const (
	StatusOpen      = "OPEN"
	StatusActive    = "ACTIVE"
	StatusCompleted = "COMPLETED"

	FreqDaily   = "daily"
	FreqWeekly  = "weekly"
	FreqMonthly = "monthly"

	SecondsDaily   int64 = 86400
	SecondsWeekly  int64 = 604800
	SecondsMonthly int64 = 2592000

	MaxCircleMembers = 30
	MaxNameLength    = 64
	MaxInt64         = int64(^uint64(0) >> 1)
)

// Member represents a participant in a circle.
type Member struct {
	Address       address
	Slot          int
	BondLocked    int64
	BondWithdrawn bool
	HasReceived   bool
}

// PayoutRecord records a settled round payout.
type PayoutRecord struct {
	Round     int
	Recipient address
	Amount    int64
	Timestamp int64
	Height    int64
	Slashed   int
}

// Circle represents an Ajo / ROSCA circle.
type Circle struct {
	ID                uint64
	Name              string
	Creator           address
	ContributionUgnot int64
	BondUgnot         int64
	MaxMembers        int
	Frequency         string
	CycleSeconds      int64
	Status            string
	Members           []Member
	CurrentRound      int
	RoundStartUnix    int64
	RoundDeadlineUnix int64
	PaidInRound       map[string]bool
	Payouts           []PayoutRecord
}

var (
	circles      *avl.Tree
	nextCircleID uint64
	tracker      *creditscore.Tracker
)

func init() {
	circles = avl.NewTree()
	nextCircleID = 1
	tracker = creditscore.NewTracker()
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func getCircle(id uint64) *Circle {
	val := circles.Get(padID(id))
	if val == nil {
		panic("circle not found")
	}
	return val.(*Circle)
}

func parseFrequency(frequency string) (string, int64) {
	switch strings.ToLower(strings.TrimSpace(frequency)) {
	case FreqDaily:
		return FreqDaily, SecondsDaily
	case FreqWeekly:
		return FreqWeekly, SecondsWeekly
	case FreqMonthly:
		return FreqMonthly, SecondsMonthly
	default:
		panic("frequency must be daily, weekly, or monthly")
	}
}

func frequencyLabel(freq string) string {
	switch freq {
	case FreqDaily:
		return "Daily"
	case FreqWeekly:
		return "Weekly"
	case FreqMonthly:
		return "Monthly"
	default:
		return freq
	}
}

func requireExactUgnot(expected int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != expected {
		panic("must send exact ugnot amount")
	}
}

// CreateCircle creates a new Ajo circle and locks the creator's bond in slot 0.
// EOA MsgCall only.
func CreateCircle(cur realm, name string, contributionUgnot int64, bondUgnot int64, maxMembers int, frequency string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("EOA MsgCall required")
	}
	name = strings.TrimSpace(name)
	if name == "" || len(name) > MaxNameLength {
		panic("invalid circle name")
	}
	if contributionUgnot <= 0 {
		panic("contribution must be positive")
	}
	if bondUgnot < contributionUgnot {
		panic("bond must be at least contribution")
	}
	if maxMembers < 2 || maxMembers > MaxCircleMembers {
		panic("maxMembers must be between 2 and 30")
	}
	freq, cycleSeconds := parseFrequency(frequency)
	if contributionUgnot > MaxInt64/int64(maxMembers) {
		panic("pot amount overflow")
	}

	requireExactUgnot(bondUgnot)

	creator := cur.Previous().Address()
	id := nextCircleID
	nextCircleID++

	c := &Circle{
		ID:                id,
		Name:              name,
		Creator:           creator,
		ContributionUgnot: contributionUgnot,
		BondUgnot:         bondUgnot,
		MaxMembers:        maxMembers,
		Frequency:         freq,
		CycleSeconds:      cycleSeconds,
		Status:            StatusOpen,
		Members: []Member{
			{
				Address:    creator,
				Slot:       0,
				BondLocked: bondUgnot,
			},
		},
		PaidInRound: make(map[string]bool),
	}
	circles.Set(padID(id), c)

	chain.Emit(
		"CircleCreated",
		"circleID", strconv.FormatUint(id, 10),
		"creator", creator.String(),
		"name", name,
		"frequency", freq,
	)
	return id
}

// JoinCircle joins an OPEN circle by locking bondUgnot in escrow.
// When maxMembers is reached, the circle transitions to ACTIVE and Round 1 begins.
// EOA MsgCall only.
func JoinCircle(cur realm, circleID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("EOA MsgCall required")
	}
	c := getCircle(circleID)
	if c.Status != StatusOpen {
		panic("circle is not open")
	}
	if len(c.Members) >= c.MaxMembers {
		panic("circle is full")
	}

	caller := cur.Previous().Address()
	for i := range c.Members {
		if c.Members[i].Address == caller {
			panic("already a member")
		}
	}

	requireExactUgnot(c.BondUgnot)

	slot := len(c.Members)
	c.Members = append(c.Members, Member{
		Address:    caller,
		Slot:       slot,
		BondLocked: c.BondUgnot,
	})

	chain.Emit(
		"MemberJoined",
		"circleID", strconv.FormatUint(circleID, 10),
		"member", caller.String(),
		"slot", strconv.Itoa(slot),
	)

	if len(c.Members) == c.MaxMembers {
		now := time.Now().Unix()
		c.Status = StatusActive
		c.CurrentRound = 1
		c.RoundStartUnix = now
		c.RoundDeadlineUnix = now + c.CycleSeconds
		c.PaidInRound = make(map[string]bool)

		chain.Emit(
			"CircleActivated",
			"circleID", strconv.FormatUint(circleID, 10),
			"startUnix", strconv.FormatInt(now, 10),
			"deadlineUnix", strconv.FormatInt(c.RoundDeadlineUnix, 10),
		)
	}
}

// Contribute submits the caller's contribution for the active round into escrow.
// When all members have paid, the round auto-settles and sends the pot to the round recipient.
// EOA MsgCall only.
func Contribute(cur realm, circleID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("EOA MsgCall required")
	}
	c := getCircle(circleID)
	if c.Status != StatusActive {
		panic("circle is not active")
	}

	caller := cur.Previous().Address()
	isMember := false
	for i := range c.Members {
		if c.Members[i].Address == caller {
			isMember = true
			break
		}
	}
	if !isMember {
		panic("caller is not a member")
	}
	if c.PaidInRound[caller.String()] {
		panic("already contributed this round")
	}

	requireExactUgnot(c.ContributionUgnot)

	c.PaidInRound[caller.String()] = true
	if time.Now().Unix() <= c.RoundDeadlineUnix {
		tracker.RecordOnTime(caller)
	} else {
		tracker.RecordLate(caller)
	}

	chain.Emit(
		"ContributionReceived",
		"circleID", strconv.FormatUint(circleID, 10),
		"round", strconv.Itoa(c.CurrentRound),
		"member", caller.String(),
	)

	if len(c.PaidInRound) == c.MaxMembers {
		pot := c.ContributionUgnot * int64(c.MaxMembers)
		settleRound(cur, c, pot, 0)
	}
}

// SlashAndSettle can be called by anyone once the current round deadline has passed.
// It deducts contributionUgnot from each unpaid member's locked bond, records a slash,
// and pays out the round recipient so the circle never stalls.
func SlashAndSettle(cur realm, circleID uint64) {
	c := getCircle(circleID)
	if c.Status != StatusActive {
		panic("circle is not active")
	}
	if time.Now().Unix() <= c.RoundDeadlineUnix {
		panic("round deadline has not passed")
	}

	var pot int64
	slashedCount := 0
	for i := range c.Members {
		addr := c.Members[i].Address
		if c.PaidInRound[addr.String()] {
			pot += c.ContributionUgnot
			continue
		}
		deduct := c.ContributionUgnot
		if c.Members[i].BondLocked < deduct {
			deduct = c.Members[i].BondLocked
		}
		c.Members[i].BondLocked -= deduct
		pot += deduct
		slashedCount++
		tracker.RecordSlash(addr)

		chain.Emit(
			"MemberSlashed",
			"circleID", strconv.FormatUint(circleID, 10),
			"round", strconv.Itoa(c.CurrentRound),
			"member", addr.String(),
			"slashedUgnot", strconv.FormatInt(deduct, 10),
		)
	}

	settleRound(cur, c, pot, slashedCount)
}

func settleRound(cur realm, c *Circle, pot int64, slashedCount int) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	round := c.CurrentRound
	recipientIdx := round - 1
	recipient := c.Members[recipientIdx].Address
	now := time.Now().Unix()
	height := runtime.ChainHeight()

	// Effects before interactions (CEI)
	c.Members[recipientIdx].HasReceived = true
	c.Payouts = append(c.Payouts, PayoutRecord{
		Round:     round,
		Recipient: recipient,
		Amount:    pot,
		Timestamp: now,
		Height:    height,
		Slashed:   slashedCount,
	})

	if round == c.MaxMembers {
		c.Status = StatusCompleted
		c.PaidInRound = make(map[string]bool)
		for i := range c.Members {
			tracker.RecordCompletedCircle(c.Members[i].Address)
		}
		chain.Emit(
			"CircleCompleted",
			"circleID", strconv.FormatUint(c.ID, 10),
		)
	} else {
		c.CurrentRound = round + 1
		c.RoundStartUnix = now
		c.RoundDeadlineUnix = now + c.CycleSeconds
		c.PaidInRound = make(map[string]bool)
	}

	chain.Emit(
		"RoundSettled",
		"circleID", strconv.FormatUint(c.ID, 10),
		"round", strconv.Itoa(round),
		"recipient", recipient.String(),
		"amount", strconv.FormatInt(pot, 10),
	)

	// Interaction
	if pot > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: pot}})
	}
}

// WithdrawBond allows a member to withdraw their remaining unslashed bond
// once the circle has completed all rounds.
func WithdrawBond(cur realm, circleID uint64) {
	c := getCircle(circleID)
	if c.Status != StatusCompleted {
		panic("circle is not completed")
	}

	caller := cur.Previous().Address()
	memberIdx := -1
	for i := range c.Members {
		if c.Members[i].Address == caller {
			memberIdx = i
			break
		}
	}
	if memberIdx < 0 {
		panic("caller is not a member")
	}
	if c.Members[memberIdx].BondWithdrawn {
		panic("bond already withdrawn")
	}
	amount := c.Members[memberIdx].BondLocked
	if amount <= 0 {
		panic("no bond remaining")
	}

	// Effects before interactions (CEI)
	c.Members[memberIdx].BondLocked = 0
	c.Members[memberIdx].BondWithdrawn = true

	chain.Emit(
		"BondWithdrawn",
		"circleID", strconv.FormatUint(circleID, 10),
		"member", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
	)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// GetCircle returns a deep value copy of a circle's state.
func GetCircle(circleID uint64) Circle {
	c := getCircle(circleID)
	membersCopy := make([]Member, len(c.Members))
	copy(membersCopy, c.Members)
	payoutsCopy := make([]PayoutRecord, len(c.Payouts))
	copy(payoutsCopy, c.Payouts)
	paidCopy := make(map[string]bool, len(c.PaidInRound))
	for k, v := range c.PaidInRound {
		paidCopy[k] = v
	}
	return Circle{
		ID:                c.ID,
		Name:              c.Name,
		Creator:           c.Creator,
		ContributionUgnot: c.ContributionUgnot,
		BondUgnot:         c.BondUgnot,
		MaxMembers:        c.MaxMembers,
		Frequency:         c.Frequency,
		CycleSeconds:      c.CycleSeconds,
		Status:            c.Status,
		Members:           membersCopy,
		CurrentRound:      c.CurrentRound,
		RoundStartUnix:    c.RoundStartUnix,
		RoundDeadlineUnix: c.RoundDeadlineUnix,
		PaidInRound:       paidCopy,
		Payouts:           payoutsCopy,
	}
}

// GetCreditProfile returns a value copy of the address's credit profile.
func GetCreditProfile(addr address) creditscore.Profile {
	return tracker.GetProfile(addr)
}

// GetCreditScore returns the numeric score (0-1000) and trust tier for addr.
func GetCreditScore(addr address) (int64, string) {
	return tracker.Score(addr), tracker.Tier(addr)
}

func circleEscrowUgnot(c *Circle) int64 {
	var total int64
	for i := range c.Members {
		total += c.Members[i].BondLocked
		if c.Status == StatusActive && c.PaidInRound[c.Members[i].Address.String()] {
			total += c.ContributionUgnot
		}
	}
	return total
}

// Render renders the CirclePot gnoweb markdown UI.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "circle/") {
		idStr := strings.TrimPrefix(path, "circle/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "> [!WARNING]\n> Invalid circle ID: " + markdown.EscapeInline(idStr)
		}
		val := circles.Get(padID(id))
		if val == nil {
			return "> [!WARNING]\n> Circle #" + strconv.FormatUint(id, 10) + " not found."
		}
		return renderCircle(val.(*Circle))
	}
	return "> [!WARNING]\n> Path not found: " + markdown.EscapeInline(path)
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# CirclePot — Bond-Backed Ajo & Savings Circles\n\n")
	sb.WriteString("Rotating savings circles on Gno with collateralized escrow bonds, human-readable payout schedules, and deterministic on-chain credit scoring.\n\n")
	sb.WriteString("## Active & Open Circles\n\n")

	if circles.Size() == 0 {
		sb.WriteString("_No circles created yet._\n\n")
	} else {
		sb.WriteString("| ID | Name | Status | Frequency | Round | Contribution (ugnot) | Bond (ugnot) | Escrow (ugnot) | Members |\n")
		sb.WriteString("|---|---|---|---|---|---|---|---|---|\n")
		circles.Iterate("", "", func(_ string, val any) bool {
			c := val.(*Circle)
			idStr := strconv.FormatUint(c.ID, 10)
			sb.WriteString("| [#" + idStr + "](/r/g1pqdalu3ajmldwcd7jt67g03uwwaku8xmz0t56e/circlepot_v2:circle/" + idStr + ") | ")
			sb.WriteString(markdown.EscapeInline(c.Name) + " | ")
			sb.WriteString(c.Status + " | ")
			sb.WriteString(frequencyLabel(c.Frequency) + " | ")
			sb.WriteString(strconv.Itoa(c.CurrentRound) + "/" + strconv.Itoa(c.MaxMembers) + " | ")
			sb.WriteString(strconv.FormatInt(c.ContributionUgnot, 10) + " | ")
			sb.WriteString(strconv.FormatInt(c.BondUgnot, 10) + " | ")
			sb.WriteString(strconv.FormatInt(circleEscrowUgnot(c), 10) + " | ")
			sb.WriteString(strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " |\n")
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Credit Scoreboard\n\n")
	hasProfiles := false
	var scoreBuf strings.Builder
	scoreBuf.WriteString("| Address | Score | Tier | On-Time | Late | Slashes | Completed | Streak |\n")
	scoreBuf.WriteString("|---|---|---|---|---|---|---|---|\n")
	tracker.Iterate(func(p creditscore.Profile) bool {
		hasProfiles = true
		sc := creditscore.ComputeScore(p)
		tier := creditscore.TierForScore(sc)
		scoreBuf.WriteString("| " + p.Address.String() + " | ")
		scoreBuf.WriteString(strconv.FormatInt(sc, 10) + " | ")
		scoreBuf.WriteString(tier + " | ")
		scoreBuf.WriteString(strconv.FormatInt(p.OnTimePayments, 10) + " | ")
		scoreBuf.WriteString(strconv.FormatInt(p.LatePayments, 10) + " | ")
		scoreBuf.WriteString(strconv.FormatInt(p.Slashes, 10) + " | ")
		scoreBuf.WriteString(strconv.FormatInt(p.CompletedCircles, 10) + " | ")
		scoreBuf.WriteString(strconv.FormatInt(p.Streak, 10) + " |\n")
		return false
	})
	if !hasProfiles {
		sb.WriteString("_No credit profiles recorded yet._\n")
	} else {
		sb.WriteString(scoreBuf.String())
	}
	return sb.String()
}

func renderCircle(c *Circle) string {
	var sb strings.Builder
	idStr := strconv.FormatUint(c.ID, 10)
	sb.WriteString("# Circle #" + idStr + ": " + markdown.EscapeInline(c.Name) + "\n\n")
	sb.WriteString("[← Back to all circles](/r/g1pqdalu3ajmldwcd7jt67g03uwwaku8xmz0t56e/circlepot_v2)\n\n")
	sb.WriteString("- **Status:** " + c.Status + "\n")
	sb.WriteString("- **Creator:** " + c.Creator.String() + "\n")
	sb.WriteString("- **Frequency:** " + frequencyLabel(c.Frequency) + " (" + strconv.FormatInt(c.CycleSeconds, 10) + "s)\n")
	sb.WriteString("- **Contribution:** " + strconv.FormatInt(c.ContributionUgnot, 10) + " ugnot\n")
	sb.WriteString("- **Bond:** " + strconv.FormatInt(c.BondUgnot, 10) + " ugnot\n")
	sb.WriteString("- **Escrow Balance:** " + strconv.FormatInt(circleEscrowUgnot(c), 10) + " ugnot\n")
	sb.WriteString("- **Members:** " + strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + "\n")

	if c.Status == StatusActive {
		now := time.Now().Unix()
		remaining := c.RoundDeadlineUnix - now
		if remaining < 0 {
			remaining = 0
		}
		recipient := c.Members[c.CurrentRound-1].Address
		sb.WriteString("- **Current Round:** " + strconv.Itoa(c.CurrentRound) + "/" + strconv.Itoa(c.MaxMembers) + "\n")
		sb.WriteString("- **Current Recipient:** " + recipient.String() + "\n")
		sb.WriteString("- **Round Start (Unix):** " + strconv.FormatInt(c.RoundStartUnix, 10) + "\n")
		sb.WriteString("- **Round Deadline (Unix):** " + strconv.FormatInt(c.RoundDeadlineUnix, 10) + " (" + strconv.FormatInt(remaining, 10) + "s remaining)\n")
	}

	sb.WriteString("\n## Payout Schedule\n\n")
	sb.WriteString("| Round | Slot | Member | Status |\n")
	sb.WriteString("|---|---|---|---|\n")
	for round := 1; round <= c.MaxMembers; round++ {
		idx := round - 1
		memberStr := "_Open Slot_"
		statusStr := "Open"
		if idx < len(c.Members) {
			m := c.Members[idx]
			memberStr = m.Address.String()
			if m.HasReceived {
				statusStr = "Paid Out"
			} else if c.Status == StatusActive && c.CurrentRound == round {
				statusStr = "Up Next"
			} else {
				statusStr = "Upcoming"
			}
		}
		sb.WriteString("| " + strconv.Itoa(round) + " | #" + strconv.Itoa(round) + " | " + memberStr + " | " + statusStr + " |\n")
	}

	sb.WriteString("\n## Member Roster\n\n")
	sb.WriteString("| Slot | Address | Bond Locked | Paid This Round | Received Pot | Score (Tier) |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	for i := range c.Members {
		m := c.Members[i]
		paid := "No"
		if c.PaidInRound[m.Address.String()] {
			paid = "Yes"
		}
		rec := "No"
		if m.HasReceived {
			rec = "Yes"
		}
		sc := tracker.Score(m.Address)
		tier := tracker.Tier(m.Address)
		sb.WriteString("| " + strconv.Itoa(m.Slot+1) + " | ")
		sb.WriteString(m.Address.String() + " | ")
		sb.WriteString(strconv.FormatInt(m.BondLocked, 10) + " ugnot | ")
		sb.WriteString(paid + " | ")
		sb.WriteString(rec + " | ")
		sb.WriteString(strconv.FormatInt(sc, 10) + " (" + tier + ") |\n")
	}

	sb.WriteString("\n## Payout History\n\n")
	if len(c.Payouts) == 0 {
		sb.WriteString("_No payouts yet._\n")
	} else {
		sb.WriteString("| Round | Recipient | Amount (ugnot) | Timestamp (Unix) | Block Height | Slashed |\n")
		sb.WriteString("|---|---|---|---|---|---|\n")
		for i := range c.Payouts {
			p := c.Payouts[i]
			sb.WriteString("| " + strconv.Itoa(p.Round) + " | ")
			sb.WriteString(p.Recipient.String() + " | ")
			sb.WriteString(strconv.FormatInt(p.Amount, 10) + " | ")
			sb.WriteString(strconv.FormatInt(p.Timestamp, 10) + " | ")
			sb.WriteString(strconv.FormatInt(p.Height, 10) + " | ")
			sb.WriteString(strconv.Itoa(p.Slashed) + " |\n")
		}
	}
	return sb.String()
}
