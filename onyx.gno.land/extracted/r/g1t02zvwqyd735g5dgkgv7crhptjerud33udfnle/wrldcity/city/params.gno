package city

// Economy parameters: the numbers the admin may change after deploy. Starting
// values and limits come from p/citycfg. Car prices live in the cars realm and
// are changed through here too, so there is one place to tune the economy.

import (
	"chain"
	"strconv"
	"strings"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/jobmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/cars"
)

var params avl.Tree // key -> int64

func init() {
	addJobParams(cfg.JobBread, cfg.BreadBase, cfg.BreadFloor, cfg.BreadCeiling, cfg.BreadTypical, cfg.BreadCap)
	addJobParams(cfg.JobTaxi, cfg.TaxiBase, cfg.TaxiFloor, cfg.TaxiCeiling, cfg.TaxiTypical, cfg.TaxiCap)
}

// addJobParams stores a job's starting values and opens its first epoch.
func addJobParams(id string, base, floor, ceiling, typical, limit int64) {
	params.Set(id+".base", base)
	params.Set(id+".floor", floor)
	params.Set(id+".ceiling", ceiling)
	params.Set(id+".typical", typical)
	params.Set(id+".cap", limit)
	jobStates.Set(id, &jobState{epoch: jobmath.EpochOf(now()), rate: currentRate(id, 0), prevRate: currentRate(id, 0)})
}

// SetParam changes one economy number. Admin only, as a direct wallet call.
//
// Keys: <job>.base, <job>.floor, <job>.ceiling, <job>.typical, <job>.cap,
// licence.<id>.price and car.<model>.price. A job must keep floor <= base <= ceiling after every
// single change, so change them in an order that respects that.
//
// Pay changes (base, floor, ceiling, typical) start with the next epoch: the
// current epoch's rate is frozen first. Caps and prices apply immediately.
// Every change is logged in the activity feed and emitted as a ParamChanged
// event, which stays in the chain's history.
func SetParam(cur realm, key string, value int64) {
	prev := cur.Previous()
	if !prev.IsUserCall() || prev.Address() != cars.Admin() {
		panic("ERR_FORBIDDEN: admin only")
	}
	requireUser(cur) // also refuses attached coins

	var old int64
	if model := carPriceModel(key); model != "" {
		checkLimit(value, cfg.MinPrice, cfg.MaxPrice)
		old = cars.ModelPrice(model)
		cars.SetModelPrice(cross(cur), model, value)
	} else {
		v := params.Get(key)
		if v == nil {
			panic("ERR_BAD_PARAM: unknown parameter")
		}
		old = v.(int64)
		if strings.HasPrefix(key, "licence.") {
			checkLimit(value, cfg.MinPrice, cfg.MaxPrice)
			params.Set(key, value)
		} else {
			setJobParam(key, value)
		}
	}

	oldS, newS := strconv.FormatInt(old, 10), strconv.FormatInt(value, 10)
	logEvent("admin changed " + key + " from " + oldS + " to " + newS)
	chain.Emit("ParamChanged", "key", key, "old", oldS, "new", newS)
}

// setJobParam validates and stores a "<job>.<field>" value. key exists.
func setJobParam(key string, value int64) {
	dot := strings.Index(key, ".")
	id, field := key[:dot], key[dot+1:]
	switch field {
	case "cap":
		checkLimit(value, 1, cfg.MaxCap)
		params.Set(key, value)
		return
	case "typical":
		checkLimit(value, 1, cfg.MaxTypical)
	default:
		checkLimit(value, 1, cfg.MaxPay)
	}

	base, floor, ceiling := param(id+".base"), param(id+".floor"), param(id+".ceiling")
	switch field {
	case "base":
		base = value
	case "floor":
		floor = value
	case "ceiling":
		ceiling = value
	}
	if floor > base || base > ceiling {
		panic("ERR_LIMIT: must keep floor <= base <= ceiling")
	}
	settle(id, jobmath.EpochOf(now())) // freeze this epoch's rate first
	params.Set(key, value)
}

// Params returns every tunable number as one flat JSON object.
func Params() string {
	parts := []string{}
	params.Iterate("", "", func(key string, v any) bool {
		parts = append(parts, jint(key, v.(int64)))
		return false
	})
	for _, id := range cars.ModelIDs() {
		parts = append(parts, jint("car."+id+".price", cars.ModelPrice(id)))
	}
	return "{" + strings.Join(parts, ",") + "}"
}

// param returns the value of a parameter that is known to exist.
func param(key string) int64 { return params.Get(key).(int64) }

// carPriceModel returns the model of a "car.<model>.price" key, or "" if key
// is not one or the model does not exist.
func carPriceModel(key string) string {
	for _, id := range cars.ModelIDs() {
		if key == "car."+id+".price" {
			return id
		}
	}
	return ""
}

func checkLimit(v, min, max int64) {
	if v < min || v > max {
		panic("ERR_LIMIT: must be between " + strconv.FormatInt(min, 10) + " and " + strconv.FormatInt(max, 10))
	}
}
