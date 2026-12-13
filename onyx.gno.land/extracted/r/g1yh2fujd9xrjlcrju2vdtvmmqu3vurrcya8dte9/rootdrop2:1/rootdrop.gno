// Package rootdrop is Rootdrop: a Merkle-proof airdrop distributor realm
// for Gno.land.
//
// A creator funds a campaign with native ugnot and commits to the whole
// recipient list with a single 32-byte Merkle root. Recipients claim by
// presenting a Merkle proof; the realm verifies the proof on-chain and
// pays out. The recipient list itself never touches the chain, so a
// campaign for ten people and a campaign for a hundred thousand people
// cost the same to create. After the deadline height the creator can
// reclaim whatever was not claimed.
//
// Leaf encoding (versioned, domain-separated):
//
//	leaf = sha256("rootdrop/v1|<index>|<address>|<amountUgnot>")
//
// Internal nodes use commutative (sorted-pair) hashing:
//
//	node = sha256(min(a,b) || max(a,b))
//
// so proofs carry no left/right flags. The companion builder in
// tools/merkle.py (Python standard library only) produces roots and
// proofs in exactly this format.
package rootdrop2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	denom         = "ugnot"
	leafDomain    = "rootdrop/v1"
	maxLeafCount  = 1000000
	maxProofDepth = 32 // 2^32 leaves is far beyond maxLeafCount
	maxTitleLen   = 80
)

// Campaign is one funded airdrop committed to a Merkle root.
type Campaign struct {
	ID             int64
	Creator        address
	Title          string
	RootHex        string
	LeafCount      int
	Total          int64 // ugnot funded at creation
	ClaimedTotal   int64 // ugnot paid out so far
	ClaimCount     int
	DeadlineHeight int64
	Reclaimed      bool
}

var (
	campaigns []*Campaign
	claimed   = map[string]bool{} // "<campaignID>:<index>" -> true
)

// LeafHash returns the hex leaf hash for one allocation. It is exported
// so creators and claimants can verify a leaf off-chain against the
// exact code the realm runs.
func LeafHash(index int, addr string, amount int64) string {
	pre := leafDomain + "|" + strconv.Itoa(index) + "|" + addr + "|" + strconv.FormatInt(amount, 10)
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// Verify checks a Merkle proof for one allocation against a root.
// Pure function: no state is read or written.
func Verify(rootHex string, index int, addr string, amount int64, proof []string) bool {
	if len(proof) > maxProofDepth || index < 0 || amount <= 0 {
		return false
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != sha256.Size {
		return false
	}
	node, err := hex.DecodeString(LeafHash(index, addr, amount))
	if err != nil {
		return false
	}
	for _, siblingHex := range proof {
		sibling, err := hex.DecodeString(siblingHex)
		if err != nil || len(sibling) != sha256.Size {
			return false
		}
		node = hashPair(node, sibling)
	}
	return hex.EncodeToString(node) == strings.ToLower(rootHex)
}

// hashPair hashes two nodes commutatively: order does not matter.
func hashPair(a, b []byte) []byte {
	lo, hi := a, b
	if hex.EncodeToString(a) > hex.EncodeToString(b) {
		lo, hi = b, a
	}
	buf := make([]byte, 0, 2*sha256.Size)
	buf = append(buf, lo...)
	buf = append(buf, hi...)
	sum := sha256.Sum256(buf)
	return sum[:]
}

// CreateCampaign funds a new airdrop. Send the full campaign budget as
// ugnot with the call; it is held by the realm until claimed or
// reclaimed. Returns the campaign ID.
func CreateCampaign(cur realm, title, rootHex string, leafCount int, deadlineHeight int64) int64 {
	caller := mustUserCaller(cur)
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			panic("rootdrop: only ugnot funding is accepted")
		}
	}
	total := sent.AmountOf(denom)
	if total <= 0 {
		panic("rootdrop: campaign must be funded with ugnot sent with the call")
	}
	if len(title) == 0 || len(title) > maxTitleLen {
		panic("rootdrop: title must be 1-80 characters")
	}
	for _, ch := range title {
		ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
			(ch >= '0' && ch <= '9') || ch == ' ' || ch == '-' ||
			ch == '_' || ch == '.' || ch == ',' || ch == '\''
		if !ok {
			panic("rootdrop: title contains unsupported characters")
		}
	}
	root, err := hex.DecodeString(rootHex)
	if err != nil || len(root) != sha256.Size {
		panic("rootdrop: rootHex must be 64 hex characters (32 bytes)")
	}
	if leafCount < 1 || leafCount > maxLeafCount {
		panic("rootdrop: leafCount out of range")
	}
	if deadlineHeight <= runtime.ChainHeight() {
		panic("rootdrop: deadlineHeight must be in the future")
	}

	id := int64(len(campaigns))
	campaigns = append(campaigns, &Campaign{
		ID:             id,
		Creator:        caller,
		Title:          title,
		RootHex:        strings.ToLower(rootHex),
		LeafCount:      leafCount,
		Total:          total,
		DeadlineHeight: deadlineHeight,
	})
	return id
}

// Claim pays the caller's allocation if the Merkle proof verifies.
// The leaf binds index, caller address, and amount, so a proof cannot
// be replayed by another address or for a different amount, and each
// index can be claimed exactly once per campaign.
// Claim takes the proof as comma-separated hex siblings: MsgCall
// arguments cannot carry []string (vm convertArgToGno rejects slice
// types other than []byte), so the wire format is one CSV string.
func Claim(cur realm, campaignID int64, index int, amount int64, proofCSV string) int64 {
	proof := parseProofCSV(proofCSV)
	caller := mustUserCaller(cur)
	c := mustCampaign(campaignID)
	if c.Reclaimed {
		panic("rootdrop: campaign already reclaimed")
	}
	if runtime.ChainHeight() > c.DeadlineHeight {
		panic("rootdrop: claim deadline has passed")
	}
	if index < 0 || index >= c.LeafCount {
		panic("rootdrop: index out of range")
	}
	key := strconv.FormatInt(campaignID, 10) + ":" + strconv.Itoa(index)
	if claimed[key] {
		panic("rootdrop: allocation already claimed")
	}
	if !Verify(c.RootHex, index, caller.String(), amount, proof) {
		panic("rootdrop: invalid Merkle proof")
	}
	if c.ClaimedTotal+amount > c.Total {
		panic("rootdrop: claim exceeds remaining campaign funds")
	}

	// Effects before interaction: mark claimed and account first.
	claimed[key] = true
	c.ClaimedTotal += amount
	c.ClaimCount++

	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(denom, amount)))
	return amount
}

func parseProofCSV(proofCSV string) []string {
	if proofCSV == "" {
		return nil
	}
	return strings.Split(proofCSV, ",")
}

// Reclaim returns unclaimed funds to the creator after the deadline.
func Reclaim(cur realm, campaignID int64) int64 {
	caller := mustUserCaller(cur)
	c := mustCampaign(campaignID)
	if caller != c.Creator {
		panic("rootdrop: only the creator can reclaim")
	}
	if runtime.ChainHeight() <= c.DeadlineHeight {
		panic("rootdrop: deadline has not passed yet")
	}
	if c.Reclaimed {
		panic("rootdrop: already reclaimed")
	}
	remaining := c.Total - c.ClaimedTotal
	c.Reclaimed = true
	if remaining > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).
			SendCoins(cur.Address(), c.Creator, chain.NewCoins(chain.NewCoin(denom, remaining)))
	}
	return remaining
}

// CampaignCount returns how many campaigns exist.
func CampaignCount() int {
	return len(campaigns)
}

// IsClaimed reports whether an allocation index was already claimed.
func IsClaimed(campaignID int64, index int) bool {
	return claimed[strconv.FormatInt(campaignID, 10)+":"+strconv.Itoa(index)]
}

func mustCampaign(id int64) *Campaign {
	if id < 0 || id >= int64(len(campaigns)) {
		panic("rootdrop: campaign not found")
	}
	return campaigns[id]
}

// Render serves the realm home page and per-campaign pages as Markdown
// for gnoweb. Paths: "" (list), "campaign/<id>", "how" (instructions).
func Render(path string) string {
	if path == "how" {
		return renderHow()
	}
	if strings.HasPrefix(path, "campaign/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "campaign/"), 10, 64)
		if err != nil || id < 0 || id >= int64(len(campaigns)) {
			return "# Rootdrop\n\nCampaign not found.\n"
		}
		return renderCampaign(campaigns[id])
	}
	var b strings.Builder
	b.WriteString("# Rootdrop — Merkle airdrop distributor\n\n")
	b.WriteString("Fund a campaign with one Merkle root; recipients claim with a proof. ")
	b.WriteString("The recipient list never touches the chain.\n\n")
	b.WriteString("Campaigns: **" + strconv.Itoa(len(campaigns)) + "** · current height **")
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10) + "**\n\n")
	if len(campaigns) == 0 {
		b.WriteString("_No campaigns yet. See `how` for creating one._\n")
	}
	for _, c := range campaigns {
		b.WriteString("- [campaign/" + strconv.FormatInt(c.ID, 10) + "](campaign/" +
			strconv.FormatInt(c.ID, 10) + ") — **" + c.Title + "** · claimed " +
			strconv.Itoa(c.ClaimCount) + "/" + strconv.Itoa(c.LeafCount) +
			" · " + strconv.FormatInt(c.ClaimedTotal, 10) + "/" +
			strconv.FormatInt(c.Total, 10) + " ugnot · deadline height " +
			strconv.FormatInt(c.DeadlineHeight, 10) + "\n")
	}
	return b.String()
}

func renderCampaign(c *Campaign) string {
	var b strings.Builder
	b.WriteString("# " + c.Title + "\n\n")
	b.WriteString("- Campaign ID: " + strconv.FormatInt(c.ID, 10) + "\n")
	b.WriteString("- Creator: `" + c.Creator.String() + "`\n")
	b.WriteString("- Merkle root: `" + c.RootHex + "`\n")
	b.WriteString("- Allocations: " + strconv.Itoa(c.LeafCount) +
		" · claimed " + strconv.Itoa(c.ClaimCount) + "\n")
	b.WriteString("- Funds: " + strconv.FormatInt(c.ClaimedTotal, 10) + " / " +
		strconv.FormatInt(c.Total, 10) + " ugnot claimed\n")
	b.WriteString("- Deadline height: " + strconv.FormatInt(c.DeadlineHeight, 10) +
		" (current " + strconv.FormatInt(runtime.ChainHeight(), 10) + ")\n")
	b.WriteString("- Reclaimed: " + strconv.FormatBool(c.Reclaimed) + "\n\n")
	b.WriteString("Claim with `Claim(campaignID, index, amount, proof)` — ")
	b.WriteString("see the `how` page for proof format.\n")
	return b.String()
}

func renderHow() string {
	return "# How Rootdrop works\n\n" +
		"1. Build a Merkle tree over allocations off-chain " +
		"(`leaf = sha256(\"rootdrop/v1|<index>|<address>|<amountUgnot>\")`, " +
		"sorted-pair node hashing). The repo's `tools/merkle.py` does this.\n" +
		"2. `CreateCampaign(title, rootHex, leafCount, deadlineHeight)` " +
		"sending the full budget in ugnot with the call.\n" +
		"3. Each recipient calls `Claim(campaignID, index, amount, proof)`; " +
		"the realm verifies the proof and pays.\n" +
		"4. After the deadline height, the creator calls `Reclaim(campaignID)` " +
		"to recover unclaimed funds.\n"
}

// mustUserCaller returns the calling EOA address. Identity comes from
// cur.Previous() (statically scoped to this crossing call), and the
// IsUserCall guard rejects intermediate realms and maketx-run ephemeral
// realms, so the OriginSend envelope cannot be pre-consumed or spoofed
// by another realm sitting between the signer and Rootdrop.
func mustUserCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("rootdrop: must be called directly by a user account")
	}
	return prev.Address()
}
