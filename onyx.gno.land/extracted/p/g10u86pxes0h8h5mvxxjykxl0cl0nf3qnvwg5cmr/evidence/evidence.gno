// Package evidence is a claim bound to the digest it read.
//
// The rule it enforces is the one M7 put on bindings: an answer that cannot name what it read is a
// claim, and a claim with a policy attached looks more authoritative than it is. A decision claim
// additionally needs at least one citation, and `Check` refuses a digest that is not the one bound.
package evidence

const (
	// Bound means the claim was recorded against a digest.
	Bound = "bound"
	// Unbound means it never was.
	Unbound = "unbound"
)

// Claim is something asserted about a digest.
type Claim struct {
	Subject   string
	Digest    string
	Citations int
	Decision  bool
	Bound     bool
}

// Bind records a claim against the digest it read.
//
// The digest must be `sha256:` followed by 64 hex characters, because a digest with any other shape
// cannot be compared to another one; a decision claim needs a citation, because a decision that
// cites nothing cannot be checked by anybody.
func Bind(subject, digest string, citations int, decision bool) Claim {
	if subject == "" {
		panic("a claim needs a subject")
	}
	if !isDigest(digest) {
		panic("a digest is sha256: followed by 64 hex characters, not " + digest)
	}
	if citations < 0 {
		panic("a citation count cannot be negative")
	}
	if decision && citations < 1 {
		panic("a decision claim needs at least one citation")
	}
	return Claim{Subject: subject, Digest: digest, Citations: citations, Decision: decision,
		Bound: true}
}

// State answers with Bound or Unbound.
func (c Claim) State() string {
	if c.Bound {
		return Bound
	}
	return Unbound
}

// Check compares the claim's digest to the digest presented now, and returns the claim only when
// they match. A mismatch names both digests: "wrong digest" is a sentence nobody can act on.
func (c Claim) Check(digest string) Claim {
	if !c.Bound {
		panic("claim was never bound")
	}
	if digest != c.Digest {
		panic("claim was bound to " + c.Digest + ", not " + digest)
	}
	return c
}

func isDigest(digest string) bool {
	const prefix = "sha256:"
	if len(digest) != len(prefix)+64 {
		return false
	}
	for i := 0; i < len(prefix); i++ {
		if digest[i] != prefix[i] {
			return false
		}
	}
	for i := len(prefix); i < len(digest); i++ {
		c := digest[i]
		hex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !hex {
			return false
		}
	}
	return true
}
