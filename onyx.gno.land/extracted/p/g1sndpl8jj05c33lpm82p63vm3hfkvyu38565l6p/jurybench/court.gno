// Package jurybench is a THROWAWAY gas-test copy of package jury, which is a reusable, stake-weighted jury for Gno realms.
//
// A realm creates one *Court with NewCourt, stores it in an UNEXPORTED
// package variable, and wraps each method in its own crossing function:
// the realm checks the caller (cur.Previous().Address()), moves the real
// coins (OriginSend in, a RealmSend banker out) and passes plain values
// here. The Court only keeps the books, in integers.
//
// Case lifecycle:
//
//	Open --Draw--> Commit --> Reveal --Advance--> Appeal --Advance--> Final
//	  ^                                              |
//	  +------------------- Appeal -------------------+
//
//   - Draw picks jurors at random, weighted by free stake, in a later block
//     than the case (or appeal) was created, and locks LockAmount each.
//   - Commit: each juror submits CommitHash(vote, salt, juror).
//   - Reveal: each juror submits vote and salt; the hash must match.
//   - Advance tallies a round when its reveal phase is over. The option
//     with strictly the most votes wins; a tie or no votes means "no
//     majority" (ruling 0).
//   - Appeal (paid, during the appeal window) starts a new round with
//     2n+1 jurors who did not sit in earlier rounds of the case.
//   - Advance after the appeal window (or after the last round) finalizes:
//     the ruling is the last round's winner. Jurors (from every round)
//     who voted for it share the pot equally; jurors who voted otherwise
//     or did not reveal lose PenaltyBps of their locked amount into the
//     pot. If the ruling is 0, revealed jurors neither win nor lose and
//     the pot goes to the treasury. Integer division remainders are paid
//     one unit at a time to the first coherent jurors, so nothing is lost.
//
// Randomness: there is no randomness source on gno.land. The Court keeps a
// public rolling entropy pool, mixed with sha256 on every Join (a hash each
// juror commits), every Reveal (the juror's salt, fixed at commit time)
// and every Draw. A draw uses sha256(pool, case id, round, block time).
// The block time is not known when someone prepares an earlier input, but
// on gno.land it has whole-second precision, so it can be guessed. This is
// weak randomness: a realm should restrict who may call Draw and read the
// README section "How jurors are chosen and how it could be gamed".
//
// Unaudited. Test coins only.
package jurybench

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
	cfg        Config
	jurors     *avl.Tree // address string -> *juror, every record
	staked     *avl.Tree // address string -> *juror, those with stake > 0
	cases      *avl.Tree // zero-padded case id -> *caseData
	nextID     uint64
	pool       []byte // 32-byte rolling entropy pool (public)

	totalStake int64 // sum of all juror stakes, locked included
	escrow     int64 // rewards and appeal fees of unfinished cases
	treasury   int64 // undistributed pots of cases with no coherent juror
}

type juror struct {
	stake  int64
	locked int64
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
}

// NewCourt returns an empty Court with the given rules.
func NewCourt(cfg Config) (*Court, error) {
	if err := cfg.Validate(); err != nil {
		return nil, err
	}
	return &Court{
		cfg:    cfg,
		jurors: avl.NewTree(),
		staked: avl.NewTree(),
		cases:  avl.NewTree(),
		pool:   hashParts([]byte("gno.land/p/nym-rubric001/jury/v0 entropy pool")),
	}, nil
}

// ---- Jurors ----

// Join registers addr as a juror with an initial stake of amount, which the
// caller must already have received. entropy is a 64-hex-character sha256
// of a secret the juror chose; it is mixed into the entropy pool so that
// early draws do not depend only on public data.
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
	c.jurors.Set(addr.String(), j)
	c.staked.Set(addr.String(), j)
	c.totalStake += amount
	c.mix([]byte("join"), []byte(addr.String()), e)
	return nil
}

// AddStake adds amount (already received) to a registered juror's stake.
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
	return nil
}

// Withdraw removes amount from a juror's free (unlocked) stake. The caller
// must then send amount to the juror. What remains must be 0 or at least
// MinStake. At zero stake the juror leaves the pool and frees its slot; the
// record is kept if the juror ever sat on a jury, and deleted otherwise.
func (c *Court) Withdraw(addr address, amount int64) error {
	j := c.getJuror(addr)
	if j == nil {
		return ErrUnknownJuror
	}
	if amount < 1 {
		return ErrInvalidAmount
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
	if left == 0 {
		c.staked.Remove(addr.String())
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
	if options < 2 || options > c.cfg.MaxOptions {
		return 0, ErrInvalidOptions
	}
	if reward < 0 || reward > MaxAmount {
		return 0, ErrInvalidAmount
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
	}
	c.cases.Set(caseKey(cs.id), cs)
	c.escrow += reward
	return cs.id, nil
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
// or appeal was created (CaseInfo.DrawFrom). The block time is part of the
// seed, so whoever chooses when to call it has some influence: the realm
// decides who may. With too few eligible jurors it returns
// ErrNotEnoughJurors and changes nothing.
func (c *Court) Draw(id uint64) error {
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
	ri := len(cs.rounds)
	size := c.cfg.RoundSize(ri)
	cands := c.eligible(cs)
	if len(cands) < size {
		return ErrNotEnoughJurors
	}
	seed := drawSeed(c.pool, cs.id, ri, time.Now().UnixNano())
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

// Reveal opens a juror's committed vote. The salt is mixed into the
// entropy pool.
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
	if vote < 1 || vote > cs.options {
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
	return c.cfg.AppealFeePerJuror * int64(c.cfg.RoundSize(len(cs.rounds))), nil
}

// Appeal starts a new, larger round. paid must equal AppealFee exactly and
// must already have been received. It fails, changing nothing, if there
// are not enough eligible jurors right now.
func (c *Court) Appeal(id uint64, appellant address, paid int64) error {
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
	if len(c.eligible(cs)) < c.cfg.RoundSize(len(cs.rounds)) {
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
