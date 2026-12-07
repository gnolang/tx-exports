package phaigo

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"

	"gno.land/p/nt/avl/v0"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

var (
	nextLinkID    uint64
	nextPacketID  uint64
	nextAirdropID uint64
	nextBatchID   uint64

	linkDrops  = avl.NewTree() // padded id -> *LinkDrop
	redPackets = avl.NewTree() // padded id -> *RedPacket
	airdrops   = avl.NewTree() // padded id -> *MerkleAirdrop
	batches    = avl.NewTree() // padded id -> *Batch

	commits        = avl.NewTree() // "<kind>:<padded id>:<addr>" -> *ClaimCommit
	creatorIndex   = avl.NewTree() // "<addr>:<kind>:<padded id>" -> true
	liabilities    = avl.NewTree() // asset key -> int64 locked for open drops
	uniqueClaimers = avl.NewTree() // addr -> true

	stats ProtocolStats
)

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) < 20 {
		s = strings.Repeat("0", 20-len(s)) + s
	}
	return s
}

func now() int64    { return time.Now().Unix() }
func height() int64 { return runtime.ChainHeight() }

func liability(key string) int64 {
	v := liabilities.Get(key)
	if v == nil {
		return 0
	}
	return v.(int64)
}

func addLiability(key string, amount int64) {
	sum, ok := p.SafeAddInt64(liability(key), amount)
	if !ok {
		panic("liability overflow")
	}
	liabilities.Set(key, sum)
}

func subLiability(key string, amount int64) {
	cur := liability(key)
	if amount > cur {
		panic("internal: liability underflow")
	}
	if cur == amount {
		liabilities.Remove(key)
		return
	}
	liabilities.Set(key, cur-amount)
}

func indexCreator(creator address, kind string, id uint64) {
	creatorIndex.Set(string(creator)+":"+kind+":"+padID(id), true)
}

func recordClaimer(addr address) {
	stats.TotalClaims++
	uniqueClaimers.Set(string(addr), true)
}

func commitKey(kind string, id uint64, addr address) string {
	return kind + ":" + padID(id) + ":" + string(addr)
}

func mustLink(id uint64) *LinkDrop {
	v := linkDrops.Get(padID(id))
	if v == nil {
		panic("link drop not found")
	}
	return v.(*LinkDrop)
}

func mustPacket(id uint64) *RedPacket {
	v := redPackets.Get(padID(id))
	if v == nil {
		panic("red packet not found")
	}
	return v.(*RedPacket)
}

func mustAirdrop(id uint64) *MerkleAirdrop {
	v := airdrops.Get(padID(id))
	if v == nil {
		panic("airdrop not found")
	}
	return v.(*MerkleAirdrop)
}

func validateMemo(memo string) {
	if len(memo) > MaxMemoLength {
		panic("memo longer than 140 bytes")
	}
}

func validateExpiry(seconds int64) {
	if seconds < MinExpirySeconds || seconds > MaxExpirySeconds {
		panic("expiry must be between 60 seconds and 365 days")
	}
}

func validateSecretHash(h string) {
	if !p.IsHash(h) {
		panic("secret hash must be 64 lowercase hex chars")
	}
}

// checkSecret verifies secret against the stored hash.
func checkSecret(secret, want string) {
	got, err := p.HashSecret(secret)
	if err != nil || got != want {
		panic("wrong secret")
	}
}

// storeCommit records (or replaces) the caller's commitment for a drop.
func storeCommit(kind string, id uint64, caller address, commitHash string) {
	if !p.IsHash(commitHash) {
		panic("commit hash must be 64 lowercase hex chars")
	}
	commits.Set(commitKey(kind, id, caller), &ClaimCommit{CommitHash: commitHash, BlockHeight: height()})
}

// consumeCommit checks the caller's commitment against the revealed secret
// and deletes it. The window is [commit+MinCommitDelayBlks, commit+CommitTTLBlocks].
func consumeCommit(kind string, id uint64, caller address, secret string) {
	key := commitKey(kind, id, caller)
	v := commits.Get(key)
	if v == nil {
		panic("no commitment from this address; commit first")
	}
	c := v.(*ClaimCommit)
	h := height()
	if h < c.BlockHeight+MinCommitDelayBlks {
		panic("reveal must be in a later block than the commit")
	}
	if h > c.BlockHeight+CommitTTLBlocks {
		panic("commitment expired; commit again")
	}
	if p.HashCommitment(kind, id, string(caller), secret) != c.CommitHash {
		panic("commitment does not match secret and caller")
	}
	commits.Remove(key)
}

var (
	realmPath string
	admin     address // deployer; can only change the web app link
	webAppURL = "https://github.com"
)

func init(cur realm) {
	realmPath = cur.PkgPath()
	admin = cur.Previous().Address()
}

// SetWebAppURL updates the web app link shown on the gnoweb page. Only the
// deployer can call it; it has no effect on funds.
func SetWebAppURL(cur realm, url string) {
	rejectCoins(cur)
	if cur.Previous().Address() != admin {
		panic("only the deployer can set the web app URL")
	}
	if !strings.HasPrefix(url, "https://") || len(url) > 200 || strings.ContainsAny(url, " ()[]<>\"'\n") {
		panic("invalid url")
	}
	webAppURL = url
}
