// Package cars holds every car in the city as a GRC721 NFT, plus the model
// registry that says what each kind of car is.
//
//   - A model (van, hatch, ...) fixes the body type, which decides which jobs
//     the car can do, and the tier range it can be upgraded through.
//   - A car is one instance of a model: id, model, owner, tier, and two flags
//     (transferable, listed).
//
// Players never call the write functions here directly. The city realm mints
// starter cars and promotes tiers; the market realm mints sold cars, moves
// cars between owners and sets the listed flag. Starter cars are minted
// non-transferable and can never move: Transfer refuses them, and a GRC721
// transfer hook refuses them again as a backstop.
package cars

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/grc721/v0"
)

// Body types: fixed per model, decide which jobs a car can do.
const (
	BodyVan      = "van"
	BodyHatch    = "hatch"
	BodyMuscle   = "muscle"
	BodySupercar = "supercar"
	BodyMinibus  = "minibus" // not built yet
	BodyLorry    = "lorry"   // not built yet
	BodyTruck    = "truck"   // not built yet
)

// Tiers from lowest to highest. Tier decides races and base speed in the
// client; it never changes job pay.
var tiers = []string{"D", "C", "B", "A"}

// modelRec describes one kind of car. Declared in this realm, so other realms
// cannot construct or modify one.
type modelRec struct {
	ID             string
	Body           string
	RaceEligible   bool
	PremiumSeating bool
	BaseTier       string
	MaxTier        string
	Price          int64 // city sale price in credits
}

// carRec is one NFT instance.
type carRec struct {
	ID           string
	Model        string
	Owner        address
	Tier         string
	Transferable bool
	Listed       bool
}

var (
	nft    *grc721.Token
	ledger *grc721.PrivateLedger

	models     avl.Tree // modelId -> *modelRec
	modelOrder []string // registry order, for listing
	nextID     int64    = 1

	// These two grow with every player. A B+ tree packs many entries into one
	// stored object, so each car costs its owner far less storage deposit than
	// in an avl.Tree, which stores two objects per entry.
	cars    = bptree.NewBPTreeN(cfg.TreeFanout) // carId -> *carRec
	byOwner = bptree.NewBPTreeN(cfg.TreeFanout) // owner + "/" + zero-padded carId -> nil

	// The admin of the whole game. The city realm asks Admin() too.
	admin                = address(cfg.Admin)
	pendingAdmin address // proposed next admin, "" if none
)

func init(cur realm) {
	nft, ledger = grc721.NewToken("City Cars", "CCAR", 0, cur)
	ledger.RegisterExtension(&lockHook{})

	addModel(cfg.ModelVan, BodyVan, false, false, "D", "C", cfg.VanPrice)
	addModel(cfg.ModelHatch, BodyHatch, true, false, "C", "B", cfg.HatchPrice)
	addModel(cfg.ModelMuscle, BodyMuscle, true, true, "B", "A", cfg.MusclePrice)
	addModel(cfg.ModelSupercar, BodySupercar, true, true, "A", "A", cfg.SupercarPrice)
}

// ---------------------------------------------------------------------------
// Writes (game realms only)

// MintStarter gives `to` the free starter van: D tier, non-transferable.
// Only the city realm may call it (at registration), at most once per address.
// Returns the new car id.
func MintStarter(cur realm, to address) string {
	requireCaller(cur, cfg.CityPath)
	if !to.IsValid() {
		panic("ERR_BAD_ARG: invalid address")
	}
	if StarterOf(to) != "" {
		panic("ERR_EXISTS: address already has a starter car")
	}
	m := mustModel(cfg.StarterModel)
	return mint(to, m, false)
}

// MintNew mints a new, transferable car of modelId for `to`, at the model's
// base tier. Only the market realm may call it, after taking payment.
// Returns the new car id.
func MintNew(cur realm, to address, modelId string) string {
	requireCaller(cur, cfg.MarketPath)
	if !to.IsValid() {
		panic("ERR_BAD_ARG: invalid address")
	}
	return mint(to, mustModel(modelId), true)
}

// Transfer moves carId from `from` to `to`. Only the market realm may call it
// (after taking payment). Starter cars never move. Clears the listed flag.
func Transfer(cur realm, from, to address, carId string) {
	requireCaller(cur, cfg.MarketPath)
	c := mustCar(carId)
	if c.Owner != from {
		panic("ERR_NOT_OWNER: car " + carId + " is not owned by the seller")
	}
	if !c.Transferable {
		panic("ERR_NOT_TRANSFERABLE: car " + carId)
	}
	if !to.IsValid() || to == from {
		panic("ERR_BAD_ARG: invalid recipient")
	}
	// The ledger moves the NFT (the lock hook runs here too); the owner is the
	// spender, so no approval is involved.
	if err := ledger.TransferFrom(from, from, to, grc721.TokenID(carId)); err != nil {
		panic("ERR_TRANSFER: " + err.Error())
	}
	byOwner.Remove(ownerKey(from, carId))
	byOwner.Set(ownerKey(to, carId), nil)
	c.Owner = to
	c.Listed = false
}

// SetListed sets or clears the listed flag. Only the market realm may call it.
// A non-transferable car cannot be listed.
func SetListed(cur realm, carId string, listed bool) {
	requireCaller(cur, cfg.MarketPath)
	c := mustCar(carId)
	if listed && !c.Transferable {
		panic("ERR_NOT_TRANSFERABLE: car " + carId)
	}
	c.Listed = listed
}

// Promote raises carId one tier (D->C->B->A), up to its model's max tier.
// Only the city realm may call it, after taking payment. A listed car cannot
// be promoted. Body type never changes. Returns the new tier.
func Promote(cur realm, carId string) string {
	requireCaller(cur, cfg.CityPath)
	c := mustCar(carId)
	if c.Listed {
		panic("ERR_LISTED: delist the car before upgrading it")
	}
	next := nextTier(c)
	if next == "" {
		panic("ERR_MAX_TIER: car " + carId + " is already at its maximum tier")
	}
	c.Tier = next
	return next
}

// SetModelPrice changes the city sale price of a model. Only the city realm
// may call it (it forwards the admin's city.SetParam).
func SetModelPrice(cur realm, modelId string, price int64) {
	requireCaller(cur, cfg.CityPath)
	m := mustModel(modelId)
	if price < cfg.MinPrice || price > cfg.MaxPrice {
		panic("ERR_BAD_ARG: price out of range")
	}
	m.Price = price
}

// ---------------------------------------------------------------------------
// Admin (one wallet; the deployer until it hands the role over)

// ProposeAdmin starts a handover of the admin role to newAdmin. Nothing changes
// until that wallet calls AcceptAdmin, so a mistyped address cannot lock
// everyone out. A new proposal replaces the previous one; an empty address
// cancels it. Admin only, as a direct wallet call.
func ProposeAdmin(cur realm, newAdmin address) {
	requireAdmin(cur)
	if newAdmin != "" && !newAdmin.IsValid() {
		panic("ERR_BAD_ARG: invalid address")
	}
	if newAdmin == admin {
		panic("ERR_BAD_ARG: this wallet is already the admin")
	}
	pendingAdmin = newAdmin
	chain.Emit("AdminProposed", "admin", admin.String(), "proposed", newAdmin.String())
}

// AcceptAdmin completes the handover. Only the proposed wallet may call it,
// directly. The previous admin loses the role at once.
func AcceptAdmin(cur realm) {
	caller := requireUser(cur)
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("ERR_FORBIDDEN: only the proposed admin can accept")
	}
	old := admin
	admin, pendingAdmin = caller, ""
	chain.Emit("AdminChanged", "old", old.String(), "new", caller.String())
}

// AddModel registers a new car model. Admin only, as a direct wallet call.
// body must be one of the body types; tiers are D, C, B, A with
// baseTier <= maxTier; modelId is 1-16 characters of a-z, 0-9, _. A model can
// never be changed (except its price) or removed. Emits a ModelAdded event.
func AddModel(cur realm, modelId, body string, raceEligible, premiumSeating bool, baseTier, maxTier string, price int64) {
	requireAdmin(cur)
	if !validID(modelId) {
		panic("ERR_BAD_ARG: invalid model id")
	}
	addModel(modelId, body, raceEligible, premiumSeating, baseTier, maxTier, price)
	chain.Emit("ModelAdded", "model", modelId, "body", body, "price", strconv.FormatInt(price, 10))
}

// ---------------------------------------------------------------------------
// Reads (anyone)

// Admin returns the wallet that holds the admin role.
func Admin() address { return admin }

// PendingAdmin returns the proposed next admin, or "" if there is none.
func PendingAdmin() address { return pendingAdmin }

// ModelOf returns the model id of a car.
func ModelOf(carId string) string { return mustCar(carId).Model }

// NextTier returns the tier carId would reach with one upgrade, or "" if it is
// already at its model's max tier.
func NextTier(carId string) string { return nextTier(mustCar(carId)) }

// ModelPrice returns the city sale price of a model.
func ModelPrice(modelId string) int64 { return mustModel(modelId).Price }

// Car returns one car as JSON. Panics with ERR_NOT_FOUND for an unknown id.
func Car(carId string) string { return carJSON(mustCar(carId)) }

// OwnerOf returns the owner address of a car.
func OwnerOf(carId string) address { return mustCar(carId).Owner }

// CarsOf returns all cars owned by addr as a JSON array (empty array if none).
func CarsOf(addr address) string {
	parts := []string{}
	prefix := addr.String() + "/"
	byOwner.Iterate(prefix, prefix+"\xff", func(key string, _ any) bool {
		parts = append(parts, carJSON(mustCar(trimID(key[len(prefix):]))))
		return false
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// CarIDsOf returns the ids of the cars owned by addr (for other realms).
func CarIDsOf(addr address) []string {
	ids := []string{}
	prefix := addr.String() + "/"
	byOwner.Iterate(prefix, prefix+"\xff", func(key string, _ any) bool {
		ids = append(ids, trimID(key[len(prefix):]))
		return false
	})
	return ids
}

// Info returns the fields other realms need to check job eligibility,
// as plain values (never a pointer to stored state).
func Info(carId string) (owner address, body string, premium bool, tier string, transferable, listed bool) {
	c := mustCar(carId)
	m := mustModel(c.Model)
	return c.Owner, m.Body, m.PremiumSeating, c.Tier, c.Transferable, c.Listed
}

// StarterOf returns the id of addr's starter car, or "" if none. The starter
// is the owner's only non-transferable car.
func StarterOf(addr address) string {
	starter := ""
	prefix := addr.String() + "/"
	byOwner.Iterate(prefix, prefix+"\xff", func(key string, _ any) bool {
		id := trimID(key[len(prefix):])
		if mustCar(id).Transferable {
			return false
		}
		starter = id
		return true
	})
	return starter
}

// Model returns one model as JSON.
func Model(modelId string) string { return modelJSON(mustModel(modelId)) }

// Models returns every model as a JSON array, in registry order.
func Models() string {
	parts := []string{}
	for _, id := range modelOrder {
		parts = append(parts, modelJSON(mustModel(id)))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// ModelIDs returns the ids of every model, in registry order (a copy).
func ModelIDs() []string { return append([]string{}, modelOrder...) }

// TotalCars returns how many cars exist.
func TotalCars() int64 { return nft.TotalSupply() }

// ---------------------------------------------------------------------------
// Internal

func mint(to address, m *modelRec, transferable bool) string {
	id := strconv.FormatInt(nextID, 10)
	nextID++
	cars.Set(id, &carRec{
		ID:           id,
		Model:        m.ID,
		Owner:        to,
		Tier:         m.BaseTier,
		Transferable: transferable,
	})
	byOwner.Set(ownerKey(to, id), nil)
	if err := ledger.Mint(to, grc721.TokenID(id)); err != nil {
		panic("ERR_MINT: " + err.Error())
	}
	return id
}

func addModel(id, body string, race, premium bool, baseTier, maxTier string, price int64) {
	if models.Has(id) {
		panic("ERR_EXISTS: model " + id)
	}
	if !validBody(body) || tierIndex(baseTier) < 0 || tierIndex(maxTier) < tierIndex(baseTier) || price < cfg.MinPrice || price > cfg.MaxPrice {
		panic("ERR_BAD_ARG: invalid model " + id)
	}
	models.Set(id, &modelRec{
		ID: id, Body: body, RaceEligible: race, PremiumSeating: premium,
		BaseTier: baseTier, MaxTier: maxTier, Price: price,
	})
	modelOrder = append(modelOrder, id)
}

func mustCar(id string) *carRec {
	v := cars.Get(id)
	if v == nil {
		panic("ERR_NOT_FOUND: car " + id)
	}
	return v.(*carRec)
}

func mustModel(id string) *modelRec {
	v := models.Get(id)
	if v == nil {
		panic("ERR_NOT_FOUND: model " + id)
	}
	return v.(*modelRec)
}

// ownerKey zero-pads the id so the owner index iterates in id order.
func ownerKey(owner address, id string) string {
	return owner.String() + "/" + strings.Repeat("0", 12-len(id)) + id
}

func trimID(padded string) string {
	s := strings.TrimLeft(padded, "0")
	if s == "" {
		return "0"
	}
	return s
}

func tierIndex(t string) int {
	for i, x := range tiers {
		if x == t {
			return i
		}
	}
	return -1
}

func validBody(b string) bool {
	switch b {
	case BodyVan, BodyHatch, BodyMuscle, BodySupercar, BodyMinibus, BodyLorry, BodyTruck:
		return true
	}
	return false
}

func nextTier(c *carRec) string {
	i := tierIndex(c.Tier)
	if i >= tierIndex(mustModel(c.Model).MaxTier) {
		return ""
	}
	return tiers[i+1]
}

func validID(s string) bool {
	if len(s) < 1 || len(s) > 16 {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if !(ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '_') {
			return false
		}
	}
	return true
}

// requireAdmin panics unless the caller is the admin wallet calling directly.
func requireAdmin(cur realm) {
	if requireUser(cur) != admin {
		panic("ERR_FORBIDDEN: admin only")
	}
}

// requireUser returns the signing wallet, or panics if the caller is not a
// direct wallet call or attached GNOT (it would be stuck here forever).
func requireUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("ERR_FORBIDDEN: must be called directly from a wallet")
	}
	if len(unsafe.OriginSend()) > 0 {
		panic("ERR_COINS: do not attach coins to this call")
	}
	return prev.Address()
}

func requireCaller(cur realm, allowed ...string) {
	caller := cur.Previous().PkgPath()
	for _, p := range allowed {
		if caller == p {
			return
		}
	}
	panic("ERR_FORBIDDEN: only game realms may change cars")
}

// lockHook is attached to the GRC721 ledger. It refuses any ledger transfer of
// a non-transferable car, whichever code path tries it.
type lockHook struct{}

func (h *lockHook) ExtensionKind() string                 { return "citycars.lock" }
func (h *lockHook) OnMint(to address, tid grc721.TokenID) {}
func (h *lockHook) OnBurn(tid grc721.TokenID)             {}
func (h *lockHook) OnTransfer(from, to address, tid grc721.TokenID) {
	if !mustCar(tid.String()).Transferable {
		panic("ERR_NOT_TRANSFERABLE: car " + tid.String())
	}
}

func carJSON(c *carRec) string {
	m := mustModel(c.Model)
	return "{" +
		jstr("id", c.ID) + "," +
		jstr("model", c.Model) + "," +
		jstr("body", m.Body) + "," +
		jstr("owner", c.Owner.String()) + "," +
		jstr("tier", c.Tier) + "," +
		jstr("maxTier", m.MaxTier) + "," +
		jbool("transferable", c.Transferable) + "," +
		jbool("listed", c.Listed) + "," +
		jbool("raceEligible", m.RaceEligible) + "," +
		jbool("premiumSeating", m.PremiumSeating) +
		"}"
}

func modelJSON(m *modelRec) string {
	return "{" +
		jstr("id", m.ID) + "," +
		jstr("body", m.Body) + "," +
		jbool("raceEligible", m.RaceEligible) + "," +
		jbool("premiumSeating", m.PremiumSeating) + "," +
		jstr("baseTier", m.BaseTier) + "," +
		jstr("maxTier", m.MaxTier) + "," +
		jint("price", m.Price) +
		"}"
}

func jstr(k, v string) string       { return strconv.Quote(k) + ":" + strconv.Quote(v) }
func jint(k string, v int64) string { return strconv.Quote(k) + ":" + strconv.FormatInt(v, 10) }
func jbool(k string, v bool) string {
	if v {
		return strconv.Quote(k) + ":true"
	}
	return strconv.Quote(k) + ":false"
}

// ---------------------------------------------------------------------------
// gnoweb dashboard

func Render(path string) string {
	if strings.HasPrefix(path, "car/") {
		id := path[len("car/"):]
		v := cars.Get(id)
		if v == nil {
			return "# Car not found\n"
		}
		c := v.(*carRec)
		m := mustModel(c.Model)
		return "# Car #" + c.ID + "\n\n" +
			"| | |\n|---|---|\n" +
			"| Model | " + m.ID + " |\n" +
			"| Body | " + m.Body + " |\n" +
			"| Tier | " + c.Tier + " (max " + m.MaxTier + ") |\n" +
			"| Owner | `" + c.Owner.String() + "` |\n" +
			"| Transferable | " + yesNo(c.Transferable) + " |\n" +
			"| Listed | " + yesNo(c.Listed) + " |\n"
	}
	var b strings.Builder
	b.WriteString("# City Cars\n\n")
	b.WriteString("Every car in the city is an NFT. Cars in circulation: " + strconv.FormatInt(TotalCars(), 10) + "\n\n")
	b.WriteString("## Models\n\n| Model | Body | Tiers | Premium seating | Race eligible | Price |\n|---|---|---|---|---|---|\n")
	for _, id := range modelOrder {
		m := mustModel(id)
		b.WriteString("| " + m.ID + " | " + m.Body + " | " + m.BaseTier + "–" + m.MaxTier + " | " +
			yesNo(m.PremiumSeating) + " | " + yesNo(m.RaceEligible) + " | " + strconv.FormatInt(m.Price, 10) + " |\n")
	}
	b.WriteString("\nSee one car at `:car/<id>`.\n\nAdmin: `" + admin.String() + "`\n")
	if pendingAdmin != "" {
		b.WriteString("\nProposed next admin: `" + pendingAdmin.String() + "`\n")
	}
	return b.String()
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}
