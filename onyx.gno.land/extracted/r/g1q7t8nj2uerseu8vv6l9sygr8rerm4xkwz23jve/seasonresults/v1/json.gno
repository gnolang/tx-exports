package seasonresults

import (
	"strconv"

	seasoncodec "gno.land/p/g1q7t8nj2uerseu8vv6l9sygr8rerm4xkwz23jve/seasoncodec/v1"
)

// EpochJSON returns null for an unknown epoch. Epoch and height numbers are
// decimal strings so clients do not have to round int64 values.
func EpochJSON(epoch int64) string {
	meta, ok := epochAt(epoch)
	if !ok {
		return "null"
	}
	return "{" +
		"\"epoch\":\"" + strconv.FormatInt(epoch, 10) + "\"," +
		"\"status\":\"" + meta.status + "\"," +
		"\"count\":" + strconv.Itoa(meta.count) + "," +
		"\"root\":\"" + meta.rootHex + "\"," +
		"\"sealed_height\":\"" + strconv.FormatInt(meta.sealedHeight, 10) + "\"," +
		"\"prune_after\":\"" + strconv.FormatInt(meta.pruneAfter, 10) + "\"," +
		"\"manifest_digest\":\"" + meta.manifestDigestHex + "\"," +
		"\"pruned_height\":\"" + strconv.FormatInt(meta.prunedHeight, 10) + "\"" +
		"}"
}

func RecordsJSON(epoch int64, offset, limit int) string {
	if offset < 0 {
		panic("seasonresults: offset must be non-negative")
	}
	if limit < 1 || limit > 16 {
		panic("seasonresults: limit must be between 1 and 16")
	}
	meta, ok := epochAt(epoch)
	if !ok {
		return "null"
	}

	records := ""
	if meta.status != StatusPruned && payloadEpoch == epoch {
		end := len(payload)
		if offset < end {
			if limit < end-offset {
				end = offset + limit
			}
			for i := offset; i < end; i++ {
				if records != "" {
					records += ","
				}
				records += "\"" + seasoncodec.EncodeHex(payload[i]) + "\""
			}
		}
	}

	return "{" +
		"\"status\":\"" + meta.status + "\"," +
		"\"offset\":" + strconv.Itoa(offset) + "," +
		"\"records\":[" + records + "]" +
		"}"
}
