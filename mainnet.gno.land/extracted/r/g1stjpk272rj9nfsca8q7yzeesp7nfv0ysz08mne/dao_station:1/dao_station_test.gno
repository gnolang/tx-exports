package dao_station

import (
	"strings"
	"testing"

	"gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/dao"
)

func mustPanic(t *testing.T, label string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("expected panic for %s", label)
	}
}

func TestDAOStationGuardedExecution(cur realm, t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob := address("g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne")

	admin = alice
	station.Config.VotingPeriodBlocks = 0
	station.Config.TimelockBlocks = 0

	testing.SetRealm(testing.NewUserRealm(alice))
	SetSoulboundGate(cross(cur), "", "", 1)
	SetMember(cross(cur), alice, 2)
	SetMember(cross(cur), bob, 1)

	propID := CreateProposal(cross(cur), "Fund Phase 1 Audit", "QmAuditSpec", "FUND_VAULT", "2500000", "prop-audit-1")
	Vote(cross(cur), propID, uint8(dao.VoteYes))

	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), propID, uint8(dao.VoteNo))

	status := Finalize(cross(cur), propID)
	if status != "PASSED" {
		t.Fatalf("expected PASSED, got %s", status)
	}

	res := Execute(cross(cur), propID)
	if res != "approved_spend:2500000" {
		t.Fatalf("unexpected execute result: %s", res)
	}

	guardJSON := Render("json/guard")
	if !strings.Contains(guardJSON, `"total_spent":2500000`) {
		t.Fatalf("expected total_spent 2500000 in guard json, got %s", guardJSON)
	}
}

func TestSoulboundCredentialGating(cur realm, t *testing.T) {
	alice := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	carol := address("g1v96hg6r0wgc47h6lta047h6lta047h6lta047h")

	admin = alice
	station.Config.VotingPeriodBlocks = 0
	station.Config.TimelockBlocks = 0

	active := true
	gate.Checker = func(caller address, credType, jurisdiction string) bool {
		return caller == carol && credType == "DAO_COUNCIL" && jurisdiction == "GLOBAL" && active
	}
	defer func() { gate.Checker = nil }()

	testing.SetRealm(testing.NewUserRealm(alice))
	SetSoulboundGate(cross(cur), "DAO_COUNCIL", "GLOBAL", 3)

	testing.SetRealm(testing.NewUserRealm(carol))
	propID := CreateProposal(cross(cur), "Soulbound Gated Prop", "QmSpec", "SIGNAL", "", "prop-sb-1")
	Vote(cross(cur), propID, uint8(dao.VoteYes))

	active = false
	mustPanic(t, "revoked soulbound credential", func() {
		CreateProposal(cross(cur), "Should Fail", "QmSpec", "SIGNAL", "", "prop-sb-2")
	})

	if got := Render("json/gate"); !strings.Contains(got, `"cred_type":"DAO_COUNCIL"`) {
		t.Fatalf("unexpected gate json: %s", got)
	}
}
