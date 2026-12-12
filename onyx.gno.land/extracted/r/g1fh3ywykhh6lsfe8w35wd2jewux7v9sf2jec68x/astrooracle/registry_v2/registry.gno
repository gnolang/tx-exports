// Package registry_v2 implements on-chain Signer & Validator onboarding applications
// for the AstroOracle v2 M-of-N Ed25519 committee (Phase H 3-of-5 -> 5-of-9 expansion).
package registry_v2

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const MaxApplications = 64

var (
	ErrUnauthorized     = errors.New("astrooracle/registry_v2: unauthorized caller")
	ErrInvalidPubKey    = errors.New("astrooracle/registry_v2: invalid 32-byte Ed25519 hex pubkey")
	ErrInvalidFields    = errors.New("astrooracle/registry_v2: invalid moniker or infra_spec")
	ErrInvalidEndpoint  = errors.New("astrooracle/registry_v2: endpoint_url must be https:// without whitespace and <= 160 chars")
	ErrAlreadyActive    = errors.New("astrooracle/registry_v2: pubkey already active in oracle_v2 signer set")
	ErrAlreadyApplied   = errors.New("astrooracle/registry_v2: active application already exists for pubkey")
	ErrAppNotFound      = errors.New("astrooracle/registry_v2: signer application not found")
	ErrNotPending       = errors.New("astrooracle/registry_v2: application must be PENDING for applicant update")
	ErrInvalidStatus    = errors.New("astrooracle/registry_v2: status must be PENDING, APPROVED, or REJECTED")
	ErrRegistryFull     = errors.New("astrooracle/registry_v2: registry full with active PENDING/APPROVED applications")
)

var canonicalRegions = []string{
	"ap-southeast",
	"ap-northeast",
	"eu-central",
	"eu-west",
	"us-east",
	"us-west",
	"other",
}

// SignerApplication records an operator's on-chain validator application.
type SignerApplication struct {
	ID            uint64
	Applicant     address
	PubKeyHex     string
	Moniker       string
	Organization  string
	Region        string
	RegionLabel   string
	Contact       string
	InfraSpec     string
	EndpointURL   string
	Status        string // PENDING | APPROVED | REJECTED | WITHDRAWN
	ReviewNote    string
	AppliedHeight int64
	AppliedTime   int64
	UpdatedHeight int64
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

func normalizeRegion(raw string) (string, string) {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) > 64 {
		trimmed = trimmed[:64]
	}
	lower := strings.ToLower(trimmed)
	switch {
	case strings.Contains(lower, "ap-southeast") || strings.Contains(lower, "singapore"):
		if trimmed == "" {
			trimmed = "Singapore (ap-southeast-1)"
		}
		return "ap-southeast", trimmed
	case strings.Contains(lower, "ap-northeast") || strings.Contains(lower, "tokyo"):
		if trimmed == "" {
			trimmed = "Tokyo (ap-northeast-1)"
		}
		return "ap-northeast", trimmed
	case strings.Contains(lower, "eu-central") || strings.Contains(lower, "frankfurt") || strings.Contains(lower, "zurich"):
		if trimmed == "" {
			trimmed = "Frankfurt (eu-central-1)"
		}
		return "eu-central", trimmed
	case strings.Contains(lower, "eu-west") || strings.Contains(lower, "london") || strings.Contains(lower, "dublin"):
		if trimmed == "" {
			trimmed = "London (eu-west-2)"
		}
		return "eu-west", trimmed
	case strings.Contains(lower, "us-east") || strings.Contains(lower, "virginia"):
		if trimmed == "" {
			trimmed = "Virginia (us-east-1)"
		}
		return "us-east", trimmed
	case strings.Contains(lower, "us-west") || strings.Contains(lower, "oregon"):
		if trimmed == "" {
			trimmed = "Oregon (us-west-2)"
		}
		return "us-west", trimmed
	default:
		if trimmed == "" {
			trimmed = "Other"
		}
		return "other", trimmed
	}
}

func validateEndpointURL(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", nil
	}
	if len(trimmed) > 160 {
		return "", ErrInvalidEndpoint
	}
	if strings.ContainsAny(trimmed, " \t\r\n") {
		return "", ErrInvalidEndpoint
	}
	if !strings.HasPrefix(strings.ToLower(trimmed), "https://") || len(trimmed) <= len("https://") {
		return "", ErrInvalidEndpoint
	}
	return trimmed, nil
}

func trimOptionalField(raw string, maxLen int) string {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) > maxLen {
		return trimmed[:maxLen]
	}
	return trimmed
}

func moveToTail(pubHex string) {
	for i, existing := range appOrder {
		if existing == pubHex {
			appOrder = append(appOrder[:i], appOrder[i+1:]...)
			break
		}
	}
	appOrder = append(appOrder, pubHex)
}

func evictOneInactiveOrPanic() {
	for i, key := range appOrder {
		existing, ok := appsByPubKey[key]
		if !ok || existing.Status == "REJECTED" || existing.Status == "WITHDRAWN" {
			appOrder = append(appOrder[:i], appOrder[i+1:]...)
			delete(appsByPubKey, key)
			return
		}
	}
	panic(ErrRegistryFull)
}

// ApplyAsSigner registers an operator's Ed25519 signing key and metadata for Phase H quorum review.
func ApplyAsSigner(
	cur realm,
	pubKeyHex, moniker, organization, region, contact, infraSpec, endpointURL string,
) uint64 {
	normPub := types_v2.NormalizeHex(pubKeyHex)
	pubBytes, err := hex.DecodeString(normPub)
	if err != nil || len(pubBytes) != 32 {
		panic(ErrInvalidPubKey)
	}

	moniker = strings.TrimSpace(moniker)
	infraSpec = strings.TrimSpace(infraSpec)
	if moniker == "" || len(moniker) > 64 || infraSpec == "" || len(infraSpec) > 256 {
		panic(ErrInvalidFields)
	}

	cleanEndpoint, err := validateEndpointURL(endpointURL)
	if err != nil {
		panic(err)
	}

	for _, active := range oracle_v2.ListSigners() {
		if types_v2.NormalizeHex(active.PubKeyHex) == normPub {
			panic(ErrAlreadyActive)
		}
	}

	existing, exists := appsByPubKey[normPub]
	if exists && (existing.Status == "PENDING" || existing.Status == "APPROVED") {
		panic(ErrAlreadyApplied)
	}

	if !exists && len(appOrder) >= MaxApplications {
		evictOneInactiveOrPanic()
	}

	regionCode, regionLabel := normalizeRegion(region)
	height := runtime.ChainHeight()
	nowSec := time.Now().Unix()

	nextAppID++
	app := &SignerApplication{
		ID:            nextAppID,
		Applicant:     cur.Previous().Address(),
		PubKeyHex:     normPub,
		Moniker:       moniker,
		Organization:  trimOptionalField(organization, 96),
		Region:        regionCode,
		RegionLabel:   regionLabel,
		Contact:       trimOptionalField(contact, 96),
		InfraSpec:     infraSpec,
		EndpointURL:   cleanEndpoint,
		Status:        "PENDING",
		ReviewNote:    "",
		AppliedHeight: height,
		AppliedTime:   nowSec,
		UpdatedHeight: height,
	}

	moveToTail(normPub)
	appsByPubKey[normPub] = app

	chain.Emit(
		"SignerApplicationSubmitted",
		"id", strconv.FormatUint(app.ID, 10),
		"pubkey", normPub,
		"moniker", moniker,
		"region", regionCode,
	)
	return app.ID
}

// WithdrawApplication allows the original applicant to withdraw a PENDING application.
func WithdrawApplication(cur realm, pubKeyHex string) {
	normPub := types_v2.NormalizeHex(pubKeyHex)
	app, ok := appsByPubKey[normPub]
	if !ok {
		panic(ErrAppNotFound)
	}
	if cur.Previous().Address() != app.Applicant {
		panic(ErrUnauthorized)
	}
	if app.Status != "PENDING" {
		panic(ErrNotPending)
	}
	app.Status = "WITHDRAWN"
	app.UpdatedHeight = runtime.ChainHeight()
	chain.Emit("SignerApplicationWithdrawn", "id", strconv.FormatUint(app.ID, 10), "pubkey", normPub)
}

// UpdateApplicationMetadata allows the original applicant to update region/contact/infra/endpoint while PENDING.
func UpdateApplicationMetadata(cur realm, pubKeyHex, region, contact, infraSpec, endpointURL string) {
	normPub := types_v2.NormalizeHex(pubKeyHex)
	app, ok := appsByPubKey[normPub]
	if !ok {
		panic(ErrAppNotFound)
	}
	if cur.Previous().Address() != app.Applicant {
		panic(ErrUnauthorized)
	}
	if app.Status != "PENDING" {
		panic(ErrNotPending)
	}

	infraSpec = strings.TrimSpace(infraSpec)
	if infraSpec == "" || len(infraSpec) > 256 {
		panic(ErrInvalidFields)
	}
	cleanEndpoint, err := validateEndpointURL(endpointURL)
	if err != nil {
		panic(err)
	}

	regionCode, regionLabel := normalizeRegion(region)
	app.Region = regionCode
	app.RegionLabel = regionLabel
	app.Contact = trimOptionalField(contact, 96)
	app.InfraSpec = infraSpec
	app.EndpointURL = cleanEndpoint
	app.UpdatedHeight = runtime.ChainHeight()

	chain.Emit("SignerApplicationUpdated", "id", strconv.FormatUint(app.ID, 10), "pubkey", normPub, "region", regionCode)
}

// ReviewApplication allows oracle_v2 Admin to mark a signer application APPROVED, REJECTED, or PENDING.
func ReviewApplication(cur realm, pubKeyHex, status, reviewNote string) {
	if cur.Previous().Address() != oracle_v2.Admin() {
		panic(ErrUnauthorized)
	}
	normPub := types_v2.NormalizeHex(pubKeyHex)
	app, ok := appsByPubKey[normPub]
	if !ok {
		panic(ErrAppNotFound)
	}
	normStatus := strings.ToUpper(strings.TrimSpace(status))
	if normStatus != "PENDING" && normStatus != "APPROVED" && normStatus != "REJECTED" {
		panic(ErrInvalidStatus)
	}
	app.Status = normStatus
	app.ReviewNote = trimOptionalField(reviewNote, 200)
	app.UpdatedHeight = runtime.ChainHeight()
	chain.Emit("SignerApplicationReviewed", "pubkey", normPub, "status", normStatus)
}

func targetExpansionStage(activeCount int) string {
	if activeCount < 5 {
		return "3-of-5"
	}
	if activeCount < 9 {
		return "5-of-9"
	}
	return "9+"
}

func computeRegionCounts() map[string]int {
	counts := make(map[string]int, len(canonicalRegions))
	for _, code := range canonicalRegions {
		counts[code] = 0
	}
	for _, pub := range appOrder {
		app, ok := appsByPubKey[pub]
		if !ok || app.Status == "REJECTED" || app.Status == "WITHDRAWN" {
			continue
		}
		if _, known := counts[app.Region]; known {
			counts[app.Region]++
		} else {
			counts["other"]++
		}
	}
	return counts
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", `\r`)
	s = strings.ReplaceAll(s, "\t", `\t`)
	return s
}

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(escapeJSON(s))
	b.WriteByte('"')
}

// ExportApplicationsJSON returns committee expansion metadata, region counts, and recorded applications as JSON.
func ExportApplicationsJSON() string {
	activeSigners := len(oracle_v2.ListSigners())
	threshold := oracle_v2.GetThreshold()
	stage := targetExpansionStage(activeSigners)
	regionCounts := computeRegionCounts()

	var b strings.Builder
	b.WriteString(`{"total_applications":`)
	b.WriteString(strconv.FormatUint(nextAppID, 10))
	b.WriteString(`,"admin":`)
	writeJSONStr(&b, oracle_v2.Admin().String())
	b.WriteString(`,"oracle_threshold":`)
	b.WriteString(strconv.Itoa(threshold))
	b.WriteString(`,"active_oracle_signers":`)
	b.WriteString(strconv.Itoa(activeSigners))
	b.WriteString(`,"target_stage":`)
	writeJSONStr(&b, stage)
	b.WriteString(`,"region_counts":{`)
	for i, code := range canonicalRegions {
		if i > 0 {
			b.WriteByte(',')
		}
		writeJSONStr(&b, code)
		b.WriteByte(':')
		b.WriteString(strconv.Itoa(regionCounts[code]))
	}
	b.WriteString(`},"applications":[`)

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
		b.WriteString(`,"applicant":`)
		writeJSONStr(&b, app.Applicant.String())
		b.WriteString(`,"pub_key_hex":`)
		writeJSONStr(&b, app.PubKeyHex)
		b.WriteString(`,"moniker":`)
		writeJSONStr(&b, app.Moniker)
		b.WriteString(`,"organization":`)
		writeJSONStr(&b, app.Organization)
		b.WriteString(`,"region":`)
		writeJSONStr(&b, app.Region)
		b.WriteString(`,"region_label":`)
		writeJSONStr(&b, app.RegionLabel)
		b.WriteString(`,"contact":`)
		writeJSONStr(&b, app.Contact)
		b.WriteString(`,"infra_spec":`)
		writeJSONStr(&b, app.InfraSpec)
		b.WriteString(`,"endpoint_url":`)
		writeJSONStr(&b, app.EndpointURL)
		b.WriteString(`,"status":`)
		writeJSONStr(&b, app.Status)
		b.WriteString(`,"review_note":`)
		writeJSONStr(&b, app.ReviewNote)
		b.WriteString(`,"applied_height":`)
		b.WriteString(strconv.FormatInt(app.AppliedHeight, 10))
		b.WriteString(`,"applied_time":`)
		b.WriteString(strconv.FormatInt(app.AppliedTime, 10))
		b.WriteString(`,"updated_height":`)
		b.WriteString(strconv.FormatInt(app.UpdatedHeight, 10))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb summary and table of Phase H signer onboarding applications.
func Render(_ string) string {
	activeSigners := len(oracle_v2.ListSigners())
	threshold := oracle_v2.GetThreshold()
	stage := targetExpansionStage(activeSigners)
	regionCounts := computeRegionCounts()

	var b strings.Builder
	b.WriteString("# AstroOracle Phase H Signer Onboarding Registry (v2)\n\n")
	b.WriteString("- **Oracle Quorum:** " + strconv.Itoa(threshold) + " / " + strconv.Itoa(activeSigners) + " (Target: `" + stage + "`)\n")
	b.WriteString("- **Total Applications:** " + strconv.FormatUint(nextAppID, 10) + "\n")
	b.WriteString("- **Regions:** ")
	for i, code := range canonicalRegions {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(code + "=" + strconv.Itoa(regionCounts[code]))
	}
	b.WriteString("\n\n")

	if len(appOrder) == 0 {
		b.WriteString("_No signer applications recorded yet._\n")
		return b.String()
	}

	b.WriteString("| ID | Moniker | Organization | Region | Status | Endpoint | Ed25519 PubKey |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(appOrder) - 1; i >= 0; i-- {
		app, ok := appsByPubKey[appOrder[i]]
		if !ok {
			continue
		}
		ep := app.EndpointURL
		if ep == "" {
			ep = "push-only"
		}
		b.WriteString("| #" + strconv.FormatUint(app.ID, 10) +
			" | " + app.Moniker +
			" | " + app.Organization +
			" | " + app.Region +
			" | " + app.Status +
			" | " + ep +
			" | `" + app.PubKeyHex + "` |\n")
	}
	return b.String()
}
