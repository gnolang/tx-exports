// Package dao is a small treasury DAO. Anyone can put native GNOT into the shared treasury, and a
// contribution gives voting weight equal to the total amount you have put in. Members propose a
// grant from the treasury to themselves, everyone votes for or against with their weight, and after
// the voting period anyone can execute the result: an approved proposal is paid out of the treasury.
//
// Honest limits: contributions are donations (they cannot be withdrawn), weight is counted when a
// vote is cast, and funding just before voting is allowed. It is a teaching template, not a
// production governance system.
package dao

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom           = "ugnot"
	ugnotPerGnot    = 1000000
	maxTitleLen     = 80
	maxDescLen      = 500
	minDurationSecs = 60
	maxDurationSecs = 30 * 24 * 3600
	maxMembers      = 100
	listLimit       = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle       = "title must be 1-80 printable characters"
	errDescription = "description must be at most 500 printable characters"
	errDuration    = "voting period must be between 60 seconds and 30 days"
	errUnknown     = "unknown proposal"
	errNotUserCall = "only direct user calls (maketx call) are accepted"
	errPayment     = "send exactly one coin denomination: ugnot, amount greater than zero"
	errMembersFull = "the DAO already has the maximum number of members"
	errNotMember   = "only members (people who funded the treasury) can do this"
	errAmount      = "the amount must be greater than zero and no more than the treasury holds"
	errVotingOver  = "voting on this proposal is over"
	errAlreadyVote = "you already voted on this proposal"
	errStillVoting = "the voting period has not ended yet"
	errExecuted    = "this proposal has already been executed"
	errTreasury    = "the treasury does not hold enough to pay this proposal yet"
)

type vote struct {
	voter  address
	yes    bool
	weight int64
}

type member struct {
	addr   address
	funded int64
}

// Proposal asks for amount ugnot from the treasury, paid to its proposer if it is approved.
type Proposal struct {
	id          int
	proposer    address
	title       string
	description string
	amount      int64
	deadline    int64 // unix seconds, block time
	votes       []*vote
	yes, no     int64
	result      string // "", "paid" or "rejected"
}

var (
	members   []*member
	proposals []*Proposal
	treasury  int64 // ugnot held for the DAO
	totalWt   int64 // sum of all members' funding
)

// Fund adds the ugnot attached to this call to the treasury and raises the caller's voting weight by the same amount.
func Fund(cur realm) {
	// These two checks must stay together: OriginSend() describes the coins attached to the
	// transaction, which reach this realm only when the caller is a plain user account.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic(errPayment)
	}
	amount := sent.AmountOf(denom)
	who := cur.Previous().Address()
	m := findMember(who)
	if m == nil {
		if len(members) >= maxMembers {
			panic(errMembersFull)
		}
		m = &member{addr: who}
		members = append(members, m)
	}
	m.funded += amount
	treasury += amount
	totalWt += amount
}

// Propose asks the DAO for a grant of amount ugnot, paid to the caller if approved.
// durationSecs is how long voting stays open. Only members can propose.
func Propose(cur realm, title, description string, amount, durationSecs int64) int {
	who := cur.Previous().Address()
	if findMember(who) == nil {
		panic(errNotMember)
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(description) > maxDescLen || !cleanText(description) {
		panic(errDescription)
	}
	if amount <= 0 || amount > treasury {
		panic(errAmount)
	}
	if durationSecs < minDurationSecs || durationSecs > maxDurationSecs {
		panic(errDuration)
	}
	id := len(proposals) + 1
	proposals = append(proposals, &Proposal{
		id:          id,
		proposer:    who,
		title:       title,
		description: description,
		amount:      amount,
		deadline:    time.Now().Unix() + durationSecs,
	})
	return id
}

// Vote casts the caller's whole weight for (yes) or against proposal id. One vote per member.
func Vote(cur realm, id int, yes bool) {
	p := mustGet(id)
	who := cur.Previous().Address()
	m := findMember(who)
	if m == nil {
		panic(errNotMember)
	}
	if p.result != "" || time.Now().Unix() >= p.deadline {
		panic(errVotingOver)
	}
	for _, v := range p.votes {
		if v.voter == who {
			panic(errAlreadyVote)
		}
	}
	p.votes = append(p.votes, &vote{voter: who, yes: yes, weight: m.funded})
	if yes {
		p.yes += m.funded
	} else {
		p.no += m.funded
	}
}

// Execute settles proposal id after voting ends. Anyone can call it. The proposal passes when more
// weight voted yes than no and at least half of all weight took part. A passed proposal is paid
// from the treasury to its proposer.
func Execute(cur realm, id int) {
	p := mustGet(id)
	if p.result != "" {
		panic(errExecuted)
	}
	if time.Now().Unix() < p.deadline {
		panic(errStillVoting)
	}
	if !p.passes() {
		p.result = "rejected"
		return
	}
	if p.amount > treasury {
		panic(errTreasury)
	}
	p.result = "paid" // effects before the transfer
	treasury -= p.amount
	pay(cur, p.proposer, p.amount)
}

// TreasuryBalance returns the ugnot the DAO holds.
func TreasuryBalance() int64 {
	return treasury
}

// MemberCount returns how many accounts have funded the treasury.
func MemberCount() int {
	return len(members)
}

// ProposalCount returns how many proposals exist.
func ProposalCount() int {
	return len(proposals)
}

// MemberJSON returns the voting weight of an account as a JSON object string (read-only).
func MemberJSON(addr string) string {
	for _, m := range members {
		if m.addr.String() == addr {
			return `{"member":true,"funded":` + strconv.FormatInt(m.funded, 10) + "}"
		}
	}
	return `{"member":false,"funded":0}`
}

// StatsJSON returns the treasury balance, member count, total weight and proposal count (read-only).
func StatsJSON() string {
	return "{" +
		`"treasury":` + strconv.FormatInt(treasury, 10) + "," +
		`"members":` + strconv.Itoa(len(members)) + "," +
		`"totalWeight":` + strconv.FormatInt(totalWt, 10) + "," +
		`"proposals":` + strconv.Itoa(len(proposals)) +
		"}"
}

// ProposalJSON returns proposal id as a JSON object string (read-only).
func ProposalJSON(id int) string {
	return mustGet(id).json(time.Now().Unix())
}

// ListJSON returns the newest proposals (at most 20) as a JSON array string.
func ListJSON() string {
	now := time.Now().Unix()
	out := "["
	shown := 0
	for i := len(proposals) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += proposals[i].json(now)
		shown++
	}
	return out + "]"
}

// Render shows the treasury and proposal list at the root path and one proposal at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(proposals) {
		return "# Proposal not found\n\nUse a numeric proposal id, for example `:1`.\n"
	}
	return renderProposal(proposals[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Proposal {
	if id < 1 || id > len(proposals) {
		panic(errUnknown)
	}
	return proposals[id-1]
}

func findMember(a address) *member {
	for _, m := range members {
		if m.addr == a {
			return m
		}
	}
	return nil
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// passes reports whether the votes cast so far would approve the proposal.
func (p *Proposal) passes() bool {
	return p.yes > p.no && (p.yes+p.no)*2 >= totalWt
}

// state is "voting", "ended" (voting over, not executed yet), "paid" or "rejected".
func (p *Proposal) state(now int64) string {
	if p.result != "" {
		return p.result
	}
	if now < p.deadline {
		return "voting"
	}
	return "ended"
}

func (p *Proposal) json(now int64) string {
	remaining := int64(0)
	if now < p.deadline {
		remaining = p.deadline - now
	}
	return "{" +
		`"id":` + strconv.Itoa(p.id) + "," +
		`"proposer":` + jsonString(p.proposer.String()) + "," +
		`"title":` + jsonString(p.title) + "," +
		`"description":` + jsonString(p.description) + "," +
		`"amount":` + strconv.FormatInt(p.amount, 10) + "," +
		`"deadline":` + strconv.FormatInt(p.deadline, 10) + "," +
		`"secondsRemaining":` + strconv.FormatInt(remaining, 10) + "," +
		`"yes":` + strconv.FormatInt(p.yes, 10) + "," +
		`"no":` + strconv.FormatInt(p.no, 10) + "," +
		`"voters":` + strconv.Itoa(len(p.votes)) + "," +
		`"status":` + jsonString(p.state(now)) +
		"}"
}

func renderList() string {
	out := "# DAO treasury\n\n"
	out += "- **Treasury:** " + formatGnot(treasury) + " GNOT\n"
	out += "- **Members:** " + strconv.Itoa(len(members)) + "\n\n"
	if len(proposals) == 0 {
		return out + "No proposals yet.\n"
	}
	now := time.Now().Unix()
	out += "## Proposals\n\n"
	shown := 0
	for i := len(proposals) - 1; i >= 0 && shown < listLimit; i-- {
		p := proposals[i]
		out += "- **#" + strconv.Itoa(p.id) + "** " + escape(p.title) + " - " + formatGnot(p.amount) + " GNOT, " + p.state(now) + "\n"
		shown++
	}
	return out
}

func renderProposal(p *Proposal) string {
	now := time.Now().Unix()
	out := "# " + escape(p.title) + "\n\n"
	if p.description != "" {
		out += escape(p.description) + "\n\n"
	}
	out += "- **Request:** " + formatGnot(p.amount) + " GNOT to " + p.proposer.String() + "\n"
	out += "- **Status:** " + p.state(now) + "\n"
	if p.state(now) == "voting" {
		out += "- Time left: " + strconv.FormatInt(p.deadline-now, 10) + " seconds\n"
	}
	out += "- Yes weight: " + formatGnot(p.yes) + " GNOT, no weight: " + formatGnot(p.no) + " GNOT, voters: " + strconv.Itoa(len(p.votes)) + "\n"
	return out
}

// formatGnot renders an ugnot amount as GNOT with up to 6 decimals.
func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	out := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return out
	}
	digits := strconv.FormatInt(frac, 10)
	digits = strings.Repeat("0", 6-len(digits)) + digits
	return out + "." + strings.TrimRight(digits, "0")
}

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
