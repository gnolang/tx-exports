package city

// Licences are badges on a wallet that unlock jobs. A player buys each one
// once, for credits paid to the treasury. They never expire and cannot be
// sold or moved to another wallet.

import (
	"strconv"
	"strings"

	cfg "gno.land/p/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/citycfg"
	"gno.land/r/g1t02zvwqyd735g5dgkgv7crhptjerud33udfnle/wrldcity/credits"
)

// licenceIDs lists the licences on sale. The price of each is the parameter
// "licence.<id>.price".
var licenceIDs = []string{cfg.LicenceTaxi}

func init() {
	params.Set(licencePriceKey(cfg.LicenceTaxi), cfg.TaxiLicencePrice)
}

// BuyLicence buys a licence for the calling wallet at its current price.
func BuyLicence(cur realm, licence string) {
	caller := requireUser(cur)
	p := getPlayer(caller)
	if p == nil {
		panic("ERR_NOT_REGISTERED: register in the city first")
	}
	if !contains(licenceIDs, licence) {
		panic("ERR_BAD_ARG: unknown licence")
	}
	if contains(p.licences, licence) {
		panic("ERR_HAS_LICENCE: you already hold the " + licence + " licence")
	}
	price := param(licencePriceKey(licence))
	p.licences = append(p.licences, licence)
	// Panics with ERR_FUNDS if the player cannot pay, which cancels the whole
	// transaction, including the line above.
	credits.Move(cross(cur), caller, credits.Treasury(), price)
	logEvent(p.name + " bought a " + licence + " licence for " + strconv.FormatInt(price, 10) + " credits")
}

// HasLicence reports whether addr holds a licence.
func HasLicence(addr address, licence string) bool {
	p := getPlayer(addr)
	return p != nil && contains(p.licences, licence)
}

func licencePriceKey(id string) string { return "licence." + id + ".price" }

// licencesJSON returns the player's licences as a JSON array. The ids come
// from licenceIDs, never from user input.
func licencesJSON(p *player) string {
	if len(p.licences) == 0 {
		return "[]"
	}
	return `["` + strings.Join(p.licences, `","`) + `"]`
}
