package grade_rules_registry_v7_1

// ==============================
// v7_1: "기록 성공 + 조회 캡처"용 안정화 버전
// - Tx 함수: crossing(첫 인자 cur realm)
// - map[key] slice append: 복사 후 재할당(tainted/readonly 회피)
// ==============================

var Version string = "v7.1.0"

// ==============================
// 1) 발행/기록 주체
// ==============================

const (
	Issuer_GyeonggiDOE = "경기도교육청"
	Issuer_GimpoHS     = "김포고등학교"
	Issuer_HwangMinwoo = "황민우"
)

// ==============================
// 2) 데이터 구조
// ==============================

// 문서(PDF) 버전 기록
type DocRevision struct {
	DocVer  string
	PdfHash string
	Issuer  string
	Ts      int64
	Summary string
}

// 조항 위치(조/항/호)
type ArticleLocator struct {
	ArticleNo string
	ClauseNo  string
	ItemNo    string
}

// 조항 단위 변경 기록
type ArticleRevision struct {
	Loc        ArticleLocator
	ArticleKey string
	Rev        int
	TextHash   string
	RefDocVer  string
	Issuer     string
	Editor     string
	EditDate   string
	Ts         int64
	Summary    string
}

// ==============================
// 3) 상태(State)
// ==============================

var DocRevisions []DocRevision
var ArticleRevisions map[string][]ArticleRevision

func init() {
	if ArticleRevisions == nil {
		ArticleRevisions = make(map[string][]ArticleRevision)
	}
}

// ==============================
// 4) ArticleKey 규칙
// ==============================

func MakeArticleKey(articleNo, clauseNo, itemNo, topic string) string {
	return articleNo + "|" + clauseNo + "|" + itemNo + "|" + topic
}

// ==============================
// 5) 내부 로직(append-only)
// ==============================

func AddDocRevision(docVer, pdfHash, issuer, summary string, ts int64) {
	DocRevisions = append(DocRevisions, DocRevision{
		DocVer:  docVer,
		PdfHash: pdfHash,
		Issuer:  issuer,
		Ts:      ts,
		Summary: summary,
	})
}

func AddArticleRevision(loc ArticleLocator, topic, textHash, refDocVer, issuer, editor, editDate, summary string, ts int64) {
	key := MakeArticleKey(loc.ArticleNo, loc.ClauseNo, loc.ItemNo, topic)

	prev := ArticleRevisions[key]

	// ✅ 핵심: prev 복사 → in-place append 회피(tainted/readonly 회피)
	cp := make([]ArticleRevision, len(prev))
	for i := 0; i < len(prev); i++ {
		cp[i] = prev[i]
	}

	nextRev := len(cp) + 1
	cp = append(cp, ArticleRevision{
		Loc:        loc,
		ArticleKey: key,
		Rev:        nextRev,
		TextHash:   textHash,
		RefDocVer:  refDocVer,
		Issuer:     issuer,
		Editor:     editor,
		EditDate:   editDate,
		Ts:         ts,
		Summary:    summary,
	})

	// ✅ 마지막에 map에 새 슬라이스 재할당
	ArticleRevisions[key] = cp
}

// ==============================
// 6) 트랜잭션용 함수 (crossing Tx*)
// - MsgCall로 호출 가능하게 첫 인자 cur realm 사용
// ==============================

func TxAddDocRevision(cur realm,
	docVer string,
	pdfHash string,
	issuer string,
	summary string,
	ts int64,
) {
	AddDocRevision(docVer, pdfHash, issuer, summary, ts)
}

func TxAddArticleRevision(cur realm,
	articleNo string,
	clauseNo string,
	itemNo string,
	topic string,
	textHash string,
	refDocVer string,
	issuer string,
	editor string,
	editDate string,
	summary string,
	ts int64,
) {
	AddArticleRevision(
		ArticleLocator{
			ArticleNo: articleNo,
			ClauseNo:  clauseNo,
			ItemNo:    itemNo,
		},
		topic,
		textHash,
		refDocVer,
		issuer,
		editor,
		editDate,
		summary,
		ts,
	)
}

// ==============================
// 7) 조회(웹/검증용)
// ==============================

func ListDocRevisions() []DocRevision {
	return DocRevisions
}

func ListArticleRevisions(articleKey string) []ArticleRevision {
	if ArticleRevisions == nil {
		return nil
	}
	return ArticleRevisions[articleKey]
}

func GetLatestArticleRevision(articleKey string) (ArticleRevision, bool) {
	h := ListArticleRevisions(articleKey)
	if len(h) == 0 {
		return ArticleRevision{}, false
	}
	return h[len(h)-1], true
}

// ==============================
// 수행평가 증빙(Evidence)
// ==============================

type Evidence struct {
	EvidenceKey string // 예: "phy2_mech_perf_A"
	FileHash    string // 안내문 PDF 또는 요약본 해시
	RuleStamp   string // 수행평가 운영 근거
	Ts          int64
	Note        string
}

var Evidences []Evidence

func AddEvidence(eKey, fileHash, ruleStamp, note string, ts int64) {
	Evidences = append(Evidences, Evidence{
		EvidenceKey: eKey,
		FileHash:    fileHash,
		RuleStamp:   ruleStamp,
		Ts:          ts,
		Note:        note,
	})
}

func ListEvidences() []Evidence {
	return Evidences
}
