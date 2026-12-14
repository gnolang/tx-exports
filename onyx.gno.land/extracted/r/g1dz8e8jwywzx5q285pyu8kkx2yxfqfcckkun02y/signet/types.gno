// Package signet implements Seedless Passkey Smart Accounts on Gno.land v1.8.1:
//   - Hardware-backed W3C WebAuthn (NIST P-256) authentication via p/p256 & p/webauthn
//   - Per-account isolated native g1... identities & direct ugnot custody via cur.Sub()
//   - Multi-device M-of-N Passkey key rings & rolling-window spending caps
//   - Untrusted gasless relayer fee caps & domain-separated anti-replay nonces
//   - Privacy-preserving RSA-2048/Ed25519 DKIM email recovery with timelock & Passkey veto
package signet

import (
	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/p256"
)

const (
	PkgPath = "gno.land/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet"

	DefaultAdminAddr        = address("g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y")
	DefaultSponsorGrant     = int64(200_000)   // 0.2 GNOT starter grant per account (capped)
	MaxSponsorGrant         = int64(1_000_000) // 1.0 GNOT hard ceiling
	DefaultTimelockBlocks   = int64(50)        // ~2-4 min timelock (vetoable anytime by Passkey)
	MinTimelockBlocks       = int64(5)
	DefaultWindowBlocks     = int64(720)       // ~1 hour rolling spending window
	MaxKeysPerAccount       = 8
	MaxAccountIDLen         = 32
	ProtocolVersion         = "v1.0.0"
)

// ActionTarget is implemented by external Gno.land realms that accept authenticated
// cross-realm calls from Signet Passkey Smart Accounts.
//
// When Signet invokes target.OnSignetAction(cross(sub), action, payload):
//   - cur.Previous().Address() is the Passkey account's isolated g1... sub-address.
//   - cur.Previous().PkgPath() is "<signetPkgPath>#<accountID>".
//   - cur.Previous().Subpath() is "<accountID>".
//   - The callee CANNOT mint a banker for cur.Previous() (IsCurrent() == false).
type ActionTarget interface {
	OnSignetAction(cur realm, action string, payload string) string
}

// RegisteredTarget links a human-readable target name to an ActionTarget implementation
// and its receiving address (used when attaching native ugnot to cross-realm actions).
type RegisteredTarget struct {
	Name        string
	PkgPath     string
	Address     address
	Target      ActionTarget
	Description string
	AddedHeight int64
}

// Passkey represents a registered hardware WebAuthn credential on a Smart Account.
type Passkey struct {
	KeyID       string
	CredIDHex   string
	PubX        []byte
	PubY        []byte
	Comb        *p256.CombTable // 4-Slice Joint Comb table (~441M gas verify)
	RPIDHash    [32]byte
	Origin      string
	Label       string
	SignCount   uint32
	AddedHeight int64
	Revoked     bool
}

// Policy defines an account's spending cap and multi-device authorization threshold.
type Policy struct {
	Threshold      int   // Required distinct Passkeys for high-value / policy actions (1..N)
	PerTxCapUgnot  int64 // Single-key per-tx cap; 0 = unlimited for 1-of-1, >0 requires Threshold keys above cap
	WindowBlocks   int64 // Rolling window length in blocks
	WindowCapUgnot int64 // Rolling window cap for single-key transfers; >0 requires Threshold keys above cap
	RequireUV      bool  // Require hardware User Verification (TouchID / FaceID / PIN)
}

// RecoveryState stores privacy-preserving DKIM email guardian config and any pending timelocked recovery.
type RecoveryState struct {
	GuardianHash        [32]byte // sha256(normalizedEmail + "|" + GuardianSalt); zero = unset
	GuardianSalt        string
	TimelockBlocks      int64
	Pending             bool
	PendingCredIDHex    string
	PendingPubX         []byte
	PendingPubY         []byte
	PendingRPIDHash     [32]byte
	PendingOrigin       string
	PendingLabel        string
	InitiatedHeight     int64
	UnlockHeight        int64
	InitiatedByDomain   string
	InitiatedBySelector string
}

// LastAssertionTelemetry records the most recent verified WebAuthn assertion for native gnoweb telemetry.
type LastAssertionTelemetry struct {
	Height     int64
	Action     string
	KeyID      string
	SignCount  uint32
	UP         bool
	UV         bool
	Nonce      uint64
	Relayer    address
	RelayerFee int64
}

// Account is a Seedless Passkey Smart Account with its own isolated cur.Sub(ID) g1... identity.
type Account struct {
	ID                string
	Address           address
	CreatedHeight     int64
	Nonce             uint64
	NextKeySeq        int
	Keys              []*Passkey
	Policy            Policy
	WindowStartHeight int64
	WindowSpentUgnot  int64
	Recovery          RecoveryState
	LastTelemetry     LastAssertionTelemetry
	TxCount           uint64
	GrantClaimed      bool
}

// DKIMKeyAnchor is an auditable on-chain DKIM selector public key (e.g. proton.me/protonmail, gmail.com/...).
type DKIMKeyAnchor struct {
	Domain        string
	Selector      string
	Algorithm     string // "rsa-sha256" or "ed25519-sha256"
	Modulus       []byte
	Exponent      []byte
	Ed25519Pub    []byte
	Active        bool
	DNSNote       string
	UpdatedHeight int64
}

// Protocol state
var (
	admin               address = DefaultAdminAddr
	paused              bool
	successorPath       string
	sponsorGrantUgnot   int64 = DefaultSponsorGrant
	totalVerifiedTxs    uint64
	totalDKIMRecoveries uint64
	totalDKIMVetos      uint64

	accountOrder []string
	accounts     map[string]*Account

	targetOrder []string
	targets     map[string]*RegisteredTarget

	dkimOrder           []string
	dkimAnchors         map[string]*DKIMKeyAnchor
	usedEmailNullifiers map[[32]byte]bool
)
