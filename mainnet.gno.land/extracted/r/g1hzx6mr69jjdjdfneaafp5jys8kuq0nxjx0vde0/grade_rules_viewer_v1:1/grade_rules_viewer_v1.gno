package grade_rules_viewer_v1

import (
    "strconv"
    "strings"
    registry "gno.land/r/g1hzx6mr69jjdjdfneaafp5jys8kuq0nxjx0vde0/grade_rules_registry_v7_1"
    evidence "gno.land/r/g1hzx6mr69jjdjdfneaafp5jys8kuq0nxjx0vde0/grade_rules_evidence_v1"
)

func recordLine(s string) string {
    s = strings.ReplaceAll(s, "\n", " ")
    s = strings.ReplaceAll(s, "\r", " ")
    return "    " + s + "\n\n"
}

func Render(path string) string {
    out := "# 교육행정 규정 및 증빙 검증 시스템\n\n"
    out += "## Gno Mainnet 공개 조회\n\n"
    out += "기존 릴름의 실제 저장 데이터를 조회합니다.\n\n"

    docs := registry.ListDocRevisions()
    out += "## 1. 규정 문서 기록 (" + strconv.Itoa(len(docs)) + "건)\n\n"

    for i, d := range docs {
        if i >= 20 {
            break
        }
        out += "### 문서 기록 " + strconv.Itoa(i+1) + "\n\n"
        out += recordLine(d.DocVer + " | " + d.PdfHash + " | " + d.Issuer + " | " + d.Summary)
    }

    out += "## 2. 수행평가 관련 세부 규정\n\n"

    keys := []string{
        "Ⅲ|3|라.2)|평가계획 및 사전 안내",
        "Ⅲ|3|라.6)|평가 세부 기준 및 협의 심의 절차",
    }

    for _, key := range keys {
        out += recordLine(key)
        revisions := registry.ListArticleRevisions(key)

        for i, r := range revisions {
            if i >= 20 {
                break
            }
            out += "### 등록 이력 " + strconv.Itoa(i+1) + "\n\n"
            out += recordLine(r.ArticleKey + " | Rev " + strconv.Itoa(r.Rev) + " | " + r.TextHash + " | " + r.RefDocVer)
        }
    }

    records := evidence.ListEvidences()
    out += "## 3. 수행평가 증빙 기록 (" + strconv.Itoa(len(records)) + "건)\n\n"

    for i, e := range records {
        if i >= 20 {
            break
        }

        out += "### 증빙 기록 " + strconv.Itoa(i+1) + "\n\n"
        out += "**EvidenceKey**\n\n"
        out += recordLine(e.EvidenceKey)
        out += "**SHA-256**\n\n"
        out += recordLine(e.FileHash)
        out += "**RuleStamp**\n\n"
        out += recordLine(e.RuleStamp)
        out += "**Note**\n\n"
        out += recordLine(e.Note)
        out += "등록 입력 시각: " + strconv.FormatInt(e.Ts, 10) + "\n\n"
        out += "---\n\n"
    }

    out += "## 4. 연구 범위\n\n"
    out += "원본 문서는 외부에서 관리하며 해시와 "
    out += "규정 참조 정보를 블록체인에 기록합니다.\n\n"
    out += "등록 정보는 공식 승인 여부와 별도로 검증해야 합니다.\n"
    out += "각 조회 목록은 처음 20개 기록까지 표시합니다.\n"

    return out
}
