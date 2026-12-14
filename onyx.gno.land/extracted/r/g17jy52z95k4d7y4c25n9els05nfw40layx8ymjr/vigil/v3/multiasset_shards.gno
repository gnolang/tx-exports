package vigil

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/pulse"
)

const (
	maxTokensPerVault = 8
	maxShardLen       = 1536
)

// TokenHolding tracks a canonical GRC20 token locked inside a Vigil vault.
type TokenHolding struct {
	Token    *grc20.Token
	Teller   grc20.Teller
	Symbol   string
	Decimals int
	Balance  int64
}

// shards isolates per-heir encrypted GF(256) Shamir threshold shards keyed by
// "<seqid>:<heirAddr>" so each individual heir can call PurgeShard after
// settlement and receive their own GnoVM storage-deposit refund.
var (
	shards = avl.NewTree() // seqid + ":" + heir -> string

	totalShardsStored uint64
	totalShardsPurged uint64
	totalTokenDeposits uint64
)

// DepositGRC20 pulls `amount` units of a canonical GRC20 `*grc20.Token` from the
// caller (who must first Approve Vigil's realm address) into vault `id`.
// Vigil constructs its own RealmTeller internally so untrusted Teller wrappers
// cannot spoof transfer capabilities.
func DepositGRC20(cur realm, id uint64, tok *grc20.Token, amount int64) {
	if tok == nil {
		panic("grc20 token cannot be nil")
	}
	teller := tok.RealmTeller(0, cur)
	depositCanonicalGRC20(0, cur, id, tok, teller, amount)
}

// DepositGRC20Teller pulls `amount` units via a caller-supplied GRC20 Teller.
// Enforces grc20.IsCanonicalTeller(teller) per Gno v1.8.1 capability security
// to reject embedding-based spoofed Teller wrappers.
func DepositGRC20Teller(cur realm, id uint64, teller grc20.Teller, amount int64) {
	if teller == nil || !grc20.IsCanonicalTeller(teller) {
		panic("non-canonical GRC20 teller rejected")
	}
	depositCanonicalGRC20(0, cur, id, nil, teller, amount)
}

func depositCanonicalGRC20(_ int, rlm realm, id uint64, tok *grc20.Token, teller grc20.Teller, amount int64) {
	if amount <= 0 {
		panic("grc20 deposit amount must be positive")
	}
	rec := mustGet(id)
	caller := rlm.Previous().Address()
	now := time.Now().Unix()

	st := rec.Switch.StatusAt(now)
	if st == pulse.StatusSettled || st == pulse.StatusCanceled {
		panic("cannot deposit GRC20 into a finished vault (status: " + st.String() + ")")
	}

	if err := teller.TransferFrom(0, rlm, caller, rlm.Address(), amount); err != nil {
		panic("grc20 TransferFrom failed: " + err.Error())
	}

	sym := teller.GetSymbol()
	var existing *TokenHolding
	for _, h := range rec.Tokens {
		if (tok != nil && h.Token == tok) || (tok == nil && h.Symbol == sym) {
			existing = h
			break
		}
	}
	if existing != nil {
		existing.Balance += amount
	} else {
		if len(rec.Tokens) >= maxTokensPerVault {
			panic("vault reached maximum distinct GRC20 token limit")
		}
		rec.Tokens = append(rec.Tokens, &TokenHolding{
			Token:    tok,
			Teller:   teller,
			Symbol:   sym,
			Decimals: teller.GetDecimals(),
			Balance:  amount,
		})
	}
	totalTokenDeposits++

	if caller == rec.Switch.Owner {
		aborted, err := rec.Switch.CheckIn(caller, now)
		if err != nil {
			panic(err.Error())
		}
		totalCheckIns++
		if aborted {
			totalVetoes++
		}
	}

	chain.Emit("VaultGRC20Deposited",
		"id", strconv.FormatUint(rec.ID, 10),
		"sender", caller.String(),
		"symbol", sym,
		"amount", strconv.FormatInt(amount, 10),
	)
}

// SetHeirShard stores a client-side AES-256-GCM encrypted GF(256) Shamir shard
// assigned to a specific vault heir, setting the vault's k-of-n threshold.
// Owner-only; also counts as a live CheckIn (vetoing any active GRACE).
func SetHeirShard(cur realm, id uint64, threshold int, heir address, ciphertext string) {
	rec := mustGet(id)
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	if len(rec.Switch.Heirs) < 2 {
		panic("threshold shards require at least 2 heirs")
	}
	if threshold < 2 || threshold > len(rec.Switch.Heirs) {
		panic("shard threshold must be in [2, number of heirs]")
	}
	if !rec.Switch.IsHeir(heir) {
		panic("target address is not a designated heir of this vault")
	}
	if len(ciphertext) == 0 || len(ciphertext) > maxShardLen {
		panic("shard ciphertext must be 1.." + strconv.Itoa(maxShardLen) + " bytes")
	}
	checkCapsule(ciphertext)

	aborted, err := rec.Switch.CheckIn(caller, now)
	if err != nil {
		panic(err.Error())
	}
	totalCheckIns++
	if aborted {
		totalVetoes++
	}

	key := shardKey(id, heir)
	if shards.Get(key) == nil {
		rec.ShardsStored++
		totalShardsStored++
	}
	rec.ShardThreshold = threshold
	shards.Set(key, ciphertext)

	chain.Emit("VaultShardStored",
		"id", strconv.FormatUint(rec.ID, 10),
		"heir", heir.String(),
		"threshold", strconv.Itoa(threshold),
		"bytes", strconv.Itoa(len(ciphertext)),
	)
}

// PurgeShard deletes ONLY the calling heir's encrypted Shamir shard after vault
// settlement, triggering the Gno VM to refund that shard's storage deposit
// directly to the calling heir.
func PurgeShard(cur realm, id uint64) {
	rec := mustGet(id)
	caller := cur.Previous().Address()

	if !rec.Switch.Settled {
		panic("shard can only be purged by its heir after vault settlement")
	}
	if !rec.Switch.IsHeir(caller) {
		panic("only a designated vault heir can purge their shard")
	}

	key := shardKey(id, caller)
	v := shards.Get(key)
	if v == nil {
		panic("no stored shard found for caller on this vault")
	}
	freed := len(v.(string))
	shards.Remove(key)
	if rec.ShardsStored > 0 {
		rec.ShardsStored--
	}
	rec.ShardsPurged++
	totalShardsPurged++

	chain.Emit("VaultShardPurged",
		"id", strconv.FormatUint(rec.ID, 10),
		"heir", caller.String(),
		"freed_bytes", strconv.Itoa(freed),
	)
}

// GetHeirShard returns the encrypted Shamir shard stored for `heir` on vault `id`.
func GetHeirShard(id uint64, heir address) string {
	v := shards.Get(shardKey(id, heir))
	if v == nil {
		return ""
	}
	return v.(string)
}

// VaultTokenBalance returns the locked GRC20 balance for `symbol` on vault `id`.
func VaultTokenBalance(id uint64, symbol string) int64 {
	rec := get(id)
	if rec == nil {
		return 0
	}
	for _, t := range rec.Tokens {
		if t.Symbol == symbol {
			return t.Balance
		}
	}
	return 0
}

func shardKey(id uint64, heir address) string {
	return seqid.ID(id).String() + ":" + heir.String()
}

func purgeAllShards(rec *VaultRecord) {
	for _, h := range rec.Switch.Heirs {
		key := shardKey(rec.ID, h.Addr)
		if shards.Get(key) != nil {
			shards.Remove(key)
			if rec.ShardsStored > 0 {
				rec.ShardsStored--
			}
			rec.ShardsPurged++
			totalShardsPurged++
		}
	}
}

func refundAllTokens(_ int, rlm realm, rec *VaultRecord, to address) {
	for _, t := range rec.Tokens {
		amt := t.Balance
		if amt <= 0 {
			continue
		}
		t.Balance = 0
		if err := t.Teller.Transfer(0, rlm, to, amt); err != nil {
			panic("grc20 refund failed for " + t.Symbol + ": " + err.Error())
		}
	}
}

func settleAllTokens(_ int, rlm realm, rec *VaultRecord, keeper address) {
	for _, t := range rec.Tokens {
		amt := t.Balance
		if amt <= 0 {
			continue
		}
		t.Balance = 0
		plan, err := rec.Switch.ComputePayouts(amt, keeper)
		if err != nil {
			panic("grc20 payout plan failed for " + t.Symbol + ": " + err.Error())
		}
		if plan.KeeperBounty > 0 {
			if err := t.Teller.Transfer(0, rlm, keeper, plan.KeeperBounty); err != nil {
				panic("grc20 keeper payout failed for " + t.Symbol + ": " + err.Error())
			}
		}
		for _, p := range plan.HeirPayouts {
			if p.Amount > 0 {
				if err := t.Teller.Transfer(0, rlm, p.To, p.Amount); err != nil {
					panic("grc20 heir payout failed for " + t.Symbol + ": " + err.Error())
				}
			}
		}
		chain.Emit("VaultGRC20Settled",
			"id", strconv.FormatUint(rec.ID, 10),
			"symbol", t.Symbol,
			"keeper_bounty", strconv.FormatInt(plan.KeeperBounty, 10),
			"total_settled", strconv.FormatInt(amt, 10),
		)
	}
}
