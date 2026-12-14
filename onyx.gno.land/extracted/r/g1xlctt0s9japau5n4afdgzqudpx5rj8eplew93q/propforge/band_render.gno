package propforge

import (
	"bytes"
	"strconv"
	"strings"

	"gno.land/p/g1xlctt0s9japau5n4afdgzqudpx5rj8eplew93q/pass"
)

func renderBandHome(now int64) string {
	var b bytes.Buffer

	b.WriteString("# Wristband\n\nA feature of [Propforge](")
	b.WriteString(realmLink(RealmPath))
	b.WriteString(").\n\n")
	b.WriteString("One pass, every door.\n\n")
	b.WriteString("Issuer: `")
	b.WriteString(issuerAddr.String())
	b.WriteString("`\n\n")
	b.WriteString("Policy: `")
	b.WriteString(humanDuration(policy.DurationSeconds))
	b.WriteString("` passes, delegation up to `")
	b.WriteString(humanDuration(policy.MaxDelegationSeconds))
	b.WriteString("`.\n\n")

	b.WriteString("## Claim\n\n")
	b.WriteString("- [Claim a ")
	b.WriteString(humanDuration(policy.DurationSeconds))
	b.WriteString(" pass](")
	b.WriteString(realmLink(RealmPath))
	b.WriteString("$help&func=ClaimDefault)\n\n")

	b.WriteString("## Venues\n\n")
	for _, id := range venueIDs {
		v := venues[id]
		b.WriteString("- [")
		b.WriteString(v.Name)
		b.WriteString("](")
		b.WriteString(realmLink(v.Path))
		b.WriteString(") (`")
		b.WriteString(v.ID)
		b.WriteString("`) — `")
		b.WriteString(v.Path)
		b.WriteString("`\n")
	}
	b.WriteString("\n")

	b.WriteString("## Passes\n\n")
	if len(passIDs) == 0 {
		b.WriteString("_No passes yet._\n\n")
	} else {
		b.WriteString("| Pass | Owner | Status | Time left | Delegate | Scope |\n")
		b.WriteString("|---|---|---|---|---|---|\n")
		for _, id := range passIDs {
			v := passes[id].ViewAt(now)
			b.WriteString("| [")
			b.WriteString(v.ID)
			b.WriteString("](")
			b.WriteString(realmLink(RealmPath))
			b.WriteString(":pass/")
			b.WriteString(v.ID)
			b.WriteString(") | `")
			b.WriteString(v.Owner.String())
			b.WriteString("` | ")
			b.WriteString(v.Status.String())
			b.WriteString(" | ")
			b.WriteString(humanDuration(v.SecondsLeft))
			b.WriteString(" | ")
			b.WriteString(delegateLabel(v.Delegate))
			b.WriteString(" | `")
			b.WriteString(v.VenueScope)
			b.WriteString("` |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Machine-readable\n\n")
	b.WriteString("- `json/venues`\n")
	b.WriteString("- `json/passes`\n")
	b.WriteString("- `json/pass/<id>`\n")
	b.WriteString("- `json/policy`\n")
	return b.String()
}

func renderVenues() string {
	var b bytes.Buffer
	b.WriteString("# Venues\n\n")
	b.WriteString("Issuer: `")
	b.WriteString(RealmPath)
	b.WriteString("`\n\n")
	for _, id := range venueIDs {
		v := venues[id]
		b.WriteString("- `")
		b.WriteString(v.ID)
		b.WriteString("` — [")
		b.WriteString(v.Name)
		b.WriteString("](")
		b.WriteString(realmLink(v.Path))
		b.WriteString(")\n")
	}
	return b.String()
}

func renderPass(passID string, now int64) string {
	p, ok := passes[passID]
	if !ok {
		return "# Pass not found\n\nNo pass with that ID.\n"
	}
	v := p.ViewAt(now)

	var b bytes.Buffer
	b.WriteString("# Pass `")
	b.WriteString(v.ID)
	b.WriteString("`\n\n")
	b.WriteString("- Owner: `")
	b.WriteString(v.Owner.String())
	b.WriteString("`\n")
	b.WriteString("- Status: **")
	b.WriteString(v.Status.String())
	b.WriteString("**\n")
	b.WriteString("- Time left: **")
	b.WriteString(humanDuration(v.SecondsLeft))
	b.WriteString("**\n")
	b.WriteString("- Expires at: `")
	b.WriteString(strconv.FormatInt(v.ExpiresAt, 10))
	b.WriteString("` (unix seconds)\n")
	b.WriteString("- Venue scope: `")
	b.WriteString(v.VenueScope)
	b.WriteString("`\n")
	b.WriteString("- Current holder: `")
	b.WriteString(v.Holder.String())
	b.WriteString("` (")
	b.WriteString(v.HolderRole)
	b.WriteString(")\n")
	if v.Status == pass.Lent {
		b.WriteString("- Delegation left: **")
		b.WriteString(humanDuration(v.DelegationSecondsLeft))
		b.WriteString("**\n")
	}
	if v.Delegate != address("") {
		b.WriteString("- Delegate: `")
		b.WriteString(v.Delegate.String())
		b.WriteString("`\n")
	}
	b.WriteString("\n## Doors\n\n")
	b.WriteString("| Venue | Access for current holder | Pass page |\n")
	b.WriteString("|---|---|---|\n")
	for _, id := range venueIDs {
		venue := venues[id]
		state := "CLOSED"
		if IsValid(v.ID, v.Holder, venue.ID) {
			state = "OPEN"
		}
		b.WriteString("| ")
		b.WriteString(venue.Name)
		b.WriteString(" | ")
		b.WriteString(state)
		b.WriteString(" | [open](")
		b.WriteString(realmLink(venue.Path))
		b.WriteString(":pass/")
		b.WriteString(v.ID)
		b.WriteString(") |\n")
	}
	return b.String()
}

func renderJSONPasses(now int64) string {
	var b bytes.Buffer
	b.WriteString(`{"chainNow":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"passes":[`)
	for i, id := range passIDs {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(viewJSON(passes[id].ViewAt(now)))
	}
	b.WriteString("]}")
	return b.String()
}

func renderJSONPass(passID string, now int64) string {
	p, ok := passes[passID]
	if !ok {
		return `{"chainNow":` + strconv.FormatInt(now, 10) + `,"found":false}`
	}
	body := viewJSON(p.ViewAt(now))
	return `{"chainNow":` + strconv.FormatInt(now, 10) + `,"found":true,` + strings.TrimPrefix(body, "{")
}

func renderJSONVenues(now int64) string {
	var b bytes.Buffer
	b.WriteString(`{"chainNow":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"issuer":`)
	b.WriteString(strconv.Quote(RealmPath))
	b.WriteString(`,"venues":[`)
	for i, id := range venueIDs {
		if i > 0 {
			b.WriteString(",")
		}
		v := venues[id]
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Quote(v.ID))
		b.WriteString(`,"name":`)
		b.WriteString(strconv.Quote(v.Name))
		b.WriteString(`,"path":`)
		b.WriteString(strconv.Quote(v.Path))
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

func renderJSONPolicy(now int64) string {
	var b bytes.Buffer
	b.WriteString(`{"chainNow":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"durationSeconds":`)
	b.WriteString(strconv.FormatInt(policy.DurationSeconds, 10))
	b.WriteString(`,"delegable":`)
	b.WriteString(strconv.FormatBool(policy.Delegable))
	b.WriteString(`,"maxDelegationSeconds":`)
	b.WriteString(strconv.FormatInt(policy.MaxDelegationSeconds, 10))
	b.WriteString(`,"priceUgnot":`)
	b.WriteString(strconv.FormatInt(policy.PriceUGNOT, 10))
	b.WriteString("}")
	return b.String()
}

func viewJSON(v pass.View) string {
	var b bytes.Buffer
	b.WriteString(`{"id":`)
	b.WriteString(strconv.Quote(v.ID))
	b.WriteString(`,"owner":`)
	b.WriteString(strconv.Quote(v.Owner.String()))
	b.WriteString(`,"delegate":`)
	b.WriteString(strconv.Quote(addrString(v.Delegate)))
	b.WriteString(`,"status":`)
	b.WriteString(strconv.Quote(v.Status.String()))
	b.WriteString(`,"issuedAt":`)
	b.WriteString(strconv.FormatInt(v.IssuedAt, 10))
	b.WriteString(`,"expiresAt":`)
	b.WriteString(strconv.FormatInt(v.ExpiresAt, 10))
	b.WriteString(`,"delegatedUntil":`)
	b.WriteString(strconv.FormatInt(v.DelegatedUntil, 10))
	b.WriteString(`,"venueScope":`)
	b.WriteString(strconv.Quote(v.VenueScope))
	b.WriteString(`,"secondsLeft":`)
	b.WriteString(strconv.FormatInt(v.SecondsLeft, 10))
	b.WriteString(`,"delegationSecondsLeft":`)
	b.WriteString(strconv.FormatInt(v.DelegationSecondsLeft, 10))
	b.WriteString(`,"holder":`)
	b.WriteString(strconv.Quote(v.Holder.String()))
	b.WriteString(`,"holderRole":`)
	b.WriteString(strconv.Quote(v.HolderRole))
	b.WriteString("}")
	return b.String()
}

func realmLink(pkgPath string) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/")
}

func delegateLabel(addr address) string {
	if addr == address("") {
		return "-"
	}
	return addr.String()
}

func addrString(addr address) string {
	if addr == address("") {
		return ""
	}
	return addr.String()
}

func humanDuration(seconds int64) string {
	if seconds <= 0 {
		return "0s"
	}
	days := seconds / 86400
	hours := (seconds % 86400) / 3600
	minutes := (seconds % 3600) / 60
	secs := seconds % 60

	var b bytes.Buffer
	if days > 0 {
		b.WriteString(strconv.FormatInt(days, 10))
		b.WriteString("d ")
	}
	if hours > 0 {
		b.WriteString(strconv.FormatInt(hours, 10))
		b.WriteString("h ")
	}
	if minutes > 0 {
		b.WriteString(strconv.FormatInt(minutes, 10))
		b.WriteString("m ")
	}
	if secs > 0 || b.Len() == 0 {
		b.WriteString(strconv.FormatInt(secs, 10))
		b.WriteString("s")
	}
	return strings.TrimSpace(b.String())
}
