// Package jury is a reusable, stake-weighted jury for Gno realms.
//
// A realm creates one *Court with NewCourt, stores it in an UNEXPORTED
// package variable, and wraps each method in its own crossing function:
// the realm checks the caller (cur.Previous().Address()), moves the real
// coins (OriginSend in, a RealmSend banker out) and passes plain values
// here. The Court only keeps the books, in integers.
//
// Case lifecycle:
//
//		Open --Draw--> Commit --> Reveal --Advance--> Appeal --Advance--> Final
//		  ^                                              |
//		  +------------------- Appeal -------------------+
//
//	  - Draw picks jurors at random, weighted by free stake, in a later block
//	    than the case (or appeal) was created, and locks LockAmount each.
//	  - Commit: each juror submits CommitHash(vote, salt, juror).
//	  - Reveal: each juror submits vote and salt; the hash must match.
//	  - Advance tallies a round when its reveal phase is over. The option
//	    with strictly the most votes wins; a tie or no votes means "no
//	    majority" (ruling 0).
//	  - Appeal (paid, during the appeal window) starts a new round with
//	    2n+1 jurors who did not sit in earlier rounds of the case.
//	  - Advance after the appeal window (or after the last round) finalizes:
//	    the ruling is the last round's winner. Jurors (from every round)
//	    who voted for it share the pot equally; jurors who voted otherwise
//	    or did not reveal lose PenaltyBps of their locked amount into the
//	    pot. If the ruling is 0, revealed jurors neither win nor lose and
//	    the pot goes to the treasury. Integer division remainders are paid
//	    one unit at a time to the first coherent jurors, so nothing is lost.
//	  - With Config.AllowAbstain a juror may reveal VoteAbstain: the vote
//	    is not counted, and the seat neither wins nor loses.
//	  - With Config.ActivationBlocks, added stake and withdrawals
//	    (RequestWithdraw, then Withdraw) affect draws only after that wait.
//
// Randomness: there is no randomness source on gno.land. The Court keeps a
// public rolling entropy pool, mixed with sha256 on every Join (a hash each
// juror commits), every Reveal (the juror's salt, fixed at commit time)
// and every Draw. A draw uses sha256(pool, case id, round, block time),
// with the pool at least ActivationBlocks old, plus a secret for
// DrawWithSecret. The block time has whole-second precision on gno.land,
// so it can be guessed, and without a secret every other input is public.
// This is weak randomness: a realm should restrict who may call Draw,
// preferably require a secret fixed in advance (see SecretHash), and read
// the README section "How jurors are chosen and how it could be gamed".
//
// Unaudited. Test coins only.
package jurytest

import (
	"strconv"
	"time"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

// Court is a jury system: a pool of staked jurors and the cases they
// decide. Keep it in an unexported variable of your realm; its mutating
// methods trust their arguments, so only your realm's guarded crossing
// functions may reach them.
type Court struct {
	cfg    Config
	jurors *avl.Tree // address string -> *juror, every record
	staked *avl.Tree // address string -> *juror, those with stake > 0
	cases  *avl.Tree // zero-padded case id -> *caseData
	nextID uint64
	pool   []byte // 32-byte rolling entropy pool (public)

	// Earlier values of pool, so that a draw can read one that is at least
	// ActivationBlocks old. See drawPool.
	poolEpoch int64  // epoch of the last change to pool
	poolStart []byte // pool as it was when poolEpoch began
	poolOlder []byte // pool as it was when the epoch before that began

	totalStake int64 // sum of all juror stakes, locked included
	escrow     int64 // rewards and appeal fees of unfinished cases
	treasury   int64 // undistributed pots of cases with no coherent juror

	barred *avl.Tree // address string -> true: suspended, never drawn (stake stays withdrawable)
}

type juror struct {
	stake  int64
	locked int64

	fresh   int64 // recently added stake, not counted in draws before freshAt
	freshAt int64
	out     int64 // stake asked to be withdrawn, ignored by draws from outAt
	outAt   int64

	active []uint64 // ids of unsettled cases where this juror has a seat
	stats  Stats
}

type seat struct {
	juror     address
	committed bool
	commit    []byte // cleared after reveal to save storage
	vote      int    // 0 until revealed
	result    Result
	delta     int64
}

type round struct {
	seats     []*seat
	drawnAt   int64
	commitEnd int64
	revealEnd int64
	appealEnd int64
	tallied   bool
	winner    int // 0 = no majority
	appellant address
	fee       int64
}

type caseData struct {
	id           uint64
	options      int
	createdAt    int64
	reward       int64
	fees         int64
	state        Phase // stored coarse state: Open, Commit, Appeal, Final, Cancelled
	drawAfter    int64 // a draw must happen at a height strictly above this
	drawDeadline int64 // appeal rounds only: abandon the appeal after this height
	rounds       []*round
	ruling       int
	excluded     []address // never drawn onto this case, in any round
	size         int       // jurors in the first round (rounds grow 2n+1)
	tolerance    int       // votes this close to the ruling are "near": no reward, no penalty
	restricted   bool      // jurors come only from a list the caller passes at each draw
	rank         int       // 0, or the number of answers being ranked (3 or 4): votes are orderings
}

// NewCourt returns an empty Court with the given rules.
func NewCourt(cfg Config) (*Court, error) {
	if err := cfg.Validate(); err != nil {
		return nil, err
	}
	pool := hashParts([]byte("gno.land/p/nym-rubric001/jury/v2 entropy pool"))
	return &Court{
		cfg:       cfg,
		jurors:    avl.NewTree(),
		staked:    avl.NewTree(),
		cases:     avl.NewTree(),
		pool:      pool,
		poolStart: pool,
		poolOlder: pool,
	}, nil
}

// ---- Jurors ----

// Join registers addr as a juror with an initial stake of amount, which the
// caller must already have received. entropy is a 64-hex-character sha256
// of a secret the juror chose; it is mixed into the entropy pool so that
// early draws do not depend only on public data. Both the stake and the
// entropy count in draws only after Config.ActivationBlocks.
func (c *Court) Join(addr address, amount int64, entropy string) error {
	if !addr.IsValid() {
		return ErrInvalidAddress
	}
	if c.jurors.Has(addr.String()) {
		return ErrAlreadyJuror
	}
	if amount < c.cfg.MinStake || amount > MaxAmount {
		return ErrBelowMinStake
	}
	if c.staked.Size() >= c.cfg.MaxJurors {
		return ErrPoolFull
	}
	e, ok := decodeHash(entropy)
	if !ok {
		return ErrInvalidEntropy
	}
	j := &juror{stake: amount}
	c.freshen(j, amount)
	c.jurors.Set(addr.String(), j)
	c.staked.Set(addr.String(), j)
	c.totalStake += amount
	c.mix([]byte("join"), []byte(addr.String()), e)
	return nil
}

// AddStake adds amount (already received) to a registered juror's stake.
// It counts in draws only after Config.ActivationBlocks, and adding more
// before then restarts that wait for all the stake still waiting.
// A juror whose stake is 0 takes a pool slot again, so it must add at
// least MinStake and the pool must not be full.
func (c *Court) AddStake(addr address, amount int64) error {
	j := c.getJuror(addr)
	if j == nil {
		return ErrUnknownJuror
	}
	if amount < 1 || amount > MaxAmount || j.stake+amount > MaxAmount {
		return ErrInvalidAmount
	}
	if j.stake == 0 {
		if amount < c.cfg.MinStake {
			return ErrBelowMinStake
		}
		if c.staked.Size() >= c.cfg.MaxJurors {
			return ErrPoolFull
		}
		c.staked.Set(addr.String(), j)
	}
	j.stake += amount
	c.totalStake += amount
	c.freshen(j, amount)
	return nil
}

// RequestWithdraw announces that a juror will withdraw amount. Until
// Config.ActivationBlocks have passed it changes nothing: the stake still
// counts in draws and can still be locked. After that, draws ignore it and
// Withdraw may take it. What would remain must be 0 or at least MinStake.
// Only one request can be open at a time.
func (c *Court) RequestWithdraw(addr address, amount int64) error {
	j := c.getJuror(addr)
	if j == nil {
		return ErrUnknownJuror
	}
	if j.out > 0 {
		return ErrWithdrawPending
	}
	if amount < 1 || amount > j.stake {
		return ErrInvalidAmount
	}
	if left := j.stake - amount; left != 0 && left < c.cfg.MinStake {
		return ErrBelowMinStake
	}
	j.out = amount
	j.outAt = runtime.ChainHeight() + c.cfg.ActivationBlocks
	return nil
}

// CancelWithdraw drops an open withdrawal request. If draws were already
// ignoring that stake, it counts again only after Config.ActivationBlocks.
func (c *Court) CancelWithdraw(addr address) error {
	j := c.getJuror(addr)
	if j == nil {
		return ErrUnknownJuror
	}
	if j.out == 0 {
		return ErrNoWithdrawRequest
	}
	if runtime.ChainHeight() >= j.outAt {
		c.freshen(j, j.out)
	}
	j.out, j.outAt = 0, 0
	return nil
}

// Withdraw removes amount from a juror's free (unlocked) stake. The caller
// must then send amount to the juror. With an activation delay, the amount
// must be covered by a request made with RequestWithdraw at least
// ActivationBlocks ago. What remains must be 0 or at least MinStake. At
// zero stake the juror leaves the pool and frees its slot; the record is
// kept if the juror ever sat on a jury, and deleted otherwise.
func (c *Court) Withdraw(addr address, amount int64) error {
	j := c.getJuror(addr)
	if j == nil {
		return ErrUnknownJuror
	}
	if amount < 1 {
		return ErrInvalidAmount
	}
	if c.cfg.ActivationBlocks > 0 {
		if j.out == 0 {
			return ErrNoWithdrawRequest
		}
		if runtime.ChainHeight() < j.outAt {
			return ErrTooEarly
		}
		if amount > j.out {
			return ErrInvalidAmount
		}
	}
	if amount > j.stake-j.locked {
		return ErrStakeLocked
	}
	left := j.stake - amount
	if left != 0 && left < c.cfg.MinStake {
		return ErrBelowMinStake
	}
	j.stake = left
	c.totalStake -= amount
	if j.out > amount {
		j.out -= amount
	} else {
		j.out, j.outAt = 0, 0
	}
	if left == 0 {
		c.emptied(addr, j)
		if j.stats.Seats == 0 {
			c.jurors.Remove(addr.String())
		}
	}
	return nil
}

// ---- Cases ----

// NewCase opens a case with options choices (votes are 1..options) and an
// optional reward (already received) paid to the coherent jurors. It
// returns the case id (ids start at 1).
func (c *Court) NewCase(options int, reward int64) (uint64, error) {
	return c.NewCaseWith(CaseOpts{Options: options, Reward: reward})
}

// CaseOpts are the settings of one case. Zero values mean the court default.
type CaseOpts struct {
	Options    int
	Reward     int64
	Size       int  // first-round jurors: odd; 0 = Config.InitialJurors
	Tolerance  int  // 0 = exact match only; 1 = a vote 1 away from the ruling is neither rewarded nor penalized
	Restricted bool // jurors come only from the list given to DrawAmong / AppealAmong
	Rank       int  // 0, or 3 or 4 answers to put in order; Options must then be Factorial(Rank), Tolerance 0
}

// NewCaseWith opens a case with its own panel size, tolerance and
// restriction. See NewCase.
func (c *Court) NewCaseWith(o CaseOpts) (uint64, error) {
	options, reward := o.Options, o.Reward
	if options < 2 || options > c.cfg.MaxOptions {
		return 0, ErrInvalidOptions
	}
	if reward < 0 || reward > MaxAmount {
		return 0, ErrInvalidAmount
	}
	size := o.Size
	if size == 0 {
		size = c.cfg.InitialJurors
	}
	if size < 1 || size%2 == 0 || roundSizeFrom(size, c.cfg.MaxRounds-1) > maxRoundSize || size > c.cfg.MaxJurors || o.Tolerance < 0 || o.Tolerance >= options {
		return 0, ErrInvalidCase
	}
	if o.Rank != 0 && ((o.Rank != 3 && o.Rank != 4) || options != Factorial(o.Rank) || o.Tolerance != 0) {
		return 0, ErrInvalidCase
	}
	now := runtime.ChainHeight()
	c.nextID++
	cs := &caseData{
		id:        c.nextID,
		options:   options,
		createdAt: now,
		reward:    reward,
		state:     PhaseOpen,
		drawAfter: now,
		size:      size,
		tolerance: o.Tolerance,
		restricted: o.Restricted,
		rank:       o.Rank,
	}
	c.cases.Set(caseKey(cs.id), cs)
	c.escrow += reward
	return cs.id, nil
}

// MaxExcluded bounds the addresses one case can keep off its juries.
const MaxExcluded = 8

// Exclude keeps the given addresses off every jury of a case (the first
// panel and appeals), for example the person who posted it and whoever
// approved it. It works only before the first draw.
func (c *Court) Exclude(id uint64, who ...address) error {
	cs := c.getCase(id)
	if cs == nil {
		return ErrUnknownCase
	}
	if cs.state != PhaseOpen || len(cs.rounds) > 0 {
		return ErrWrongPhase
	}
	for _, a := range who {
		if !a.IsValid() {
			return ErrInvalidAddress
		}
		dup := false
		for _, e := range cs.excluded {
			dup = dup || e == a
		}
		if dup {
			continue
		}
		if len(cs.excluded) >= MaxExcluded {
			return ErrTooManyExcluded
		}
		cs.excluded = append(cs.excluded, a)
	}
	return nil
}

// Cancel closes a case that never had jurors drawn and returns its reward,
// which the caller should send back to whoever paid it.
func (c *Court) Cancel(id uint64) (int64, error) {
	cs := c.getCase(id)
	if cs == nil {
		return 0, ErrUnknownCase
	}
	if cs.state != PhaseOpen || len(cs.rounds) > 0 {
		return 0, ErrWrongPhase
	}
	refund := cs.reward
	c.escrow -= refund
	cs.reward = 0
	cs.state = PhaseCancelled
	return refund, nil
}

// Draw seats the jurors of the next round, only in a block after the case
// or appeal was created (CaseInfo.DrawFrom). The seed is the delayed
// entropy pool, the case, the round and the block time, all of which are
// public or predictable, so whoever chooses when to call it has some
// influence: the realm decides who may. With too few eligible jurors it
// returns ErrNotEnoughJurors and changes nothing.
func (c *Court) Draw(id uint64) error { return c.draw(id, "", nil) }

// DrawWithSecret is Draw with a secret mixed into the seed, so that nobody
// without the secret can predict the jury. The realm must make sure the
// secret was fixed before the case existed, for example by checking it
// against a hash chain (see SecretHash); the Court only mixes it in.
func (c *Court) DrawWithSecret(id uint64, secret string) error {
	if secret == "" {
		return ErrInvalidSecret
	}
	return c.draw(id, secret, nil)
}

// MaxAllowed bounds the list passed to DrawAmong and AppealAmong.
const MaxAllowed = 255

// DrawAmong is DrawWithSecret for a restricted case: only jurors in allowed
// (and otherwise eligible) can be drawn. The list is the caller's to keep
// honest, for example the holders of an expert badge.
func (c *Court) DrawAmong(id uint64, secret string, allowed []address) error {
	if secret == "" {
		return ErrInvalidSecret
	}
	if len(allowed) > MaxAllowed {
		return ErrTooManyAllowed
	}
	return c.draw(id, secret, &allowed)
}

// EligibleCount returns how many jurors could be drawn for the case's next
// round, given allowed for a restricted case (ignored otherwise).
func (c *Court) EligibleCount(id uint64, allowed []address) (int, error) {
	cs := c.getCase(id)
	if cs == nil {
		return 0, ErrUnknownCase
	}
	return len(c.eligibleIn(cs, allowedSet(cs, &allowed))), nil
}

// RoundSizeOf returns the size of the case's next round, or of its first
// round when none has been drawn.
func (c *Court) RoundSizeOf(id uint64) (int, error) {
	cs := c.getCase(id)
	if cs == nil {
		return 0, ErrUnknownCase
	}
	return roundSizeFrom(cs.size, len(cs.rounds)), nil
}

func (c *Court) draw(id uint64, secret string, allowed *[]address) error {
	cs := c.getCase(id)
	if cs == nil {
		return ErrUnknownCase
	}
	if cs.state != PhaseOpen {
		return ErrWrongPhase
	}
	now := runtime.ChainHeight()
	if now <= cs.drawAfter {
		return ErrTooEarly
	}
	if cs.restricted && allowed == nil {
		return ErrExpertsRequired
	}
	ri := len(cs.rounds)
	size := roundSizeFrom(cs.size, ri)
	cands := c.eligibleIn(cs, allowedSet(cs, allowed))
	if len(cands) < size {
		return ErrNotEnoughJurors
	}
	seed := drawSeed(c.drawPool(now), cs.id, ri, time.Now().UnixNano())
	if secret != "" {
		seed = secretSeed(seed, secret)
	}
	chosen := weightedSample(seed, cands, size)

	r := &round{
		drawnAt:   now,
		commitEnd: now + c.cfg.CommitBlocks,
		revealEnd: now + c.cfg.CommitBlocks + c.cfg.RevealBlocks,
	}
	for _, addr := range chosen {
		j := c.getJuror(addr)
		j.locked += c.cfg.LockAmount
		j.active = append(j.active, cs.id)
		j.stats.Seats++
		r.seats = append(r.seats, &seat{juror: addr})
	}
	cs.rounds = append(cs.rounds, r)
	cs.state = PhaseCommit
	c.mix([]byte("drawn"), seed)
	return nil
}

// Commit records a juror's hidden vote: commitment must be
// CommitHash(vote, salt, juror), as 64 hex characters.
func (c *Court) Commit(id uint64, addr address, commitment string) error {
	cs := c.getCase(id)
	if cs == nil {
		return ErrUnknownCase
	}
	now := runtime.ChainHeight()
	if cs.state != PhaseCommit || commitOver(cs.current(), now) {
		return ErrWrongPhase
	}
	h, ok := decodeHash(commitment)
	if !ok {
		return ErrInvalidCommitment
	}
	s := cs.current().seatOf(addr)
	if s == nil {
		return ErrNotSeated
	}
	if s.committed {
		return ErrAlreadyCommitted
	}
	s.committed = true
	s.commit = h
	return nil
}

// Reveal opens a juror's committed vote: an option, or VoteAbstain when the
// rules allow it. The salt is mixed into the entropy pool.
func (c *Court) Reveal(id uint64, addr address, vote int, salt string) error {
	cs := c.getCase(id)
	if cs == nil {
		return ErrUnknownCase
	}
	now := runtime.ChainHeight()
	r := cs.current()
	if cs.state != PhaseCommit || !commitOver(r, now) || now > r.revealEnd {
		return ErrWrongPhase
	}
	s := r.seatOf(addr)
	if s == nil {
		return ErrNotSeated
	}
	if !s.committed {
		return ErrNotCommitted
	}
	if s.vote != 0 {
		return ErrAlreadyRevealed
	}
	abstain := vote == VoteAbstain && c.cfg.AllowAbstain
	if !abstain && (vote < 1 || vote > cs.options) {
		return ErrInvalidVote
	}
	if len(salt) < minSaltLen || len(salt) > maxSaltLen {
		return ErrInvalidSalt
	}
	want := CommitHash(vote, salt, addr)
	if want != hexString(s.commit) {
		return ErrHashMismatch
	}
	s.vote = vote
	s.commit = nil
	c.mix([]byte("reveal"), []byte(addr.String()), []byte(salt))
	return nil
}

// AppealFee returns the fee for appealing the case's current round.
func (c *Court) AppealFee(id uint64) (int64, error) {
	cs := c.getCase(id)
	if cs == nil {
		return 0, ErrUnknownCase
	}
	return c.cfg.AppealFeePerJuror * int64(roundSizeFrom(cs.size, len(cs.rounds))), nil
}

// Appeal starts a new, larger round. paid must equal AppealFee exactly and
// must already have been received. It fails, changing nothing, if there
// are not enough eligible jurors right now.
func (c *Court) Appeal(id uint64, appellant address, paid int64) error {
	return c.appeal(id, appellant, paid, nil)
}

// AppealAmong is Appeal for a restricted case; allowed is the list the
// appeal round's jurors must come from.
func (c *Court) AppealAmong(id uint64, appellant address, paid int64, allowed []address) error {
	if len(allowed) > MaxAllowed {
		return ErrTooManyAllowed
	}
	return c.appeal(id, appellant, paid, &allowed)
}

func (c *Court) appeal(id uint64, appellant address, paid int64, allowed *[]address) error {
	cs := c.getCase(id)
	if cs == nil {
		return ErrUnknownCase
	}
	if !appellant.IsValid() {
		return ErrInvalidAddress
	}
	now := runtime.ChainHeight()
	if cs.state != PhaseAppeal || now > cs.current().appealEnd {
		return ErrWrongPhase
	}
	if len(cs.rounds) >= c.cfg.MaxRounds {
		return ErrNoMoreAppeals
	}
	r := cs.current()
	if r.fee > 0 || r.appellant.IsValid() {
		return ErrAlreadyAppealed
	}
	fee, _ := c.AppealFee(id)
	if paid != fee {
		return ErrWrongFee
	}
	if cs.restricted && allowed == nil {
		return ErrExpertsRequired
	}
	if len(c.eligibleIn(cs, allowedSet(cs, allowed))) < roundSizeFrom(cs.size, len(cs.rounds)) {
		return ErrNotEnoughJurors
	}
	r.appellant = appellant
	r.fee = paid
	cs.fees += paid
	c.escrow += paid
	cs.state = PhaseOpen
	cs.drawAfter = now
	cs.drawDeadline = now + c.cfg.DrawBlocks
	return nil
}

// Treasury returns the undistributed balance (pots of cases where no juror
// was coherent).
func (c *Court) Treasury() int64 { return c.treasury }

// TakeTreasury removes amount from the treasury; the caller then sends or
// reuses the coins (for example as a reward for new cases).
func (c *Court) TakeTreasury(amount int64) error {
	if amount < 1 {
		return ErrInvalidAmount
	}
	if amount > c.treasury {
		return ErrInsufficientFunds
	}
	c.treasury -= amount
	return nil
}

// ---- helpers ----

// freshen records that amount of j's stake only counts in draws after the
// activation delay.
func (c *Court) freshen(j *juror, amount int64) {
	now := runtime.ChainHeight()
	if now >= j.freshAt {
		j.fresh = 0
	}
	j.fresh += amount
	j.freshAt = now + c.cfg.ActivationBlocks
}

// emptied takes a juror with no stake left out of the draw pool.
func (c *Court) emptied(addr address, j *juror) {
	j.fresh, j.freshAt, j.out, j.outAt = 0, 0, 0, 0
	c.staked.Remove(addr.String())
}

// weight is the free stake of j that counts in a draw at height now.
func weight(j *juror, now int64) int64 {
	w := j.stake - j.locked
	if now < j.freshAt {
		w -= j.fresh
	}
	if j.out > 0 && now >= j.outAt {
		w -= j.out
	}
	if w < 0 {
		return 0
	}
	return w
}

func (c *Court) getJuror(addr address) *juror {
	v := c.jurors.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*juror)
}

func (c *Court) getCase(id uint64) *caseData {
	v := c.cases.Get(caseKey(id))
	if v == nil {
		return nil
	}
	return v.(*caseData)
}

func (cs *caseData) current() *round {
	if len(cs.rounds) == 0 {
		return nil
	}
	return cs.rounds[len(cs.rounds)-1]
}

func (r *round) seatOf(addr address) *seat {
	for _, s := range r.seats {
		if s.juror == addr {
			return s
		}
	}
	return nil
}

func allCommitted(r *round) bool {
	for _, s := range r.seats {
		if !s.committed {
			return false
		}
	}
	return true
}

// commitOver: the commit deadline passed, or every juror has committed.
func commitOver(r *round, now int64) bool {
	return now > r.commitEnd || allCommitted(r)
}

// revealOver: the reveal deadline passed, or the commit phase is over and
// every juror who committed has revealed.
func revealOver(r *round, now int64) bool {
	if now > r.revealEnd {
		return true
	}
	if !commitOver(r, now) {
		return false
	}
	for _, s := range r.seats {
		if s.committed && s.vote == 0 {
			return false
		}
	}
	return true
}

// caseKey zero-pads ids so the tree iterates in numeric order.
func caseKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

// SetBarred suspends (true) or reinstates (false) a juror: a barred juror is
// never drawn onto a new round. Seats already held are unaffected and the
// stake stays withdrawable.
func (c *Court) SetBarred(addr address, barred bool) error {
	if !addr.IsValid() {
		return ErrInvalidAddress
	}
	if c.barred == nil {
		c.barred = avl.NewTree()
	}
	if barred {
		c.barred.Set(addr.String(), true)
	} else {
		c.barred.Remove(addr.String())
	}
	return nil
}

// IsBarred reports whether addr is suspended.
func (c *Court) IsBarred(addr address) bool {
	return c.barred != nil && c.barred.Has(addr.String())
}
