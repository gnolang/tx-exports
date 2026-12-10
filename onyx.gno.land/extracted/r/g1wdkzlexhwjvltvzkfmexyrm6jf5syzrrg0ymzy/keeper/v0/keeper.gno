// Package keeper holds the admin rights of the Tapster oracle behind a
// 24-hour timelock.
//
// The owner can only propose changes. Each proposal waits DelaySecs on chain,
// where anyone can read it, and then anyone can execute it. Reporters and
// consumers therefore get a full day's notice of any parameter change and can
// leave or stop reading before it lands. The one exception is an emergency
// pause of a feed, which takes effect at once; unpausing goes through the
// timelock like everything else.
//
// The owner can hand ownership, or the oracle's admin rights themselves, to
// another account or a DAO realm, again only through the timelock.
package keeper

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapster/v0"
)

const (
	DelaySecs = 24 * 3600     // wait between proposing and executing
	GraceSecs = 7 * 24 * 3600 // a proposal not executed within this window lapses
	maxNote   = 140

	tapsterPkg = "gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/tapster/v0"
	keeperPkg  = "gno.land/r/g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy/keeper/v0"
)

var owner address = "g1wdkzlexhwjvltvzkfmexyrm6jf5syzrrg0ymzy"

// Proposal is one queued change to the oracle.
type Proposal struct {
	ID       int
	Kind     string // params, feed, unpause, protocol, admin, owner
	Note     string
	By       address
	QueuedAt int64
	ETA      int64
	State    string // queued, executed, cancelled
	DoneAt   int64

	Pair, Description                      string
	Decimals, MinReports                   int
	RoundSecs, ToleranceBps, OutlierBps    int64
	SlashBps, RewardPerReport              int64
	MinStake, UnbondingSecs                int64
	Addr                                   address
}

var (
	proposals = avl.NewTree() // zero-padded id -> *Proposal
	nextID    = 1
	pauses    []string // emergency pauses, newest first
)

func now() int64 { return time.Now().Unix() }
func key(id int) string { return pad(int64(id), 8) }

func assertOwner(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().Address() != owner {
		panic("owner only")
	}
}

func cleanNote(s string) string {
	s = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(s, "\n", " "), "\r", " "))
	if len(s) > maxNote {
		s = s[:maxNote]
	}
	return s
}

func queue(cur realm, p *Proposal, note string) int {
	assertOwner(cur)
	p.ID = nextID
	nextID++
	p.Note = cleanNote(note)
	p.By = cur.Previous().Address()
	p.QueuedAt = now()
	p.ETA = p.QueuedAt + DelaySecs
	p.State = "queued"
	proposals.Set(key(p.ID), p)
	return p.ID
}

// ProposeParams queues new parameters for a feed (see tapster.SetFeedParams).
func ProposeParams(cur realm, pair string, roundSecs int64, minReports int, toleranceBps, outlierBps, slashBps, rewardPerReport int64, note string) int {
	return queue(cur, &Proposal{Kind: "params", Pair: pair, RoundSecs: roundSecs, MinReports: minReports,
		ToleranceBps: toleranceBps, OutlierBps: outlierBps, SlashBps: slashBps, RewardPerReport: rewardPerReport}, note)
}

// ProposeFeed queues a new feed.
func ProposeFeed(cur realm, pair, description string, decimals int, roundSecs int64, minReports int, note string) int {
	return queue(cur, &Proposal{Kind: "feed", Pair: pair, Description: description, Decimals: decimals, RoundSecs: roundSecs, MinReports: minReports}, note)
}

// ProposeUnpause queues reopening a paused feed.
func ProposeUnpause(cur realm, pair, note string) int {
	return queue(cur, &Proposal{Kind: "unpause", Pair: pair}, note)
}

// ProposeProtocol queues a new minimum stake and unbonding period.
func ProposeProtocol(cur realm, minStake, unbondingSecs int64, note string) int {
	return queue(cur, &Proposal{Kind: "protocol", MinStake: minStake, UnbondingSecs: unbondingSecs}, note)
}

// ProposeAdmin queues handing the oracle's admin rights to another address,
// such as a DAO realm. After it executes, this realm no longer controls Tapster.
func ProposeAdmin(cur realm, newAdmin address, note string) int {
	if !newAdmin.IsValid() {
		panic("invalid address")
	}
	return queue(cur, &Proposal{Kind: "admin", Addr: newAdmin}, note)
}

// ProposeOwner queues a new owner for this timelock.
func ProposeOwner(cur realm, newOwner address, note string) int {
	if !newOwner.IsValid() {
		panic("invalid address")
	}
	return queue(cur, &Proposal{Kind: "owner", Addr: newOwner}, note)
}

// Cancel withdraws a queued proposal.
func Cancel(cur realm, id int) {
	assertOwner(cur)
	p := mustProposal(id)
	if p.State != "queued" {
		panic("proposal is " + p.State)
	}
	p.State = "cancelled"
	p.DoneAt = now()
}

// Execute applies a proposal once its delay has passed. Anyone can call it.
func Execute(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	p := mustProposal(id)
	if p.State != "queued" {
		panic("proposal is " + p.State)
	}
	t := now()
	if t < p.ETA {
		panic("timelock: executable in " + strconv.FormatInt(p.ETA-t, 10) + "s")
	}
	if t > p.ETA+GraceSecs {
		panic("proposal lapsed; propose it again")
	}
	p.State = "executed" // set first so a panicking call below reverts it too
	p.DoneAt = t
	switch p.Kind {
	case "params":
		tapster.SetFeedParams(cross(cur), p.Pair, p.RoundSecs, p.MinReports, p.ToleranceBps, p.OutlierBps, p.SlashBps, p.RewardPerReport)
	case "feed":
		tapster.AddFeed(cross(cur), p.Pair, p.Description, p.Decimals, p.RoundSecs, p.MinReports)
	case "unpause":
		tapster.SetPaused(cross(cur), p.Pair, false)
	case "protocol":
		tapster.SetProtocol(cross(cur), p.MinStake, p.UnbondingSecs)
	case "admin":
		tapster.TransferAdmin(cross(cur), p.Addr)
	case "owner":
		owner = p.Addr
	default:
		panic("unknown proposal kind")
	}
}

// Pause stops a feed at once. Use it when a feed is being manipulated or its
// sources break; reopening it takes a proposal and the full delay.
func Pause(cur realm, pair, reason string) {
	assertOwner(cur)
	tapster.SetPaused(cross(cur), pair, true)
	pauses = append([]string{ufmt.Sprintf("%s paused at %s: %s", pair, time.Unix(now(), 0).UTC().Format("2006-01-02 15:04 UTC"), cleanNote(reason))}, pauses...)
	if len(pauses) > 20 {
		pauses = pauses[:20]
	}
}

func mustProposal(id int) *Proposal {
	v := proposals.Get(key(id))
	if v == nil {
		panic("unknown proposal")
	}
	return v.(*Proposal)
}

// Address is this realm's address: the one to make Tapster's admin.
func Address() address { return chain.PackageAddress(keeperPkg) }

// Owner returns who may propose changes.
func Owner() address { return owner }

// Pending returns the number of queued proposals.
func Pending() int {
	n := 0
	proposals.Iterate("", "", func(_ string, v any) bool {
		if v.(*Proposal).State == "queued" {
			n++
		}
		return false
	})
	return n
}

func (p *Proposal) summary() string {
	switch p.Kind {
	case "params":
		return ufmt.Sprintf("%s: rounds %ds, %d reports, reward within %s, slash %s beyond %s, reward %s GNOT",
			p.Pair, p.RoundSecs, p.MinReports, pct(p.ToleranceBps), pct(p.SlashBps), pct(p.OutlierBps), gnot(p.RewardPerReport))
	case "feed":
		return ufmt.Sprintf("add feed %s (%s), %d decimals, rounds %ds, %d reports", p.Pair, p.Description, p.Decimals, p.RoundSecs, p.MinReports)
	case "unpause":
		return "reopen " + p.Pair
	case "protocol":
		return ufmt.Sprintf("minimum stake %s GNOT, unbonding %ds", gnot(p.MinStake), p.UnbondingSecs)
	case "admin":
		return "hand Tapster's admin rights to " + p.Addr.String()
	case "owner":
		return "new timelock owner " + p.Addr.String()
	}
	return p.Kind
}

func pad(n int64, width int) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < width {
		s = "0" + s
	}
	return s
}
func pct(bps int64) string { return strconv.FormatInt(bps/100, 10) + "." + pad(bps%100, 2) + "%" }
func gnot(u int64) string  { return strconv.FormatInt(u/1000000, 10) + "." + pad(u%1000000, 6) }

func when(t int64) string {
	d := t - now()
	if d <= 0 {
		return "now"
	}
	if d < 3600 {
		return "in " + strconv.FormatInt(d/60, 10) + " min"
	}
	return "in " + strconv.FormatInt(d/3600, 10) + " h " + strconv.FormatInt(d%3600/60, 10) + " min"
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# 🗝️ Tapster Keeper\n\n")
	b.WriteString("This realm holds the admin rights of the [Tapster oracle](" + strings.TrimPrefix(tapsterPkg, "gno.land") + "). ")
	b.WriteString("Every change waits **24 hours** here before anyone can execute it, so reporters and the realms that read Tapster see it coming. ")
	b.WriteString("Only an emergency pause is immediate; reopening a feed waits like any other change.\n\n")
	b.WriteString("Oracle admin: `" + tapster.Admin().String() + "`")
	b.WriteString(" · Owner: `" + owner.String() + "`\n\n")

	var queued, done []*Proposal
	proposals.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Proposal)
		if p.State == "queued" {
			queued = append(queued, p)
		} else if len(done) < 15 {
			done = append(done, p)
		}
		return false
	})
	b.WriteString("## Queued\n\n")
	if len(queued) == 0 {
		b.WriteString("Nothing queued. Tapster's settings cannot change in the next 24 hours.\n\n")
	}
	for _, p := range queued {
		b.WriteString(ufmt.Sprintf("- **#%d** %s", p.ID, p.summary()))
		if p.Note != "" {
			b.WriteString(" (\"" + p.Note + "\")")
		}
		if now() >= p.ETA && now() <= p.ETA+GraceSecs {
			b.WriteString(" · ready, [execute](" + txlink.NewLink("Execute").AddArgs("id", strconv.Itoa(p.ID)).URL() + ")\n")
		} else if now() > p.ETA+GraceSecs {
			b.WriteString(" · lapsed\n")
		} else {
			b.WriteString(" · executable " + when(p.ETA) + "\n")
		}
	}
	b.WriteString("\n## History\n\n")
	if len(done) == 0 && len(pauses) == 0 {
		b.WriteString("No changes yet.\n")
	}
	for _, p := range done {
		b.WriteString(ufmt.Sprintf("- #%d %s: %s\n", p.ID, p.State, p.summary()))
	}
	for _, s := range pauses {
		b.WriteString("- ⏸️ " + s + "\n")
	}
	return b.String()
}
