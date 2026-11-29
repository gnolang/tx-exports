// Package neonlib holds the pure, stateless game rules of Neon District:
// the city map, job table, odds and cooldown maths, wanted-level decay,
// turf yield, car generation and a deterministic pseudo-random generator.
//
// Everything here is side-effect free so it can be unit tested in isolation
// and reused by other realms (e.g. a future "racing" realm).
package neonlib

import (
	"crypto/sha256"
	"strconv"
)

// ---------------------------------------------------------------------------
// City map
// ---------------------------------------------------------------------------

// Grid is the width/height of the square city map.
const Grid = 6

// NumDistricts is the number of districts (Grid*Grid).
const NumDistricts = Grid * Grid

var names = [NumDistricts]string{
	"Chrome Bay", "Neon Pier", "Saltwire Docks", "Glasshouse", "Skyline Heights", "Vapor Marina",
	"Kowloon Steps", "Pixel Market", "Redlight Row", "Circuit Park", "Satellite Hill", "Echo Harbor",
	"Rustbelt Yards", "Midnight Plaza", "Hologram Ave", "Synth Central", "Velvet Strip", "Gridlock Junction",
	"Ironworks", "Static Gardens", "Arcade Quarter", "Quantum Square", "Cobalt Heights", "Lantern Bazaar",
	"Ghost Rail", "Sodium Flats", "Overdrive Lot", "Neural District", "Ozone Terrace", "Laser Lanes",
	"Smog Basin", "Copper Canal", "Blackout Blocks", "Mirage Mall", "Turbine Point", "Fluxport",
}

// ValidDistrict reports whether id is a district on the map.
func ValidDistrict(id int) bool { return id >= 0 && id < NumDistricts }

// DistrictName returns the display name of a district.
func DistrictName(id int) string {
	if !ValidDistrict(id) {
		return "Nowhere"
	}
	return names[id]
}

// Tier is 3 for the 2x2 downtown core, 2 for the ring around it, 1 for the edge.
func Tier(id int) int {
	r, c := id/Grid, id%Grid
	d := abs(r*2 - (Grid - 1))
	if dc := abs(c*2 - (Grid - 1)); dc > d {
		d = dc
	}
	switch {
	case d <= 1:
		return 3
	case d <= 3:
		return 2
	default:
		return 1
	}
}

// Adjacent reports whether two districts share an edge (4-neighbourhood).
func Adjacent(a, b int) bool {
	if !ValidDistrict(a) || !ValidDistrict(b) {
		return false
	}
	ra, ca, rb, cb := a/Grid, a%Grid, b/Grid, b%Grid
	return abs(ra-rb)+abs(ca-cb) == 1
}

// Neighbors returns the up to 4 districts adjacent to id.
func Neighbors(id int) []int {
	out := []int{}
	r, c := id/Grid, id%Grid
	if r > 0 {
		out = append(out, id-Grid)
	}
	if r < Grid-1 {
		out = append(out, id+Grid)
	}
	if c > 0 {
		out = append(out, id-1)
	}
	if c < Grid-1 {
		out = append(out, id+1)
	}
	return out
}

// ClaimCost is the NEON burnt to claim an unowned district.
func ClaimCost(tier int) int64 { return int64(200 * tier) }

// AttackCost is the NEON burnt to contest an owned district.
func AttackCost(tier int) int64 { return int64(150 * tier) }

// YieldPerMinute is the NEON a district produces for its owner per minute.
func YieldPerMinute(tier int) int64 { return int64(tier * 2) }

// MaxAccrualSeconds caps uncollected yield (12h) so idle turf cannot hoard.
const MaxAccrualSeconds = 12 * 3600

// Yield returns the NEON accrued by a district of the given tier over elapsed seconds.
func Yield(tier int, elapsed int64) int64 {
	if elapsed <= 0 {
		return 0
	}
	if elapsed > MaxAccrualSeconds {
		elapsed = MaxAccrualSeconds
	}
	return YieldPerMinute(tier) * elapsed / 60
}

// MaxDefense caps how far a district can be fortified.
const MaxDefense = 500

// AttackOdds is the % chance an attack on a district succeeds.
func AttackOdds(attackPower, defense, stars int) int {
	return Clamp(50+(attackPower-defense)/4-stars*5, 10, 85)
}

// ---------------------------------------------------------------------------
// Jobs (heists)
// ---------------------------------------------------------------------------

// Job describes one heist type.
type Job struct {
	Name     string
	Base     int   // base success %
	MinPay   int64 // NEON
	MaxPay   int64
	Heat     int   // wanted points gained on success (doubled on failure)
	Cooldown int64 // seconds, before wanted-level penalty
	NeedsCar bool
}

var jobs = []Job{
	{"Pickpocket Run", 85, 50, 120, 15, 30, false},
	{"Corner Store", 70, 150, 300, 40, 90, false},
	{"Armored Truck", 50, 500, 900, 90, 300, true},
	{"Casino Vault", 30, 1500, 3000, 160, 900, true},
}

// NumJobs is the number of heist types.
func NumJobs() int { return len(jobs) }

// GetJob returns the job with the given id; ok is false if it doesn't exist.
func GetJob(id int) (Job, bool) {
	if id < 0 || id >= len(jobs) {
		return Job{}, false
	}
	return jobs[id], true
}

// HeistOdds computes the % success chance of a job.
//   - car speed/armor add up to +20
//   - each district held by the player's crew adds +1 (max +10)
//   - each wanted star removes 8
func HeistOdds(j Job, speed, armor, crewTurf, stars int) int {
	carBonus := Clamp(speed*2+armor, 0, 20)
	turfBonus := Clamp(crewTurf, 0, 10)
	return Clamp(j.Base+carBonus+turfBonus-stars*8, 5, 95)
}

// Cooldown returns the cooldown in seconds after a job, scaled by stars (+25% per star).
func Cooldown(base int64, stars int) int64 {
	return base * int64(4+stars) / 4
}

// ---------------------------------------------------------------------------
// Wanted level ("police")
// ---------------------------------------------------------------------------

// MaxHeat caps wanted points; 100 points = 1 star, 5 stars max.
const MaxHeat = 500

// HeatDecayPerMinute is how fast the police forget about you.
const HeatDecayPerMinute = 10

// JailSeconds is how long a BUSTED player is locked out of actions.
const JailSeconds = 180

// BustStars is the wanted level at which a failed job gets you busted.
const BustStars = 4

// Stars converts wanted points to 0..5 stars.
func Stars(heat int) int {
	return Clamp(heat/100, 0, 5)
}

// DecayHeat returns the wanted points after elapsed seconds of lying low.
func DecayHeat(heat int, elapsed int64) int {
	if elapsed <= 0 {
		return heat
	}
	dec := elapsed * HeatDecayPerMinute / 60
	if dec >= int64(heat) {
		return 0
	}
	return heat - int(dec)
}

// AddHeat adds wanted points, capped at MaxHeat.
func AddHeat(heat, add int) int {
	return Clamp(heat+add, 0, MaxHeat)
}

// ---------------------------------------------------------------------------
// Cars
// ---------------------------------------------------------------------------

var models = []string{"Vortex GT", "Neon Viper", "Iron Hauler", "Ghost Coupe", "Pulse RS", "Kuro Drift", "Halo Interceptor", "Rust Bucket"}

// Car stats are 1..10.
type CarStats struct {
	Model  string
	Speed  int
	Armor  int
	Rarity string
}

// StealOdds is the % chance of successfully stealing a car.
func StealOdds(stars int) int { return Clamp(65-stars*7, 15, 65) }

// StealCooldown is the base cooldown (seconds) after a steal attempt.
const StealCooldown = 60

// CraftCost is the NEON burnt to build a car in the chop shop.
const CraftCost int64 = 800

// ScrapValue is the NEON paid for scrapping a car.
func ScrapValue(speed, armor int) int64 { return int64((speed + armor) * 20) }

// GenCar rolls a car. Crafted cars have a stat floor of 4.
func GenCar(r *Rand, crafted bool) CarStats {
	floor := 1
	if crafted {
		floor = 4
	}
	speed := floor + r.Intn(11-floor)
	armor := floor + r.Intn(11-floor)
	model := models[r.Intn(len(models))]
	return CarStats{Model: model, Speed: speed, Armor: armor, Rarity: Rarity(speed + armor)}
}

// Rarity labels a car by its stat total.
func Rarity(total int) string {
	switch {
	case total >= 18:
		return "Legendary"
	case total >= 15:
		return "Epic"
	case total >= 11:
		return "Rare"
	default:
		return "Common"
	}
}

// ---------------------------------------------------------------------------
// Deterministic pseudo-randomness
// ---------------------------------------------------------------------------

// Rand is a SHA-256 based deterministic stream.
//
// SECURITY / LIMITS: the seed is built from public chain context (height,
// block time, caller, a global nonce). Anyone can recompute it, and block
// producers can influence it. It is fine for a testnet game with no real
// value, NOT for anything with money on the line. The realm also only
// accepts rolls from direct user calls (MsgCall), so a contract or MsgRun
// script cannot roll and revert on a bad outcome.
type Rand struct {
	seed [32]byte
	ctr  uint64
}

// NewRand creates a stream from arbitrary seed material.
func NewRand(material string) *Rand {
	return &Rand{seed: sha256.Sum256([]byte(material))}
}

// Uint64 returns the next pseudo-random 64-bit value.
func (r *Rand) Uint64() uint64 {
	buf := make([]byte, 0, 40)
	buf = append(buf, r.seed[:]...)
	c := r.ctr
	for i := 0; i < 8; i++ {
		buf = append(buf, byte(c>>(8*i)))
	}
	r.ctr++
	h := sha256.Sum256(buf)
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(h[i])
	}
	return v
}

// Intn returns a value in [0, n). n must be > 0.
func (r *Rand) Intn(n int) int {
	if n <= 0 {
		panic("neonlib: Intn with n <= 0")
	}
	return int(r.Uint64() % uint64(n))
}

// Roll returns true with probability pct/100.
func (r *Rand) Roll(pct int) bool { return r.Intn(100) < pct }

// Range returns a value in [lo, hi].
func (r *Rand) Range(lo, hi int64) int64 {
	if hi <= lo {
		return lo
	}
	return lo + int64(r.Uint64()%uint64(hi-lo+1))
}

// Seed builds seed material from chain context.
func Seed(chainID string, height, unixNano int64, caller string, nonce uint64) string {
	return chainID + "|" + strconv.FormatInt(height, 10) + "|" + strconv.FormatInt(unixNano, 10) + "|" + caller + "|" + strconv.FormatUint(nonce, 10)
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// ValidName accepts 3..16 chars of letters, digits, space, '-' or '_'.
// Restricting the alphabet keeps markdown and JSON output injection-free.
func ValidName(s string) bool {
	if len(s) < 3 || len(s) > 16 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '_'
		if !ok {
			return false
		}
	}
	return s[0] != ' ' && s[len(s)-1] != ' '
}

// ValidTag accepts 2..5 upper-case letters or digits.
func ValidTag(s string) bool {
	if len(s) < 2 || len(s) > 5 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
			return false
		}
	}
	return true
}

// Clamp bounds v to [lo, hi].
func Clamp(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

func abs(v int) int {
	if v < 0 {
		return -v
	}
	return v
}
