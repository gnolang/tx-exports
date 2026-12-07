package phaigo

import (
	"chain"
	"strconv"

	p "gno.land/p/g1vz74y9hqljcg0mk5rya0t6c5287qnsphtyrjqg/phaigo"
)

// BatchSendNative sends the attached ugnot to up to 200 recipients in one
// transaction. recipients and amounts are comma-separated and aligned by
// position; the attached amount must equal their sum exactly.
func BatchSendNative(cur realm, recipients string, amounts string, memo string) uint64 {
	sent := receiveNative(cur)
	addrs, amts, total := parseBatch(recipients, amounts, memo)
	if sent != total {
		panic("attached ugnot must equal the sum of amounts: want " + strconv.FormatInt(total, 10))
	}
	a := nativeAsset()
	id := recordBatch(cur, a, total, len(addrs), memo)
	for i := range addrs {
		pay(cur, a, addrs[i], amts[i])
	}
	return id
}

// BatchSendGRC20 moves a registered GRC20 from the caller to each recipient
// directly (the realm never holds the tokens). The caller must first approve
// this realm's address for at least the sum of amounts.
func BatchSendGRC20(cur realm, tokenKey string, recipients string, amounts string, memo string) uint64 {
	rejectCoins(cur)
	a := grc20Asset(tokenKey)
	addrs, amts, total := parseBatch(recipients, amounts, memo)
	id := recordBatch(cur, a, total, len(addrs), memo)
	for i := range addrs {
		transferGRC20From(cur, tokenKey, addrs[i], amts[i])
	}
	return id
}

func parseBatch(recipients, amounts, memo string) ([]address, []int64, int64) {
	validateMemo(memo)
	rs, err := p.SplitList(recipients, MaxBatchRecipients)
	if err != nil {
		panic(err)
	}
	as, err := p.SplitList(amounts, MaxBatchRecipients)
	if err != nil {
		panic(err)
	}
	if len(rs) != len(as) {
		panic("recipients and amounts have different lengths")
	}
	addrs := make([]address, len(rs))
	amts := make([]int64, len(as))
	var total int64
	for i := range rs {
		addr := address(rs[i])
		if !addr.IsValid() {
			panic("invalid address at position " + strconv.Itoa(i) + ": " + rs[i])
		}
		n, err := p.ParseAmount(as[i])
		if err != nil {
			panic("invalid amount at position " + strconv.Itoa(i))
		}
		var ok bool
		total, ok = p.SafeAddInt64(total, n)
		if !ok {
			panic("sum of amounts overflows")
		}
		addrs[i] = addr
		amts[i] = n
	}
	return addrs, amts, total
}

func recordBatch(cur realm, a Asset, total int64, count int, memo string) uint64 {
	creator := cur.Previous().Address()
	nextBatchID++
	id := nextBatchID
	batches.Set(padID(id), &Batch{
		ID:         id,
		Creator:    creator,
		Asset:      a,
		Total:      total,
		Recipients: int64(count),
		Memo:       memo,
		CreatedAt:  now(),
	})
	indexCreator(creator, KindBatch, id)
	stats.TotalBatches++
	stats.TotalDispersedRecipients += int64(count)
	chain.Emit("BatchDispersed",
		"id", strconv.FormatUint(id, 10),
		"creator", string(creator),
		"asset", a.Key(),
		"total", strconv.FormatInt(total, 10),
		"recipients", strconv.Itoa(count),
	)
	return id
}
