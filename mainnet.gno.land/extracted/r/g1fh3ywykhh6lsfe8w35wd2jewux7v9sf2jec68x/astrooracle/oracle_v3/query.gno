package oracle_v3

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/committee"
)

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(types_v2.EscapeJSON(s))
	b.WriteByte('"')
}

func ExportStateJSON() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"chain_id":`)
	writeJSONStr(&b, runtime.ChainID())
	b.WriteString(`,"realm_path":`)
	writeJSONStr(&b, selfPkgPath)
	b.WriteString(`,"block_height":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"block_time":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"global_paused":`)
	b.WriteString(strconv.FormatBool(globalPaused))
	b.WriteString(`,"committee_epoch":`)
	b.WriteString(strconv.FormatUint(committee.CurrentEpoch(), 10))
	b.WriteString(`,"threshold":`)
	b.WriteString(strconv.Itoa(committee.GetThreshold()))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(committee.ActiveCount()))
	b.WriteString(`,"fee_escrow_enabled":`)
	b.WriteString(strconv.FormatBool(feeEscrowEnabled))
	b.WriteString(`,"require_fee_payment":`)
	b.WriteString(strconv.FormatBool(requireFeePayment))
	b.WriteString(`,"admin":`)
	writeJSONStr(&b, admin.String())
	b.WriteString(`,"guardian":`)
	writeJSONStr(&b, guardian.String())
	b.WriteString(`,"feeds":[`)

	feedIDs := ListFeeds()
	for i, id := range feedIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		fs := feedsByName[id]
		effMaxDev := effectiveMaxDevLocked(fs, now)
		b.WriteString(`{"numeric_id":`)
		b.WriteString(strconv.Itoa(int(fs.numericID)))
		b.WriteString(`,"feed_id":`)
		writeJSONStr(&b, id)
		b.WriteString(`,"decimals":`)
		b.WriteString(strconv.Itoa(int(fs.config.Decimals)))
		b.WriteString(`,"heartbeat_sec":`)
		b.WriteString(strconv.FormatInt(fs.config.HeartbeatSec, 10))
		b.WriteString(`,"effective_max_deviation_bps":`)
		b.WriteString(strconv.FormatUint(effMaxDev, 10))
		b.WriteString(`,"history_cap":`)
		b.WriteString(strconv.Itoa(fs.history.Capacity()))
		b.WriteString(`,"history_count":`)
		b.WriteString(strconv.Itoa(fs.history.Count()))
		b.WriteString(`,"paused":`)
		b.WriteString(strconv.FormatBool(fs.config.Paused))

		latest, ok := fs.history.Latest()
		b.WriteString(`,"has_price":`)
		b.WriteString(strconv.FormatBool(ok))
		if ok {
			b.WriteString(`,"price":`)
			b.WriteString(strconv.FormatUint(latest.Price, 10))
			b.WriteString(`,"formatted_price":`)
			writeJSONStr(&b, types_v2.FormatFixed(latest.Price, latest.Decimals))
			b.WriteString(`,"timestamp":`)
			b.WriteString(strconv.FormatInt(latest.Timestamp, 10))
			b.WriteString(`,"block_height":`)
			b.WriteString(strconv.FormatInt(latest.BlockHeight, 10))
			b.WriteString(`,"round_id":`)
			b.WriteString(strconv.FormatUint(latest.RoundID, 10))
			b.WriteString(`,"signer_count":`)
			b.WriteString(strconv.Itoa(latest.SignerCount))
		} else {
			b.WriteString(`,"price":0,"formatted_price":"0","timestamp":0,"block_height":0,"round_id":0,"signer_count":0`)
		}
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

func ExportFeedHistoryJSON(feedName string, limit int) string {
	if limit <= 0 {
		limit = 32
	}
	fs, ok := feedsByName[feedName]
	if !ok {
		var b strings.Builder
		b.WriteString(`{"feed_id":`)
		writeJSONStr(&b, feedName)
		b.WriteString(`,"found":false,"decimals":0,"rounds":[]}`)
		return b.String()
	}
	recent := fs.history.Recent(limit)
	var b strings.Builder
	b.WriteString(`{"numeric_id":`)
	b.WriteString(strconv.Itoa(int(fs.numericID)))
	b.WriteString(`,"feed_id":`)
	writeJSONStr(&b, feedName)
	b.WriteString(`,"found":true,"decimals":`)
	b.WriteString(strconv.Itoa(int(fs.config.Decimals)))
	b.WriteString(`,"rounds":[`)
	for i, r := range recent {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"round_id":`)
		b.WriteString(strconv.FormatUint(r.RoundID, 10))
		b.WriteString(`,"price":`)
		b.WriteString(strconv.FormatUint(r.Price, 10))
		b.WriteString(`,"formatted_price":`)
		writeJSONStr(&b, types_v2.FormatFixed(r.Price, r.Decimals))
		b.WriteString(`,"timestamp":`)
		b.WriteString(strconv.FormatInt(r.Timestamp, 10))
		b.WriteString(`,"block_height":`)
		b.WriteString(strconv.FormatInt(r.BlockHeight, 10))
		b.WriteString(`,"signer_count":`)
		b.WriteString(strconv.Itoa(r.SignerCount))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}
