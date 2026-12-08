// Package registry implements on-chain Signer & Validator onboarding applications
// for the AstroOracle M-of-N Ed25519 committee.
package registry

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle"
)

const MaxApplications = 64

var (
	ErrUnauthorized     = errors.New("astrooracle/registry: unauthorized caller")
	ErrInvalidPubKey    = errors.New("astrooracle/registry: invalid 32-byte Ed25519 hex pubkey")
	ErrInvalidFields    = errors.New("astrooracle/registry: moniker and infra_spec are required")
	ErrAlreadyActive    = errors.New("astrooracle/registry: pubkey already active in oracle signer set")
	ErrAlreadyApplied   = errors.New("astrooracle/registry: application already exists for pubkey")
	ErrAppNotFound      = errors.New("astrooracle/registry: signer application not found")
	ErrInvalidStatus    = errors.New("astrooracle/registry: status must be PENDING, APPROVED, or REJECTED")
)

// SignerApplication records an operator's on-chain validator application.
type SignerApplication struct {
	ID            uint64
	Applicant     address
	PubKeyHex     string
	Moniker       string
	Organization  string
	Region        string
	Contact       string
	InfraSpec     string
	Status        string // PENDING | APPROVED | REJECTED
	ReviewNote    string
	AppliedHeight int64
	AppliedTime   int64
}

var (
	nextAppID    uint64
	appOrder     []string
	appsByPubKey map[string]*SignerApplication
)

func init(cur realm) {
	_ = cur
	appsByPubKey = make(map[string]*SignerApplication)
}

// ApplyAsSigner registers an operator's Ed25519 signing key and metadata for quorum review.
func ApplyAsSigner(
	cur realm,
	pubKeyHex, moniker, organization, region, contact, infraSpec string,
) uint64 {
	normPub := types.NormalizeHex(pubKeyHex)
	pubBytes, err := hex.DecodeString(normPub)
	if err != nil || len(pubBytes) != 32 {
		panic(ErrInvalidPubKey)
	}

	moniker = strings.TrimSpace(moniker)
	infraSpec = strings.TrimSpace(infraSpec)
	if moniker == "" || len(moniker) > 64 || infraSpec == "" || len(infraSpec) > 256 {
		panic(ErrInvalidFields)
	}

	for _, active := range oracle.ListSigners() {
		if types.NormalizeHex(active.PubKeyHex) == normPub {
			panic(ErrAlreadyActive)
		}
	}
	if _, exists := appsByPubKey[normPub]; exists {
		panic(ErrAlreadyApplied)
	}

	nextAppID++
	app := &SignerApplication{
		ID:            nextAppID,
		Applicant:     cur.Previous().Address(),
		PubKeyHex:     normPub,
		Moniker:       moniker,
		Organization:  strings.TrimSpace(organization),
		Region:        strings.TrimSpace(region),
		Contact:       strings.TrimSpace(contact),
		InfraSpec:     infraSpec,
		Status:        "PENDING",
		ReviewNote:    "",
		AppliedHeight: runtime.ChainHeight(),
		AppliedTime:   time.Now().Unix(),
	}

	if len(appOrder) >= MaxApplications {
		oldest := appOrder[0]
		appOrder = appOrder[1:]
		delete(appsByPubKey, oldest)
	}
	appOrder = append(appOrder, normPub)
	appsByPubKey[normPub] = app

	chain.Emit("SignerApplicationSubmitted", "id", strconv.FormatUint(app.ID, 10), "pubkey", normPub, "moniker", moniker)
	return app.ID
}

// ReviewApplication allows Admin to mark a signer application APPROVED, REJECTED, or PENDING.
func ReviewApplication(cur realm, pubKeyHex, status, reviewNote string) {
	if cur.Previous().Address() != oracle.Admin() {
		panic(ErrUnauthorized)
	}
	normPub := types.NormalizeHex(pubKeyHex)
	app, ok := appsByPubKey[normPub]
	if !ok {
		panic(ErrAppNotFound)
	}
	normStatus := strings.ToUpper(strings.TrimSpace(status))
	if normStatus != "PENDING" && normStatus != "APPROVED" && normStatus != "REJECTED" {
		panic(ErrInvalidStatus)
	}
	app.Status = normStatus
	app.ReviewNote = strings.TrimSpace(reviewNote)
	chain.Emit("SignerApplicationReviewed", "pubkey", normPub, "status", normStatus)
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return s
}

// ExportApplicationsJSON returns all recorded signer onboarding applications as JSON.
func ExportApplicationsJSON() string {
	var b strings.Builder
	b.WriteString(`{"total_applications":`)
	b.WriteString(strconv.FormatUint(nextAppID, 10))
	b.WriteString(`,"admin":"`)
	b.WriteString(escapeJSON(oracle.Admin().String()))
	b.WriteString(`","applications":[`)

	first := true
	for i := len(appOrder) - 1; i >= 0; i-- {
		app, ok := appsByPubKey[appOrder[i]]
		if !ok {
			continue
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":`)
		b.WriteString(strconv.FormatUint(app.ID, 10))
		b.WriteString(`,"applicant":"`)
		b.WriteString(escapeJSON(app.Applicant.String()))
		b.WriteString(`","pub_key_hex":"`)
		b.WriteString(escapeJSON(app.PubKeyHex))
		b.WriteString(`","moniker":"`)
		b.WriteString(escapeJSON(app.Moniker))
		b.WriteString(`","organization":"`)
		b.WriteString(escapeJSON(app.Organization))
		b.WriteString(`","region":"`)
		b.WriteString(escapeJSON(app.Region))
		b.WriteString(`","contact":"`)
		b.WriteString(escapeJSON(app.Contact))
		b.WriteString(`","infra_spec":"`)
		b.WriteString(escapeJSON(app.InfraSpec))
		b.WriteString(`","status":"`)
		b.WriteString(app.Status)
		b.WriteString(`","review_note":"`)
		b.WriteString(escapeJSON(app.ReviewNote))
		b.WriteString(`","applied_height":`)
		b.WriteString(strconv.FormatInt(app.AppliedHeight, 10))
		b.WriteString(`,"applied_time":`)
		b.WriteString(strconv.FormatInt(app.AppliedTime, 10))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb table of validator / signer onboarding applications.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroOracle Signer Onboarding Registry\n\n")
	b.WriteString("- **Total Applications:** " + strconv.FormatUint(nextAppID, 10) + "\n\n")
	if len(appOrder) == 0 {
		b.WriteString("_No pending signer applications yet._\n")
		return b.String()
	}
	b.WriteString("| ID | Moniker | Organization | Region | Status | Ed25519 PubKey |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(appOrder) - 1; i >= 0; i-- {
		app, ok := appsByPubKey[appOrder[i]]
		if !ok {
			continue
		}
		b.WriteString("| #" + strconv.FormatUint(app.ID, 10) + " | " + app.Moniker + " | " + app.Organization + " | " + app.Region + " | " + app.Status + " | `" + app.PubKeyHex + "` |\n")
	}
	return b.String()
}
