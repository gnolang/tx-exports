package grade_rules_evidence_v1

// ==============================
// Evidence v1 (append-only)
// - 수행평가 안내문/산출물 "원문"은 저장하지 않고, 해시 + 규정근거(ruleStamp)만 기록하고 조회
// - Tx 함수는 crossing 형태(첫 인자 cur realm)
// ==============================

var Version string = "evidence_v1.0.0"

// 증빙 1건
type Evidence struct {
	EvidenceKey string // "phy2_mech_notice_A_2026-05-05"
	FileHash    string // "sha256_xxx" (안내문 PDF/파일 해시)
	RuleStamp   string // "doc=2026-v1; basis=...; date=..."
	Note        string // "Version A 수행평가 안내문 증빙"
	Ts          int64  // Unix time
}

var Evidences []Evidence

// 내부 로직 (append-only)
func AddEvidence(eKey, fileHash, ruleStamp, note string, ts int64) {
	Evidences = append(Evidences, Evidence{
		EvidenceKey: eKey,
		FileHash:    fileHash,
		RuleStamp:   ruleStamp,
		Note:        note,
		Ts:          ts,
	})
}

// Tx 진입점 (MsgCall로 호출)
func TxAddEvidence(cur realm,
	eKey string,
	fileHash string,
	ruleStamp string,
	note string,
	ts int64,
) {
	AddEvidence(eKey, fileHash, ruleStamp, note, ts)
}

// 조회
func ListEvidences() []Evidence {
	return Evidences
}
