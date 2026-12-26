package wrapped_claim

import (
	"strings"

	"gno.land/p/moul/txlink/v0"
)

// Render displays the campaign status or checks one address under addr/<g1...>.
func Render(path string) string {
	wURL := strings.TrimPrefix(wrappedPath, "gno.land")
	if rest, ok := strings.CutPrefix(path, "addr/"); ok {
		addr := address(rest)
		if !addr.IsValid() {
			return "# Invalid address\n\nPass a valid gno address under `addr/<g1...>`.\n"
		}
		return renderAddress(addr, wURL)
	}

	var b strings.Builder
	b.WriteString("# MintMark x Realm Wrapped Claim\n\n")
	b.WriteString("One MintMark voucher per address that signed [Realm Wrapped Season 1](" + wURL + ":" + SeasonID + "). ")
	b.WriteString("Claims are recorded permanently per address, so unsigning and signing again does not grant a second voucher.\n\n")

	if symbol == "" {
		b.WriteString("Campaign status: **not configured yet**.\n")
		return b.String()
	}

	mode := "standard"
	if coFunded {
		mode = "co-funded"
	}
	state := "open"
	if paused {
		state = "paused"
	} else if claimedCount >= maxClaims {
		state = "cap reached"
	}

	b.WriteString("- Status: **" + state + "**\n")
	b.WriteString("- Gate: `wrapped.PersonaOf(\"" + SeasonID + "\", caller) != \"\"`\n")
	b.WriteString("- Series: [`" + symbol + "`](" + mintmarkURL + ":s/" + symbol + ") (" + mode + ")\n")
	b.WriteString("- Voucher per claim: **" + itoa(unitsPerClaim) + "** `" + symbol + "`\n")
	b.WriteString("- Claimed: **" + itoa(claimedCount) + " / " + itoa(maxClaims) + "** (" + itoa(RemainingClaims()) + " remaining)\n")
	b.WriteString("- Realm budget: **" + itoa(BudgetUgnot()) + " ugnot**\n\n")

	if !paused && claimedCount < maxClaims {
		b.WriteString("[Claim your voucher](" + txlink.Realm(pkgPath).NewLink("Claim").URL() + ")\n\n")
	}
	b.WriteString("Check an address at `addr/<g1...>`.\n")
	return b.String()
}

func renderAddress(addr address, wURL string) string {
	var b strings.Builder
	b.WriteString("# Claim Status: `" + addr.String() + "`\n\n")
	persona := personaOf(addr)
	if persona == "" {
		b.WriteString("- Realm Wrapped " + SeasonID + ": **not signed** ([sign first](" + wURL + ":" + SeasonID + "))\n")
	} else {
		b.WriteString("- Realm Wrapped " + SeasonID + " persona: `" + persona + "`\n")
	}
	if HasClaimed(addr) {
		b.WriteString("- Claimed: **yes** (as `" + ClaimedPersona(addr) + "`)\n")
	} else {
		b.WriteString("- Claimed: **no**\n")
	}
	if Eligible(addr) {
		b.WriteString("- Eligible now: **yes** ([Claim](" + txlink.Realm(pkgPath).NewLink("Claim").URL() + "))\n")
	} else {
		b.WriteString("- Eligible now: **no**\n")
	}
	return b.String()
}
