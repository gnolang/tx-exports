package pledgepoll

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	RealmPath        = "gno.land/r/nym-questhall001/pledgepoll"
	DenomUgnot       = "ugnot"
	UgnotPerGnot     = int64(1000000)
	MinStakeUgnot    = int64(1000000) // 1 GNOT minimum refundable stake
	MinOptions       = 2
	MaxOptions       = 6
	MinDurationHours = int64(1)
	MaxDurationHours = int64(24 * 90) // 90 days max

	PollStatusOpen   = "open"
	PollStatusClosed = "closed"

	maxSqrtInt64 = int64(3037000499) // floor(sqrt(math.MaxInt64))
)

// Option represents a single selectable choice in a quadratic conviction poll.
type Option struct {
	Index          int
	Label          string
	QuadraticScore int64
	TotalStaked    int64
	VoterCount     int64
}

// VoteRecord stores a voter's refundable stake and resulting quadratic power.
type VoteRecord struct {
	Voter          address
	OptionIdx      int
	StakeUgnot     int64
	QuadraticVotes int64
	VotedAt        int64
	Refunded       bool
	RefundedAt     int64
}

// Poll represents an on-chain quadratic conviction poll with 100% refundable stake.
type Poll struct {
	ID                  uint64
	Creator             address
	Title               string
	Description         string
	Options             []*Option
	CreatedAt           int64
	ClosesAt            int64
	ClosedAt            int64
	Status              string
	WinningOptionIdx    int
	TotalStaked         int64
	TotalRefunded       int64
	TotalQuadraticScore int64
	TotalVoters         int64
	Votes               *avl.Tree // voter address string -> *VoteRecord
}

var (
	polls                 *avl.Tree // zero-padded poll ID -> *Poll
	nextPollID            uint64
	totalLifetimeStaked   int64
	totalLifetimeRefunded int64
	totalVotesCast        int64
)

func init() {
	polls = avl.NewTree()
	nextPollID = 1
}

// CalcQuadraticPower computes floor(sqrt(stakeUgnot / 1_000_000)).
// Returns 0 if stakeUgnot is below MinStakeUgnot (1 GNOT).
func CalcQuadraticPower(stakeUgnot int64) int64 {
	if stakeUgnot < MinStakeUgnot {
		return 0
	}
	wholeGnot := stakeUgnot / UgnotPerGnot
	return isqrt(wholeGnot)
}

// isqrt computes exact floor(sqrt(n)) for non-negative int64 without overflow.
func isqrt(n int64) int64 {
	if n <= 0 {
		return 0
	}
	lo := int64(1)
	hi := n
	if hi > maxSqrtInt64 {
		hi = maxSqrtInt64
	}
	for lo < hi {
		mid := lo + (hi-lo+1)/2
		if mid <= n/mid {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

func requireDirectUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	return prev.Address()
}

func pollKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func mustGetPoll(pollID uint64) *Poll {
	if pollID == 0 {
		panic("poll not found")
	}
	raw := polls.Get(pollKey(pollID))
	if raw == nil {
		panic("poll not found")
	}
	return raw.(*Poll)
}

func createPollInternal(caller address, title, description string, rawOptions []string, durationHours int64) uint64 {
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		panic("poll title is required")
	}
	if len(cleanTitle) > 140 {
		panic("poll title exceeds 140 characters")
	}
	cleanDesc := strings.TrimSpace(description)
	if len(cleanDesc) > 1000 {
		panic("poll description exceeds 1000 characters")
	}
	if durationHours < MinDurationHours || durationHours > MaxDurationHours {
		panic("duration must be between 1 and 2160 hours")
	}
	if len(rawOptions) < MinOptions || len(rawOptions) > MaxOptions {
		panic("poll must have between 2 and 6 options")
	}

	opts := make([]*Option, 0, len(rawOptions))
	seen := make(map[string]bool)
	for idx, raw := range rawOptions {
		lbl := strings.TrimSpace(raw)
		if lbl == "" {
			panic("poll options cannot be empty")
		}
		if len(lbl) > 80 {
			panic("option label exceeds 80 characters")
		}
		lower := strings.ToLower(lbl)
		if seen[lower] {
			panic("duplicate poll option")
		}
		seen[lower] = true
		opts = append(opts, &Option{
			Index: idx,
			Label: lbl,
		})
	}

	now := time.Now().Unix()
	id := nextPollID
	nextPollID++

	p := &Poll{
		ID:               id,
		Creator:          caller,
		Title:            cleanTitle,
		Description:      cleanDesc,
		Options:          opts,
		CreatedAt:        now,
		ClosesAt:         now + durationHours*3600,
		Status:           PollStatusOpen,
		WinningOptionIdx: -1,
		Votes:            avl.NewTree(),
	}

	polls.Set(pollKey(id), p)

	chain.Emit(
		"PollCreated",
		"poll_id", strconv.FormatUint(id, 10),
		"creator", caller.String(),
		"title", cleanTitle,
		"options", strconv.Itoa(len(opts)),
		"closes_at", strconv.FormatInt(p.ClosesAt, 10),
	)

	return id
}

// CreatePoll creates a new on-chain quadratic conviction poll with a slice of options.
func CreatePoll(cur realm, title, description string, options []string, durationHours int64) uint64 {
	caller := requireDirectUser(cur)
	return createPollInternal(caller, title, description, options, durationHours)
}

// CreatePollCSV creates a new on-chain quadratic conviction poll using a pipe-separated ("|") options string.
func CreatePollCSV(cur realm, title, description, optionsCSV string, durationHours int64) uint64 {
	caller := requireDirectUser(cur)
	trimmed := strings.TrimSpace(optionsCSV)
	if trimmed == "" {
		panic("poll must have between 2 and 6 options")
	}
	parts := strings.Split(trimmed, "|")
	return createPollInternal(caller, title, description, parts, durationHours)
}

// recomputeWinner deterministically updates WinningOptionIdx.
// Tie-break order: higher QuadraticScore, then higher TotalStaked, then lower OptionIdx.
func (p *Poll) recomputeWinner() {
	if p.TotalVoters == 0 {
		p.WinningOptionIdx = -1
		return
	}
	bestIdx := 0
	for i := 1; i < len(p.Options); i++ {
		curOpt := p.Options[i]
		bestOpt := p.Options[bestIdx]
		if curOpt.QuadraticScore > bestOpt.QuadraticScore ||
			(curOpt.QuadraticScore == bestOpt.QuadraticScore && curOpt.TotalStaked > bestOpt.TotalStaked) {
			bestIdx = i
		}
	}
	p.WinningOptionIdx = bestIdx
}

// Vote stakes refundable ugnot (>= 1,000,000 ugnot = 1 GNOT) behind an option and awards
// integer square-root quadratic voting power: floor(sqrt(staked_GNOT)).
func Vote(cur realm, pollID uint64, optionIdx int) int64 {
	caller := requireDirectUser(cur)
	p := mustGetPoll(pollID)

	if p.Status != PollStatusOpen {
		panic("poll is closed")
	}
	now := time.Now().Unix()
	if now >= p.ClosesAt {
		panic("poll voting window expired")
	}
	if optionIdx < 0 || optionIdx >= len(p.Options) {
		panic("invalid option index")
	}
	voterKey := caller.String()
	if p.Votes.Has(voterKey) {
		panic("already voted in this poll")
	}

	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic("minimum stake is 1000000 ugnot")
	}
	for _, c := range sent {
		if c.Denom != DenomUgnot {
			panic("only ugnot stake accepted")
		}
	}
	stake := sent.AmountOf(DenomUgnot)
	if stake < MinStakeUgnot {
		panic("minimum stake is 1000000 ugnot")
	}

	power := CalcQuadraticPower(stake)
	if power <= 0 {
		panic("minimum stake is 1000000 ugnot")
	}

	rec := &VoteRecord{
		Voter:          caller,
		OptionIdx:      optionIdx,
		StakeUgnot:     stake,
		QuadraticVotes: power,
		VotedAt:        now,
		Refunded:       false,
	}
	p.Votes.Set(voterKey, rec)

	opt := p.Options[optionIdx]
	opt.QuadraticScore += power
	opt.TotalStaked += stake
	opt.VoterCount++

	p.TotalStaked += stake
	p.TotalQuadraticScore += power
	p.TotalVoters++
	p.recomputeWinner()

	totalLifetimeStaked += stake
	totalVotesCast++

	chain.Emit(
		"VoteCast",
		"poll_id", strconv.FormatUint(pollID, 10),
		"voter", voterKey,
		"option_idx", strconv.Itoa(optionIdx),
		"stake_ugnot", strconv.FormatInt(stake, 10),
		"quadratic_votes", strconv.FormatInt(power, 10),
	)

	return power
}

// ClosePoll locks the poll's winning option and unlocks 100% refundable stake withdrawals.
// The creator may close at any time; any user may close once ClosesAt has passed.
func ClosePoll(cur realm, pollID uint64) {
	caller := requireDirectUser(cur)
	p := mustGetPoll(pollID)

	if p.Status != PollStatusOpen {
		panic("poll already closed")
	}

	now := time.Now().Unix()
	if caller != p.Creator && now < p.ClosesAt {
		panic("only creator can close poll before deadline")
	}

	p.Status = PollStatusClosed
	p.ClosedAt = now
	p.recomputeWinner()

	chain.Emit(
		"PollClosed",
		"poll_id", strconv.FormatUint(pollID, 10),
		"closed_by", caller.String(),
		"winning_option_idx", strconv.Itoa(p.WinningOptionIdx),
		"total_staked", strconv.FormatInt(p.TotalStaked, 10),
	)
}

// ClaimStakeRefund returns 100% of the caller's staked ugnot after the poll closes.
// Uses strict Checks-Effects-Interactions before sending funds via BankerTypeRealmSend.
func ClaimStakeRefund(cur realm, pollID uint64) int64 {
	caller := requireDirectUser(cur)
	p := mustGetPoll(pollID)

	if p.Status != PollStatusClosed {
		panic("poll must be closed before claiming refund")
	}

	voterKey := caller.String()
	raw := p.Votes.Get(voterKey)
	if raw == nil {
		panic("no vote found for caller")
	}
	rec := raw.(*VoteRecord)
	if rec.Refunded {
		panic("stake already refunded")
	}

	// Effects before interactions (CEI)
	amount := rec.StakeUgnot
	rec.Refunded = true
	rec.RefundedAt = time.Now().Unix()
	p.TotalRefunded += amount
	totalLifetimeRefunded += amount

	// Interaction
	realmBanker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmBanker.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))

	chain.Emit(
		"StakeRefunded",
		"poll_id", strconv.FormatUint(pollID, 10),
		"voter", voterKey,
		"amount_ugnot", strconv.FormatInt(amount, 10),
	)

	return amount
}

// GetPollJSON returns a full JSON representation of a single poll and its votes.
func GetPollJSON(pollID uint64) string {
	p := mustGetPoll(pollID)
	return encodePollJSON(p, true)
}

// GetBoardJSON returns a JSON snapshot of the entire PledgePoll board and aggregate stats.
func GetBoardJSON() string {
	var openCount, closedCount int64
	var pollList []*Poll

	polls.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Poll)
		if p.Status == PollStatusOpen {
			openCount++
		} else {
			closedCount++
		}
		pollList = append(pollList, p)
		return false
	})

	var sb strings.Builder
	sb.WriteString(`{"realmPath":"`)
	sb.WriteString(escapeJSON(RealmPath))
	sb.WriteString(`","minStakeUgnot":`)
	sb.WriteString(strconv.FormatInt(MinStakeUgnot, 10))
	sb.WriteString(`,"pollCount":`)
	sb.WriteString(strconv.Itoa(len(pollList)))
	sb.WriteString(`,"openCount":`)
	sb.WriteString(strconv.FormatInt(openCount, 10))
	sb.WriteString(`,"closedCount":`)
	sb.WriteString(strconv.FormatInt(closedCount, 10))
	sb.WriteString(`,"totalLifetimeStakedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalLifetimeStaked, 10))
	sb.WriteString(`,"totalLifetimeRefundedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalLifetimeRefunded, 10))
	sb.WriteString(`,"currentlyLockedUgnot":`)
	sb.WriteString(strconv.FormatInt(totalLifetimeStaked-totalLifetimeRefunded, 10))
	sb.WriteString(`,"totalVotesCast":`)
	sb.WriteString(strconv.FormatInt(totalVotesCast, 10))
	sb.WriteString(`,"polls":[`)
	for i, p := range pollList {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(encodePollJSON(p, true))
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func encodePollJSON(p *Poll, includeVotes bool) string {
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(p.ID, 10))
	sb.WriteString(`,"creator":"`)
	sb.WriteString(escapeJSON(p.Creator.String()))
	sb.WriteString(`","title":"`)
	sb.WriteString(escapeJSON(p.Title))
	sb.WriteString(`","description":"`)
	sb.WriteString(escapeJSON(p.Description))
	sb.WriteString(`","status":"`)
	sb.WriteString(escapeJSON(p.Status))
	sb.WriteString(`","createdAt":`)
	sb.WriteString(strconv.FormatInt(p.CreatedAt, 10))
	sb.WriteString(`,"closesAt":`)
	sb.WriteString(strconv.FormatInt(p.ClosesAt, 10))
	sb.WriteString(`,"closedAt":`)
	sb.WriteString(strconv.FormatInt(p.ClosedAt, 10))
	sb.WriteString(`,"winningOptionIdx":`)
	sb.WriteString(strconv.Itoa(p.WinningOptionIdx))
	sb.WriteString(`,"winningOptionLabel":"`)
	if p.WinningOptionIdx >= 0 && p.WinningOptionIdx < len(p.Options) {
		sb.WriteString(escapeJSON(p.Options[p.WinningOptionIdx].Label))
	}
	sb.WriteString(`","totalStakedUgnot":`)
	sb.WriteString(strconv.FormatInt(p.TotalStaked, 10))
	sb.WriteString(`,"totalRefundedUgnot":`)
	sb.WriteString(strconv.FormatInt(p.TotalRefunded, 10))
	sb.WriteString(`,"totalQuadraticScore":`)
	sb.WriteString(strconv.FormatInt(p.TotalQuadraticScore, 10))
	sb.WriteString(`,"totalVoters":`)
	sb.WriteString(strconv.FormatInt(p.TotalVoters, 10))
	sb.WriteString(`,"options":[`)
	for i, opt := range p.Options {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"index":`)
		sb.WriteString(strconv.Itoa(opt.Index))
		sb.WriteString(`,"label":"`)
		sb.WriteString(escapeJSON(opt.Label))
		sb.WriteString(`","quadraticScore":`)
		sb.WriteString(strconv.FormatInt(opt.QuadraticScore, 10))
		sb.WriteString(`,"totalStakedUgnot":`)
		sb.WriteString(strconv.FormatInt(opt.TotalStaked, 10))
		sb.WriteString(`,"voterCount":`)
		sb.WriteString(strconv.FormatInt(opt.VoterCount, 10))
		sb.WriteString(`}`)
	}
	sb.WriteString(`]`)
	if includeVotes {
		sb.WriteString(`,"votes":[`)
		first := true
		p.Votes.Iterate("", "", func(_ string, val any) bool {
			rec := val.(*VoteRecord)
			if !first {
				sb.WriteString(",")
			}
			first = false
			sb.WriteString(`{"voter":"`)
			sb.WriteString(escapeJSON(rec.Voter.String()))
			sb.WriteString(`","optionIdx":`)
			sb.WriteString(strconv.Itoa(rec.OptionIdx))
			sb.WriteString(`,"stakeUgnot":`)
			sb.WriteString(strconv.FormatInt(rec.StakeUgnot, 10))
			sb.WriteString(`,"quadraticVotes":`)
			sb.WriteString(strconv.FormatInt(rec.QuadraticVotes, 10))
			sb.WriteString(`,"votedAt":`)
			sb.WriteString(strconv.FormatInt(rec.VotedAt, 10))
			sb.WriteString(`,"refunded":`)
			if rec.Refunded {
				sb.WriteString("true")
			} else {
				sb.WriteString("false")
			}
			sb.WriteString(`,"refundedAt":`)
			sb.WriteString(strconv.FormatInt(rec.RefundedAt, 10))
			sb.WriteString(`}`)
			return false
		})
		sb.WriteString(`]`)
	}
	sb.WriteString(`}`)
	return sb.String()
}

func escapeJSON(s string) string {
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(" ")
			} else {
				sb.WriteByte(c)
			}
		}
	}
	return sb.String()
}

func formatGnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / UgnotPerGnot
	frac := (ugnot % UgnotPerGnot) / 10000 // 2 decimal places
	prefix := ""
	if neg {
		prefix = "-"
	}
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) == 1 {
		fracStr = "0" + fracStr
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func asciiBar(score, maxScore int64, width int) string {
	if width <= 0 {
		width = 20
	}
	if maxScore <= 0 || score <= 0 {
		return strings.Repeat("░", width)
	}
	filled := int((score * int64(width)) / maxScore)
	if filled == 0 && score > 0 {
		filled = 1
	}
	if filled > width {
		filled = width
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled)
}

func padRight(s string, width int) string {
	r := []rune(s)
	if len(r) >= width {
		return string(r[:width])
	}
	return s + strings.Repeat(" ", width-len(r))
}

func padLeft(s string, width int) string {
	r := []rune(s)
	if len(r) >= width {
		return s
	}
	return strings.Repeat(" ", width-len(r)) + s
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}

// Render serves human-readable Markdown views across routes:
// - ""          : Active & closed polls dashboard with live winning option
// - "poll/<id>" : Detailed poll view with ASCII quadratic bar chart & CLI snippets
// - "help"      : Protocol rules, quadratic math, and CLI usage guide
func Render(path string) string {
	clean := strings.Trim(strings.TrimSpace(path), "/")
	if clean == "" {
		return renderHome()
	}
	if clean == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(clean, "poll/") {
		idStr := strings.TrimPrefix(clean, "poll/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil || id == 0 {
			return "# PledgePoll — Invalid Poll ID\n\n[Back to PledgePoll](/r/nym-questhall001/pledgepoll)"
		}
		raw := polls.Get(pollKey(id))
		if raw == nil {
			return ufmt.Sprintf("# PledgePoll — Poll #%d Not Found\n\n[Back to PledgePoll](/r/nym-questhall001/pledgepoll)", id)
		}
		return renderPollDetail(raw.(*Poll))
	}
	return ufmt.Sprintf("# PledgePoll — Unknown Route `%s`\n\nTry [Dashboard](/r/nym-questhall001/pledgepoll) or [Help](/r/nym-questhall001/pledgepoll:help).", clean)
}

func renderHome() string {
	var openPolls []*Poll
	var closedPolls []*Poll

	polls.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Poll)
		if p.Status == PollStatusOpen {
			openPolls = append(openPolls, p)
		} else {
			closedPolls = append(closedPolls, p)
		}
		return false
	})

	var sb strings.Builder
	sb.WriteString("# PledgePoll — On-Chain Quadratic Conviction Polling\n\n")
	sb.WriteString("Sybil-resistant governance polling with **100% refundable GNOT stake** and **integer square-root quadratic voting power**: `votes = floor(sqrt(staked_GNOT))`.\n\n")
	sb.WriteString("Navigation: **Dashboard** | [Protocol Help & CLI](/r/nym-questhall001/pledgepoll:help)\n\n")

	sb.WriteString("## Protocol Snapshot\n\n")
	sb.WriteString("| Active Polls | Closed Polls | Total Votes | Lifetime Staked | Currently Locked |\n")
	sb.WriteString("| --- | --- | --- | --- | --- |\n")
	sb.WriteString(ufmt.Sprintf("| %d | %d | %d | %s | %s |\n\n",
		len(openPolls),
		len(closedPolls),
		totalVotesCast,
		formatGnot(totalLifetimeStaked),
		formatGnot(totalLifetimeStaked-totalLifetimeRefunded),
	))

	sb.WriteString("## Active Polls\n\n")
	if len(openPolls) == 0 {
		sb.WriteString("_No active polls right now. Create one with `CreatePollCSV`._\n\n")
	} else {
		sb.WriteString("| ID | Title | Leading Option | Quadratic Score | Staked | Voters |\n")
		sb.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, p := range openPolls {
			leader := "No votes yet"
			if p.WinningOptionIdx >= 0 && p.WinningOptionIdx < len(p.Options) {
				leader = p.Options[p.WinningOptionIdx].Label
			}
			sb.WriteString(ufmt.Sprintf("| #%d | [%s](/r/nym-questhall001/pledgepoll:poll/%d) | %s | %d | %s | %d |\n",
				p.ID, p.Title, p.ID, leader, p.TotalQuadraticScore, formatGnot(p.TotalStaked), p.TotalVoters))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Closed Polls (Refunds Unlocked)\n\n")
	if len(closedPolls) == 0 {
		sb.WriteString("_No closed polls yet._\n\n")
	} else {
		sb.WriteString("| ID | Title | Final Winner | Quadratic Score | Refunded / Staked | Voters |\n")
		sb.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, p := range closedPolls {
			winner := "No votes cast"
			if p.WinningOptionIdx >= 0 && p.WinningOptionIdx < len(p.Options) {
				winner = p.Options[p.WinningOptionIdx].Label
			}
			sb.WriteString(ufmt.Sprintf("| #%d | [%s](/r/nym-questhall001/pledgepoll:poll/%d) | **%s** | %d | %s / %s | %d |\n",
				p.ID, p.Title, p.ID, winner, p.TotalQuadraticScore, formatGnot(p.TotalRefunded), formatGnot(p.TotalStaked), p.TotalVoters))
		}
		sb.WriteString("\n")
	}

	return sb.String()
}

func renderPollDetail(p *Poll) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Poll #%d: %s\n\n", p.ID, p.Title))
	sb.WriteString("[Back to Dashboard](/r/nym-questhall001/pledgepoll) | [Help & CLI](/r/nym-questhall001/pledgepoll:help)\n\n")
	if p.Description != "" {
		sb.WriteString(p.Description + "\n\n")
	}

	winnerLabel := "Pending first vote"
	if p.WinningOptionIdx >= 0 && p.WinningOptionIdx < len(p.Options) {
		winnerLabel = ufmt.Sprintf("#%d — %s", p.WinningOptionIdx, p.Options[p.WinningOptionIdx].Label)
	}

	sb.WriteString("## Summary\n\n")
	sb.WriteString("| Field | Value |\n")
	sb.WriteString("| --- | --- |\n")
	sb.WriteString(ufmt.Sprintf("| Status | **%s** |\n", strings.ToUpper(p.Status)))
	sb.WriteString(ufmt.Sprintf("| Creator | `%s` |\n", p.Creator.String()))
	sb.WriteString(ufmt.Sprintf("| Leading / Winning Option | **%s** |\n", winnerLabel))
	sb.WriteString(ufmt.Sprintf("| Total Quadratic Power | %d votes |\n", p.TotalQuadraticScore))
	sb.WriteString(ufmt.Sprintf("| Total Refundable Stake | %s (%d voters) |\n", formatGnot(p.TotalStaked), p.TotalVoters))
	sb.WriteString(ufmt.Sprintf("| Refunded So Far | %s |\n", formatGnot(p.TotalRefunded)))
	sb.WriteString(ufmt.Sprintf("| Closes At (Unix) | %d |\n\n", p.ClosesAt))

	var maxScore int64
	for _, opt := range p.Options {
		if opt.QuadraticScore > maxScore {
			maxScore = opt.QuadraticScore
		}
	}

	sb.WriteString("## Quadratic Conviction Chart\n\n```text\n")
	for _, opt := range p.Options {
		marker := "  "
		if p.WinningOptionIdx == opt.Index {
			marker = "★ "
		}
		pct := int64(0)
		if p.TotalQuadraticScore > 0 {
			pct = (opt.QuadraticScore * 100) / p.TotalQuadraticScore
		}
		sb.WriteString(ufmt.Sprintf("%s[%d] %s | %s | %s qv (%s%%) | %s\n",
			marker,
			opt.Index,
			padRight(opt.Label, 24),
			asciiBar(opt.QuadraticScore, maxScore, 20),
			padLeft(strconv.FormatInt(opt.QuadraticScore, 10), 4),
			padLeft(strconv.FormatInt(pct, 10), 3),
			formatGnot(opt.TotalStaked),
		))
	}
	sb.WriteString("```\n\n")

	sb.WriteString("## Options Breakdown\n\n")
	sb.WriteString("| Idx | Option | Quadratic Score | Share | Staked GNOT | Voters |\n")
	sb.WriteString("| --- | --- | --- | --- | --- | --- |\n")
	for _, opt := range p.Options {
		pct := int64(0)
		if p.TotalQuadraticScore > 0 {
			pct = (opt.QuadraticScore * 100) / p.TotalQuadraticScore
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | **%d** | %d%% | %s | %d |\n",
			opt.Index, opt.Label, opt.QuadraticScore, pct, formatGnot(opt.TotalStaked), opt.VoterCount))
	}
	sb.WriteString("\n")

	if p.TotalVoters > 0 {
		sb.WriteString("## Voter Ledger\n\n")
		sb.WriteString("| Voter | Option | Stake | Quadratic Power | Refund Status |\n")
		sb.WriteString("| --- | --- | --- | --- | --- |\n")
		p.Votes.Iterate("", "", func(_ string, val any) bool {
			rec := val.(*VoteRecord)
			refundStatus := "Locked until close"
			if rec.Refunded {
				refundStatus = "Refunded (100%)"
			} else if p.Status == PollStatusClosed {
				refundStatus = "Claimable now"
			}
			sb.WriteString(ufmt.Sprintf("| `%s` | #%d (%s) | %s | %d | %s |\n",
				shortAddr(rec.Voter),
				rec.OptionIdx,
				p.Options[rec.OptionIdx].Label,
				formatGnot(rec.StakeUgnot),
				rec.QuadraticVotes,
				refundStatus,
			))
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## CLI Actions\n\n```bash\n")
	sb.WriteString(ufmt.Sprintf("# Stake 9 GNOT -> 3 quadratic votes on Option 0\ngnokey maketx call -pkgpath %s -func Vote -args %d -args 0 -send 9000000ugnot -gas-fee 1000000ugnot -gas-wanted 5000000 <key>\n\n", RealmPath, p.ID))
	sb.WriteString(ufmt.Sprintf("# Close poll (creator anytime, or anyone after deadline)\ngnokey maketx call -pkgpath %s -func ClosePoll -args %d -gas-fee 1000000ugnot -gas-wanted 5000000 <key>\n\n", RealmPath, p.ID))
	sb.WriteString(ufmt.Sprintf("# Reclaim 100%% of your staked ugnot once closed\ngnokey maketx call -pkgpath %s -func ClaimStakeRefund -args %d -gas-fee 1000000ugnot -gas-wanted 5000000 <key>\n", RealmPath, p.ID))
	sb.WriteString("```\n")

	return sb.String()
}

func renderHelp() string {
	var sb strings.Builder
	sb.WriteString("# PledgePoll — Protocol Help & CLI Guide\n\n")
	sb.WriteString("[Back to Dashboard](/r/nym-questhall001/pledgepoll)\n\n")
	sb.WriteString("## Why Quadratic Conviction Polling?\n\n")
	sb.WriteString("Standard token-weighted polls let one whale with 100 GNOT overpower 99 community members staking 1 GNOT each. ")
	sb.WriteString("PledgePoll applies exact integer square-root quadratic weighting (`isqrt(staked_GNOT)`) while keeping **100% of every voter's stake refundable** once the poll closes:\n\n")
	sb.WriteString("| Refundable Stake | Raw Capital Ratio | Quadratic Voting Power | Cost After Close |\n")
	sb.WriteString("| --- | --- | --- | --- |\n")
	sb.WriteString("| 1 GNOT (`1000000ugnot`) | 1x | **1 vote** | 0 GNOT (100% refunded) |\n")
	sb.WriteString("| 4 GNOT (`4000000ugnot`) | 4x | **2 votes** | 0 GNOT (100% refunded) |\n")
	sb.WriteString("| 9 GNOT (`9000000ugnot`) | 9x | **3 votes** | 0 GNOT (100% refunded) |\n")
	sb.WriteString("| 25 GNOT (`25000000ugnot`) | 25x | **5 votes** | 0 GNOT (100% refunded) |\n")
	sb.WriteString("| 100 GNOT (`100000000ugnot`) | 100x | **10 votes** | 0 GNOT (100% refunded) |\n\n")
	sb.WriteString("## Security Invariants\n\n")
	sb.WriteString("- **Direct EOA Calls Only**: Every state-mutating entrypoint verifies `cur.Previous().IsUserCall()`.\n")
	sb.WriteString("- **One Vote Per Address Per Poll**: Double-voting is rejected on-chain.\n")
	sb.WriteString("- **Checks-Effects-Interactions**: `ClaimStakeRefund` marks `Refunded = true` and updates accounting before calling `BankerTypeRealmSend`.\n")
	sb.WriteString("- **Zero Permanent Fee**: Voters reclaim 100% of their staked `ugnot` when a poll closes.\n\n")
	sb.WriteString("## Create a Poll (CLI)\n\n```bash\n")
	sb.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath %s -func CreatePollCSV \\\n", RealmPath))
	sb.WriteString("  -args \"Q2 Ecosystem Grant Priority\" \\\n")
	sb.WriteString("  -args \"Stake refundable GNOT to signal funding conviction.\" \\\n")
	sb.WriteString("  -args \"Dev Tooling|Core Security|Mobile Wallet|Docs & Guides\" \\\n")
	sb.WriteString("  -args 48 -gas-fee 1000000ugnot -gas-wanted 5000000 <key>\n```\n")
	return sb.String()
}
