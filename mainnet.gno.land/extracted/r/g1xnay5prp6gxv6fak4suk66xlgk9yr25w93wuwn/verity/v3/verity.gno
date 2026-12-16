package verity

import (
	"gno.land/p/g1xnay5prp6gxv6fak4suk66xlgk9yr25w93wuwn/attestation"
	credential "gno.land/p/g1xnay5prp6gxv6fak4suk66xlgk9yr25w93wuwn/credential/v2"
	"gno.land/p/g1xnay5prp6gxv6fak4suk66xlgk9yr25w93wuwn/trustpolicy"
)

type Issuer struct {
	ID      string
	Account string
	Active  bool
}

var admin string
var initialized bool

var issuers = map[string]Issuer{}
var credentials = map[string]credential.Credential{}
var attestations = map[string]attestation.Attestation{}
var policies = map[string]trustpolicy.Policy{}

const AUTHORIZED_ADMIN = "g1xnay5prp6gxv6fak4suk66xlgk9yr25w93wuwn"

func Initialize(cur realm) {
    if initialized {
        panic("already initialized")
    }

    caller := cur.Previous().Address().String()
    if caller != AUTHORIZED_ADMIN {
        panic("authorized administrator only")
    }

    admin = AUTHORIZED_ADMIN
    initialized = true
}

func isAdmin(caller string) bool {
	return initialized && caller == admin
}

// GetAdmin returns the Verity realm administrator.
func GetAdmin() string {
    return admin
}

func RegisterIssuer(cur realm, id string, account string) {
	caller := cur.Previous().Address().String()

	if !isAdmin(caller) {
		panic("admin only")
	}
	if id == "" || account == "" {
		panic("issuer ID and account required")
	}
	if _, exists := issuers[id]; exists {
		panic("issuer already exists")
	}

	for _, existing := range issuers {
		if existing.Account == account && existing.Active {
			panic("account already registered as an active issuer")
		}
	}

	issuers[id] = Issuer{
		ID:      id,
		Account: account,
		Active:  true,
	}
}

func RevokeIssuer(cur realm, id string) {
	caller := cur.Previous().Address().String()

	if !isAdmin(caller) {
		panic("admin only")
	}

	issuer, exists := issuers[id]
	if !exists {
		panic("issuer not found")
	}

	issuer.Active = false
	issuers[id] = issuer
}

// GetIssuer returns a registered issuer by ID.
func GetIssuer(id string) Issuer {
    issuer, exists := issuers[id]
    if !exists {
        panic("issuer not found")
    }
    return issuer
}

// GetIssuersPublic returns all registered issuers.
func GetIssuersPublic() []Issuer {
    result := make([]Issuer, 0, len(issuers))
    for _, issuer := range issuers {
        result = append(result, issuer)
    }
    return result
}

// activeIssuerID returns the active issuer registration for an account.
func activeIssuerID(account string) string {
        issuerID := ""

        for id, issuer := range issuers {
                if issuer.Account == account && issuer.Active {
                        if issuerID != "" {
                                panic("multiple active issuer registrations found")
                        }
                        issuerID = id
                }
        }

        return issuerID
}

func SubmitCredential(
        cur realm,
        id string,
        subject string,
        title string,
        description string,
        evidenceURI string,
        evidenceHash string,
) {
        caller := cur.Previous().Address().String()
        issuerID := activeIssuerID(caller)

        if issuerID == "" {
                panic("active issuer authorization required")
        }

        record := credential.Credential{
                ID:           id,
                IssuerID:     issuerID,
                Subject:      subject,
                Title:        title,
                Description:  description,
                EvidenceURI:  evidenceURI,
                EvidenceHash: evidenceHash,
        }

        if err := record.Validate(); err != nil {
                panic(err.Error())
        }
        if _, exists := credentials[id]; exists {
                panic("credential already exists")
        }

        credentials[id] = record
}

func SubmitOfficialAttestation(
	cur realm,
	id string,
	credentialID string,
	statement string,
	issuedAt int64,
	expiresAt int64,
) {
	caller := cur.Previous().Address().String()

	record, exists := credentials[credentialID]
	if !exists {
		panic("credential not found")
	}
	if caller == record.Subject {
		panic("self-attestation prohibited")
	}
	if id == "" || statement == "" {
		panic("attestation ID and statement required")
	}
	if _, exists := attestations[id]; exists {
		panic("attestation already exists")
	}
	if expiresAt > 0 && expiresAt <= issuedAt {
		panic("expiration must be later than issuance")
	}

	issuerID := ""

	for registeredID, issuer := range issuers {
		if issuer.Account == caller && issuer.Active {
			if issuerID != "" {
				panic("multiple active issuer registrations found")
			}
			issuerID = registeredID
		}
	}

	if issuerID == "" {
		panic("active issuer authorization required")
	}

	if issuerID == record.IssuerID {
		panic("independent issuer attestation required")
	}

	attestations[id] = attestation.Attestation{
		ID:           id,
		CredentialID: credentialID,
		Subject:      record.Subject,
		Attester:     caller,
		AttesterType: "official",
		IssuerID:     issuerID,
		Statement:    statement,
		IssuedAt:     issuedAt,
		ExpiresAt:    expiresAt,
	}
}

func hasPeerAttested(credentialID string, caller string) bool {
	for _, existing := range attestations {
		if existing.CredentialID == credentialID &&
			existing.Attester == caller &&
			existing.AttesterType == "peer" {
			return true
		}
	}
	return false
}

func SubmitPeerAttestation(
	cur realm,
	id string,
	credentialID string,
	statement string,
	issuedAt int64,
	expiresAt int64,
) {
	caller := cur.Previous().Address().String()

	record, exists := credentials[credentialID]
	if !exists {
		panic("credential not found")
	}
	if caller == record.Subject {
		panic("self-attestation prohibited")
	}
	if id == "" || statement == "" {
		panic("attestation ID and statement required")
	}
	if _, exists := attestations[id]; exists {
		panic("attestation already exists")
	}
	if expiresAt > 0 && expiresAt <= issuedAt {
		panic("expiration must be later than issuance")
	}

	if hasPeerAttested(credentialID, caller) {
		panic("peer has already attested to this credential")
	}

	attestations[id] = attestation.Attestation{
		ID:           id,
		CredentialID: credentialID,
		Subject:      record.Subject,
		Attester:     caller,
		AttesterType: "peer",
		Statement:    statement,
		IssuedAt:     issuedAt,
		ExpiresAt:    expiresAt,
	}
}

func RevokeAttestation(cur realm, id string) {
	caller := cur.Previous().Address().String()

	record, exists := attestations[id]
	if !exists {
		panic("attestation not found")
	}

	if caller != record.Attester && !isAdmin(caller) {
		panic("attester or admin required")
	}

	record.Revoked = true
	attestations[id] = record
}

func CreatePolicy(
	cur realm,
	id string,
	name string,
	minOfficial int,
	minPeer int,
	allowPeer bool,
) {
	caller := cur.Previous().Address().String()

	if !isAdmin(caller) {
		panic("admin only")
	}
	if _, exists := policies[id]; exists {
		panic("policy already exists")
	}

	policy := trustpolicy.Policy{
		ID:               id,
		Name:             name,
		MinOfficial:      minOfficial,
		MinPeer:          minPeer,
		RequireOfficial:  minOfficial > 0,
		AllowPeer:        allowPeer,
		RequireUnexpired: true,
	}

	if !policy.Validate() {
		panic("invalid trust policy")
	}

	policies[id] = policy
}

func EvaluateTrust(
	cur realm,
	subject string,
	credentialID string,
	policyID string,
	now int64,
) bool {
	policy, exists := policies[policyID]
	if !exists {
		return false
	}

	record, exists := credentials[credentialID]
	if !exists || record.Subject != subject {
		return false
	}

	officialCount := 0
	peerCount := 0

	for _, item := range attestations {
		if item.CredentialID != credentialID {
			continue
		}
		if item.Subject != subject {
			continue
		}

		if policy.RequireUnexpired && !item.IsValid(now) {
			continue
		}
		if !policy.RequireUnexpired && item.Revoked {
			continue
		}

		if item.AttesterType == "official" {
			issuer, issuerExists := issuers[item.IssuerID]
			if issuerExists && issuer.Active {
				officialCount++
			}
		} else if item.AttesterType == "peer" && policy.AllowPeer {
			peerCount++
		}
	}

	return officialCount >= policy.MinOfficial &&
		peerCount >= policy.MinPeer
}

func GetCredential(id string) credential.Credential {
	record, exists := credentials[id]
	if !exists {
		panic("credential not found")
	}
	return record
}

func GetAttestation(id string) attestation.Attestation {
	record, exists := attestations[id]
	if !exists {
		panic("attestation not found")
	}
	return record
}

func GetPolicy(id string) trustpolicy.Policy {
	record, exists := policies[id]
	if !exists {
		panic("policy not found")
	}
	return record
}


// IssuerApplication represents an organisation's request to become
// an authorised Verity issuer.
type IssuerApplication struct {
    ID           string
    Applicant    string
    Organization string
    Description  string
    Status       string
}

var issuerApplications = map[string]IssuerApplication{}

func SubmitIssuerApplication(
    cur realm,
    id string,
    organization string,
    description string,
) {
    caller := cur.Previous().Address().String()

    if !initialized {
        panic("verity not initialized")
    }
    if id == "" || organization == "" || description == "" {
        panic("application ID, organization and description required")
    }
    if _, exists := issuerApplications[id]; exists {
        panic("application already exists")
    }

    for _, issuer := range issuers {
        if issuer.Account == caller && issuer.Active {
            panic("account is already an active issuer")
        }
    }

    for _, application := range issuerApplications {
        if application.Applicant == caller && application.Status == "pending" {
            panic("account already has a pending application")
        }
    }

    issuerApplications[id] = IssuerApplication{
        ID:           id,
        Applicant:    caller,
        Organization: organization,
        Description:  description,
        Status:       "pending",
    }
}

func ApproveIssuerApplication(
    cur realm,
    applicationID string,
    issuerID string,
) {
    caller := cur.Previous().Address().String()

    if !isAdmin(caller) {
        panic("admin only")
    }

    application, exists := issuerApplications[applicationID]
    if !exists {
        panic("application not found")
    }
    if application.Status != "pending" {
        panic("application is not pending")
    }
    if issuerID == "" {
        panic("issuer ID required")
    }
    if _, exists := issuers[issuerID]; exists {
        panic("issuer already exists")
    }

    for _, existing := range issuers {
        if existing.Account == application.Applicant && existing.Active {
            panic("account already registered as an active issuer")
        }
    }

    issuers[issuerID] = Issuer{
        ID:      issuerID,
        Account: application.Applicant,
        Active:  true,
    }

    application.Status = "approved"
    issuerApplications[applicationID] = application
}

func RejectIssuerApplication(cur realm, applicationID string) {
    caller := cur.Previous().Address().String()

    if !isAdmin(caller) {
        panic("admin only")
    }

    application, exists := issuerApplications[applicationID]
    if !exists {
        panic("application not found")
    }
    if application.Status != "pending" {
        panic("application is not pending")
    }

    application.Status = "rejected"
    issuerApplications[applicationID] = application
}

func GetIssuerApplication(id string) IssuerApplication {
    application, exists := issuerApplications[id]
    if !exists {
        panic("application not found")
    }
    return application
}

// GetIssuerApplications returns all submitted issuer applications.
// Access is restricted to the Verity admin.
func GetIssuerApplications(cur realm) []IssuerApplication {
    caller := cur.Previous().Address().String()

    if !isAdmin(caller) {
        panic("admin only")
    }

    applications := make([]IssuerApplication, 0, len(issuerApplications))
    for _, application := range issuerApplications {
        applications = append(applications, application)
    }

    return applications
}

// GetIssuerApplicationsPublic returns all submitted issuer applications.
// Application records are publicly readable; approval and rejection remain admin-only.
func GetIssuerApplicationsPublic() []IssuerApplication {
    applications := make([]IssuerApplication, 0, len(issuerApplications))
    for _, application := range issuerApplications {
        applications = append(applications, application)
    }

    return applications
}

// WithdrawIssuerApplication allows an applicant to withdraw
// their own pending issuer application.
func WithdrawIssuerApplication(cur realm, applicationID string) {
    caller := cur.Previous().Address().String()

    application, exists := issuerApplications[applicationID]
    if !exists {
        panic("application not found")
    }
    if application.Applicant != caller {
        panic("applicant only")
    }
    if application.Status != "pending" {
        panic("application is not pending")
    }

    application.Status = "withdrawn"
    issuerApplications[applicationID] = application
}

// Tracks whether legacy records have already been imported.
var legacyDataImported bool

// ImportLegacyData imports issuer registrations and applications from the
// previous Verity realm. Only the initialized realm administrator may call it.
func ImportLegacyData(
    cur realm,
    legacyIssuers []Issuer,
    legacyApplications []IssuerApplication,
) {
    caller := cur.Previous().Address().String()

    if !isAdmin(caller) {
        panic("admin only")
    }
    if legacyDataImported {
        panic("legacy data already imported")
    }

    for _, issuer := range legacyIssuers {
        if issuer.ID == "" || issuer.Account == "" {
            panic("legacy issuer ID and account required")
        }
        if _, exists := issuers[issuer.ID]; exists {
            panic("legacy issuer already exists")
        }
        if issuer.Active {
            for _, existing := range issuers {
                if existing.Account == issuer.Account && existing.Active {
                    panic("duplicate active issuer account")
                }
            }
        }
        issuers[issuer.ID] = issuer
    }

    for _, application := range legacyApplications {
        if application.ID == "" ||
            application.Applicant == "" ||
            application.Organization == "" ||
            application.Description == "" {
            panic("legacy application fields required")
        }
        if application.Status != "pending" &&
            application.Status != "approved" &&
            application.Status != "rejected" {
            panic("invalid legacy application status")
        }
        if _, exists := issuerApplications[application.ID]; exists {
            panic("legacy application already exists")
        }
        issuerApplications[application.ID] = application
    }

    legacyDataImported = true
}
