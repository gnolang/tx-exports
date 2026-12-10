package realmlens

import (
	"strconv"
	"strings"
	"testing"
)

func TestRecordAndRender(cur realm, t *testing.T) {
	before := totalCalls
	expectedID := nextEntryID
	id := RecordEntry(cur, "", "  Hello Onyx | 透視 🧪  ")
	if id != expectedID || totalCalls != before+1 || nextEntryID != id+1 {
		t.Fatal("record did not advance the persistent globals")
	}
	item := entries[len(entries)-1]
	if item.Tag != "general" || item.Message != "Hello Onyx | 透視 🧪" || item.Author != lastCaller {
		t.Fatalf("unexpected entry %+v", item)
	}
	if out := Render(""); !strings.Contains(out, "Hello Onyx \\| 透視 🧪") {
		t.Fatalf("Render missing escaped public text: %s", out)
	}
	snap := GetSnapshotJSON()
	if !strings.Contains(snap, "\"totalCalls\":"+strconv.Itoa(before+1)) ||
		!strings.Contains(snap, "\"message\":\"Hello Onyx | 透視 🧪\"") {
		t.Fatalf("unexpected JSON %s", snap)
	}
}

func TestUpvote(cur realm, t *testing.T) {
	id := RecordEntry(cur, "state", "A state change")
	beforeCalls, beforeVotes := totalCalls, totalVotes
	if votes := UpvoteEntry(cur, id); votes != 1 {
		t.Fatalf("expected first vote, got %d", votes)
	}
	if totalCalls != beforeCalls+1 || totalVotes != beforeVotes+1 || entries[len(entries)-1].Upvotes != 1 {
		t.Fatal("vote did not persist")
	}
}

func TestEmptyMessagePanics(cur realm, t *testing.T) {
	before := GetSnapshotJSON()
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic on an empty message")
		}
		if GetSnapshotJSON() != before {
			t.Fatal("invalid input mutated the snapshot")
		}
	}()
	RecordEntry(cur, "demo", " \t \n ")
}

func TestMissingVotePanics(cur realm, t *testing.T) {
	before := GetSnapshotJSON()
	defer func() {
		if recover() == nil {
			t.Fatal("expected panic on missing entry")
		}
		if GetSnapshotJSON() != before {
			t.Fatal("missing entry mutated the snapshot")
		}
	}()
	UpvoteEntry(cur, 0)
}

func TestRollingWindow(cur realm, t *testing.T) {
	first := nextEntryID
	for n := 0; n <= MaxEntries; n++ {
		RecordEntry(cur, "window", "bounded state")
	}
	if len(entries) != MaxEntries || entries[0].ID != first+1 || entries[MaxEntries-1].ID != first+MaxEntries {
		t.Fatalf("incorrect retained window of %d entries starting at #%d", len(entries), entries[0].ID)
	}
}
