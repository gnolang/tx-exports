package flowrail

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	streams          = avl.NewTree() // paddedID -> *Stream
	senderIndex      = avl.NewTree() // sender+"/"+paddedID -> uint64
	recipientIndex   = avl.NewTree() // recipient+"/"+paddedID -> uint64
	assetStreamIndex = avl.NewTree() // assetKey+"|"+paddedID -> uint64
	assetAudits      = avl.NewTree() // assetKey -> *AssetAudit
	statusCounts     [5]uint64       // O(1) incremental counts indexed by Status
	nextStreamID     uint64
	reentrancyLock   bool
)

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 20 {
		return raw
	}
	return strings.Repeat("0", 20-len(raw)) + raw
}

func indexKey(addr address, id uint64) string {
	return addr.String() + "/" + padID(id)
}

func assetIndexKey(assetKey string, id uint64) string {
	return assetKey + "|" + padID(id)
}

func mustGetStream(id uint64) *Stream {
	v := streams.Get(padID(id))
	if v == nil {
		panic("flowrail: stream not found")
	}
	return v.(*Stream)
}

func saveNewStream(s *Stream) {
	key := padID(s.ID)
	streams.Set(key, s)
	senderIndex.Set(indexKey(s.Sender, s.ID), s.ID)
	recipientIndex.Set(indexKey(s.Recipient, s.ID), s.ID)
	assetStreamIndex.Set(assetIndexKey(s.AssetKey, s.ID), s.ID)
	statusCounts[s.Status]++
}

// setStreamStatus maintains O(1) global status counters on every lifecycle change.
func setStreamStatus(s *Stream, next Status) {
	if s.Status == next {
		return
	}
	if statusCounts[s.Status] > 0 {
		statusCounts[s.Status]--
	}
	s.Status = next
	statusCounts[next]++
}

func reindexRecipient(s *Stream, oldRecipient, newRecipient address) {
	recipientIndex.Remove(indexKey(oldRecipient, s.ID))
	recipientIndex.Set(indexKey(newRecipient, s.ID), s.ID)
}

func getOrCreateAudit(assetKey, symbol string, decimals int) *AssetAudit {
	if v := assetAudits.Get(assetKey); v != nil {
		return v.(*AssetAudit)
	}
	a := &AssetAudit{
		AssetKey: assetKey,
		Symbol:   symbol,
		Decimals: decimals,
	}
	assetAudits.Set(assetKey, a)
	return a
}

func getAudit(assetKey string) *AssetAudit {
	if v := assetAudits.Get(assetKey); v != nil {
		return v.(*AssetAudit)
	}
	return nil
}

func listStreamIDsByPrefix(tree *avl.Tree, prefix string) []uint64 {
	start := prefix
	// Increment final separator byte ('/' 0x2f -> '0' 0x30, '|' 0x7c -> '}' 0x7d).
	last := prefix[len(prefix)-1]
	end := prefix[:len(prefix)-1] + string(byte(last+1))
	var ids []uint64
	tree.Iterate(start, end, func(_ string, val any) bool {
		ids = append(ids, val.(uint64))
		return false
	})
	return ids
}
