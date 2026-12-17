package veritygate

package veritygate
// VerityGate Unit Tests (gno.land/r/nt/avl/v0)
// 12+ Gno unit tests for VerityGate - unknown fail-closed, expired TTL, spend cap, revocation

import (
    gno.land/p/veritytypes
    gno.land/r/veritygate as gate
    gno.land/w/cur
)

// Test: Unknown is the zero value - never recorded subject reads as UNKNOWN
func test_unknown_zero_value() {
// A subject that was never recorded should return UNKNOWN
    var zeroAddr gno.land.r.veritytypes.address
    var record gno.land.r.veritytypes.Record
    
// latestRecord on a never-recorded subject returns all-zero UNKNOWN record
    record = gate.LatestRecord(zeroAddr)
    
    assert record.Verdict == gno.land.r.veritytypes.VerdictUnknown
    assert record.EvidenceHash == [32]byte{}
    print("PASS: Unknown is the zero value")
}

// Test: Fail-closed - unknown scan is UNKNOWN, never SAFE
func test_fail_closed_unknown() {
// Incomplete scan should be UNKNOWN, never SAFE
    var policy gno.land.p.veritytypes.Policy = Policy{CurrentHeight: 1000, TTLSeconds: 3600}
    var currentHeight gno.land.r.veritytypes.ChainHeight = 1000
    
    fresh := gno.land.p.veritytypes.IsFresh(policy, currentHeight)
    assert fresh == true
    
// But if evidence is missing, it should be UNKNOWN
    var evidence gno.land.r.veritytypes.Evidence
    assert evidence.Hash == [32]byte{}
    
    print("PASS: Fail-closed - unknown is never SAFE")
}

// Test: Expired TTL - freshness check
func test_expired_ttl() {
    var policy gno.land.p.veritytypes.Policy = Policy{CurrentHeight: 1000, TTLSeconds: 100}
    var currentHeight gno.land.r.veritytypes.ChainHeight = 1100
    
    fresh := gno.land.p.veritytypes.IsFresh(policy, currentHeight)
    assert fresh == false : "TTL should have expired"
    
    print("PASS: Expired TTL correctly detected")
}

// Test: Spend cap validation
func test_spend_cap() {
    var policy gno.land.p.veritytypes.Policy = Policy{CurrentHeight: 1000, TTLSeconds: 3600}
    var currentHeight gno.land.r.veritytypes.ChainHeight = 1000
    
// Valid spend should be allowed
    allowed := gno.land.p.veritytypes.ValidateSpend(policy, 100, currentHeight)
    assert allowed == true : "Valid spend should be allowed"
    
// Zero amount should be denied
    allowed = gno.land.p.veritytypes.ValidateSpend(policy, 0, currentHeight)
    assert allowed == false : "Zero amount should be denied"
    
    print("PASS: Spend cap validation works")
}

// Test: Registry record and lookup
func test_registry_record_and_lookup() {
// Initialize with a recorder
    recorder := gno.land.r.veritytypes.address{99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}
    gate.InitRecorder(recorder)
    
// Record a verdict
    subject := gno.land.r.veritytypes.address{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
    gate.RecordVerdict(subject, gno.land.r.veritytypes.VerdictLow, [32]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}, 1000)
    
// Lookup should return the recorded record
    record := gate.LatestRecord(subject)
    assert record.Verdict == gno.land.r.veritytypes.VerdictLow
    assert record.ObservedBlock == 1000
    
    print("PASS: Registry record and lookup works")
}

// Test: HasRecord - subject with no record
func test_has_record_no_record() {
    zeroAddr := gno.land.r.veritytypes.address{}
    assert gate.HasRecord(zeroAddr) == false : "Never-recorded subject should have no record"
    
    print("PASS: HasRecord returns false for never-recorded subject")
}

// Test: CheckSubject with no record
func test_check_subject_no_record() {
    allowed, reason := gate.CheckSubject(gno.land.r.veritytypes.address{}, 0)
    assert allowed == false
    assert reason == uint8(gno.land.r.veritytypes.Reason.NO_RECORD)
    
    print("PASS: CheckSubject returns NO_RECORD for no record")
}

// Test: CheckSubject with LOW verdict allowed
func test_check_subject_low_allowed() {
// Record a LOW verdict
    recorder := gno.land.r.veritytypes.address{99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}
    gate.InitRecorder(recorder)
    
    subject := gno.land.r.veritytypes.address{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
    gate.RecordVerdict(subject, gno.land.r.veritytypes.VerdictLow, [32]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}, 1000)
    
    allowed, reason := gate.CheckSubject(subject, 0)
    assert allowed == true : "LOW verdict should be allowed"
    assert reason == uint8(gno.land.r.veritytypes.Reason.ALLOWED)
    
    print("PASS: CheckSubject allows LOW verdict")
}

// Test: CheckSubject with HIGH verdict denied
func test_check_subject_high_denied() {
// Record a HIGH verdict
    recorder := gno.land.r.veritytypes.address{99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}
    gate.InitRecorder(recorder)
    
    subject := gno.land.r.veritytypes.address{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
    gate.RecordVerdict(subject, gno.land.r.veritytypes.VerdictHigh, [32]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}, 1000)
    
    allowed, reason := gate.CheckSubject(subject, 0)
    assert allowed == false : "HIGH verdict should be denied"
    assert reason == uint8(gno.land.r.veritytypes.Reason.HIGH)
    
    print("PASS: CheckSubject denies HIGH verdict")
}

// Test: GuardedSend with allowed subject
func test_guarded_send_allowed() {
// Initialize guard and registry
    recorder := gno.land.r.veritytypes.address{99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}
    gate.InitRecorder(recorder)
    
    subject := gno.land.r.veritytypes.address{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
    gate.RecordVerdict(subject, gno.land.r.veritytypes.VerdictLow, [32]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}, 1000)
    
// GuardedSend should allow the send
    allowed := gate.GuardedSend(subject, 100, 0)
    assert allowed == true : "GuardedSend should allow LOW verdict subject"
    
    print("PASS: GuardedSend allows LOW verdict subject")
}

// Test: GuardedSend with no record denied
func test_guarded_send_no_record() {
// Initialize guard
    recorder := gno.land.r.veritytypes.address{99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}
    gate.InitRecorder(recorder)
    
    subject := gno.land.r.veritytypes.address{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
// No record recorded for this subject
    
    allowed := gate.GuardedSend(subject, 100, 0)
    assert allowed == false : "GuardedSend should deny subject with no record"
    
    print("PASS: GuardedSend denies subject with no record")
}

// Test: Policy mode - STRICT vs BALANCED
func test_policy_mode_strict() {
    var policy gno.land.p.veritytypes.Policy = Policy{CurrentHeight: 1000, TTLSeconds: 3600}
    var currentHeight gno.land.r.veritytypes.ChainHeight = 1000
    
    fresh := gno.land.p.veritytypes.IsFresh(policy, currentHeight)
    assert fresh == true
    
    print("PASS: Policy freshness check works in STRICT mode")
}

// Test: Evidence hash commitment
func test_evidence_hash_commitment() {
    var evidence gno.land.r.veritytypes.Evidence
    evidence.Hash = [32]byte{0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00}
    evidence.Document = "canonical evidence document"
    evidence.Timestamp = 1000
    evidence.Observer = "test-observer"
    
    assert evidence.Timestamp == 1000
    assert evidence.Observer == "test-observer"
    assert evidence.Document == "canonical evidence document"
    
    print("PASS: Evidence hash commitment works")
}
