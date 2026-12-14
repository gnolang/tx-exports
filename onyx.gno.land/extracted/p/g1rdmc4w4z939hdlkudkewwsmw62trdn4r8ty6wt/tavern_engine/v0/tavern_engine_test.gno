package tavern_engine

import (
"strings"
"testing"
)

func TestOpenQuestLifecycle(t *testing.T) {
creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
hunter := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")

eng := NewEngine()
id := eng.PostQuest(creator, "Build Gno MCP Adapter", 5000000, false)
if id != 0 {
t.Fatalf("expected id 0, got %d", id)
}

eng.ClaimOpen(hunter, 0)
eng.CompleteQuest(creator, 0, "https://github.com")

rendered := eng.Render()
if !strings.Contains(rendered, "PAID (https://github.com)") {
t.Fatalf("expected PAID status, got:\n%s", rendered)
}
}

func TestSybilGatedQuestReplayProtection(t *testing.T) {
creator := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
hunter1 := address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
hunter2 := address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")

eng := NewEngine()
id := eng.PostQuest(creator, "Audit Sybil-Gated Escrow Realm", 10000000, true)
eng.ClaimSybil(hunter1, id, "nullifier_human_01", 100, 500, "sig_ok")

if !strings.Contains(eng.Render(), "[SYBIL-GATED]") {
t.Fatalf("expected [SYBIL-GATED] badge in Render()")
}

// Duplicate nullifier replay on a second quest must panic
id2 := eng.PostQuest(creator, "Second Sybil Quest", 8000000, true)
defer func() {
if r := recover(); r == nil {
t.Fatalf("expected panic on nullifier replay")
}
}()
eng.ClaimSybil(hunter2, id2, "nullifier_human_01", 105, 500, "sig_ok")
}