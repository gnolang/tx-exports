package credential

// Credential represents an achievement submitted for verification.
type Credential struct {
    ID           string
    IssuerID     string
    Subject      string
    Title        string
    Description  string
    EvidenceURI  string
    EvidenceHash string
    CreatedAt    int64
    IssuedAt     int64
    ExpiresAt    int64
}

func (c Credential) Validate() error {
    if c.ID == "" {
        return ErrEmptyID{}
    }
    if c.IssuerID == "" {
        return ErrEmptyIssuerID{}
    }
    if c.Subject == "" {
        return ErrEmptySubject{}
    }
    if c.Title == "" {
        return ErrEmptyTitle{}
    }
    return nil
}

type ErrEmptyID struct{}

func (e ErrEmptyID) Error() string {
    return "credential ID is required"
}

type ErrEmptySubject struct{}

func (e ErrEmptySubject) Error() string {
    return "credential subject is required"
}

type ErrEmptyTitle struct{}

func (e ErrEmptyTitle) Error() string {
    return "credential title is required"
}

type ErrEmptyIssuerID struct{}

func (e ErrEmptyIssuerID) Error() string {
    return "credential issuer ID is required"
}
