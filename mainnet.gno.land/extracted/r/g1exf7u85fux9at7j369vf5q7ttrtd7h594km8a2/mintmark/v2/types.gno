package mintmark

import (
	"chain/runtime/unsafe"

	"gno.land/p/g1exf7u85fux9at7j369vf5q7ttrtd7h594km8a2/banknote/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
)

const (
	EventSeriesCreated    = "MintMarkSeriesCreated"
	EventMerchantAdded    = "MintMarkMerchantAdded"
	EventMerchantRemoved  = "MintMarkMerchantRemoved"
	EventMatchPoolTopUp   = "MintMarkMatchPoolTopUp"
	EventNotesMinted      = "MintMarkNotesMinted"
	EventNotesCoFunded    = "MintMarkNotesCoFunded"
	EventNotesRedeemed    = "MintMarkNotesRedeemed"
	EventMerchantSettled  = "MintMarkMerchantSettled"
	EventExpiredReclaimed = "MintMarkExpiredReclaimed"

	maxRecentActivities = 20
	renderListLimit     = 20
)

// Series stores the on-chain accounting metadata for one native banknote series.
// Actual ugnot reserves live in the isolated sub-realm bank account cur.Sub("s/" + symbol),
// and live supply lives in the consensus bank module (banker.TotalCoin).
type Series struct {
	Spec              banknote.Spec
	Issuer            address
	SubAddr           address
	CommonsAddr       address
	MatchPool         int64
	TotalMinted       int64
	TotalRedeemed     int64
	TotalKioskSettled int64
	TotalCommonsPaid  int64
	Reclaimed         bool
	ReclaimedUgnot    int64
	Merchants         *avl.Tree // string(merchantRealmAddr) -> address (payoutAddr)
}

// Activity records a bounded audit trail of recent protocol actions.
type Activity struct {
	Kind   string
	Symbol string
	Actor  address
	Units  int64
	Ugnot  int64
	Height int64
}

var (
	realmPkgPath   string
	seriesBySymbol *avl.Tree // symbol -> *Series
	seriesOrder    []string
	recentActivity []*Activity
	baseURL        string
	router         *mux.Router
)

func init() {
	realmPkgPath = unsafe.CurrentRealm().PkgPath()
	initState()
	initRouter()
}

func initState() {
	seriesBySymbol = avl.NewTree()
	seriesOrder = nil
	recentActivity = nil
}

func getSeries(symbol string) *Series {
	v := seriesBySymbol.Get(symbol)
	if v == nil {
		panic("series not found: " + symbol)
	}
	return v.(*Series)
}

func recordActivity(kind, symbol string, actor address, units, ugnot, height int64) {
	ev := &Activity{
		Kind:   kind,
		Symbol: symbol,
		Actor:  actor,
		Units:  units,
		Ugnot:  ugnot,
		Height: height,
	}
	recentActivity = append(recentActivity, ev)
	if len(recentActivity) > maxRecentActivities {
		recentActivity = recentActivity[len(recentActivity)-maxRecentActivities:]
	}
}
