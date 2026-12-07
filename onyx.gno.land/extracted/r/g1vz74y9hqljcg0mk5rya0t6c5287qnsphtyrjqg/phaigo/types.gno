package phaigo

import "gno.land/p/nt/avl/v0"

const (
	MaxBatchRecipients = 200
	MaxPacketSlots     = 500
	MaxMemoLength      = 140
	MinExpirySeconds   = 60
	MaxExpirySeconds   = 365 * 86400
	MinCommitDelayBlks = 1   // a reveal must land at least one block after its commit
	CommitTTLBlocks    = 100 // a commit older than this can no longer be revealed
	NativeDenom        = "ugnot"

	KindLink    = "link"
	KindPacket  = "packet"
	KindAirdrop = "airdrop"
	KindBatch   = "batch"
)

type AssetKind uint8

const (
	AssetNative AssetKind = 0 // ugnot
	AssetGRC20  AssetKind = 1 // a token registered in r/nt/grc20reg
)

// Asset identifies what a drop holds. TokenKey is the grc20reg key
// ("<realm path>.<symbol>") for GRC20 and empty for ugnot.
type Asset struct {
	Kind     AssetKind
	TokenKey string
}

// Key is the bookkeeping key used for liabilities: "ugnot" or the token key.
func (a Asset) Key() string {
	if a.Kind == AssetNative {
		return NativeDenom
	}
	return a.TokenKey
}

// LinkDrop locks an amount behind the hash of a secret that travels in a link.
type LinkDrop struct {
	ID            uint64
	Creator       address
	Asset         Asset
	Amount        int64
	SecretHash    string
	Memo          string
	RequireCommit bool
	CreatedAt     int64
	ExpiresAt     int64
	Claimed       bool
	ClaimedBy     address
	ClaimedAt     int64
	Refunded      bool
}

// RedPacket splits one pool between up to TotalSlots distinct addresses.
type RedPacket struct {
	ID              uint64
	Creator         address
	Asset           Asset
	TotalAmount     int64
	RemainingAmount int64
	TotalSlots      int64
	RemainingSlots  int64
	MinUnit         int64
	Random          bool
	SecretHash      string // empty: anyone may claim
	Seed            string
	Memo            string
	RequireCommit   bool
	CreatedAt       int64
	ExpiresAt       int64
	Refunded        bool
	Claimers        *avl.Tree // address -> *PacketClaim
	ClaimOrder      *avl.Tree // padded slot index -> address
}

type PacketClaim struct {
	Claimer   address
	Amount    int64
	ClaimedAt int64
	SlotIndex int64
}

// MerkleAirdrop lets the addresses committed to in MerkleRoot claim their
// amount with a proof.
type MerkleAirdrop struct {
	ID              uint64
	Creator         address
	Asset           Asset
	TotalAmount     int64
	RemainingAmount int64
	MerkleRoot      string
	Memo            string
	CreatedAt       int64
	ExpiresAt       int64
	Refunded        bool
	ClaimCount      int64
	ClaimedIndices  *avl.Tree // padded index -> address
}

// Batch records a completed one-transaction disperse.
type Batch struct {
	ID         uint64
	Creator    address
	Asset      Asset
	Total      int64
	Recipients int64
	Memo       string
	CreatedAt  int64
}

type ClaimCommit struct {
	CommitHash  string
	BlockHeight int64
}

type ProtocolStats struct {
	TotalLinkDrops           int64
	TotalPackets             int64
	TotalBatches             int64
	TotalAirdrops            int64
	TotalClaims              int64
	TotalDispersedRecipients int64
}
