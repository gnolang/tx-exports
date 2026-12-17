package proofpass

import (
	"strconv"
	"strings"
	"time"
)

// JSON read views for off-chain clients (vm/qeval). They mirror the typed
// read functions; validity is always computed at read time.

// StatsJSON returns registry counters, the admin and the current block time.
func StatsJSON() string {
	p, i, a, acc, rev := Stats()
	var b strings.Builder
	b.WriteString(`{"admin":`)
	jsonStr(&b, admin.String())
	b.WriteString(`,"profiles":` + strconv.Itoa(p))
	b.WriteString(`,"issuers":` + strconv.Itoa(i))
	b.WriteString(`,"attestations":` + strconv.Itoa(a))
	b.WriteString(`,"accepted":` + strconv.Itoa(acc))
	b.WriteString(`,"revoked":` + strconv.Itoa(rev))
	b.WriteString(`,"now":` + strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(`,"maxPageSize":` + strconv.Itoa(MaxPageSize) + `}`)
	return b.String()
}

// GetProfileJSON returns the profile as JSON, or "null".
func GetProfileJSON(addr address) string {
	p, ok := GetProfile(addr)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeProfile(&b, p)
	return b.String()
}

// GetIssuerJSON returns the issuer as JSON, or "null".
func GetIssuerJSON(addr address) string {
	iss, ok := GetIssuer(addr)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeIssuer(&b, iss)
	return b.String()
}

// GetAttestationJSON returns the record with computed validity, or "null".
func GetAttestationJSON(id uint64) string {
	a, v, ok := GetAttestation(id)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeAttestation(&b, a, v)
	return b.String()
}

// ListAttestationsJSON pages a holder's records: {"items":[...],"next":N}.
func ListAttestationsJSON(addr address, cursor uint64, limit int) string {
	items, next := ListAttestations(addr, cursor, limit)
	return attestationPageJSON(items, next)
}

// ListIssuedJSON pages an issuer's records: {"items":[...],"next":N}.
func ListIssuedJSON(addr address, cursor uint64, limit int) string {
	items, next := ListIssued(addr, cursor, limit)
	return attestationPageJSON(items, next)
}

// ListIssuersJSON pages issuers: {"items":[...],"next":"g1..."|""}.
func ListIssuersJSON(cursor string, limit int) string {
	items, next := ListIssuers(cursor, limit)
	var b strings.Builder
	b.WriteString(`{"items":[`)
	for i, iss := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeIssuer(&b, iss)
	}
	b.WriteString(`],"next":`)
	jsonStr(&b, next)
	b.WriteByte('}')
	return b.String()
}

// CheckCredentialJSON returns {"valid":bool,"reason":"...","id":N,"attestation":{...}|null}.
func CheckCredentialJSON(subject, issuer address, kind string) string {
	valid, reason, id := CheckCredential(subject, issuer, kind)
	var b strings.Builder
	b.WriteString(`{"valid":` + strconv.FormatBool(valid) + `,"reason":`)
	jsonStr(&b, reason)
	b.WriteString(`,"id":` + strconv.FormatUint(id, 10) + `,"attestation":`)
	if a, v, ok := GetAttestation(id); ok && id != 0 {
		writeAttestation(&b, a, v)
	} else {
		b.WriteString("null")
	}
	b.WriteByte('}')
	return b.String()
}

func attestationPageJSON(items []Attestation, next uint64) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"items":[`)
	for i := range items {
		if i > 0 {
			b.WriteByte(',')
		}
		writeAttestation(&b, items[i], validityOf(&items[i], now))
	}
	b.WriteString(`],"next":` + strconv.FormatUint(next, 10) + `}`)
	return b.String()
}

func writeProfile(b *strings.Builder, p Profile) {
	b.WriteString(`{"owner":`)
	jsonStr(b, p.Owner.String())
	b.WriteString(`,"displayName":`)
	jsonStr(b, p.DisplayName)
	b.WriteString(`,"bio":`)
	jsonStr(b, p.Bio)
	b.WriteString(`,"createdAt":` + strconv.FormatInt(p.CreatedAt, 10))
	b.WriteString(`,"updatedAt":` + strconv.FormatInt(p.UpdatedAt, 10) + `}`)
}

func writeIssuer(b *strings.Builder, iss Issuer) {
	b.WriteString(`{"address":`)
	jsonStr(b, iss.Address.String())
	b.WriteString(`,"name":`)
	jsonStr(b, iss.Name)
	b.WriteString(`,"website":`)
	jsonStr(b, iss.Website)
	b.WriteString(`,"active":` + strconv.FormatBool(iss.Active))
	b.WriteString(`,"registeredAt":` + strconv.FormatInt(iss.RegisteredAt, 10))
	b.WriteString(`,"updatedAt":` + strconv.FormatInt(iss.UpdatedAt, 10))
	b.WriteString(`,"issued":` + strconv.Itoa(iss.Issued) + `}`)
}

func writeAttestation(b *strings.Builder, a Attestation, v Validity) {
	b.WriteString(`{"id":` + strconv.FormatUint(a.ID, 10))
	b.WriteString(`,"subject":`)
	jsonStr(b, a.Subject.String())
	b.WriteString(`,"issuer":`)
	jsonStr(b, a.Issuer.String())
	b.WriteString(`,"issuerName":`)
	name := ""
	issuerActiveNow := false
	if iss, ok := GetIssuer(a.Issuer); ok {
		name = iss.Name
		issuerActiveNow = iss.Active
	}
	jsonStr(b, name)
	b.WriteString(`,"issuerActive":` + strconv.FormatBool(issuerActiveNow))
	b.WriteString(`,"kind":`)
	jsonStr(b, a.Kind)
	b.WriteString(`,"title":`)
	jsonStr(b, a.Title)
	b.WriteString(`,"description":`)
	jsonStr(b, a.Description)
	b.WriteString(`,"evidenceHash":`)
	jsonStr(b, a.EvidenceHash)
	b.WriteString(`,"offeredAt":` + strconv.FormatInt(a.OfferedAt, 10))
	b.WriteString(`,"acceptedAt":` + strconv.FormatInt(a.AcceptedAt, 10))
	b.WriteString(`,"expiresAt":` + strconv.FormatInt(a.ExpiresAt, 10))
	b.WriteString(`,"revokedAt":` + strconv.FormatInt(a.RevokedAt, 10))
	b.WriteString(`,"closedAt":` + strconv.FormatInt(a.ClosedAt, 10))
	b.WriteString(`,"status":`)
	jsonStr(b, a.Status.String())
	b.WriteString(`,"valid":` + strconv.FormatBool(v.Valid) + `,"reason":`)
	jsonStr(b, v.Reason)
	b.WriteByte('}')
}

const hexDigits = "0123456789abcdef"

// jsonStr writes s as a JSON string literal. Control characters and HTML-
// significant characters are \u-escaped so the output is safe to embed.
func jsonStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString("\\\"")
		case r == '\\':
			b.WriteString("\\\\")
		case r < 0x20 || r == '<' || r == '>' || r == '&' || r == 0x7f || r == 0x2028 || r == 0x2029:
			b.WriteString("\\u")
			b.WriteByte(hexDigits[(r>>12)&0xf])
			b.WriteByte(hexDigits[(r>>8)&0xf])
			b.WriteByte(hexDigits[(r>>4)&0xf])
			b.WriteByte(hexDigits[r&0xf])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
}
