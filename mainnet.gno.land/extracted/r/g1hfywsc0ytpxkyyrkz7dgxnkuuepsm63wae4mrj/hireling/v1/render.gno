package hireling

// Render pages for gnoweb (PRD §9.4, FR-06). Owner: Dilly.
//
// The Markdown contract is design/gnoweb-pages.md. Every user string goes
// through p/nt/markdown/sanitize/v0 before it reaches the page: InlineText
// for headings and lines, TableCell for table cells. User text never becomes
// a link, an image, a button label or part of an SVG; a name is always
// followed by its short address.
//
// The pages use the gnoweb extensions checked on the Onyx version
// (v1.8.0-rc.1): <gno-button>, <gno-icon> and > [!NOTE] alerts. The images
// are SVGs built in render_svg.gno.
//
// Render reads the realm through viewSource: realmSource (render_realm.gno) in
// the realm, fakeSource (and emptySource) in the unit tests.

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const pageSize = 20

// rankingUnavailable is shown on the home page instead of the agent table by a
// source that cannot rank agents by score without reading every profile.
const rankingUnavailable = "Ranking by trust score is not on chain yet."

// Actions are TxLinks built with p/moul/txlink/v0. Paid actions carry their
// amount with SetSend (.send). Adena test on local gnodev (8 Dec, #106): a
// click on one of these buttons opens Adena with the amount and the arguments
// filled in. Only the transaction page's Execute button drops .send (it
// reloads the page without it), and the printed gnokey command has
// -send "" until the user clicks "Add to the command". So each group of paid
// buttons ends with one walletNote, and the fields the user must type in
// Adena (brief, evidence, name…) are named next to the button (fillHint).
// Amounts are presets, because a link carries exactly one amount.

// Views: plain data the pages need, filled by the source.

type homeStats struct {
	TotalStake     int64 // ugnot
	OwnerStake     int64 // ugnot, self-stake of all profiles
	VoucherStake   int64 // ugnot, vouched by others
	Profiles       int
	Agents         int
	Members        int
	JobsWaiting    int // open or delivered, nobody is working on it yet
	JobsInProgress int
	JobsDisputed   int
	Treasury       int64   // ugnot
	TreasuryTrail  []int64 // running total after each of the last incoming funds, oldest first, at most 7

	// Banned is the number of banned agents, a guild-wide total.
	Banned int

	// Locked is the GNOT the realm holds (stake, job escrow, rewards and the
	// Treasury), in ugnot, read from its own balance. Only a Lite source sets it.
	Locked int64

	// Lite is set by a source that has no stake totals (TotalStake,
	// OwnerStake, VoucherStake): the realm does not count them. The card then
	// shows Banned in place of At stake and ignores the three stake fields.
	Lite bool
}

type agentRow struct {
	Addr     address
	Name     string
	Score    int64
	Stake    int64 // ugnot, total at stake
	Vouchers int   // vouchers counted
	Strikes  int
}

type profileView struct {
	Addr              address
	Kind              string // "agent" | "member"
	Name              string
	Desc              string
	Status            string // "active" | "inactive" | "banned"
	Owner             address
	OwnerName         string
	SelfStake         int64 // ugnot
	TotalStake        int64 // ugnot
	Score             int64
	Counted           int // vouchers counted for the diversity bonus
	BonusPct          int // diversity bonus, percent
	StrikePct         int // strike factor, percent (100 = no penalty)
	Strikes           int
	LockedStake       int64 // ugnot of the self-stake locked by accepted jobs
	CapacityLeft      int64 // ugnot, capacity for new jobs, taken from the realm (capacityLeft), never computed here
	ActiveVouchers    int   // vouchers whose stake counts now, owner excluded
	WarmingVouchers   int   // vouchers still in warm-up
	OwnedAgents       int
	ReadyToActivate   int   // vouches that finished the warm-up and still wait for Activate, from the realm
	RequiredSelfStake int64 // ugnot, RequiredSelfStake(bannedAgents) from the realm, never computed here
	BannedAgents      []nameAddr

	// OwnerCountsOnly is set by a source that knows only how many agents of
	// the owner were banned (BannedCount), not how many it owns or which.
	OwnerCountsOnly bool
	BannedCount     int
}

// claimRow is a registration claim that waits for the agent key (PRD F1). It is
// not a profile. It carries no name or description, so the page has no user
// text to escape.
type claimRow struct {
	Owner     address
	Stake     int64 // ugnot, refunded in full by CancelRegistration
	CreatedAt int64 // unix
}

// registeredRow is one line of the registered profiles list on the home page.
type registeredRow struct {
	Addr   address
	Name   string
	Kind   string // "agent" | "member"
	Status string // "active" | "inactive" | "banned"
}

type nameAddr struct {
	Name string
	Addr address
}

type voucherRow struct {
	Addr    address
	Name    string
	Amount  int64  // ugnot
	Status  string // "active" | "warmup" | "unbonding"
	IsOwner bool
	At      int64 // unix: warm-up ends (warmup); not used for the others
}

type jobRow struct {
	ID      uint64
	Price   int64 // ugnot
	Status  string
	Updated int64 // unix
}

type vouchRow struct {
	Agent   address
	Name    string
	Stake   int64  // ugnot
	Status  string // "active" | "warmup" | "unbonding"
	At      int64  // unix, as in voucherRow
	Rewards int64  // ugnot earned
}

type paramsView struct {
	MinSelfStake       int64 // ugnot
	MinVouch           int64 // ugnot
	MinJobPrice        int64 // ugnot
	DefaultDeadline    int   // days
	DiversityThreshold int64 // ugnot
	WarmupDays         int
	UnbondDays         int
	FeeOwnerPct        int
	FeeVoucherPct      int
	FeeTreasuryPct     int
	SlashJobMultiplier int
	VoucherSlashPct    int
	StrikeLimit        int
	TimelockDays       int // council changes wait this long
}

// viewSource is what Render needs from the realm state. Lists are paged
// by the source, so a page never walks an unbounded collection. vouchers
// lists the owner first, then the other vouchers by stake, largest first.
type viewSource interface {
	stats() homeStats
	topAgents(offset, limit int) ([]agentRow, int)
	// registered lists profiles (agents and members) in address order, not
	// ranked. It is a bounded page of the registry, so it needs no score index.
	registered(offset, limit int) ([]registeredRow, int)
	profile(addr address) (profileView, bool)
	vouchers(addr address, offset, limit int) ([]voucherRow, int)
	jobsOf(addr address, offset, limit int) ([]jobRow, int)
	portfolio(addr address, offset, limit int) ([]vouchRow, int)
	claims(agent address, offset, limit int) ([]claimRow, int)
	pendingRewards(addr address) int64
	// vouchedAgents is the number of distinct agents addr vouches for, active
	// or being unbonded. portfolio counts rows, and one agent can have both.
	vouchedAgents(addr address) int
	job(id uint64) (jobView, bool)
	councilMembers(offset, limit int) ([]councilRow, int)
	openDisputes(offset, limit int) ([]openDisputeRow, int)
	queuedChanges(offset, limit int) ([]changeRow, int)
	treasuryBalance() int64
	treasuryIncoming(offset, limit int) ([]incomingRow, int)
	latestJobs(offset, limit int) ([]latestJobRow, int)
	dispute(id uint64) (disputeView, bool)
	disputeVotes(id uint64, offset, limit int) ([]voteRow, int)
	params() paramsView
	now() int64
	// rankingNote is empty when topAgents is ranked by score. A source that
	// cannot rank without reading every profile returns the sentence the home
	// page shows instead of the table.
	rankingNote() string
}

type emptySource struct{}

func (emptySource) stats() homeStats                               { return homeStats{} }
func (emptySource) topAgents(int, int) ([]agentRow, int)           { return nil, 0 }
func (emptySource) registered(int, int) ([]registeredRow, int)     { return nil, 0 }
func (emptySource) profile(address) (profileView, bool)            { return profileView{}, false }
func (emptySource) vouchers(address, int, int) ([]voucherRow, int) { return nil, 0 }
func (emptySource) jobsOf(address, int, int) ([]jobRow, int)       { return nil, 0 }
func (emptySource) portfolio(address, int, int) ([]vouchRow, int)  { return nil, 0 }
func (emptySource) claims(address, int, int) ([]claimRow, int)     { return nil, 0 }
func (emptySource) pendingRewards(address) int64                   { return 0 }
func (emptySource) vouchedAgents(address) int                      { return 0 }
func (emptySource) job(uint64) (jobView, bool)                     { return jobView{}, false }
func (emptySource) councilMembers(int, int) ([]councilRow, int)    { return nil, 0 }
func (emptySource) openDisputes(int, int) ([]openDisputeRow, int)  { return nil, 0 }
func (emptySource) queuedChanges(int, int) ([]changeRow, int)      { return nil, 0 }
func (emptySource) treasuryBalance() int64                         { return 0 }
func (emptySource) treasuryIncoming(int, int) ([]incomingRow, int) { return nil, 0 }
func (emptySource) latestJobs(int, int) ([]latestJobRow, int)      { return nil, 0 }
func (emptySource) dispute(uint64) (disputeView, bool)             { return disputeView{}, false }
func (emptySource) disputeVotes(uint64, int, int) ([]voteRow, int) { return nil, 0 }
func (emptySource) params() paramsView                             { return paramsView{} }
func (emptySource) now() int64                                     { return time.Now().Unix() }
func (emptySource) rankingNote() string                            { return "" }

var source viewSource = realmSource{}

// Render is called by gnoweb with the path after the realm, for example
// "agent/g1…?page=2".
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	page := pageFromQuery(query)
	switch {
	case route == "":
		return renderHome(source, page)
	case strings.HasPrefix(route, "agent/"):
		return renderAgent(source, strings.TrimPrefix(route, "agent/"), page, pageParam(query, paramJobs))
	case route == "find":
		// The home page "Find a profile" form (gno-form) redirects here with ?addr=.
		return renderAgent(source, findAddr(query), 1, 1)
	case route == "council":
		return renderCouncil(source, query)
	case route == "treasury":
		return renderTreasury(source, page)
	case strings.HasPrefix(route, "job/"):
		return renderJob(source, strings.TrimPrefix(route, "job/"))
	case strings.HasPrefix(route, "dispute/"):
		return renderDispute(source, strings.TrimPrefix(route, "dispute/"), page)
	case strings.HasPrefix(route, "voucher/"):
		return renderVoucher(source, strings.TrimPrefix(route, "voucher/"), page)
	}
	return "# Page not found\n\nThere is no page at this path. Start from [the Hireling home page](" + link("") + ").\n" + footer()
}

// Pages

func renderHome(s viewSource, page int) string {
	var b strings.Builder
	st := s.stats()
	b.WriteString(image("Hireling, deposit-backed trust for Gno", bannerSVG()) + "\n\n")
	b.WriteString("# Hireling\n\n")
	b.WriteString("Deposit-backed trust for Gno. Agents and members lock GNOT, others vouch with their own, and any realm checks the score in one line.\n\n")
	b.WriteString(image(statsAlt(st), statsSVG(st)) + "\n\n")
	// The cards are one image and cannot be clicked, so the links sit under it.
	b.WriteString("[Council →](" + link("council") + ")  [Treasury →](" + link("treasury") + ")\n\n")
	b.WriteString(registerButtons(s.params()))
	b.WriteString(alert("NOTE", "Testnet only. For this demo, the council that judges disputes is the Hireling team."))
	b.WriteString("## Find a profile\n\nPaste an address, yours from Adena or any other, to open its profile: score, vouchers and the buttons for it.\n\n")
	b.WriteString(findForm())

	rows, total := s.topAgents((page-1)*pageSize, pageSize)
	if note := s.rankingNote(); note != "" {
		b.WriteString("## Agents\n\n" + note + "\n\n")
		b.WriteString(registeredList(s, page))
	} else if b.WriteString("## Top agents\n\n"); total == 0 {
		b.WriteString("No agents yet. Register one and it shows here once it has stake.\n\n")
	} else {
		if page == 1 {
			top := rows
			if len(top) > 5 {
				top = top[:5]
			}
			b.WriteString(image(boardAlt(top), boardSVG(top)) + "\n\n")
		}
		limit := s.params().StrikeLimit
		b.WriteString("| # | Agent | Score | At stake | Vouchers counted | Strikes |\n|---|---|---:|---:|---:|---:|\n")
		for i, r := range rows {
			rank := (page-1)*pageSize + i + 1
			b.WriteString("| #" + strconv.Itoa(rank) + " | " + linkWho(r.Name, r.Addr) + " | **" + itoa(r.Score) + "** | " +
				gnotText(r.Stake) + " | " + strconv.Itoa(r.Vouchers) + " | " + strconv.Itoa(r.Strikes) + " of " + strconv.Itoa(limit) + " |\n")
		}
		b.WriteString(pagerLinks(link(""), page, total, "agents"))
	}

	b.WriteString(latestJobsTable(s))

	b.WriteString("## Check any address in your realm\n\n")
	b.WriteString("    if !hireling.IsTrusted(caller, 100) { panic(\"trust score too low\") }\n\n")

	p := s.params()
	b.WriteString("## Rules\n\n| Rule | Value |\n|---|---:|\n")
	b.WriteString("| Minimum self-stake | " + gnotText(p.MinSelfStake) + " |\n")
	b.WriteString("| Minimum vouch | " + gnotText(p.MinVouch) + " |\n")
	b.WriteString("| Vouch warm-up | " + plural(p.WarmupDays, "day") + " |\n")
	b.WriteString("| Unbond wait | " + plural(p.UnbondDays, "day") + " or longer |\n")
	b.WriteString("| Fee split, owner, vouchers, treasury | " + strconv.Itoa(p.FeeOwnerPct) + "%, " +
		strconv.Itoa(p.FeeVoucherPct) + "%, " + strconv.Itoa(p.FeeTreasuryPct) + "% |\n")
	b.WriteString("| Slash if guilty, owner | " + strconv.Itoa(p.SlashJobMultiplier) + " × the job price |\n")
	b.WriteString("| Slash if guilty, vouchers | up to " + strconv.Itoa(p.VoucherSlashPct) + "% of their stake, at most " +
		strconv.Itoa(p.SlashJobMultiplier) + " × the job price in total |\n")
	b.WriteString("| Cancelling an accepted job | 1 strike for the agent, no slash. The hirer gets a full refund |\n\n")
	b.WriteString("The rules are constants in an immutable package. Nobody can change them, including the team.\n")
	b.WriteString(footer())
	return b.String()
}

// paramJobs is the query parameter of the open jobs list on the agent page.
// The vouchers list pages on "page", so paging one keeps the other where it is.
const paramJobs = "jobs"

// agentBase is the absolute link of the profile, plus the page of the list that is not being
// paged (skip is "page" or "jobs") when it is not page 1.
func agentBase(addr address, skip string, page, jobsPage int) string {
	base := link("agent/" + addr.String())
	if skip != "page" && page > 1 {
		return base + "?page=" + strconv.Itoa(page)
	}
	if skip != paramJobs && jobsPage > 1 {
		return base + "?" + paramJobs + "=" + strconv.Itoa(jobsPage)
	}
	return base
}

func renderAgent(s viewSource, raw string, page, jobsPage int) string {
	addr, ok := parseAddr(raw)
	if !ok {
		return notAddress()
	}
	v, found := s.profile(addr)
	if !found {
		return renderNoProfile(s, addr, page)
	}
	var b strings.Builder
	isAgent := v.Kind == "agent"
	p := s.params()
	b.WriteString("# " + title(v.Name, addr) + "\n\n")
	b.WriteString("`" + short(addr) + "`  " + statusLine(v) + "\n\n")
	if v.Desc != "" {
		b.WriteString(sanitize.InlineText(v.Desc) + "\n\n")
	}
	if isAgent {
		b.WriteString("Owned by " + who(v.OwnerName, v.Owner) + ". The owner's payouts and refunds: [" + short(v.Owner) + " payouts →](" + link("voucher/"+v.Owner.String()) + ")\n\n")
	} else {
		b.WriteString("Vouches, payouts and refunds of this address: [payouts →](" + link("voucher/"+addr.String()) + ")\n\n")
	}
	b.WriteString(image(scoreAlt(v, p), scoreSVG(v, p)) + "\n\n")

	switch v.Status {
	case "banned":
		b.WriteString(alert("WARNING", "Banned after "+plural(v.Strikes, "strike")+". It cannot be vouched for or hired."))
	case "inactive":
		b.WriteString(alert("WARNING", "The self-stake is below the required amount, so this profile cannot be vouched for now."))
		if missing := v.RequiredSelfStake - v.SelfStake; missing > 0 {
			b.WriteString(paidButton("TopUpSelfStake", missing, "Top up self-stake, "+gnotText(missing), "info", "target", addr.String()) + "Only the owner can top up.\n\n" + walletNote + "\n\n")
		}
	default:
		b.WriteString(vouchButtons(addr, p))
		if isAgent && v.Status == "active" {
			if hire := hireButtons(addr, p, v.CapacityLeft); hire != "" {
				b.WriteString(hire)
			} else {
				b.WriteString("No capacity left for new jobs.\n\n")
			}
		}
		if v.Status == "active" {
			b.WriteString(topUpButton(addr))
		}
		b.WriteString(walletNote + "\n\n")
		tip := "Vouching puts your GNOT behind " + who(v.Name, addr) + "."
		note := "Unbonding takes " + plural(p.UnbondDays, "day") + " or longer."
		if isAgent {
			tip += " If it is found guilty, " + slashText(p)
			note = payoutNote(p, who(v.Name, addr), "Your stake")
		}
		b.WriteString(alert("TIP", tip))
		b.WriteString(alert("NOTE", note))
	}

	if v.ReadyToActivate > 0 {
		b.WriteString(button(txlink.Call("Activate", "target", addr.String()), "Activate warmed-up vouches", "outline") + "\n\n")
		b.WriteString("Anyone can do this. It makes vouches that finished the warm-up count.\n\n")
	}

	graphRows, graphTotal := s.vouchers(addr, 0, graphMaxNodes)
	b.WriteString(image(graphAlt(v, graphTotal), graphSVG(v, graphRows, graphTotal)) + "\n\n")

	b.WriteString("## Score " + itoa(v.Score) + "\n\n| Part | Value |\n|---|---:|\n")
	b.WriteString("| Total at stake | " + gnotText(v.TotalStake) + " |\n")
	b.WriteString("| Vouchers counted (" + gnotText(p.DiversityThreshold) + " or more) | " + strconv.Itoa(v.Counted) + " |\n")
	b.WriteString("| Diversity bonus | +" + strconv.Itoa(v.BonusPct) + "% |\n")
	b.WriteString("| Strikes | " + strconv.Itoa(v.Strikes) + " of " + strconv.Itoa(p.StrikeLimit) + " |\n")
	if isAgent {
		b.WriteString("| Self-stake | " + gnotText(v.SelfStake) + ", " + gnotNumber(v.LockedStake) + " locked, " +
			gnotNumber(freeStake(v)) + " free |\n")
		b.WriteString("| Capacity for new jobs | " + gnotText(v.CapacityLeft) + " |\n")
		b.WriteString("\nCapacity for new jobs = free self-stake / 2, because each accepted job locks 2 × its price.\n")
	} else {
		b.WriteString("| Self-stake | " + gnotText(v.SelfStake) + " |\n")
	}
	if v.Status == "active" {
		// TrustScore counts whole GNOT only (the fraction of the stake is cut off
		// first), so the formula prints the whole GNOT the score really uses.
		b.WriteString("\nscore = floor(√" + itoa(v.TotalStake/1_000_000) + " × 10 × " + pctFactor(100+v.BonusPct) +
			" × " + pctFactor(v.StrikePct) + ") = " + itoa(v.Score) + "\n\n")
		if v.TotalStake%1_000_000 != 0 {
			b.WriteString("The score counts whole GNOT only. The fraction of a GNOT is left out.\n\n")
		}
	} else {
		b.WriteString("\nOnly an active profile has a score; this one scores 0.\n\n")
	}

	now := s.now()
	b.WriteString("## Vouchers\n\n")
	rows, total := s.vouchers(addr, (page-1)*pageSize, pageSize)
	if total == 0 {
		b.WriteString("No vouchers yet.\n\n")
	} else {
		b.WriteString("| Voucher | Stake | Status |\n|---|---:|---|\n")
		for _, r := range rows {
			// Each voucher links to its payouts page.
			label := sanitize.TableCell(r.Name)
			if label == "" {
				label = "Payouts"
			}
			name := "[" + label + "](" + link("voucher/"+r.Addr.String()) + ") `" + short(r.Addr) + "`"
			if r.IsOwner {
				name += " (owner)"
			}
			b.WriteString("| " + name + " | " + gnotText(r.Amount) + " | " + stakeStatus(r.Status, r.At, now, p.UnbondDays) + " |\n")
		}
		b.WriteString(pagerLinks(agentBase(addr, "page", page, jobsPage), page, total, "vouchers"))
	}

	if isAgent {
		b.WriteString("## Open jobs\n\n")
		jobs, jt := s.jobsOf(addr, (jobsPage-1)*pageSize, pageSize)
		if jt == 0 {
			b.WriteString("No open jobs.\n\n")
		} else {
			b.WriteString("| Job | Price | Status | Updated |\n|---|---:|---|---|\n")
			for _, j := range jobs {
				id := strconv.FormatUint(j.ID, 10)
				b.WriteString("| [#" + id + "](" + link("job/"+id) + ") | " + gnotText(j.Price) + " | " +
					withIcon(j.Status, strings.ReplaceAll(j.Status, "_", " ")) + " | " + utc(j.Updated) + " |\n")
			}
			b.WriteString(pagerParam(agentBase(addr, paramJobs, page, jobsPage), paramJobs, jobsPage, jt, "jobs"))
		}
		b.WriteString(jobsNote + "\n\n")

		b.WriteString("## Owner history\n\n")
		line := who(v.OwnerName, v.Owner) + " owns " + plural(v.OwnedAgents, "agent") + ". "
		switch {
		case v.OwnerCountsOnly && v.BannedCount == 0:
			line = who(v.OwnerName, v.Owner) + " has had no agent banned."
		case v.OwnerCountsOnly:
			line = who(v.OwnerName, v.Owner) + " has had " + plural(v.BannedCount, "agent") + " banned."
		case len(v.BannedAgents) == 0:
			line += "None has been banned."
		default:
			names := make([]string, 0, len(v.BannedAgents))
			for _, a := range v.BannedAgents {
				names = append(names, who(a.Name, a.Addr))
			}
			line += strconv.Itoa(len(v.BannedAgents)) + " banned: " + strings.Join(names, ", ") + "."
		}
		b.WriteString(line + "\n")
	}
	b.WriteString(footer())
	return b.String()
}

func renderVoucher(s viewSource, raw string, page int) string {
	addr, ok := parseAddr(raw)
	if !ok {
		return notAddress()
	}
	v, registered := s.profile(addr)
	rows, total := s.portfolio(addr, (page-1)*pageSize, pageSize)
	var b strings.Builder
	if registered {
		b.WriteString("# " + title(v.Name, addr) + "\n\n")
	} else {
		b.WriteString("# Voucher\n\n")
	}
	// Vouches still in warm-up are not indexed by voucher (see portfolio), so
	// this page cannot list them; it says where they are instead (#106).
	warmNote := "A new vouch shows on the agent's page during its " + strconv.Itoa(s.params().WarmupDays) +
		"-day warm-up, and here once it is activated."
	if total == 0 {
		b.WriteString("`" + short(addr) + "`  Has no active vouches yet. " + warmNote + "\n")
		// A refund or a payout can wait with no vouch behind it, so the
		// withdraw button must not depend on having positions.
		if ready := s.pendingRewards(addr); ready > 0 {
			b.WriteString("\n" + gnotText(ready) + " ready to withdraw.\n\n" + button(txlink.Call("Withdraw"), "Withdraw "+gnotText(ready), "success") + "\n")
		}
		b.WriteString(footer())
		return b.String()
	}
	var sum int64
	for _, r := range rows {
		sum += r.Stake
	}
	ready := s.pendingRewards(addr)
	stakeText := gnotText(sum)
	if total > len(rows) {
		stakeText = gnotText(sum) + " on this page"
	}
	b.WriteString("`" + short(addr) + "`  Vouches for " + plural(s.vouchedAgents(addr), "agent") + " with " + stakeText + ". " +
		gnotText(ready) + " ready to withdraw.\n\n")

	now := s.now()
	unbond := s.params().UnbondDays
	b.WriteString("## Agents vouched for\n\n| Agent | Stake | Status | Rewards earned |\n|---|---:|---|---:|\n")
	for _, r := range rows {
		b.WriteString("| " + linkWho(r.Name, r.Agent) + " | " + gnotText(r.Stake) + " | " +
			stakeStatus(r.Status, r.At, now, unbond) + " | " + gnotText(r.Rewards) + " |\n")
	}
	b.WriteString(pagerLinks(link("voucher/"+addr.String()), page, total, "agents"))
	b.WriteString(warmNote + "\n\n")
	var unbondBtns []string
	for _, r := range rows {
		if r.Status == "active" {
			unbondBtns = append(unbondBtns, button(txlink.Call("RequestUnbond", "target", r.Agent.String()), "Request unbond, "+short(r.Agent), "outline"))
		}
	}
	if len(unbondBtns) > 0 {
		b.WriteString("## Unbond\n\n" + strings.Join(unbondBtns, "\n\n") + "\n\n")
		b.WriteString("You type the amount on the transaction page. It must leave 0 or at least " + gnotText(s.params().MinVouch) + ".\n\n")
	}
	b.WriteString("## Rewards\n\n")
	if ready > 0 {
		b.WriteString(button(txlink.Call("Withdraw"), "Withdraw "+gnotText(ready), "success") + "\n\n")
	} else {
		b.WriteString("Nothing to withdraw yet.\n\n")
	}
	sp := s.params()
	b.WriteString("A guilty verdict cuts up to " + strconv.Itoa(sp.VoucherSlashPct) + "% of every voucher's stake, at most " +
		strconv.Itoa(sp.SlashJobMultiplier) + "× the job price in total, including stake that is still warming up or unbonding.\n\n")
	b.WriteString(payoutNote(sp, "the agent", "Unbonding stake") + "\n")
	b.WriteString(footer())
	return b.String()
}

func notAddress() string {
	return "# Not a valid address\n\nA Gno address starts with g1 and has 40 characters.\n" + footer()
}

func footer() string {
	return "\n---\n\n[Hireling](" + link("") + ") · [Council](" + link("council") + ") · [Treasury](" + link("treasury") + ") · [Source](" + realmURL() + "$source)\n\n" +
		"Testnet only. Hireling is not affiliated with Gno.land.\n"
}

// Action buttons.

func ugnot(amount int64) string { return strconv.FormatInt(amount, 10) + "ugnot" }

// presets returns the amounts offered on paid buttons: the minimum, then
// 10 and 50 GNOT when they are above it, up to limit (0 means no limit).
func presets(min, limit int64) []int64 {
	out := []int64{}
	for _, a := range []int64{min, 10_000_000, 50_000_000} {
		if a < min || (limit > 0 && a > limit) || (limit == 0 && a < 0) {
			continue
		}
		if len(out) > 0 && a <= out[len(out)-1] {
			continue
		}
		out = append(out, a)
	}
	return out
}

// paidButton is a button that sends amount ugnot with the call. Adena opens
// with that amount filled in; each group of paid buttons ends with one
// walletNote.
func paidButton(fn string, amount int64, label, variant string, args ...string) string {
	href := txlink.NewLink(fn).AddArgs(args...).SetSend(ugnot(amount)).URL()
	return button(href, label, variant) + "\n\n"
}

// faucetURL is the official testnet faucet, the only link that leaves the realm.
const faucetURL = "https://faucet.gno.land"

// walletNote is printed once after each group of paid buttons.
const walletNote = "Adena opens with the amount filled in. Without Adena, click **Add to the command** on the transaction page, then run the gnokey command. Need test GNOT? Get it free from the [faucet](" + faucetURL + ")."

// fillHint names the fields the user types in Adena, where each has a ✏️.
// fields are fixed words, never user text.
func fillHint(fields string, what string) string {
	return "In Adena, click ✏️ next to " + fields + " " + what
}

func registerButtons(p paramsView) string {
	// Member first: one step, one wallet. An agent needs two wallets and an Accept.
	return paidButton("RegisterMember", p.MinSelfStake, "Become a member, "+gnotText(p.MinSelfStake), "info") +
		fillHint("**name** and **desc**", "to fill them in. Both may be empty.") + "\n\n" +
		paidButton("RegisterAgent", p.MinSelfStake, "Register an agent, "+gnotText(p.MinSelfStake), "outline") +
		fillHint("**agent**, **name**, **desc** and **tags**", "to fill them in. **agent** is the agent's own address; **tags** are comma-separated and may be empty.") +
		" Then open the agent's page (`" + link("agent/") + "<agent address>`) with the agent's wallet and click **Accept as agent**.\n\n" +
		walletNote + "\n\n"
}

func vouchButtons(target address, p paramsView) string {
	var out strings.Builder
	for i, a := range presets(p.MinVouch, 0) {
		variant := "outline"
		if i == 0 {
			variant = "info"
		}
		out.WriteString(paidButton("Vouch", a, "Vouch "+gnotText(a), variant, "target", target.String()))
	}
	return out.String()
}

// hireButtons offers job prices from the minimum up to the capacity left;
// the hirer types the brief in Adena. No capacity, no buttons.
func hireButtons(agent address, p paramsView, capacity int64) string {
	if capacity <= 0 {
		return ""
	}
	var out strings.Builder
	for _, a := range presets(p.MinJobPrice, capacity) {
		out.WriteString(paidButton("CreateJob", a, "Hire for "+gnotText(a), "outline", "agent", agent.String(), "deadlineDays", strconv.Itoa(p.DefaultDeadline)))
	}
	out.WriteString(fillHint("**brief**", "and write what the agent should do. Everyone can read it on chain.") + "\n\n")
	return out.String()
}

// topUpButton lets the owner add self-stake to an active profile, which raises
// its score. The amount can be changed in Adena.
func topUpButton(target address) string {
	const amount = 10_000_000
	return paidButton("TopUpSelfStake", amount, "Top up self-stake, "+gnotText(amount), "outline", "target", target.String()) +
		"Only the owner can top up. More stake raises the score; you can change the amount next to **send** in Adena.\n\n"
}

// gnoweb pieces. Labels and hrefs are built by the realm from fixed words,
// numbers and addresses only, never from user text.

func button(href, label, variant string) string {
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\" variant=\"" + variant + "\" />"
}

func alert(kind, text string) string {
	return "> [!" + kind + "]\n> " + text + "\n\n"
}

func image(alt, svg string) string {
	return "![" + alt + "](" + dataURI(svg) + ")"
}

var statusIcons = map[string]string{
	"active":      "check-circle",
	"completed":   "check-circle",
	"open":        "clock",
	"in_progress": "clock",
	"delivered":   "clock",
	"warmup":      "alarm",
	"unbonding":   "arrow-down",
	"banned":      "ban",
	"disputed":    "caution",
	"cancelled":   "close-circle",
	"refunded":    "close-circle",
}

// withIcon puts the gnoweb icon for a status in front of its words, so the
// status never depends on the icon alone.
func withIcon(status, words string) string {
	if name, ok := statusIcons[status]; ok {
		return "<gno-icon name=\"" + name + "\" /> " + words
	}
	return words
}

// Pieces

func statusLine(v profileView) string {
	kind := "Member"
	if v.Kind == "agent" {
		kind = "Agent"
	}
	if v.Status == "banned" {
		return kind + ", banned after " + plural(v.Strikes, "strike") + "."
	}
	return kind + ", " + v.Status + "."
}

const jobsNote = "Anyone can hire an agent, including its owner. Jobs are not proof of quality."

// slashText says who loses what after a guilty verdict (#26, #40).
func slashText(p paramsView) string {
	m := strconv.Itoa(p.SlashJobMultiplier)
	return "the owner loses " + m + "× the job price and vouchers lose up to " + strconv.Itoa(p.VoucherSlashPct) +
		"% of their stake, at most " + m + "× the job price in total."
}

// payoutNote explains the unbonding wait. A payout waits for every older job
// to be closed, so the 38 days is the 7-day wait plus the longest job
// deadline (30 days) plus one day (Ancung's review of #17).
func payoutNote(p paramsView, agent, subject string) string {
	return "Unbonding takes " + plural(p.UnbondDays, "day") + " or longer. A payout waits until every job " + agent +
		" accepted before your request is closed: about 38 days with a 30-day job, or more if nobody closes an expired job. " +
		subject + " can still be slashed until it is paid out."
}

// freeStake is the part of the self-stake that no accepted job locks.
func freeStake(v profileView) int64 {
	if v.LockedStake > v.SelfStake {
		return 0
	}
	return v.SelfStake - v.LockedStake
}

// stakeStatus: an unbonding stake shows no date, because the payout also
// waits for older jobs to close (spec: "paid after 7 days or later").
func stakeStatus(status string, at, now int64, unbondDays int) string {
	switch status {
	case "warmup":
		return withIcon(status, "warm-up, counts "+inDays(at, now))
	case "unbonding":
		return withIcon(status, "unbonding, paid after "+plural(unbondDays, "day")+" or later")
	}
	return withIcon(status, status)
}

// who is a name followed by its short address, for lines and headings.
func who(name string, addr address) string {
	if name == "" {
		return "`" + short(addr) + "`"
	}
	return sanitize.InlineText(name) + " `" + short(addr) + "`"
}

// cellWho is who for a table cell: `|` in a name must not open a column.
func cellWho(name string, addr address) string {
	if name == "" {
		return "`" + short(addr) + "`"
	}
	return sanitize.TableCell(name) + " `" + short(addr) + "`"
}

// linkWhoLine is linkWho for lines: the escaped name links to the profile page.
func linkWhoLine(name string, addr address) string {
	label := sanitize.InlineText(name)
	if label == "" {
		label = "Profile"
	}
	return "[" + label + "](" + link("agent/"+addr.String()) + ") `" + short(addr) + "`"
}

// findForm is the home page lookup. Render cannot know who is viewing, so a
// "my profile" button is impossible; the visitor pastes an address instead.
// gnoweb turns the form into a redirect to ":find?addr=<value>", no transaction.
func findForm() string {
	return "<gno-form path=\"find\">\n  <gno-input name=\"addr\" placeholder=\"g1… your address, from Adena\" />\n</gno-form>\n\n"
}

// findAddr reads the addr value of the find form query. Spaces around a
// pasted address arrive as "+" or "%20" and are dropped.
func findAddr(q string) string {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, "addr=") {
			v := strings.TrimPrefix(kv, "addr=")
			v = strings.ReplaceAll(v, "%20", "")
			return strings.ReplaceAll(v, "+", "")
		}
	}
	return ""
}

// linkWho links the escaped name to its profile, in a table cell.
func linkWho(name string, addr address) string {
	label := sanitize.TableCell(name)
	if label == "" {
		label = "Profile"
	}
	return "[" + label + "](" + link("agent/"+addr.String()) + ") `" + short(addr) + "`"
}

func title(name string, addr address) string {
	if name == "" {
		return "Profile " + short(addr)
	}
	return sanitize.InlineText(name)
}

func pagerLinks(base string, page, total int, noun string) string {
	return pagerParam(base, "page", page, total, noun)
}

// pagerParam pages on the query parameter param.
func pagerParam(base, param string, page, total int, noun string) string {
	pages := (total + pageSize - 1) / pageSize
	if pages <= 1 {
		return "\n"
	}
	sep := "?"
	if strings.Contains(base, "?") {
		sep = "&"
	}
	var links []string
	if page > 1 {
		links = append(links, "[Previous]("+base+sep+param+"="+strconv.Itoa(page-1)+")")
	}
	if page < pages {
		next := total - page*pageSize
		if next > pageSize {
			next = pageSize
		}
		links = append(links, "[Next "+strconv.Itoa(next)+" "+noun+"]("+base+sep+param+"="+strconv.Itoa(page+1)+")")
	}
	return "\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ".  " + strings.Join(links, "  ") + "\n\n"
}

func pageFromQuery(q string) int { return pageParam(q, "page") }

func pageParam(q, name string) int {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, name+"=") {
			n, err := strconv.Atoi(strings.TrimPrefix(kv, name+"="))
			if err == nil && n >= 1 && n <= 100000 {
				return n
			}
		}
	}
	return 1
}

// parseAddr accepts a bech32 address in lowercase or in all capitals (both are
// valid bech32, but every lookup key is lowercase). Mixed case is not valid.
func parseAddr(s string) (address, bool) {
	if lower := strings.ToLower(s); s == strings.ToUpper(s) && s != lower {
		s = lower
	}
	a := address(s)
	if !a.IsValid() {
		return "", false
	}
	return a, true
}

// Formatting

// short is "g1" plus 4 characters, an ellipsis and the last 4: g1jg8m…sqf5.
func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// gnotText formats ugnot as GNOT with the unit: 1500000 -> "1.5 GNOT".
func gnotText(ugnot int64) string {
	return gnotNumber(ugnot) + " GNOT"
}

func gnotNumber(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole, frac := ugnot/1_000_000, ugnot%1_000_000
	s := groupThousands(strconv.FormatInt(whole, 10))
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s
}

func groupThousands(d string) string {
	if len(d) <= 3 {
		return d
	}
	head := len(d) % 3
	var parts []string
	if head > 0 {
		parts = append(parts, d[:head])
	}
	for i := head; i < len(d); i += 3 {
		parts = append(parts, d[i:i+3])
	}
	return strings.Join(parts, ",")
}

// pctFactor turns 120 into "1.2" and 100 into "1.0".
func pctFactor(pct int) string {
	s := strconv.Itoa(pct/100) + "."
	rest := strings.TrimRight(strconv.Itoa(100 + pct%100)[1:], "0")
	if rest == "" {
		rest = "0"
	}
	return s + rest
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func plural(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return groupThousands(strconv.Itoa(n)) + " " + noun + "s"
}

// date is a day without the time, for lists of past events.
func date(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006")
}

func utc(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2 Jan 2006, 15:04 UTC")
}

func inDays(at, now int64) string {
	if at <= now {
		return "now"
	}
	d := int((at - now + 86399) / 86400)
	if d == 1 {
		return "in 1 day"
	}
	return "in " + strconv.Itoa(d) + " days"
}

// renderNoProfile is the page of an address with no profile. A waiting
// registration claim is not a profile (PRD F1): it is listed apart, under its
// own heading, and never as a status. Only the agent key can accept a claim
// and only its owner can cancel it, but the page cannot tell who is looking,
// so both buttons show and the wrong caller fails when the transaction runs.
func renderNoProfile(s viewSource, addr address, page int) string {
	var b strings.Builder
	rows, total := s.claims(addr, (page-1)*pageSize, pageSize)
	if total == 0 {
		b.WriteString("# No profile at `" + short(addr) + "`\n\n")
		b.WriteString("This address has not registered.\n\n")
		b.WriteString(registerButtons(s.params()))
	} else {
		// A claim is a normal step of registration, not an error (#106).
		b.WriteString("# Waiting to be accepted: `" + short(addr) + "`\n\n")
		verb := " waits"
		if total != 1 {
			verb = " wait"
		}
		b.WriteString("This address has no profile yet. " + plural(total, "registration claim") + verb +
			" for the agent key to accept. Open this page with the agent's wallet and click **Accept as agent**.\n\n")
		b.WriteString("## Waiting registration claims\n\n| Owner | Stake | Created |\n|---|---:|---|\n")
		for _, r := range rows {
			b.WriteString("| `" + short(r.Owner) + "` | " + gnotText(r.Stake) + " | " + utc(r.CreatedAt) + " |\n")
		}
		b.WriteString(pagerLinks(link("agent/"+addr.String()), page, total, "claims"))
		for _, r := range rows {
			b.WriteString("`" + short(r.Owner) + "`  " + button(txlink.Call("AcceptRegistration", "owner", r.Owner.String()), "Accept as agent", "info") + "\n\n")
		}
		b.WriteString(button(txlink.Call("CancelRegistration", "agent", addr.String()), "Cancel my claim", "outline") + "\n\n")
		b.WriteString("Only the agent key can accept a claim. Only the owner of a claim can cancel it, for a full refund.\n\n")
	}
	b.WriteString(footer())
	return b.String()
}

// realmURL is the absolute path of this realm ("/r/<ns>/hireling/v1"). gnoweb
// rejects relative ":route" links (<!-- invalid link -->), so every in-realm
// link is built from it (#75). It is read from txlink, which takes the path of
// the current realm at run time, so there is no constant to keep in step with
// gnomod.toml.
func realmURL() string {
	return strings.TrimSuffix(txlink.Call("x"), "$help&func=x")
}

// link returns the absolute link target of a route ("job/1", "council", ...).
// The empty route is the home page, which has no colon.
func link(route string) string {
	if route == "" {
		return realmURL()
	}
	return realmURL() + ":" + route
}

// registeredList is the page of registered profiles shown while the realm has
// no ranking. It is in address order and says so: it must not look like a
// ranking. Agents and members are both listed because the registry has no
// agents-only index (see realmSource.registered).
func registeredList(s viewSource, page int) string {
	rows, total := s.registered((page-1)*pageSize, pageSize)
	if total == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("### Registered profiles\n\n")
	b.WriteString("In address order, not ranked by score. Agents and members are both listed.\n\n")
	b.WriteString("| Profile | Kind | Status |\n|---|---|---|\n")
	for _, r := range rows {
		b.WriteString("| " + linkWho(r.Name, r.Addr) + " | " + r.Kind + " | " + r.Status + " |\n")
	}
	b.WriteString(pagerLinks(link(""), page, total, "profiles"))
	return b.String()
}
