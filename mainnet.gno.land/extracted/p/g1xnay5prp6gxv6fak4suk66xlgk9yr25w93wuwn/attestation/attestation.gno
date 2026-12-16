package attestation

type Attestation struct {
    ID             string
    CredentialID   string
    Subject        string
    Attester       string
    AttesterType   string
    IssuerID       string
    Statement      string
    IssuedAt       int64
    ExpiresAt      int64
    Revoked        bool
}

func (a Attestation) IsValid(now int64) bool {
    if a.ID == "" || a.CredentialID == "" {
        return false
    }
    if a.Subject == "" || a.Attester == "" {
        return false
    }
    if a.Subject == a.Attester || a.Revoked {
        return false
    }
    if a.AttesterType == "official" && a.IssuerID == "" {
        return false
    }
    if a.AttesterType == "peer" && a.IssuerID != "" {
        return false
    }
    if a.AttesterType != "official" && a.AttesterType != "peer" {
        return false
    }
    if a.ExpiresAt > 0 && now >= a.ExpiresAt {
        return false
    }
    return true
}
