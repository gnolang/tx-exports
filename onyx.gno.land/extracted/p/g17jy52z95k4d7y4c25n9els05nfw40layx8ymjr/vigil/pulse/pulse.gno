// Package pulse implements deterministic dead-man's switch state machines,
// exact basis-point distribution math, and succession-aware realm ownership
// for Gno.land.
//
// It is a pure package with zero external dependencies beyond the Gno standard
// library, designed to be imported by both asset vaults and arbitrary Gno realms
// that need verifiable, non-custodial key continuity.
package pulse

import (
	"crypto/bech32"
	"errors"
	"strconv"
	"strings"
)

const (
	// TotalBps is 100.00% expressed in basis points.
	TotalBps int64 = 10_000
	// MaxKeeperBps caps permissionless execution bounties at 5.00%.
	MaxKeeperBps int64 = 500
	// MaxHeirs bounds beneficiary slice size so Execute gas stays predictable.
	MaxHeirs = 8
	// MinHeartbeatSec prevents accidental instant-trigger misconfigurations (60s allows live demos).
	MinHeartbeatSec int64 = 60
	// MaxHeartbeatSec caps heartbeat intervals at 10 years.
	MaxHeartbeatSec int64 = 10 * 365 * 24 * 3600
	// MinGraceSec prevents zero-window hostile sweeps (60s allows live demos).
	MinGraceSec int64 = 60
	// MaxGraceSec caps grace periods at 1 year.
	MaxGraceSec int64 = 365 * 24 * 3600
)

// Status describes the lifecycle state of a dead-man's switch at a given Unix timestamp.
type Status uint8

const (
	StatusActive     Status = iota // Owner checked in within HeartbeatSec
	StatusSilent                   // HeartbeatSec elapsed; anyone may trigger Grace
	StatusGrace                    // Grace window running; owner CheckIn aborts immediately
	StatusExecutable               // Grace window expired; anyone may Execute and earn keeper bounty
	StatusSettled                  // Funds distributed to heirs (and keeper if configured)
	StatusCanceled                 // Owner withdrew and closed the vault before execution
)

func (s Status) String() string {
	switch s {
	case StatusActive:
		return "ACTIVE"
	case StatusSilent:
		return "SILENT"
	case StatusGrace:
		return "GRACE"
	case StatusExecutable:
		return "EXECUTABLE"
	case StatusSettled:
		return "SETTLED"
	case StatusCanceled:
		return "CANCELED"
	default:
		return "UNKNOWN"
	}
}

// Heir defines one beneficiary and their share of the post-bounty balance in basis points.
type Heir struct {
	Addr address
	Bps  int64 // 1..10000; all heirs in a Switch must sum to exactly 10000
}

// Payout is one exact transfer computed by ComputePayouts.
type Payout struct {
	To     address
	Amount int64
}

// PayoutPlan holds the exact, dust-free settlement breakdown.
// Invariant: KeeperBounty + sum(HeirPayouts[i].Amount) == TotalBalance.
type PayoutPlan struct {
	TotalBalance int64
	Keeper       address
	KeeperBounty int64
	HeirPayouts  []Payout
}

// Switch is the core dead-man's switch state machine.
type Switch struct {
	Owner            address
	Guardian         address // Optional; empty address disables guardian extension
	Heirs            []Heir
	HeartbeatSec     int64
	GraceSec         int64
	KeeperBps        int64
	LastCheckIn      int64
	GraceStartedAt   int64 // 0 when not in grace
	GraceTriggeredBy address
	GuardianUsed     bool // Guardian may extend each grace window at most once
	Settled          bool
	Canceled         bool
}

// ValidateCanonicalAddress rejects uppercase or non-canonical Bech32 spellings.
// A non-canonical address would pass IsValid() yet never match a caller's canonical address.
func ValidateCanonicalAddress(a address) error {
	if a == "" {
		return errors.New("empty address")
	}
	if a.IsValid() {
		if hrp, data, err := bech32.DecodeNoLimit(a.String()); err == nil {
			if enc, err := bech32.Encode(hrp, data); err == nil && enc == a.String() {
				return nil
			}
		}
	}
	return errors.New("invalid address: must be canonical lowercase bech32 (g1...)")
}

// ParseHeirsSpec parses a comma-separated "g1...:6000,g1...:4000" specification.
// It enforces canonical addresses, non-zero positive shares, uniqueness, and an exact sum of 10000 bps.
func ParseHeirsSpec(spec string) ([]Heir, error) {
	spec = strings.TrimSpace(spec)
	if spec == "" {
		return nil, errors.New("heirs specification cannot be empty")
	}
	parts := strings.Split(spec, ",")
	if len(parts) > MaxHeirs {
		return nil, errors.New("too many heirs: max " + strconv.Itoa(MaxHeirs))
	}

	heirs := make([]Heir, 0, len(parts))
	seen := make(map[string]bool, len(parts))
	var sum int64

	for _, raw := range parts {
		raw = strings.TrimSpace(raw)
		addrStr, bpsStr, ok := strings.Cut(raw, ":")
		if !ok {
			return nil, errors.New(`invalid heir entry: expected "g1...:bps"`)
		}
		addr := address(strings.TrimSpace(addrStr))
		if err := ValidateCanonicalAddress(addr); err != nil {
			return nil, err
		}
		if seen[addr.String()] {
			return nil, errors.New("duplicate heir address: " + addr.String())
		}
		seen[addr.String()] = true

		bps, err := strconv.ParseInt(strings.TrimSpace(bpsStr), 10, 64)
		if err != nil || bps <= 0 || bps > TotalBps {
			return nil, errors.New("heir basis points must be between 1 and 10000")
		}
		sum += bps
		heirs = append(heirs, Heir{Addr: addr, Bps: bps})
	}
	if sum != TotalBps {
		return nil, errors.New("heir shares must sum to 10000 bps (got " + strconv.FormatInt(sum, 10) + ")")
	}
	return heirs, nil
}

// NewSwitch constructs a validated Switch initialized at Unix timestamp now.
func NewSwitch(owner, guardian address, heirs []Heir, heartbeatSec, graceSec, keeperBps, now int64) (*Switch, error) {
	if err := ValidateCanonicalAddress(owner); err != nil {
		return nil, errors.New("owner: " + err.Error())
	}
	if guardian != "" {
		if err := ValidateCanonicalAddress(guardian); err != nil {
			return nil, errors.New("guardian: " + err.Error())
		}
		if guardian == owner {
			return nil, errors.New("guardian cannot be the same address as owner")
		}
	}
	if len(heirs) == 0 || len(heirs) > MaxHeirs {
		return nil, errors.New("must specify between 1 and " + strconv.Itoa(MaxHeirs) + " heirs")
	}

	seen := make(map[string]bool, len(heirs))
	var bpsSum int64
	copied := make([]Heir, len(heirs))
	for i, h := range heirs {
		if err := ValidateCanonicalAddress(h.Addr); err != nil {
			return nil, errors.New("heir: " + err.Error())
		}
		if h.Addr == owner {
			return nil, errors.New("owner cannot be listed as their own heir")
		}
		if seen[h.Addr.String()] {
			return nil, errors.New("duplicate heir address")
		}
		if h.Bps <= 0 || h.Bps > TotalBps {
			return nil, errors.New("invalid heir basis points")
		}
		seen[h.Addr.String()] = true
		bpsSum += h.Bps
		copied[i] = h
	}
	if bpsSum != TotalBps {
		return nil, errors.New("heir shares must sum to 10000 bps")
	}

	if heartbeatSec < MinHeartbeatSec || heartbeatSec > MaxHeartbeatSec {
		return nil, errors.New("heartbeat interval out of bounds")
	}
	if graceSec < MinGraceSec || graceSec > MaxGraceSec {
		return nil, errors.New("grace period out of bounds")
	}
	if keeperBps < 0 || keeperBps > MaxKeeperBps {
		return nil, errors.New("keeper bounty bps must be between 0 and 500")
	}
	if now <= 0 {
		return nil, errors.New("timestamp must be positive")
	}

	return &Switch{
		Owner:        owner,
		Guardian:     guardian,
		Heirs:        copied,
		HeartbeatSec: heartbeatSec,
		GraceSec:     graceSec,
		KeeperBps:    keeperBps,
		LastCheckIn:  now,
	}, nil
}

// EffectiveGraceSec returns the current grace duration (doubled once if the guardian extended it).
func (sw *Switch) EffectiveGraceSec() int64 {
	if sw.GuardianUsed {
		return sw.GraceSec * 2
	}
	return sw.GraceSec
}

// HeartbeatDeadline returns the Unix timestamp when the owner becomes silent.
func (sw *Switch) HeartbeatDeadline() int64 {
	return sw.LastCheckIn + sw.HeartbeatSec
}

// GraceDeadline returns the Unix timestamp when the grace period finishes (0 if not in grace).
func (sw *Switch) GraceDeadline() int64 {
	if sw.GraceStartedAt == 0 {
		return 0
	}
	return sw.GraceStartedAt + sw.EffectiveGraceSec()
}

// StatusAt computes the deterministic lifecycle status at Unix timestamp now.
func (sw *Switch) StatusAt(now int64) Status {
	if sw.Settled {
		return StatusSettled
	}
	if sw.Canceled {
		return StatusCanceled
	}
	if sw.GraceStartedAt > 0 {
		if now >= sw.GraceDeadline() {
			return StatusExecutable
		}
		return StatusGrace
	}
	if now >= sw.HeartbeatDeadline() {
		return StatusSilent
	}
	return StatusActive
}

// RemainingSec returns seconds remaining in the current countdown phase (Active or Grace).
func (sw *Switch) RemainingSec(now int64) int64 {
	switch sw.StatusAt(now) {
	case StatusActive:
		rem := sw.HeartbeatDeadline() - now
		if rem < 0 {
			return 0
		}
		return rem
	case StatusGrace:
		rem := sw.GraceDeadline() - now
		if rem < 0 {
			return 0
		}
		return rem
	default:
		return 0
	}
}

// ProgressPct returns 0..100 indicating remaining life in the active phase or remaining grace time.
func (sw *Switch) ProgressPct(now int64) int {
	st := sw.StatusAt(now)
	switch st {
	case StatusActive:
		if sw.HeartbeatSec <= 0 {
			return 0
		}
		rem := sw.RemainingSec(now)
		pct := int((rem * 100) / sw.HeartbeatSec)
		if pct > 100 {
			return 100
		}
		if pct < 0 {
			return 0
		}
		return pct
	case StatusGrace:
		eff := sw.EffectiveGraceSec()
		if eff <= 0 {
			return 0
		}
		rem := sw.RemainingSec(now)
		pct := int((rem * 100) / eff)
		if pct > 100 {
			return 100
		}
		if pct < 0 {
			return 0
		}
		return pct
	case StatusSettled:
		return 100
	default:
		return 0
	}
}

// CheckIn resets the owner's heartbeat clock and aborts any active grace period.
// Returns true if an active grace window was aborted (vetoed) by this check-in.
func (sw *Switch) CheckIn(caller address, now int64) (bool, error) {
	if caller != sw.Owner {
		return false, errors.New("only the vault owner can check in")
	}
	if sw.Settled {
		return false, errors.New("vault is already settled")
	}
	if sw.Canceled {
		return false, errors.New("vault is already canceled")
	}
	wasGrace := sw.GraceStartedAt > 0
	sw.LastCheckIn = now
	sw.GraceStartedAt = 0
	sw.GraceTriggeredBy = ""
	sw.GuardianUsed = false
	return wasGrace, nil
}

// TriggerGrace opens the mandatory challenge window once HeartbeatSec has elapsed.
// Anyone (heir or keeper) may call this permissionlessly.
func (sw *Switch) TriggerGrace(caller address, now int64) error {
	if err := ValidateCanonicalAddress(caller); err != nil {
		return err
	}
	st := sw.StatusAt(now)
	if st != StatusSilent {
		return errors.New("cannot trigger grace while vault status is " + st.String())
	}
	sw.GraceStartedAt = now
	sw.GraceTriggeredBy = caller
	sw.GuardianUsed = false
	return nil
}

// GuardianExtend lets the designated guardian double the active grace period once,
// protecting an offline or hospitalized owner from a premature sweep.
func (sw *Switch) GuardianExtend(caller address, now int64) error {
	if sw.Guardian == "" {
		return errors.New("vault has no guardian configured")
	}
	if caller != sw.Guardian {
		return errors.New("only the designated guardian can extend grace")
	}
	if sw.StatusAt(now) != StatusGrace {
		return errors.New("guardian extension is only allowed during GRACE status")
	}
	if sw.GuardianUsed {
		return errors.New("guardian extension was already used for this grace window")
	}
	sw.GuardianUsed = true
	return nil
}

// Cancel marks the switch as canceled by the owner before execution.
func (sw *Switch) Cancel(caller address) error {
	if caller != sw.Owner {
		return errors.New("only the vault owner can cancel and withdraw")
	}
	if sw.Settled {
		return errors.New("vault is already settled")
	}
	if sw.Canceled {
		return errors.New("vault is already canceled")
	}
	sw.Canceled = true
	sw.GraceStartedAt = 0
	return nil
}

// IsHeir reports whether addr is one of the vault's configured beneficiaries.
func (sw *Switch) IsHeir(addr address) bool {
	for _, h := range sw.Heirs {
		if h.Addr == addr {
			return true
		}
	}
	return false
}

// mulDivBps computes floor(amount * bps / 10000) without overflowing int64
// for any realistic token balance.
func mulDivBps(amount, bps int64) int64 {
	if amount <= 0 || bps <= 0 {
		return 0
	}
	q := amount / TotalBps
	r := amount % TotalBps
	return q*bps + (r*bps)/TotalBps
}

// ComputePayouts computes the exact, dust-free settlement plan for balance ugnot.
// Any integer-division remainder (at most len(Heirs)-1 ugnot) is awarded to the
// first heir so that KeeperBounty + sum(HeirPayouts) == balance holds strictly.
func (sw *Switch) ComputePayouts(balance int64, keeper address) (PayoutPlan, error) {
	if balance < 0 {
		return PayoutPlan{}, errors.New("balance cannot be negative")
	}
	plan := PayoutPlan{
		TotalBalance: balance,
		Keeper:       keeper,
		HeirPayouts:  make([]Payout, len(sw.Heirs)),
	}
	if balance == 0 {
		for i, h := range sw.Heirs {
			plan.HeirPayouts[i] = Payout{To: h.Addr, Amount: 0}
		}
		return plan, nil
	}

	bounty := int64(0)
	if sw.KeeperBps > 0 && keeper != "" {
		bounty = mulDivBps(balance, sw.KeeperBps)
	}
	plan.KeeperBounty = bounty

	distributable := balance - bounty
	var allocated int64
	for i, h := range sw.Heirs {
		share := mulDivBps(distributable, h.Bps)
		plan.HeirPayouts[i] = Payout{To: h.Addr, Amount: share}
		allocated += share
	}
	remainder := distributable - allocated
	if remainder > 0 && len(plan.HeirPayouts) > 0 {
		plan.HeirPayouts[0].Amount += remainder
	}
	return plan, nil
}

// Execute transitions an EXECUTABLE switch into SETTLED and returns the exact PayoutPlan.
func (sw *Switch) Execute(keeper address, balance int64, now int64) (PayoutPlan, error) {
	if err := ValidateCanonicalAddress(keeper); err != nil {
		return PayoutPlan{}, err
	}
	st := sw.StatusAt(now)
	if st != StatusExecutable {
		return PayoutPlan{}, errors.New("vault is not executable (status: " + st.String() + ")")
	}
	plan, err := sw.ComputePayouts(balance, keeper)
	if err != nil {
		return PayoutPlan{}, err
	}
	sw.Settled = true
	return plan, nil
}
