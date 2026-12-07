package suiteseal

import (
	"strconv"
	"strings"
)

func renderSummaryJSON() string {
	var out strings.Builder
	out.WriteString("{\"realm\":" + jsonString(realmPath))
	out.WriteString(",\"homepage\":" + jsonString(homepage))
	out.WriteString(",\"packages\":" + strconv.Itoa(packages.Size()))
	out.WriteString(",\"seals\":" + strconv.Itoa(seals.Size()))
	out.WriteString(",\"confirmations\":" + strconv.Itoa(confirmationCount))
	out.WriteString(",\"disputes\":" + strconv.Itoa(disputeCount))
	out.WriteString(",\"open_requests\":" + strconv.Itoa(requests.Size()))
	out.WriteString(",\"closed_requests\":" + strconv.Itoa(closedRequests))
	out.WriteString(",\"verifiers\":" + strconv.Itoa(verifiers.Size()))
	out.WriteString(",\"latest\":[")
	for position, seal := range latestSeals(MaxRenderRows) {
		if position > 0 {
			out.WriteString(",")
		}
		writeSealJSON(&out, seal)
	}
	out.WriteString("],\"top_verifiers\":[")
	for position, verifier := range rankedVerifiers(HomeRows) {
		if position > 0 {
			out.WriteString(",")
		}
		out.WriteString("{\"address\":" + jsonString(verifier.Address.String()))
		out.WriteString(",\"seals\":" + strconv.Itoa(verifier.Seals))
		out.WriteString(",\"confirmations\":" + strconv.Itoa(verifier.Confirmations))
		out.WriteString(",\"disputes\":" + strconv.Itoa(verifier.Disputes))
		out.WriteString(",\"requests\":" + strconv.Itoa(verifier.Requests) + "}")
	}
	out.WriteString("]}")
	return out.String()
}

func renderRequestsJSON() string {
	var out strings.Builder
	out.WriteString("[")
	for position, request := range rankedRequests(MaxRenderRows) {
		if position > 0 {
			out.WriteString(",")
		}
		writeRequestJSON(&out, request)
	}
	out.WriteString("]")
	return out.String()
}

func renderSealJSON(idText string) string {
	id, err := strconv.Atoi(idText)
	if err != nil || id < 1 {
		return "null"
	}
	raw := seals.Get(sealKey(id))
	if raw == nil {
		return "null"
	}
	var out strings.Builder
	writeSealJSON(&out, raw.(*SealRecord))
	return out.String()
}

func renderPackageJSON(pkgPath string) string {
	if !isPkgPath(pkgPath) {
		return "null"
	}
	var out strings.Builder
	out.WriteString("{\"pkg_path\":" + jsonString(pkgPath))
	out.WriteString(",\"status\":" + jsonString(Status(pkgPath)))
	best := bestSeal(pkgPath)
	if best == nil {
		out.WriteString(",\"best_seal\":null")
	} else {
		out.WriteString(",\"best_seal\":" + strconv.Itoa(best.ID))
	}
	out.WriteString(",\"seals\":[")
	if index := indexOf(pkgPath); index != nil {
		for position, id := range index.IDs {
			if position > 0 {
				out.WriteString(",")
			}
			writeSealJSON(&out, mustSeal(id))
		}
	}
	out.WriteString("],\"request\":")
	if raw := requests.Get(pkgPath); raw != nil {
		writeRequestJSON(&out, raw.(*RequestRecord))
	} else {
		out.WriteString("null")
	}
	out.WriteString("}")
	return out.String()
}

func writeSealJSON(out *strings.Builder, seal *SealRecord) {
	out.WriteString("{\"id\":" + strconv.Itoa(seal.ID))
	out.WriteString(",\"pkg_path\":" + jsonString(seal.PkgPath))
	out.WriteString(",\"status\":" + jsonString(seal.status()))
	out.WriteString(",\"source_hash\":" + jsonString(seal.SourceHash))
	out.WriteString(",\"toolchain\":" + jsonString(seal.Toolchain))
	out.WriteString(",\"test_count\":" + strconv.Itoa(seal.TestCount))
	out.WriteString(",\"file_count\":" + strconv.Itoa(seal.FileCount))
	out.WriteString(",\"note\":" + jsonString(seal.Note))
	out.WriteString(",\"sealer\":" + jsonString(seal.Sealer.String()))
	out.WriteString(",\"height\":" + strconv.FormatInt(seal.Height, 10))
	out.WriteString(",\"time\":" + strconv.FormatInt(seal.Time, 10))
	out.WriteString(",\"withdrawn\":" + strconv.FormatBool(seal.Withdrawn))
	out.WriteString(",\"confirmations\":")
	writeVotesJSON(out, seal.Confirmations)
	out.WriteString(",\"disputes\":")
	writeVotesJSON(out, seal.Disputes)
	out.WriteString("}")
}

func writeVotesJSON(out *strings.Builder, votes []Vote) {
	out.WriteString("[")
	for position, vote := range votes {
		if position > 0 {
			out.WriteString(",")
		}
		out.WriteString("{\"voter\":" + jsonString(vote.Voter.String()))
		out.WriteString(",\"toolchain\":" + jsonString(vote.Toolchain))
		out.WriteString(",\"test_count\":" + strconv.Itoa(vote.TestCount))
		out.WriteString(",\"note\":" + jsonString(vote.Note))
		out.WriteString(",\"height\":" + strconv.FormatInt(vote.Height, 10))
		out.WriteString(",\"time\":" + strconv.FormatInt(vote.Time, 10) + "}")
	}
	out.WriteString("]")
}

func writeRequestJSON(out *strings.Builder, request *RequestRecord) {
	out.WriteString("{\"pkg_path\":" + jsonString(request.PkgPath))
	out.WriteString(",\"status\":" + jsonString(Status(request.PkgPath)))
	out.WriteString(",\"note\":" + jsonString(request.Note))
	out.WriteString(",\"count\":" + strconv.Itoa(request.Count))
	out.WriteString(",\"height\":" + strconv.FormatInt(request.Height, 10))
	out.WriteString(",\"time\":" + strconv.FormatInt(request.Time, 10) + "}")
}

func jsonString(value string) string {
	var out strings.Builder
	out.WriteString("\"")
	for _, char := range value {
		switch {
		case char == '"':
			out.WriteString("\\\"")
		case char == '\\':
			out.WriteString("\\\\")
		case char == '\n':
			out.WriteString("\\n")
		case char == '\r':
			out.WriteString("\\r")
		case char == '\t':
			out.WriteString("\\t")
		case char < 0x20 || char == '<' || char == '>' || char == '&' || char == 0x2028 || char == 0x2029:
			out.WriteString(unicodeEscape(char))
		default:
			out.WriteRune(char)
		}
	}
	out.WriteString("\"")
	return out.String()
}

func unicodeEscape(char rune) string {
	const hexDigits = "0123456789abcdef"
	escaped := []byte{'\\', 'u', '0', '0', '0', '0'}
	for position := 5; position >= 2; position-- {
		escaped[position] = hexDigits[char&0xf]
		char >>= 4
	}
	return string(escaped)
}
