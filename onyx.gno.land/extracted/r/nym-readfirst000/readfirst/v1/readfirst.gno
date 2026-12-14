// Package readfirst is a review market for gno.land packages.
//
// gnoweb shows "Community realm. Read the code before you interact or
// send coins." on every package outside its -trusted-paths list. Readfirst
// pays staked Gno developers to read that code: a requester funds a review,
// three reviewers drawn at random answer a 16-point checklist in
// commit-reveal, and a path that two of them clear with the same code hash
// enters a list in gnoweb's own -trusted-paths format. Anyone can challenge
// a clearance; a jury drawn from the other reviewers decides, and the
// reviewers who cleared a broken package lose part of their stake.
package readfirst

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-readfirst000/review/v0"
)

const denom = "ugnot"

// realmPath is this realm's path without the domain, set at init so the
// same code serves any version path.
var realmPath string

// Params are fixed per network. There is no admin and no setter.
type Params struct {
	MinStake       int64 // ugnot a reviewer must keep staked to be drawn
	MinFee         int64 // ugnot a review request must hold before its draw
	ChallengeBond  int64 // ugnot a challenger locks
	Seats          int   // reviewers or jurors per round
	Quorum         int   // matching reveals needed to decide
	MaxActiveSeats int   // open rounds one reviewer can sit in at once
	DrawDelay      time.Duration
	CommitWindow   time.Duration
	RevealWindow   time.Duration
	Liability      time.Duration // how long clearers answer for a clearance with their stake
	UnbondPeriod   time.Duration
	ProtocolBps    int64 // share of review fees kept by the protocol
	JuryFeeBps     int64 // share of a challenge bond paid to the jury
	MissBps        int64 // stake share lost by a seat that does not commit or reveal
	SlashBps       int64 // stake share lost by each clearer of a revoked package
}

const gnot = 1_000_000

// Network returns the parameters of the chain this realm runs on.
func Network() Params {
	switch runtime.ChainID() {
	case "gnoland-1":
		return Params{
			MinStake: 50 * gnot, MinFee: 10 * gnot, ChallengeBond: 10 * gnot,
			Seats: 3, Quorum: 2, MaxActiveSeats: 5,
			DrawDelay: time.Hour, CommitWindow: 24 * time.Hour, RevealWindow: 12 * time.Hour,
			Liability: 30 * 24 * time.Hour, UnbondPeriod: 37 * 24 * time.Hour,
			ProtocolBps: 500, JuryFeeBps: 1000, MissBps: 500, SlashBps: 5000,
		}
	case "onyx-1":
		return Params{
			MinStake: 5 * gnot, MinFee: 2 * gnot, ChallengeBond: 2 * gnot,
			Seats: 3, Quorum: 2, MaxActiveSeats: 5,
			DrawDelay: time.Minute, CommitWindow: 30 * time.Minute, RevealWindow: 30 * time.Minute,
			Liability: 2 * 24 * time.Hour, UnbondPeriod: 3 * 24 * time.Hour,
			ProtocolBps: 500, JuryFeeBps: 1000, MissBps: 500, SlashBps: 5000,
		}
	default: // gnodev, gno test, local chains
		return Params{
			MinStake: 1000, MinFee: 300, ChallengeBond: 200,
			Seats: 3, Quorum: 2, MaxActiveSeats: 5,
			DrawDelay: 0, CommitWindow: time.Hour, RevealWindow: time.Hour,
			Liability: 24 * time.Hour, UnbondPeriod: 48 * time.Hour,
			ProtocolBps: 500, JuryFeeBps: 1000, MissBps: 500, SlashBps: 5000,
		}
	}
}

// Status is where a package path stands.
type Status int

const (
	StatusNone       Status = iota
	StatusRequested         // funded, waiting for its draw
	StatusInReview          // reviewers drawn
	StatusCleared           // in the trusted list
	StatusConcerns          // reviewed, findings published, not trusted
	StatusInvalid           // not reviewable (missing, private, not live)
	StatusChallenged        // cleared, but suspended while a jury decides
	StatusRevoked           // a jury upheld a challenge
)

var statusNames = []string{"not reviewed", "requested", "in review", "cleared", "concerns", "invalid", "challenged", "revoked"}

func (s Status) String() string { return statusNames[s] }

// Record is what Readfirst knows about one package path.
type Record struct {
	Path        string
	Status      Status
	RequestID   uint64 // latest review request
	ChallengeID uint64 // latest challenge, 0 if none
	CodeHash    string // hash of the code the reviewers agreed on
	ClearedAt   time.Time
	LiableUntil time.Time
	Clearers    []address
}

var (
	reviewers  avl.Tree // address -> *Reviewer
	records    avl.Tree // package path -> *Record
	requests   avl.Tree // padded id -> *Request
	challenges avl.Tree // padded id -> *Challenge
	claimable  avl.Tree // address -> int64 ugnot

	lastRequestID   uint64
	lastChallengeID uint64
	entropy         string // running hash of every commit and reveal
	treasury        address
	activity        []string // latest events, newest last

	// Totals shown on the home page.
	totalStaked    int64 // stake plus unbonding, all reviewers
	totalPaid      int64 // to reviewers and jurors
	totalDeposited int64 // every ugnot received
	totalClaimed   int64 // every ugnot sent out
	totalSlashed   int64
	totalProtocol  int64
)

func init(cur realm) {
	realmPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	treasury = cur.Previous().Address()
	entropy = mix("readfirst/v0", runtime.ChainID())
}

// --- coins --------------------------------------------------------------

// sent returns the ugnot attached to a direct user call. Coins only reach
// this realm through MsgCall, so payable functions refuse MsgRun and
// realm-to-realm calls.
func sent(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payable functions accept direct user calls only")
	}
	coins := unsafe.OriginSend()
	for _, c := range coins {
		if c.Denom != denom {
			panic("only ugnot is accepted")
		}
	}
	return coins.AmountOf(denom)
}

// noCoins refuses ugnot sent along with a function that does not take
// any, so no coin can land in the realm without an owner.
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function takes no coins")
	}
}

func credit(addr address, amount int64) {
	if amount <= 0 {
		return
	}
	claimable.Set(addr.String(), Claimable(addr)+amount)
}

// Claimable returns the ugnot an address can withdraw with Claim.
func Claimable(addr address) int64 {
	v := claimable.Get(addr.String())
	ok := v != nil
	if !ok {
		return 0
	}
	return v.(int64)
}

// Claim sends the caller every ugnot credited to it: review fees, jury
// fees, refunds, withdrawn stake and challenge rewards.
func Claim(cur realm) {
	noCoins(cur)
	caller := cur.Previous().Address()
	amount := Claimable(caller)
	if amount == 0 {
		panic("nothing to claim")
	}
	claimable.Remove(caller.String())
	totalClaimed += amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), caller, chain.Coins{{denom, amount}})
	chain.Emit("Claimed", "addr", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// split pays pool equally to addrs; the remainder goes to the treasury.
func split(pool int64, addrs []address) {
	if len(addrs) == 0 {
		credit(treasury, pool)
		totalProtocol += pool
		return
	}
	share := pool / int64(len(addrs))
	for _, a := range addrs {
		credit(a, share)
		totalPaid += share
		if r := getReviewer(a); r != nil {
			r.Earned += share
		}
	}
	rest := pool - share*int64(len(addrs))
	credit(treasury, rest)
	totalProtocol += rest
}

// --- randomness ---------------------------------------------------------

func mix(parts ...string) string {
	sum := sha256.Sum256([]byte(strings.Join(parts, "\x1f")))
	return hex.EncodeToString(sum[:])
}

// seed mixes the running entropy (every commit and reveal so far) with the
// round's identity and the block height of the draw. Draws are open to
// anyone once DrawDelay has passed, so a requester cannot hold one back.
func seed(kind string, id uint64) []byte {
	s := mix(entropy, kind, strconv.FormatUint(id, 10), strconv.FormatInt(runtime.ChainHeight(), 10), time.Now().String())
	entropy = mix(entropy, "draw", s)
	b, _ := hex.DecodeString(s)
	return b
}

// --- helpers ------------------------------------------------------------

func pad(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func getRecord(path string) *Record {
	v := records.Get(path)
	ok := v != nil
	if !ok {
		return nil
	}
	return v.(*Record)
}

func log(msg string) {
	activity = append(activity, time.Now().UTC().Format("2006-01-02 15:04")+" "+msg)
	if len(activity) > 30 {
		activity = activity[len(activity)-30:]
	}
}

func contains(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

// eligible lists reviewers that can be drawn, in address order.
// ponytail: walks every reviewer; index active reviewers if the pool grows past a few thousand.
func eligible(exclude []address) []address {
	p := Network()
	var out []address
	reviewers.Iterate("", "", func(_ string, v any) bool {
		r := v.(*Reviewer)
		if r.Stake >= p.MinStake && r.ActiveSeats < p.MaxActiveSeats && !contains(exclude, r.Addr) {
			out = append(out, r.Addr)
		}
		return false
	})
	return out
}

// namespaceOwner returns the address of a g1 namespace, the deployer of
// every package under it.
func namespaceOwner(path string) address {
	ns := review.Namespace(path)
	if strings.HasPrefix(ns, "g1") && address(ns).IsValid() {
		return address(ns)
	}
	return ""
}

// --- public readers (non-crossing: any realm can call them) -------------

// IsCleared reports whether a package path is in the trusted list.
func IsCleared(path string) bool {
	r := getRecord(path)
	return r != nil && r.Status == StatusCleared
}

// StatusOf returns the status name of a package path.
func StatusOf(path string) string {
	r := getRecord(path)
	if r == nil {
		return StatusNone.String()
	}
	return r.Status.String()
}

// ClearedCodeHash returns the code hash the clearers agreed on, or "".
func ClearedCodeHash(path string) string {
	r := getRecord(path)
	if r == nil || r.Status != StatusCleared {
		return ""
	}
	return r.CodeHash
}

// TrustedPaths returns the cleared packages as gnoweb -trusted-paths
// entries, comma separated, in path order.
func TrustedPaths() string {
	var entries []string
	records.Iterate("", "", func(path string, v any) bool {
		if v.(*Record).Status == StatusCleared {
			e, err := review.TrustedEntry(path)
			if err == nil {
				entries = append(entries, e)
			}
		}
		return false
	})
	return strings.Join(entries, ",")
}

// Held returns the ugnot this realm should hold: every deposit less every
// claim. The bank balance of the realm address can only be higher, by
// coins sent to it outside Readfirst's functions.
func Held() int64 { return totalDeposited - totalClaimed }

// Owed returns the ugnot owed to someone: stakes, claimable balances,
// open review fees and open challenge bonds. Held and Owed are always
// equal; the tests check it after every scenario.
func Owed() int64 {
	total := totalStaked
	claimable.Iterate("", "", func(_ string, v any) bool {
		total += v.(int64)
		return false
	})
	requests.Iterate("", "", func(_ string, v any) bool {
		if r := v.(*Request); !r.Closed {
			total += r.Funds
		}
		return false
	})
	challenges.Iterate("", "", func(_ string, v any) bool {
		if c := v.(*Challenge); !c.Closed {
			total += c.Bond
		}
		return false
	})
	return total
}

// ReviewSeats returns the addresses drawn for a review, comma separated.
func ReviewSeats(id uint64) string {
	v := requests.Get(pad(id))
	if v == nil || v.(*Request).Round == nil {
		return ""
	}
	return seatList(v.(*Request).Round)
}

// JurySeats returns the addresses drawn for a challenge jury.
func JurySeats(id uint64) string {
	v := challenges.Get(pad(id))
	if v == nil || v.(*Challenge).Round == nil {
		return ""
	}
	return seatList(v.(*Challenge).Round)
}

func seatList(r *round) string {
	out := make([]string, len(r.Seats))
	for i, s := range r.Seats {
		out[i] = s.Addr.String()
	}
	return strings.Join(out, ",")
}
