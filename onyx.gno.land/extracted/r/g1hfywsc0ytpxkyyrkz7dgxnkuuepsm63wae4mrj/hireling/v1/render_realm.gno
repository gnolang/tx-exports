package hireling

// realmSource is the viewSource that Render uses: it reads the realm state
// directly, in the same package. Owner: Dilly (Render only).
//
// Rules:
//   - Every list is a bounded read: IterateByOffset or ReverseIterateByOffset
//     with a limit, a prefix scan with a fixed cap, or a slice window. No
//     method walks all profiles, jobs or disputes.
//   - Values that the realm already computes come from its helpers
//     (capacityLeft, requiredStakeOf, TrustScore, diverseVouchersOf,
//     (*Job).acceptDeadline, (*Job).disputeEnd, (*Dispute).voteEnd and tally,
//     entryReady). Nothing is recomputed here.
//   - Render never writes. Nothing in this file may be exported.
//
// What the realm cannot give in bounded form is said on the page, not faked:
// see rankingNote, stats (Lite), jobsOf (open jobs only), councilMembers (no
// join date), the owner history (ban count only) and the notes on each method.

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"math"
	"strconv"
	"time"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// Caps of the scans that have no index. The page shows at most these many.
const (
	maxClaimScan   = 200 // claims of one agent address
	maxRankScan    = 200 // profiles read to rank the Top agents
	maxJobScan     = 100 // live jobs, and open jobs of one agent
	maxQueueScan   = maxQueuePerUser
	maxActivateSee = maxActivatePerCall // ReadyToActivate counts up to here
	secondsPerDay  = int64(86400)
)

type realmSource struct{}

// nameOf is the profile name of addr, or "" without a profile.
func nameOf(addr address) string {
	if p := getProfile(addr); p != nil {
		return p.Name
	}
	return ""
}

func satAdd(a, b int64) int64 {
	if a > 0 && b > 0 && a > math.MaxInt64-b {
		return math.MaxInt64
	}
	return a + b
}

func (realmSource) now() int64 { return time.Now().Unix() }

// rankingNote: the realm keeps no score index, so Render ranks the agents
// itself by reading every profile, which it does only while the registry is
// small (maxRankScan). Above that the home page shows the note and the
// registered list instead.
func (realmSource) rankingNote() string {
	if profiles.Size() > maxRankScan {
		return rankingUnavailable
	}
	return ""
}

// topAgents ranks the Active agents among at most maxRankScan profiles by
// trust score, then total stake, then address, and returns one page. Every
// value comes from the realm's helpers (TrustScore, totalStakeOf,
// diverseVouchersOf); the scan is bounded and nothing is written.
func (realmSource) topAgents(offset, limit int) ([]agentRow, int) {
	var rows []agentRow
	profiles.IterateByOffset(0, maxRankScan, func(key string, value any) bool {
		p := value.(*Profile)
		if p.Kind != KindAgent || p.Status != StatusActive {
			return false
		}
		rows = append(rows, agentRow{
			Addr:     p.Addr,
			Name:     p.Name,
			Score:    TrustScore(p.Addr),
			Stake:    totalStakeOf(p),
			Vouchers: diverseVouchersOf(p.Addr),
			Strikes:  p.Strikes,
		})
		return false
	})
	sortAgentRows(rows)
	total := len(rows)
	if offset >= total {
		return nil, total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	return rows[offset:end], total
}

// rankedBefore orders the Top agents table: higher score first, then more
// stake, then the smaller address, so equal agents always keep one order.
func rankedBefore(a, b agentRow) bool {
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.Stake != b.Stake {
		return a.Stake > b.Stake
	}
	return a.Addr.String() < b.Addr.String()
}

// sortAgentRows is an insertion sort; the list holds at most maxRankScan rows.
func sortAgentRows(rows []agentRow) {
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rankedBefore(rows[j], rows[j-1]); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
}

// stats gives the guild-wide totals the realm counts in constant time (the
// counters of ledger.gno: jobCount per status, agentCount, memberCount and
// bannedAgents), plus the Treasury. The realm does not count stake totals, so
// Lite stays set: the At stake card is replaced by the banned agents. Nothing
// here is per agent, and there is no ratio or success rate (PRD §5.2 #35).
// When the realm keeps stake totals, fill them and drop Lite.
func (realmSource) stats() homeStats {
	// The trail is the running total after each of the last 7 entries, oldest
	// first. Walking back from the balance needs no addition over old entries.
	var amounts []int64
	treasuryLog.ReverseIterateByOffset(0, 7, func(key string, value any) bool {
		amounts = append(amounts, value.(*treasuryEntry).Amount)
		return false
	})
	trail := make([]int64, len(amounts))
	total := treasury
	for i, a := range amounts { // newest first
		trail[len(amounts)-1-i] = total
		total -= a
	}
	return homeStats{
		Lite:           true,
		Profiles:       agentCount + memberCount,
		Agents:         agentCount,
		Members:        memberCount,
		JobsWaiting:    jobCount[JobOpen] + jobCount[JobDelivered], // waiting to be accepted or approved
		JobsInProgress: jobCount[JobInProgress],
		JobsDisputed:   jobCount[JobDisputed],
		Banned:         bannedAgents,
		Locked:         realmBalance(),
		Treasury:       treasury,
		TreasuryTrail:  trail,
	}
}

// totalStakeOf is the stake the score counts: self-stake plus the Active pool.
func totalStakeOf(p *Profile) int64 {
	return satAdd(p.Self.Stake, activeVouchedOf(p.Addr))
}

// readyToActivate counts vouches whose warm-up is over, up to
// maxActivateSee (one Activate call moves at most that many).
func readyToActivate(st *Stake, now int64) int {
	if st == nil {
		return 0
	}
	n := 0
	st.pending.IterateByOffset(0, maxActivateSee, func(key string, value any) bool {
		if now < value.(*PendingVouch).Since+phl.VouchWarmup {
			return true // oldest first, so nothing later is ready
		}
		n++
		return false
	})
	return n
}

func (realmSource) profile(addr address) (profileView, bool) {
	p := getProfile(addr)
	if p == nil {
		return profileView{}, false
	}
	kind := "member"
	if p.Kind == KindAgent {
		kind = "agent"
	}
	counted := diverseVouchersOf(addr)
	st := getStake(addr)
	v := profileView{
		Addr:              addr,
		Kind:              kind,
		Name:              p.Name,
		Desc:              p.Desc,
		Status:            p.Status.String(),
		Owner:             p.Owner,
		OwnerName:         nameOf(p.Owner),
		SelfStake:         p.Self.Stake,
		TotalStake:        totalStakeOf(p),
		Score:             TrustScore(addr),
		Counted:           counted,
		BonusPct:          bonusPct(counted),
		StrikePct:         strikePct(p.Strikes),
		Strikes:           p.Strikes,
		LockedStake:       p.Self.Locked,
		CapacityLeft:      capacityLeft(p),
		ReadyToActivate:   readyToActivate(st, time.Now().Unix()),
		RequiredSelfStake: requiredStakeOf(p),
		OwnerCountsOnly:   true, // the realm has no owner-to-agents index
		BannedCount:       bannedCountOf(p.Owner),
	}
	if st != nil {
		v.ActiveVouchers = st.positions.Size()
		v.WarmingVouchers = st.pending.Size()
	}
	return v, true
}

// bonusPct and strikePct are the two factors of the score formula as the
// page prints them: 10+N percent points for N counted vouchers (N capped) and
// (4-strikes)/4. The realm has no constants for them; a test ties them to
// phl.TrustScore so a change of the formula fails there.
func bonusPct(counted int) int {
	if counted > phl.DiversityCap {
		counted = phl.DiversityCap
	}
	return counted * 10
}

func strikePct(strikes int) int {
	if strikes > 4 {
		strikes = 4
	}
	return (4 - strikes) * 25
}

// vouchers lists the owner first, then the Active positions from the largest
// (byShares in reverse), then the vouches still in warm-up (oldest first). The
// owner row is the owner's self-stake. Unbonding stake is not listed: the realm
// has no index of unbonds by target.
func (realmSource) vouchers(addr address, offset, limit int) ([]voucherRow, int) {
	p := getProfile(addr)
	if p == nil {
		return nil, 0
	}
	st := getStake(addr)
	active, warm := 0, 0
	if st != nil {
		active, warm = st.byShares.Size(), st.pending.Size()
	}
	total := 1 + active + warm
	var rows []voucherRow
	if offset < 0 || limit <= 0 || offset >= total {
		return nil, total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	if offset == 0 {
		rows = append(rows, voucherRow{Addr: p.Owner, Name: nameOf(p.Owner), Amount: p.Self.Stake, Status: "active", IsOwner: true})
	}
	// Active positions occupy indexes 1 .. active.
	if from, to := maxInt(offset, 1), minInt(end, 1+active); from < to {
		st.byShares.ReverseIterateByOffset(from-1, to-from, func(key string, value any) bool {
			voucher := value.(address)
			pos := st.positions.Get(voucher.String()).(*Position)
			rows = append(rows, voucherRow{Addr: voucher, Name: nameOf(voucher), Amount: st.Active.ValueOf(pos.Shares), Status: "active"})
			return false
		})
	}
	// Warm-up vouches occupy the rest.
	if from, to := maxInt(offset, 1+active), end; from < to {
		st.pending.IterateByOffset(from-1-active, to-from, func(key string, value any) bool {
			pv := value.(*PendingVouch)
			rows = append(rows, voucherRow{Addr: pv.Voucher, Name: nameOf(pv.Voucher), Amount: st.Inactive.ValueOf(pv.Shares),
				Status: "warmup", At: pv.Since + phl.VouchWarmup})
			return false
		})
	}
	return rows, total
}

// jobUpdated is the last time the job state is known to have changed. The job
// has no update or close time, so a completed or cancelled job shows the time
// of its delivery, acceptance or creation.
func jobUpdated(j *Job) int64 {
	switch {
	case j.DeliveredAt > 0:
		return j.DeliveredAt
	case j.AcceptedAt > 0:
		return j.AcceptedAt
	}
	return j.CreatedAt
}

// jobsOf lists the jobs of an agent that are not finished, newest first:
// open and in_progress ones from liveJobs, and the accepted ones that wait for
// approval or a verdict (delivered, disputed) from the agent's OpenJobs. The
// realm keeps no history of finished jobs per agent. Each source is read up to
// maxJobScan entries.
func (realmSource) jobsOf(addr address, offset, limit int) ([]jobRow, int) {
	p := getProfile(addr)
	if p == nil {
		return nil, 0
	}
	var open []*Job
	prefix := addr.String() + "/"
	end := addr.String() + "0" // "0" is the byte after "/"
	n := 0
	liveJobs.Iterate(prefix, end, func(key string, value any) bool {
		if id, ok := value.(uint64); ok {
			if j := getJob(id); j != nil {
				open = append(open, j)
			}
		}
		n++
		return n >= maxJobScan
	})
	n = 0
	p.OpenJobs.Iterate("", "", func(key string, value any) bool {
		if id, ok := value.(uint64); ok {
			if j := getJob(id); j != nil && (j.Status == JobDelivered || j.Status == JobDisputed) {
				open = append(open, j)
			}
		}
		n++
		return n >= maxJobScan
	})
	// Newest first: insertion sort by id, the slice has at most 2*maxJobScan.
	for i := 1; i < len(open); i++ {
		for k := i; k > 0 && open[k].ID > open[k-1].ID; k-- {
			open[k], open[k-1] = open[k-1], open[k]
		}
	}
	total := len(open)
	if offset < 0 || offset > total {
		offset = total
	}
	stop := offset + limit
	if limit < 0 || stop > total {
		stop = total
	}
	rows := make([]jobRow, 0, stop-offset)
	for _, j := range open[offset:stop] {
		rows = append(rows, jobRow{ID: j.ID, Price: j.Price, Status: j.Status.String(), Updated: jobUpdated(j)})
	}
	return rows, total
}

// portfolio lists what addr vouches for: the Active positions (vouchedBy,
// the voucher's own index), then the vouches being unbonded (the voucher's
// queue, at most maxQueuePerUser). Vouches still in warm-up are not indexed by
// voucher, so they do not show here. Rewards is the reward earned and not yet
// credited to the balance.
func (realmSource) portfolio(addr address, offset, limit int) ([]vouchRow, int) {
	positions := 0
	var idx *voucherIndex
	if v := vouchedBy.Get(addr.String()); v != nil {
		idx = v.(*voucherIndex)
		positions = idx.targets.Size()
	}
	var unbonding []*Unbond
	if q := getQueue(addr); q != nil {
		q.entries.IterateByOffset(0, maxQueueScan, func(key string, value any) bool {
			if e := value.(*Unbond); !e.Owner {
				unbonding = append(unbonding, e)
			}
			return false
		})
	}
	total := positions + len(unbonding)
	if offset < 0 || limit <= 0 || offset >= total {
		return nil, total
	}
	end := offset + limit
	if end > total {
		end = total
	}
	var rows []vouchRow
	if from, to := offset, minInt(end, positions); from < to {
		idx.targets.IterateByOffset(from, to-from, func(key string, value any) bool {
			target := address(key)
			st := getStake(target)
			pv := st.positions.Get(addr.String())
			if pv == nil {
				return false
			}
			pos := pv.(*Position)
			rows = append(rows, vouchRow{Agent: target, Name: nameOf(target), Stake: st.Active.ValueOf(pos.Shares),
				Status: "active", Rewards: pendingRewardOf(target, addr)})
			return false
		})
	}
	for i := maxInt(offset, positions); i < end; i++ {
		e := unbonding[i-positions]
		rows = append(rows, vouchRow{Agent: e.Agent, Name: nameOf(e.Agent), Stake: getStake(e.Agent).Inactive.ValueOf(e.Shares),
			Status: "unbonding", At: e.UnlockAt})
	}
	return rows, total
}

// claims lists the waiting registration claims on the agent address, newest key
// last. The prefix scan stops at maxClaimScan, so the total is capped there.
func (realmSource) claims(agent address, offset, limit int) ([]claimRow, int) {
	var all []*Claim
	prefix := agent.String() + "/"
	end := agent.String() + "0"
	claims.Iterate(prefix, end, func(key string, value any) bool {
		all = append(all, value.(*Claim))
		return len(all) >= maxClaimScan
	})
	total := len(all)
	if offset < 0 || offset > total {
		offset = total
	}
	stop := offset + limit
	if limit < 0 || stop > total {
		stop = total
	}
	rows := make([]claimRow, 0, stop-offset)
	for _, c := range all[offset:stop] {
		rows = append(rows, claimRow{Owner: c.Owner, Stake: c.Stake, CreatedAt: c.CreatedAt})
	}
	return rows, total
}

// harvestTargets are the positions the next Withdraw call harvests: up to
// maxWithdrawPerCall keys of the voucher's index, in key order, starting after
// the cursor and wrapping around at the end. It is the selection of
// harvestRewards (stake.gno) without its writes, and a test ties the two.
func harvestTargets(idx *voucherIndex) []string {
	var visited []string
	visit := func(key string, value any) bool {
		if len(visited) >= maxWithdrawPerCall {
			return true
		}
		visited = append(visited, key)
		return false
	}
	start := ""
	if idx.cursor != "" {
		start = idx.cursor + "\x00" // first key after the cursor
	}
	idx.targets.Iterate(start, "", visit)
	if len(visited) < maxWithdrawPerCall && start != "" {
		idx.targets.Iterate("", start, visit)
	}
	return visited
}

// pendingRewards is what the next Withdraw call pays, read without writing:
// the credited balance, up to maxWithdrawPerCall ready unbonds (queue order),
// and the rewards of the positions harvestTargets selects, which resume after
// the harvest cursor like Withdraw does. With more than that, a later call
// pays the rest.
func (realmSource) pendingRewards(addr address) int64 {
	total := balanceOf(addr)
	now := time.Now().Unix()
	if q := getQueue(addr); q != nil {
		n := 0
		q.entries.IterateByOffset(0, maxQueueScan, func(key string, value any) bool {
			e := value.(*Unbond)
			if n >= maxWithdrawPerCall {
				return true
			}
			if !entryReady(e, now) {
				return false
			}
			n++
			if e.Owner {
				total = satAdd(total, e.Amount)
			} else if st := getStake(e.Agent); st != nil {
				total = satAdd(total, st.Inactive.ValueOf(e.Shares))
			}
			return false
		})
	}
	if v := vouchedBy.Get(addr.String()); v != nil {
		for _, key := range harvestTargets(v.(*voucherIndex)) {
			total = satAdd(total, pendingRewardOf(address(key), addr))
		}
	}
	return total
}

// vouchedAgents counts the distinct agents addr vouches for: the Active
// positions (one per target) plus the targets of unbonding entries that have
// no position any more. It reads the index and at most maxQueueScan entries.
func (realmSource) vouchedAgents(addr address) int {
	var idx *voucherIndex
	n := 0
	if v := vouchedBy.Get(addr.String()); v != nil {
		idx = v.(*voucherIndex)
		n = idx.targets.Size()
	}
	if q := getQueue(addr); q != nil {
		seen := map[address]bool{}
		q.entries.IterateByOffset(0, maxQueueScan, func(key string, value any) bool {
			e := value.(*Unbond)
			if e.Owner || seen[e.Agent] || (idx != nil && idx.targets.Has(e.Agent.String())) {
				return false
			}
			seen[e.Agent] = true
			n++
			return false
		})
	}
	return n
}

func (realmSource) job(id uint64) (jobView, bool) {
	j := getJob(id)
	if j == nil {
		return jobView{}, false
	}
	v := jobView{
		ID: j.ID, Agent: j.Agent, AgentName: nameOf(j.Agent), Hirer: j.Hirer, HirerName: nameOf(j.Hirer),
		Price: j.Price, Brief: j.Brief, Result: j.Result, Status: j.Status.String(),
		CreatedAt: j.CreatedAt, AcceptedAt: j.AcceptedAt, Deadline: j.Deadline, DeliveredAt: j.DeliveredAt,
		AcceptDeadline: j.acceptDeadline(), DisputeID: j.DisputeID, Deposit: phl.DisputeDeposit(j.Price),
	}
	if j.DeliveredAt > 0 {
		v.DisputeEnds = j.disputeEnd()
	}
	return v, true
}

func (realmSource) councilMembers(offset, limit int) ([]councilRow, int) {
	var rows []councilRow
	council.IterateByOffset(offset, limit, func(addr address) bool {
		// Since stays 0: the realm does not record when a member joined.
		rows = append(rows, councilRow{Addr: addr, Name: nameOf(addr)})
		return false
	})
	return rows, council.Size()
}

// openDisputes lists the unresolved disputes, newest first.
func (realmSource) openDisputes(offset, limit int) ([]openDisputeRow, int) {
	var rows []openDisputeRow
	openDisputes.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		d := mustDispute(value.(uint64))
		rows = append(rows, openDisputeRow{ID: d.ID, JobID: d.JobID, Voted: d.yes + d.no + d.abstain,
			Eligible: len(d.jurors), Ends: d.voteEnd()})
		return false
	})
	return rows, openDisputes.Size()
}

// queuedChanges lists the council changes that wait for the timelock, oldest first.
func (realmSource) queuedChanges(offset, limit int) ([]changeRow, int) {
	var rows []changeRow
	councilChanges.IterateByOffset(offset, limit, func(key string, value any) bool {
		c := value.(*councilChange)
		id, err := strconv.ParseUint(key, 10, 64)
		if err != nil {
			panic("hireling: bad council change key")
		}
		rows = append(rows, changeRow{ID: id, Member: c.member, Name: nameOf(c.member), Add: c.add, At: c.readyAt})
		return false
	})
	return rows, councilChanges.Size()
}

func (realmSource) treasuryBalance() int64 { return TreasuryBalance() }

// treasuryIncoming lists the Treasury log, newest first. The kinds come from
// the realm (ledger.gno): job_completed is a fee, guilty_verdict a slash and
// not_guilty_verdict the deposit left after the jurors were paid.
func (realmSource) treasuryIncoming(offset, limit int) ([]incomingRow, int) {
	var rows []incomingRow
	treasuryLog.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		e := value.(*treasuryEntry)
		r := incomingRow{At: e.At, JobID: e.JobID, Amount: e.Amount}
		switch e.Kind {
		case "job_completed":
			r.Kind = "fee"
		case "guilty_verdict":
			r.Kind = "slash"
		default:
			r.Kind = "deposit"
		}
		if j := getJob(e.JobID); j != nil {
			r.DisputeID = j.DisputeID
		}
		rows = append(rows, r)
		return false
	})
	return rows, treasuryLog.Size()
}

// latestJobs lists the newest jobs by id. Updated is jobUpdated.
func (realmSource) latestJobs(offset, limit int) ([]latestJobRow, int) {
	var rows []latestJobRow
	jobs.ReverseIterateByOffset(offset, limit, func(key string, value any) bool {
		j := value.(*Job)
		rows = append(rows, latestJobRow{ID: j.ID, Agent: j.Agent, AgentName: nameOf(j.Agent), Price: j.Price,
			Status: j.Status.String(), Updated: jobUpdated(j)})
		return false
	})
	return rows, jobs.Size()
}

func (realmSource) dispute(id uint64) (disputeView, bool) {
	v := disputes.Get(seqKey(id))
	if v == nil {
		return disputeView{}, false
	}
	d := v.(*Dispute)
	j := getJob(d.JobID)
	if j == nil {
		return disputeView{}, false
	}
	result := "no_verdict"
	switch d.Outcome {
	case phl.Guilty:
		result = "guilty"
	case phl.NotGuilty:
		result = "not_guilty"
	}
	out := disputeView{
		ID: d.ID, JobID: d.JobID, Hirer: j.Hirer, HirerName: nameOf(j.Hirer), Agent: j.Agent, AgentName: nameOf(j.Agent),
		Price: j.Price, Deposit: d.Deposit, Evidence: d.Evidence, VotingEnds: d.voteEnd(),
		Voted: d.yes + d.no + d.abstain, Eligible: len(d.jurors), Resolved: d.Resolved,
	}
	if d.Resolved {
		out.Result = result
	} else {
		// Resolve would work now (see dispute.gno).
		out.Ready = d.tally() != phl.Undecided || time.Now().Unix() >= d.voteEnd() || len(d.jurors) < phl.MinVotes
	}
	return out, true
}

// disputeVotes is a window on the electorate saved when the dispute opened.
func (realmSource) disputeVotes(id uint64, offset, limit int) ([]voteRow, int) {
	v := disputes.Get(seqKey(id))
	if v == nil {
		return nil, 0
	}
	d := v.(*Dispute)
	total := len(d.jurors)
	if offset < 0 || offset > total {
		offset = total
	}
	stop := offset + limit
	if limit < 0 || stop > total {
		stop = total
	}
	rows := make([]voteRow, 0, stop-offset)
	for _, jv := range d.jurors[offset:stop] {
		rows = append(rows, voteRow{Juror: jv.juror, Name: nameOf(jv.juror), Choice: jv.choice, Reason: jv.reason})
	}
	return rows, total
}

func (realmSource) params() paramsView {
	return paramsView{
		MinSelfStake:       phl.MinSelfStake,
		MinVouch:           phl.MinVouch,
		MinJobPrice:        phl.MinJobPrice,
		DefaultDeadline:    int(phl.DefaultDeadline / secondsPerDay),
		DiversityThreshold: phl.DiversityThreshold,
		WarmupDays:         int(phl.VouchWarmup / secondsPerDay),
		UnbondDays:         int(phl.UnbondDelay / secondsPerDay),
		FeeOwnerPct:        int(phl.FeeOwnerBps / 100),
		FeeVoucherPct:      int(phl.FeeVoucherBps / 100),
		FeeTreasuryPct:     int(phl.FeeTreasuryBps / 100),
		SlashJobMultiplier: int(phl.SlashJobMultiplier),
		VoucherSlashPct:    int(phl.VoucherSlashBps / 100),
		StrikeLimit:        phl.StrikeLimit,
		TimelockDays:       int(phl.CouncilTimelock / secondsPerDay),
	}
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

// realmBalance is the ugnot the realm holds: stake, job escrow, unpaid rewards
// and the Treasury. A read-only banker can be used from Render; nothing is
// written. The address is the package address of this realm.
func realmBalance() int64 {
	addr := chain.PackageAddress(runtime.ChainDomain() + realmURL())
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// registered lists profiles in address order. The profiles tree holds agents
// and members together and has no agents-only index, so a page cannot filter
// to agents without walking past members (unbounded): both are listed, with
// their kind. It is a plain IterateByOffset of at most limit entries.
func (realmSource) registered(offset, limit int) ([]registeredRow, int) {
	var rows []registeredRow
	profiles.IterateByOffset(offset, limit, func(key string, value any) bool {
		p := value.(*Profile)
		kind := "member"
		if p.Kind == KindAgent {
			kind = "agent"
		}
		rows = append(rows, registeredRow{Addr: p.Addr, Name: p.Name, Kind: kind, Status: p.Status.String()})
		return false
	})
	return rows, profiles.Size()
}
