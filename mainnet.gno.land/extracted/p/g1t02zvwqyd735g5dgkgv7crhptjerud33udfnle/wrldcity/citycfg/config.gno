// Package citycfg holds every number of the city game in one place.
//
// Two kinds of values live here:
//
//   - Fixed rules (epoch length, time-sanity limits, the destination hash
//     inputs, package paths). These never change after deploy.
//   - Starting values for the economy (job pay, caps, licence, upgrade and car
//     prices). The city realm copies them into its own state at deploy, and
//     the admin can change them later with city.SetParam, within the sanity
//     limits below. Every change is logged.
//
// Deployed /p/ packages are immutable: changing a fixed rule here means
// redeploying (scripts/deploy.ps1).
package citycfg

// Package paths. The deploy script rewrites "dev" to the deployer's g1 address.
const (
	CreditsPath = "gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/credits"
	CarsPath    = "gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/cars"
	MarketPath  = "gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/market"
	CityPath    = "gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/city"
)

// Admin is the first admin, the deployer: the only wallet allowed to add car
// models and change economy parameters. The deploy script replaces it with the
// deployer's address. Locally it is the gnodev test key "devkey". The role can
// be handed over later (cars.ProposeAdmin), so realms ask cars.Admin().
const Admin = "g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle"

// ---------------------------------------------------------------------------
// Fixed rules (not tunable after deploy)

// Time rules, in seconds, measured with the chain's block time.
const (
	EpochSeconds int64 = 1800 // 30-minute epochs

	// A run must be submitted at most this long after its endTime. Covers a
	// wallet approval pop-up (at least 2 minutes) plus block time.
	MaxSubmitDelay int64 = 300

	// Option B (late runs): a run whose start epoch is the previous epoch is
	// still accepted if submitted at most this long after its startTime.
	LateRunWindow int64 = 900

	// Average speed above this is rejected. 90 m/s is about 324 km/h: generous
	// on purpose so honest players are never rejected, even in a supercar.
	MaxSpeedMps int64 = 90
)

// TreeFanout is how many entries one node of the B+ trees in
// r/city and r/cars holds. Bigger nodes
// store a little less in total, but the player whose entry splits a full node
// pays the storage deposit of the new one, so small nodes keep that bill low.
const TreeFanout = 8

// Job ids.
const (
	JobBread = "bread"
	JobTaxi  = "taxi"
	JobVIP   = "vip"
)

// Licence ids.
const (
	LicenceTaxi = "taxi"
)

// Fixed per-job rules: number of destinations and time minimums.
const (
	BreadMinSeconds int64 = 30
	TaxiMinSeconds  int64 = 30
	VIPMinSeconds   int64 = 30
)

// Placeholder road distances in metres from the job's start point to each
// destination. The destination count of a job is the length of its table.
// Replace with real distances from the Unity map later (requires redeploy).
// Functions return a fresh slice each call, so callers cannot change them.
func BreadDistances() []int64 { return []int64{400, 550, 700, 850, 1000, 1200, 1400, 1600} }
func TaxiDistances() []int64  { return []int64{800, 1100, 1400, 1800, 2200, 2600} }
func VIPDistances() []int64   { return []int64{1500, 2000, 2500, 3000, 3500, 4000} }

// Car models.
const (
	ModelVan      = "van"
	ModelHatch    = "hatch"
	ModelMuscle   = "muscle"
	ModelSupercar = "supercar"

	StarterModel = ModelVan
)

// Registration name rules.
const (
	NameMinLen = 3
	NameMaxLen = 16
)

// Market and display.
const (
	MaxListingsPage = 50
	RecentEvents    = 20
)

// ---------------------------------------------------------------------------
// Starting values for the economy (tunable by the admin through city.SetParam)

// Bread delivery: starter job, no licence. Bodies: van, hatch.
const (
	BreadBase    int64 = 100 // pay per run when the job is "typically" busy
	BreadTypical int64 = 3   // unique workers last epoch that count as typical
	BreadFloor   int64 = 40  // never pay less
	BreadCeiling int64 = 200 // never pay more
	BreadCap     int64 = 6   // runs per wallet per epoch
)

// Taxi fare: taxi licence. Bodies: hatch, muscle.
const (
	TaxiBase    int64 = 220
	TaxiTypical int64 = 3
	TaxiFloor   int64 = 90
	TaxiCeiling int64 = 450
	TaxiCap     int64 = 4
)

// VIP fare (stretch): taxi licence and premium seating. Bodies: muscle, supercar.
const (
	VIPBase    int64 = 400
	VIPTypical int64 = 2
	VIPFloor   int64 = 200
	VIPCeiling int64 = 800
	VIPCap     int64 = 3
)

// Prices in credits.
const (
	TaxiLicencePrice int64 = 300

	VanPrice      int64 = 300
	HatchPrice    int64 = 600
	MusclePrice   int64 = 2500
	SupercarPrice int64 = 8000

	UpgradeCostToC int64 = 400
	UpgradeCostToB int64 = 1200
	UpgradeCostToA int64 = 3500
)

// Sanity limits for city.SetParam. A change outside these is rejected.
const (
	MaxPay       int64 = 10_000    // job base, floor and ceiling
	MaxTypical   int64 = 1_000     // typical workers (minimum 1)
	MaxCap       int64 = 50        // runs per epoch (minimum 1)
	MaxPrice     int64 = 1_000_000 // licence, upgrade, car and listing prices
	MinPrice     int64 = 1
	MaxListPrice       = MaxPrice

	// A player may ask at most this many times the city price of the car's
	// model. 4 leaves room for a profit on a fully upgraded car (a hatch costs
	// 600 and upgrading it 1200; its ceiling is 2400).
	MaxListMultiple int64 = 4
)
