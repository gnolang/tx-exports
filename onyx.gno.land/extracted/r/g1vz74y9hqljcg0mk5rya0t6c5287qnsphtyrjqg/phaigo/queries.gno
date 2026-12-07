package phaigo

import (
	"chain"
	"strconv"
	"strings"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

// Read-only getters. JSON is meant for off-chain clients (vm/qeval); the
// plain-value getters are meant for other realms.

const maxRecentClaims = 50

type jsonObj struct{ parts []string }

func (j *jsonObj) str(k, v string) { j.parts = append(j.parts, p.JSONString(k)+":"+p.JSONString(v)) }
func (j *jsonObj) num(k string, v int64) {
	j.parts = append(j.parts, p.JSONString(k)+":"+strconv.FormatInt(v, 10))
}
func (j *jsonObj) unum(k string, v uint64) {
	j.parts = append(j.parts, p.JSONString(k)+":"+strconv.FormatUint(v, 10))
}
func (j *jsonObj) boolean(k string, v bool) {
	j.parts = append(j.parts, p.JSONString(k)+":"+strconv.FormatBool(v))
}
func (j *jsonObj) raw(k, v string) { j.parts = append(j.parts, p.JSONString(k)+":"+v) }
func (j *jsonObj) String() string  { return "{" + strings.Join(j.parts, ",") + "}" }

func assetJSON(j *jsonObj, a Asset) {
	if a.Kind == AssetNative {
		j.str("asset", "native")
	} else {
		j.str("asset", "grc20")
	}
	j.str("assetKey", a.Key())
}

func linkJSON(d *LinkDrop) string {
	j := &jsonObj{}
	j.unum("id", d.ID)
	j.str("kind", KindLink)
	j.str("creator", string(d.Creator))
	assetJSON(j, d.Asset)
	j.num("amount", d.Amount)
	j.str("memo", d.Memo)
	j.boolean("requireCommit", d.RequireCommit)
	j.num("createdAt", d.CreatedAt)
	j.num("expiresAt", d.ExpiresAt)
	j.str("claimedBy", string(d.ClaimedBy))
	j.num("claimedAt", d.ClaimedAt)
	j.str("status", linkStatus(d))
	return j.String()
}

func packetJSON(pk *RedPacket, withClaims bool) string {
	j := &jsonObj{}
	j.unum("id", pk.ID)
	j.str("kind", KindPacket)
	j.str("creator", string(pk.Creator))
	assetJSON(j, pk.Asset)
	j.num("totalAmount", pk.TotalAmount)
	j.num("remainingAmount", pk.RemainingAmount)
	j.num("totalSlots", pk.TotalSlots)
	j.num("remainingSlots", pk.RemainingSlots)
	j.num("minUnit", pk.MinUnit)
	j.boolean("random", pk.Random)
	j.boolean("hasSecret", pk.SecretHash != "")
	j.boolean("requireCommit", pk.RequireCommit)
	j.str("memo", pk.Memo)
	j.num("createdAt", pk.CreatedAt)
	j.num("expiresAt", pk.ExpiresAt)
	j.str("status", packetStatus(pk))
	if withClaims {
		var claims []string
		pk.ClaimOrder.ReverseIterate("", "", func(_ string, v any) bool {
			c := pk.Claimers.Get(string(v.(address))).(*PacketClaim)
			cj := &jsonObj{}
			cj.str("claimer", string(c.Claimer))
			cj.num("amount", c.Amount)
			cj.num("claimedAt", c.ClaimedAt)
			cj.num("slot", c.SlotIndex)
			claims = append(claims, cj.String())
			return len(claims) >= maxRecentClaims
		})
		j.raw("recentClaims", "["+strings.Join(claims, ",")+"]")
	}
	return j.String()
}

func airdropJSON(ad *MerkleAirdrop) string {
	j := &jsonObj{}
	j.unum("id", ad.ID)
	j.str("kind", KindAirdrop)
	j.str("creator", string(ad.Creator))
	assetJSON(j, ad.Asset)
	j.num("totalAmount", ad.TotalAmount)
	j.num("remainingAmount", ad.RemainingAmount)
	j.str("merkleRoot", ad.MerkleRoot)
	j.str("memo", ad.Memo)
	j.num("createdAt", ad.CreatedAt)
	j.num("expiresAt", ad.ExpiresAt)
	j.num("claimCount", ad.ClaimCount)
	j.str("status", airdropStatus(ad))
	return j.String()
}

func batchJSON(b *Batch) string {
	j := &jsonObj{}
	j.unum("id", b.ID)
	j.str("kind", KindBatch)
	j.str("creator", string(b.Creator))
	assetJSON(j, b.Asset)
	j.num("total", b.Total)
	j.num("recipients", b.Recipients)
	j.str("memo", b.Memo)
	j.num("createdAt", b.CreatedAt)
	return j.String()
}

// GetLinkDropJSON returns the drop as JSON, or "null" if it does not exist.
func GetLinkDropJSON(id uint64) string {
	v := linkDrops.Get(padID(id))
	if v == nil {
		return "null"
	}
	return linkJSON(v.(*LinkDrop))
}

// GetRedPacketJSON returns the packet with its 50 most recent claims.
func GetRedPacketJSON(id uint64) string {
	v := redPackets.Get(padID(id))
	if v == nil {
		return "null"
	}
	return packetJSON(v.(*RedPacket), true)
}

func GetMerkleAirdropJSON(id uint64) string {
	v := airdrops.Get(padID(id))
	if v == nil {
		return "null"
	}
	return airdropJSON(v.(*MerkleAirdrop))
}

func GetBatchJSON(id uint64) string {
	v := batches.Get(padID(id))
	if v == nil {
		return "null"
	}
	return batchJSON(v.(*Batch))
}

// HasClaimedPacket reports whether addr claimed packet id, and how much.
func HasClaimedPacket(id uint64, addr address) (bool, int64) {
	v := redPackets.Get(padID(id))
	if v == nil {
		return false, 0
	}
	c := v.(*RedPacket).Claimers.Get(string(addr))
	if c == nil {
		return false, 0
	}
	return true, c.(*PacketClaim).Amount
}

func IsAirdropIndexClaimed(id uint64, index uint64) bool {
	v := airdrops.Get(padID(id))
	if v == nil {
		return false
	}
	return v.(*MerkleAirdrop).ClaimedIndices.Has(padID(index))
}

// GetCommitBlock returns the height of addr's pending commitment for a drop,
// or 0 if there is none. kind is "link" or "packet".
func GetCommitBlock(kind string, id uint64, addr address) int64 {
	v := commits.Get(commitKey(kind, id, addr))
	if v == nil {
		return 0
	}
	return v.(*ClaimCommit).BlockHeight
}

// GetCreatorDropsJSON lists everything created by creator, newest first
// within each kind, at most 100 entries.
func GetCreatorDropsJSON(creator address) string {
	var items []string
	prefix := string(creator) + ":"
	creatorIndex.ReverseIterate(prefix, prefix+"\xff", func(k string, _ any) bool {
		rest := k[len(prefix):]
		sep := strings.IndexByte(rest, ':')
		kind, pid := rest[:sep], rest[sep+1:]
		switch kind {
		case KindLink:
			items = append(items, linkJSON(linkDrops.Get(pid).(*LinkDrop)))
		case KindPacket:
			items = append(items, packetJSON(redPackets.Get(pid).(*RedPacket), false))
		case KindAirdrop:
			items = append(items, airdropJSON(airdrops.Get(pid).(*MerkleAirdrop)))
		case KindBatch:
			items = append(items, batchJSON(batches.Get(pid).(*Batch)))
		}
		return len(items) >= 100
	})
	return "[" + strings.Join(items, ",") + "]"
}

func GetProtocolStatsJSON() string {
	held, owed, ok := VerifyNativeSolvency()
	j := &jsonObj{}
	j.num("linkDrops", stats.TotalLinkDrops)
	j.num("redPackets", stats.TotalPackets)
	j.num("batches", stats.TotalBatches)
	j.num("airdrops", stats.TotalAirdrops)
	j.num("claims", stats.TotalClaims)
	j.num("uniqueClaimers", int64(uniqueClaimers.Size()))
	j.num("dispersedRecipients", stats.TotalDispersedRecipients)
	j.num("nativeHeld", held)
	j.num("nativeLiability", owed)
	j.boolean("solvent", ok)
	j.str("realm", string(chain.PackageAddress(realmPath)))
	return j.String()
}

// VerifyNativeSolvency compares the realm's ugnot balance with the ugnot it
// owes to open drops. Balance can exceed liability if someone sends coins
// to the realm address directly.
func VerifyNativeSolvency() (held int64, liability_ int64, solvent bool) {
	held = heldNative(chain.PackageAddress(realmPath))
	liability_ = liability(NativeDenom)
	return held, liability_, held >= liability_
}

// Liability returns the amount locked in open drops for an asset key
// ("ugnot" or a grc20reg key).
func Liability(assetKey string) int64 { return liability(assetKey) }

// PacketState is a cheap status check for other realms.
func PacketState(id uint64) (remainingAmount int64, remainingSlots int64, open bool) {
	v := redPackets.Get(padID(id))
	if v == nil {
		return 0, 0, false
	}
	pk := v.(*RedPacket)
	return pk.RemainingAmount, pk.RemainingSlots, packetStatus(pk) == "open"
}

// LinkState is a cheap status check for other realms.
func LinkState(id uint64) (amount int64, status string) {
	v := linkDrops.Get(padID(id))
	if v == nil {
		return 0, "missing"
	}
	d := v.(*LinkDrop)
	return d.Amount, linkStatus(d)
}
