// Package assay is a shared registry of attestations on Gno.land.
//
// An issuer signs a claim about a subject address ("this address passed
// check X"). There is no global score: every consuming app decides which
// issuers it trusts, then asks one question:
//
//	assay.Require(addr, "kyc-basic", trustedIssuers)
//
// Reads are free and callable from any realm. Writes are made by issuers,
// who are identified by the caller address.
package assay

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	model "gno.land/p/g1ursccfsj3cxed57df3qkt92ekpexua4kv964ny/assay/v0"
)

var (
	schemas = avl.NewTree() // schema name -> *model.Schema
	claims  = avl.NewTree() // model.Key(subject, schema, issuer) -> *model.Attestation
)

// isCanonical reports whether an address string is in the one spelling this
// registry stores. Bech32 also accepts an all-upper-case copy of an address,
// which would decode to the same account but build a different storage key.
func isCanonical(a address) bool {
	s := string(a)
	return s == strings.ToLower(s)
}

// cleanDescription reports whether a schema description is plain text. The
// realm's Render prints descriptions into markdown, so anything that can
// start a link, a tag, a code span or a new line is refused.
func cleanDescription(d string) bool {
	for i := 0; i < len(d); i++ {
		c := d[i]
		if c < 0x20 || c > 0x7e {
			return false
		}
		if c == '[' || c == ']' || c == '<' || c == '>' || c == '`' {
			return false
		}
	}
	return true
}

// RegisterSchema creates a new kind of claim. Names are first come, first served.
// A schema name is only a label: trust comes from which issuers an app
// accepts, so owning a name gives no authority.
func RegisterSchema(cur realm, name, description string) {
	creator := cur.Previous().Address()

	if err := model.ValidateSchema(name); err != nil {
		panic(err.Error())
	}
	if len(description) > model.MaxDescLen {
		panic("description too long (max 200 characters)")
	}
	if !cleanDescription(description) {
		panic("description must be plain text (no new lines, links, tags or backticks)")
	}
	if schemas.Has(name) {
		panic("schema already exists: " + name)
	}

	schemas.Set(name, &model.Schema{
		Name:        name,
		Description: description,
		Creator:     creator,
	})
	chain.Emit("SchemaRegistered",
		"name", name,
		"creator", creator.String(),
	)
}

// Attest records a claim by the caller (the issuer) about subject.
// Calling it again for the same subject and schema replaces the issuer's
// earlier claim, so storage per (subject, schema, issuer) is bounded.
// expiry is a unix timestamp in seconds, or 0 for no expiry.
func Attest(cur realm, subject address, schema, data string, expiry int64) {
	issuer := cur.Previous().Address()

	if !subject.IsValid() {
		panic("invalid subject address")
	}
	if !isCanonical(subject) {
		panic("subject address must be lower case")
	}
	if subject == issuer {
		panic("self-attestation is not allowed")
	}
	if !schemas.Has(schema) {
		panic("unknown schema: " + schema)
	}
	if err := model.ValidateData(data); err != nil {
		panic(err.Error())
	}

	now := time.Now().Unix()
	if expiry != 0 && expiry <= now {
		panic("expiry must be in the future (or 0 for none)")
	}

	updated := claims.Set(model.Key(subject, schema, issuer), &model.Attestation{
		Issuer:   issuer,
		Subject:  subject,
		Schema:   schema,
		Data:     data,
		IssuedAt: now,
		Expiry:   expiry,
	})
	chain.Emit("Attested",
		"issuer", issuer.String(),
		"subject", subject.String(),
		"schema", schema,
		"replaced", strconv.FormatBool(updated),
	)
}

// Note for issuers: if a realm (not a user) is an issuer, every public
// crossing function of that realm that calls Attest lets its callers cause
// attestations under the realm's address. Gate such functions yourself.

// Revoke withdraws the caller's own claim about subject under schema.
// Only the issuer can revoke: the lookup key contains the caller's address.
func Revoke(cur realm, subject address, schema string) {
	issuer := cur.Previous().Address()

	v := claims.Get(model.Key(subject, schema, issuer))
	if v == nil {
		panic("no such attestation from caller")
	}
	att := v.(*model.Attestation)
	if att.Revoked {
		return
	}
	att.Revoked = true

	chain.Emit("Revoked",
		"issuer", issuer.String(),
		"subject", subject.String(),
		"schema", schema,
	)
}

// GetSchema returns a registered schema by name.
func GetSchema(name string) (model.Schema, bool) {
	v := schemas.Get(name)
	if v == nil {
		return model.Schema{}, false
	}
	return *(v.(*model.Schema)), true
}

// Get returns issuer's latest claim about subject under schema, even if it
// has expired or been revoked. Use HasValid to check usability.
func Get(subject address, schema string, issuer address) (model.Attestation, bool) {
	v := claims.Get(model.Key(subject, schema, issuer))
	if v == nil {
		return model.Attestation{}, false
	}
	return *(v.(*model.Attestation)), true
}

// IsValidFrom reports whether one specific issuer has a valid (not revoked,
// not expired) claim about subject under schema.
func IsValidFrom(subject address, schema string, issuer address) bool {
	v := claims.Get(model.Key(subject, schema, issuer))
	if v == nil {
		return false
	}
	return v.(*model.Attestation).IsValid(time.Now().Unix())
}

// HasValid reports whether at least one of the trusted issuers has a valid
// claim about subject under schema. Cost grows with len(trusted), which is
// capped, and never with the number of claims in the registry.
func HasValid(subject address, schema string, trusted []address) bool {
	if len(trusted) > model.MaxTrusted {
		panic("too many trusted issuers (max 10)")
	}
	for _, issuer := range trusted {
		if IsValidFrom(subject, schema, issuer) {
			return true
		}
	}
	return false
}

// Require aborts the transaction unless at least one trusted issuer has a
// valid claim about subject under schema. This is the one-line gate for apps.
func Require(subject address, schema string, trusted []address) {
	if !HasValid(subject, schema, trusted) {
		panic("assay: no valid '" + schema + "' attestation for " + subject.String())
	}
}

// BySubject lists claims about subject, paginated (limit is capped at 50,
// offset at 1000). Includes expired and revoked claims; check IsValid.
// Anyone can add claims about any address, so this list can be padded with
// unwanted claims and is for display only. To make a decision, ask about
// specific issuers with IsValidFrom, HasValid or Require.
func BySubject(subject address, offset, limit int) []model.Attestation {
	if offset < 0 {
		offset = 0
	}
	if offset > model.MaxOffset {
		panic("offset too large (max 1000)")
	}
	if limit <= 0 || limit > model.MaxPage {
		limit = model.MaxPage
	}

	start, end := model.SubjectPrefix(subject)
	var out []model.Attestation
	seen := 0
	claims.Iterate(start, end, func(key string, v any) bool {
		if seen >= offset {
			out = append(out, *(v.(*model.Attestation)))
		}
		seen++
		return len(out) >= limit // returning true stops the iteration
	})
	return out
}

// Stats returns the number of registered schemas and stored attestations.
func Stats() (schemaCount, attestationCount int) {
	return schemas.Size(), claims.Size()
}

// Render is the realm's web page.
func Render(path string) string {
	out := "# Assay\n\n"
	out += "A shared attestation registry. Issuers sign claims about addresses; "
	out += "each app chooses which issuers to trust.\n\n"
	out += "- schemas: " + strconv.Itoa(schemas.Size()) + "\n"
	out += "- attestations: " + strconv.Itoa(claims.Size()) + "\n\n"

	if schemas.Size() > 0 {
		out += "## Schemas\n\n"
		schemas.IterateByOffset(0, 20, func(name string, v any) bool {
			out += "- `" + name + "`: " + v.(*model.Schema).Description + "\n"
			return false
		})
	}
	return out
}
