// Package versura runs quadratic funding rounds for Gno public goods.
//
// Donors give small amounts to projects; a matching pool is split by how many
// different people backed each project, not by how much money each gave. The
// math lives in gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf. Every number shown here is computed
// from on-chain state, so anyone can recompute a round.
//
// Only ugnot is accepted. Funds are held by this realm until Distribute.
package versura

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qfw"
	"gno.land/r/sys/users"
)

const denom = "ugnot"

// MaxProjects bounds Finalize and Render cost per round.
const MaxProjects = 100

// MaxDonorCap bounds perDonorCap (100,000 GNOT in ugnot) so the weighted maths stays far inside 64 bits.
const MaxDonorCap uint64 = 100_000_000_000

// MaxListedPerCall and MaxListed bound the organizer's allowlist.
const (
	MaxListedPerCall = 50
	MaxListed        = 1000
)

// MaxCurators bounds the co-curators an organizer can add; ApprovalsNeeded may be up to MaxCurators+1
// (the organizer counts as a curator).
const MaxCurators = 5

// Text limits keep storage and Render cost bounded.
const (
	MaxNameLen        = 80
	MaxDescLen        = 800
	MaxProjectDescLen = 400
	MaxLinkLen        = 200
)

type Status int

const (
	Open Status = iota
	Finalized
	Distributed
)

func (s Status) String() string {
	switch s {
	case Open:
		return "Open"
	case Finalized:
		return "Finalized"
	}
	return "Distributed"
}

type Project struct {
	ID          int
	Name        string
	Description string
	Payout      address
	Donors      *avl.Tree // donor address string -> running total (uint64, ugnot)
	Donations   uint64    // sum of all donations: the money the project is paid
	WMoney      uint64    // D: weighted money (equals Donations when every backer has full weight)
	Score       uint64    // S: weighted sum of floor(1e6*sqrt(total)) over donors
	Match       uint64    // set at Finalize
	Paid        bool
	Submitter   address   // who submitted it through SubmitProject (empty if the organizer added it)
	Approved    bool      // may receive gifts; always true unless the round moderates submissions
	Approvals   *avl.Tree // curator address -> true: who approved it
}

type Round struct {
	ID            int
	Name          string
	Description   string // what this round funds, written by the organizer
	Link          string // optional https:// link with more detail
	Organizer     address
	OrganizerName string // registered name of the organizer at creation
	ToppedUp      uint64 // ugnot added to the pool after creation (TopUpPool)
	Status        Status
	EndHeight    int64
	Pool         uint64
	MinDonation  uint64
	PerDonorCap  uint64
	MaxMatchBps  uint64 // 0 = no cap
	Demo         bool
	OpenSubmissions bool      // any registered name may add one project (SubmitProject)
	Submitters   *avl.Tree // submitter address -> project id
	UnlistedBps  uint64    // matching power (bps) of a wallet not on the allowlist; 10000 = everyone counts fully
	Listed       *avl.Tree // allowlisted address -> true (organizer-managed)
	Weights      *avl.Tree // donor address -> weight in bps, frozen at the donor's first gift to this round
	ParticipantsOnly bool      // approved participants count fully; submissions need approval
	ApprovalsNeeded  uint64    // curator approvals a submitted project needs (participants-only rounds)
	Curators     *avl.Tree // co-curator address -> true; they can approve projects and list wallets, like the organizer
	Participants *avl.Tree // address -> project id, for the submitter or payout of an approved project
	Projects     *avl.Tree // zero-padded project id -> *Project
	Donors       *avl.Tree // distinct donors in the round
	TotalDonated uint64
	Refund       uint64 // set at Finalize
	RefundPaid   bool
	Cursor       int // next project index to pay in Distribute
}

var (
	rounds    = avl.NewTree() // zero-padded round id -> *Round
	nextRound = 1
)

func key(i int) string {
	s := strconv.Itoa(i)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getRound(id int) *Round {
	v := rounds.Get(key(id))
	if v == nil {
		panic("versura: round not found")
	}
	return v.(*Round)
}

func (r *Round) project(pid int) *Project {
	v := r.Projects.Get(key(pid))
	if v == nil {
		panic("versura: project not found")
	}
	return v.(*Project)
}

func (r *Round) projectList() []*Project {
	out := make([]*Project, 0, r.Projects.Size())
	r.Projects.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Project))
		return false
	})
	return out
}

// requireUser panics unless the caller is a plain user call with a name
// registered in r/sys/users. It returns the caller's address.
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("versura: only user calls (maketx call) are accepted")
	}
	caller := prev.Address()
	if users.ResolveAddress(caller) == nil {
		panic("versura: register a name in r/sys/users first")
	}
	return caller
}

// sentUgnot returns the ugnot attached to this call. Any other denom, or
// more than one coin, is rejected.
func sentUgnot() uint64 {
	coins := unsafe.OriginSend()
	if len(coins) == 0 {
		return 0
	}
	if len(coins) != 1 || coins[0].Denom != denom {
		panic("versura: only ugnot is accepted")
	}
	if coins[0].Amount < 0 {
		panic("versura: negative amount")
	}
	return uint64(coins[0].Amount)
}

func pay(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, int64(amount))})
}

// CreateRound opens a round. The ugnot sent with the call is the matching pool.
// description says what the round funds; link is optional and must start with https://.
// maxMatchBps caps one project's match as basis points of the pool (0 = no cap).
func CreateRound(cur realm, name, description, link string, endHeight int64, minDonation, perDonorCap, maxMatchBps uint64, demo, openSubmissions bool, unlistedBps uint64, participantsOnly bool, approvalsNeeded uint64) int {
	caller := requireUser(cur)
	pool := sentUgnot()
	if name == "" {
		panic("versura: name required")
	}
	if len(name) > MaxNameLen {
		panic("versura: name longer than " + strconv.Itoa(MaxNameLen) + " characters")
	}
	if len(description) > MaxDescLen {
		panic("versura: description longer than " + strconv.Itoa(MaxDescLen) + " characters")
	}
	if link != "" && (len(link) > MaxLinkLen || !strings.HasPrefix(link, "https://")) {
		panic("versura: link must start with https:// and be at most " + strconv.Itoa(MaxLinkLen) + " characters")
	}
	if pool == 0 {
		panic("versura: send a matching pool in ugnot")
	}
	if endHeight <= runtime.ChainHeight() {
		panic("versura: endHeight must be in the future")
	}
	if minDonation == 0 {
		panic("versura: minDonation must be above 0")
	}
	if perDonorCap < minDonation {
		panic("versura: perDonorCap below minDonation")
	}
	if maxMatchBps > 10000 {
		panic("versura: maxMatchBps above 10000")
	}
	if unlistedBps > 10000 {
		panic("versura: unlistedBps above 10000")
	}
	if participantsOnly {
		if approvalsNeeded < 1 || approvalsNeeded > MaxCurators+1 {
			panic("versura: approvalsNeeded must be between 1 and " + strconv.Itoa(MaxCurators+1))
		}
	} else if approvalsNeeded != 0 {
		panic("versura: approvalsNeeded applies only to participants-only rounds")
	}
	if perDonorCap > MaxDonorCap {
		panic("versura: perDonorCap above " + strconv.FormatUint(MaxDonorCap, 10) + " ugnot")
	}
	id := nextRound
	nextRound++
	r := &Round{
		ID: id, Name: name, Description: description, Link: link, Organizer: caller,
		OrganizerName: users.ResolveAddress(caller).Name(), Status: Open, EndHeight: endHeight,
		Pool: pool, MinDonation: minDonation, PerDonorCap: perDonorCap,
		MaxMatchBps: maxMatchBps, Demo: demo, OpenSubmissions: openSubmissions,
		Projects: avl.NewTree(), Donors: avl.NewTree(), Submitters: avl.NewTree(),
		UnlistedBps: unlistedBps, Listed: avl.NewTree(), Weights: avl.NewTree(),
		ParticipantsOnly: participantsOnly, ApprovalsNeeded: approvalsNeeded, Curators: avl.NewTree(), Participants: avl.NewTree(),
	}
	rounds.Set(key(id), r)
	chain.Emit("RoundCreated", "round", strconv.Itoa(id), "pool", strconv.FormatUint(pool, 10))
	return id
}

// AddProject registers a project. Organizer only, while the round is open.
func AddProject(cur realm, roundID int, name, description string, payout address) int {
	caller := requireUser(cur)
	r := getRound(roundID)
	if caller != r.Organizer {
		panic("versura: only the organizer can add projects")
	}
	pid := addProject(r, name, description, payout, address(""))
	approve(r, r.project(pid))
	return pid
}

// SubmitProject lets any registered name add its own project to a round whose organizer
// turned on open submissions. Each name may submit one project per round; the project cannot
// be edited or removed afterwards. Nothing is vetted: backers read the round and decide.
func SubmitProject(cur realm, roundID int, name, description string, payout address) int {
	caller := requireUser(cur)
	r := getRound(roundID)
	if !r.OpenSubmissions {
		panic("versura: this round does not accept open submissions")
	}
	if r.Submitters.Has(caller.String()) {
		panic("versura: you already submitted a project to this round")
	}
	if r.ParticipantsOnly && r.Weights.Has(caller.String()) {
		panic("versura: you gave to this round before submitting, so your matching weight is already fixed; submit before giving")
	}
	pid := addProject(r, name, description, payout, caller)
	r.Submitters.Set(caller.String(), pid)
	if !r.ParticipantsOnly {
		approve(r, r.project(pid))
	}
	return pid
}

func addProject(r *Round, name, description string, payout, submitter address) int {
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	if name == "" {
		panic("versura: project name required")
	}
	if len(name) > MaxNameLen || len(description) > MaxProjectDescLen {
		panic("versura: project name or description too long")
	}
	if !payout.IsValid() {
		panic("versura: invalid payout address")
	}
	if r.Projects.Size() >= MaxProjects {
		panic("versura: too many projects")
	}
	pid := r.Projects.Size() + 1
	r.Projects.Set(key(pid), &Project{
		ID: pid, Name: name, Description: description, Payout: payout, Donors: avl.NewTree(),
		Submitter: submitter, Approvals: avl.NewTree(),
	})
	chain.Emit("ProjectAdded", "round", strconv.Itoa(r.ID), "project", strconv.Itoa(pid))
	return pid
}

// approve marks a project approved and makes its submitter (or, for organizer-added projects,
// its payout address) a participant of the round.
func approve(r *Round, p *Project) {
	p.Approved = true
	who := p.Submitter
	if who == "" {
		who = p.Payout
	}
	if !r.Participants.Has(who.String()) {
		r.Participants.Set(who.String(), p.ID)
	}
}

// isCurator reports whether a wallet may approve projects and list wallets: the organizer or a co-curator.
func (r *Round) isCurator(a address) bool {
	return a == r.Organizer || r.Curators.Has(a.String())
}

// AddCurator names a co-curator who can approve projects and list wallets, so one organizer does not
// hold all the say. Organizer only. Curators are frozen once the first gift is made.
func AddCurator(cur realm, roundID int, curator address) {
	caller := requireUser(cur)
	r := getRound(roundID)
	if caller != r.Organizer {
		panic("versura: only the organizer can add curators")
	}
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	if r.TotalDonated > 0 {
		panic("versura: curators are fixed once the first gift is made")
	}
	if !curator.IsValid() {
		panic("versura: invalid curator address")
	}
	if curator == r.Organizer || r.Curators.Has(curator.String()) {
		panic("versura: already a curator")
	}
	if r.Curators.Size() >= MaxCurators {
		panic("versura: too many curators")
	}
	r.Curators.Set(curator.String(), true)
	chain.Emit("CuratorAdded", "round", strconv.Itoa(roundID), "curator", curator.String())
}

// ApproveProject records the caller's approval of a submitted project. The caller must be the organizer
// or a curator, cannot approve a project they submitted or are paid by, and approves once. When the
// round's ApprovalsNeeded is reached the project can receive gifts and its submitter becomes a participant.
func ApproveProject(cur realm, roundID, projectID int) {
	caller := requireUser(cur)
	r := getRound(roundID)
	if !r.isCurator(caller) {
		panic("versura: only the organizer or a curator can approve projects")
	}
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	p := r.project(projectID)
	if p.Approved {
		panic("versura: project is already approved")
	}
	if caller == p.Submitter || caller == p.Payout {
		panic("versura: you cannot approve your own project")
	}
	if p.Approvals.Has(caller.String()) {
		panic("versura: you already approved this project")
	}
	p.Approvals.Set(caller.String(), true)
	chain.Emit("ProjectApprovalRecorded", "round", strconv.Itoa(roundID), "project", strconv.Itoa(projectID), "by", caller.String())
	if uint64(p.Approvals.Size()) >= r.ApprovalsNeeded {
		approve(r, p)
		chain.Emit("ProjectApproved", "round", strconv.Itoa(roundID), "project", strconv.Itoa(projectID))
	}
}

// TopUpPool adds the attached ugnot to an open round's matching pool, so sponsors can
// grow a running round. Anyone with a registered name may sponsor. Whatever part of the
// pool the matching does not allocate goes back to the organizer, as for any pool money.
func TopUpPool(cur realm, roundID int) {
	requireUser(cur)
	r := getRound(roundID)
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	amount := sentUgnot()
	if amount == 0 {
		panic("versura: send ugnot to top up")
	}
	if r.Pool+amount < r.Pool {
		panic("versura: pool overflow")
	}
	r.Pool += amount
	r.ToppedUp += amount
	chain.Emit("PoolToppedUp", "round", strconv.Itoa(roundID), "amount", strconv.FormatUint(amount, 10))
}

// Donate adds the attached ugnot to the caller's total for a project.
// All checks run before any state changes.
func Donate(cur realm, roundID, projectID int) {
	caller := requireUser(cur)
	r := getRound(roundID)
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	p := r.project(projectID)
	if !p.Approved {
		panic("versura: this project is not approved yet")
	}
	if sp := r.Submitters.Get(caller.String()); sp != nil && r.ParticipantsOnly && !r.project(sp.(int)).Approved {
		panic("versura: your own project is not approved yet; gifts from you count only after it is")
	}
	amount := sentUgnot()
	if amount == 0 {
		panic("versura: send ugnot to donate")
	}
	if amount < r.MinDonation {
		panic("versura: below minimum donation of " + strconv.FormatUint(r.MinDonation, 10) + " ugnot")
	}
	if caller == p.Payout || caller == p.Submitter {
		panic("versura: a project's payout address or submitter cannot donate to it")
	}
	var before uint64
	if v := p.Donors.Get(caller.String()); v != nil {
		before = v.(uint64)
	}
	after := before + amount
	if after < before || after > r.PerDonorCap {
		panic("versura: over the per-donor cap of " + strconv.FormatUint(r.PerDonorCap, 10) + " ugnot for one project")
	}
	bps := r.weightOf(caller)
	delta := qfw.ScoreDelta(before, after, bps)
	mdelta := qfw.MoneyDelta(before, after, bps)

	// effects
	r.Weights.Set(caller.String(), bps) // frozen at the first gift to the round
	p.Donors.Set(caller.String(), after)
	p.Donations += amount
	p.WMoney += mdelta
	p.Score += delta
	r.TotalDonated += amount
	r.Donors.Set(caller.String(), true)
	chain.Emit("Donated", "round", strconv.Itoa(roundID), "project", strconv.Itoa(projectID),
		"amount", strconv.FormatUint(amount, 10))
}

// weightOf returns the donor's matching power in bps: the frozen weight if they already gave to this
// round, otherwise full power for a listed wallet and the round's UnlistedBps for any other.
func (r *Round) weightOf(donor address) uint64 {
	if v := r.Weights.Get(donor.String()); v != nil {
		return v.(uint64)
	}
	if r.Listed.Has(donor.String()) || (r.ParticipantsOnly && r.Participants.Has(donor.String())) {
		return 10000
	}
	return r.UnlistedBps
}

// ListWallets adds trusted wallets to the round's allowlist: a comma-separated list of addresses.
// Organizer only, while the round is open. A donor's weight is frozen at their first gift, so listing
// a wallet only affects donors who have not given to this round yet. Listing has no effect when the
// round's unlistedBps is 10000.
func ListWallets(cur realm, roundID int, wallets string) int {
	caller := requireUser(cur)
	r := getRound(roundID)
	if !r.isCurator(caller) {
		panic("versura: only the organizer or a curator can list wallets")
	}
	if r.Status != Open || runtime.ChainHeight() >= r.EndHeight {
		panic("versura: round is closed")
	}
	added := 0
	parts := strings.Split(wallets, ",")
	if len(parts) > MaxListedPerCall {
		panic("versura: too many wallets in one call (max " + strconv.Itoa(MaxListedPerCall) + ")")
	}
	for _, raw := range parts {
		a := address(strings.TrimSpace(raw))
		if !a.IsValid() {
			panic("versura: invalid wallet address: " + raw)
		}
		if r.Listed.Has(a.String()) {
			continue
		}
		if r.Listed.Size() >= MaxListed {
			panic("versura: allowlist is full")
		}
		r.Listed.Set(a.String(), true)
		added++
	}
	chain.Emit("WalletsListed", "round", strconv.Itoa(roundID), "added", strconv.Itoa(added))
	return added
}

// DonorWeight returns a donor's matching power in bps for a round: the frozen weight if they have
// given, otherwise the weight they would get on their first gift now.
func DonorWeight(roundID int, donor address) uint64 {
	return getRound(roundID).weightOf(donor)
}

// IsParticipant reports whether a wallet counts as a participant of a participants-only round.
func IsParticipant(roundID int, wallet address) bool {
	return getRound(roundID).Participants.Has(wallet.String())
}

// IsCurator reports whether a wallet is the organizer or a curator of the round.
func IsCurator(roundID int, wallet address) bool {
	return getRound(roundID).isCurator(wallet)
}

// IsListed reports whether a wallet is on the round's allowlist.
func IsListed(roundID int, wallet address) bool {
	return getRound(roundID).Listed.Has(wallet.String())
}

// excesses returns each project's weight, in project order.
func (r *Round) excesses() []uint64 {
	ps := r.projectList()
	out := make([]uint64, len(ps))
	for i, p := range ps {
		out[i] = qf.Excess(p.Score, p.WMoney)
	}
	return out
}

// Finalize computes every project's match and freezes the round. Anyone can call it after endHeight.
func Finalize(cur realm, roundID int) {
	r := getRound(roundID)
	if r.Status != Open {
		panic("versura: round already finalized")
	}
	if runtime.ChainHeight() < r.EndHeight {
		panic("versura: round has not ended")
	}
	matches, refund := qf.Allocate(r.Pool, r.excesses(), r.MaxMatchBps)
	for i, p := range r.projectList() {
		p.Match = matches[i]
	}
	r.Refund = refund
	r.Status = Finalized
	if r.Projects.Size() == 0 {
		r.Status = Distributed
	}
	chain.Emit("Finalized", "round", strconv.Itoa(roundID), "refund", strconv.FormatUint(refund, 10))
}

// Distribute pays each project its donations plus match. batch limits how
// many projects are paid in one call (0 = all remaining); call again to continue.
func Distribute(cur realm, roundID int, batch int) {
	r := getRound(roundID)
	if r.Status != Finalized {
		panic("versura: round is not awaiting distribution")
	}
	if batch < 0 {
		panic("versura: negative batch")
	}
	ps := r.projectList()
	end := len(ps)
	if batch > 0 && r.Cursor+batch < end {
		end = r.Cursor + batch
	}
	for i := r.Cursor; i < end; i++ {
		p := ps[i]
		if p.Paid {
			continue
		}
		p.Paid = true // effects before interaction
		r.Cursor = i + 1
		pay(cur, p.Payout, p.Donations+p.Match)
	}
	r.Cursor = end
	if r.Cursor >= len(ps) {
		r.Status = Distributed
		chain.Emit("Distributed", "round", strconv.Itoa(roundID))
	}
}

// RefundRemainder returns the unallocated pool (cap excess and rounding dust)
// to the organizer, after Distribute.
func RefundRemainder(cur realm, roundID int) {
	caller := requireUser(cur)
	r := getRound(roundID)
	if caller != r.Organizer {
		panic("versura: only the organizer can claim the refund")
	}
	if r.Status != Distributed {
		panic("versura: distribute first")
	}
	if r.RefundPaid {
		panic("versura: refund already paid")
	}
	r.RefundPaid = true
	pay(cur, r.Organizer, r.Refund)
}

// RoundInfo is a read-only summary of a round. Amounts are ugnot.
func RoundInfo(roundID int) (status string, pool, totalDonated, refund uint64, donors, projects int) {
	r := getRound(roundID)
	return r.Status.String(), r.Pool, r.TotalDonated, r.Refund, r.Donors.Size(), r.Projects.Size()
}

// ProjectInfo is a read-only summary of a project. Before Finalize, match is
// the current estimate; after, it is the final match. Amounts are ugnot.
func ProjectInfo(roundID, projectID int) (donors int, donations, score, match uint64) {
	r := getRound(roundID)
	p := r.project(projectID)
	m := p.Match
	if r.Status == Open {
		matches, _ := qf.Allocate(r.Pool, r.excesses(), r.MaxMatchBps)
		m = matches[projectID-1]
	}
	return p.Donors.Size(), p.Donations, p.Score, m
}

// DonorTotal returns how much donor has given to a project in a round.
func DonorTotal(roundID, projectID int, donor address) uint64 {
	if v := getRound(roundID).project(projectID).Donors.Get(donor.String()); v != nil {
		return v.(uint64)
	}
	return 0
}

// RoundCount returns how many rounds exist (ids run from 1 to RoundCount).
func RoundCount() int {
	return nextRound - 1
}
