package oracle_v2

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
)

func writeJSONStr(b *strings.Builder, s string) {
	b.WriteByte('"')
	b.WriteString(types_v2.EscapeJSON(s))
	b.WriteByte('"')
}

// ExportStateJSON serializes the full oracle_v2 state (config, effective deviation caps, signers, and feeds) for vm/qeval consumers.
func ExportStateJSON() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`{"chain_id":`)
	writeJSONStr(&b, runtime.ChainID())
	b.WriteString(`,"block_height":`)
	b.WriteString(strconv.FormatInt(runtime.ChainHeight(), 10))
	b.WriteString(`,"block_time":`)
	b.WriteString(strconv.FormatInt(now, 10))
	b.WriteString(`,"global_paused":`)
	b.WriteString(strconv.FormatBool(globalPaused))
	b.WriteString(`,"admin":`)
	writeJSONStr(&b, admin.String())
	b.WriteString(`,"pending_admin":`)
	writeJSONStr(&b, pendingAdmin.String())
	b.WriteString(`,"guardian":`)
	writeJSONStr(&b, guardian.String())
	b.WriteString(`,"threshold":`)
	b.WriteString(strconv.Itoa(signers.Threshold()))
	b.WriteString(`,"signer_count":`)
	b.WriteString(strconv.Itoa(signers.Count()))

	b.WriteString(`,"signers":[`)
	signerList := signers.List()
	for i, s := range signerList {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"pub_key_hex":`)
		writeJSONStr(&b, s.PubKeyHex)
		b.WriteString(`,"label":`)
		writeJSONStr(&b, s.Label)
		b.WriteString(`,"active":`)
		b.WriteString(strconv.FormatBool(s.Active))
		b.WriteByte('}')
	}
	b.WriteString(`],"feeds":[`)

	feedIDs := ListFeeds()
	for i, id := range feedIDs {
		if i > 0 {
			b.WriteByte(',')
		}
		fs := feeds[id]
		effMaxDev := effectiveMaxDevLocked(fs, now)
		b.WriteString(`{"feed_id":`)
		writeJSONStr(&b, id)
		b.WriteString(`,"decimals":`)
		b.WriteString(strconv.Itoa(int(fs.config.Decimals)))
		b.WriteString(`,"heartbeat_sec":`)
		b.WriteString(strconv.FormatInt(fs.config.HeartbeatSec, 10))
		b.WriteString(`,"max_deviation_bps":`)
		b.WriteString(strconv.FormatUint(fs.config.MaxDeviationBps, 10))
		b.WriteString(`,"max_deviation_ceiling_bps":`)
		b.WriteString(strconv.FormatUint(fs.config.MaxDeviationCeilingBps, 10))
		b.WriteString(`,"deviation_step_bps_per_hour":`)
		b.WriteString(strconv.FormatUint(fs.config.DeviationStepBpsPerHr, 10))
		b.WriteString(`,"effective_max_deviation_bps":`)
		b.WriteString(strconv.FormatUint(effMaxDev, 10))
		b.WriteString(`,"max_publish_age_sec":`)
		b.WriteString(strconv.FormatInt(fs.config.MaxPublishAgeSec, 10))
		b.WriteString(`,"max_future_skew_sec":`)
		b.WriteString(strconv.FormatInt(fs.config.MaxFutureSkewSec, 10))
		b.WriteString(`,"max_spread_sec":`)
		b.WriteString(strconv.FormatInt(fs.config.MaxTimestampSpreadSec, 10))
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

		twap, twapErr := fs.history.ComputeTWAP(fs.config.HeartbeatSec, now)
		hasTWAP := twapErr == nil
		b.WriteString(`,"has_twap":`)
		b.WriteString(strconv.FormatBool(hasTWAP))
		b.WriteString(`,"twap":`)
		if hasTWAP {
			b.WriteString(strconv.FormatUint(twap, 10))
		} else {
			b.WriteByte('0')
		}
		b.WriteByte('}')
	}

	b.WriteString(`]}`)
	return b.String()
}

// ExportFeedHistoryJSON returns recent ring-buffer rounds for feedID (newest first) as JSON.
func ExportFeedHistoryJSON(feedID string, limit int) string {
	if limit <= 0 {
		limit = 32
	}
	fs, ok := feeds[feedID]
	if !ok {
		var b strings.Builder
		b.WriteString(`{"feed_id":`)
		writeJSONStr(&b, feedID)
		b.WriteString(`,"found":false,"decimals":0,"rounds":[]}`)
		return b.String()
	}

	recent := fs.history.Recent(limit)
	var b strings.Builder
	b.WriteString(`{"feed_id":`)
	writeJSONStr(&b, feedID)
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
