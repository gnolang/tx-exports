package registry

import (
	"encoding/csv"
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/g1tr3r5x6xtq0k664z654z75f5ylwz94pluy3jn6/apijson/v0"
)

const (
	maxDescription = 512
	maxListBytes   = 2048
	maxListEntries = 16
	maxManifest    = 4096
)

func manifestJSON(realmPath string, publisher address, description, units, riskFlags, widgets, descriptions, functionRiskFlags string) string {
	if !validDescription(description) {
		panic("invalid manifest description")
	}
	result := apijson.Envelope(jsonObject(
		apijson.Field{Name: "realm", Value: apijson.String(realmPath)},
		apijson.Field{Name: "publisher", Value: apijson.String(publisher.String())},
		apijson.Field{Name: "description", Value: apijson.String(description)},
		apijson.Field{Name: "units", Value: parseHints(units, "unit", validUnit)},
		apijson.Field{Name: "riskFlags", Value: parseRisks(riskFlags)},
		apijson.Field{Name: "suggestedWidgets", Value: parseHints(widgets, "widget", validWidget)},
		apijson.Field{Name: "descriptions", Value: parseDescriptions(descriptions)},
		apijson.Field{Name: "functionRiskFlags", Value: parseFunctionRisks(functionRiskFlags)},
	), "")
	if len(result) > maxManifest {
		panic("manifest exceeds storage limit")
	}
	return result
}

func validDescription(value string) bool {
	if len(value) > maxDescription || !utf8.ValidString(value) || strings.TrimSpace(value) == "" {
		return false
	}
	for _, r := range value {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return false
		}
	}
	return true
}

func parseDescriptions(input string) apijson.Value {
	if len(input) > maxListBytes {
		panic("metadata list exceeds size limit")
	}
	reader := csv.NewReader(strings.NewReader(input))
	reader.FieldsPerRecord = 2
	rows, err := reader.ReadAll()
	if err != nil {
		panic("invalid description CSV")
	}
	if len(rows) > maxListEntries {
		panic("metadata list exceeds item limit")
	}
	var values []apijson.Value
	seen := make(map[string]bool)
	for _, row := range rows {
		target, description := row[0], row[1]
		if !validTarget(target) || strings.Count(target, ".") > 1 {
			panic("invalid description target")
		}
		if seen[target] {
			panic("duplicate description target")
		}
		seen[target] = true
		if !validDescription(description) {
			panic("invalid target description")
		}
		values = append(values, jsonObject(
			apijson.Field{Name: "target", Value: apijson.String(target)},
			apijson.Field{Name: "description", Value: apijson.String(description)},
		))
	}
	return apijson.Array(values...)
}

func parseFunctionRisks(input string) apijson.Value {
	var values []apijson.Value
	seen := make(map[string]bool)
	for _, entry := range parseList(input) {
		target, flags, found := strings.Cut(entry, "=")
		if !found || !validTarget(target) || strings.Contains(target, ".") {
			panic("invalid function risk target")
		}
		if seen[target] {
			panic("duplicate function risk target")
		}
		seen[target] = true
		values = append(values, jsonObject(
			apijson.Field{Name: "target", Value: apijson.String(target)},
			apijson.Field{Name: "flags", Value: riskArray(strings.Split(flags, "|"), validFunctionRisk)},
		))
	}
	return apijson.Array(values...)
}

func jsonObject(fields ...apijson.Field) apijson.Value {
	value, err := apijson.Object(fields...)
	if err != nil {
		panic(err.Error())
	}
	return value
}

func parseList(input string) []string {
	if input == "" {
		return nil
	}
	if len(input) > maxListBytes {
		panic("metadata list exceeds size limit")
	}
	items := strings.Split(input, ",")
	if len(items) > maxListEntries {
		panic("metadata list exceeds item limit")
	}
	return items
}

func parseHints(input, kind string, valid func(string) bool) apijson.Value {
	var values []apijson.Value
	seen := make(map[string]bool)
	for _, entry := range parseList(input) {
		target, value, found := strings.Cut(entry, "=")
		if !found || !validTarget(target) || !valid(value) {
			panic("invalid " + kind + " hint")
		}
		if seen[target] {
			panic("duplicate " + kind + " target")
		}
		seen[target] = true
		values = append(values, jsonObject(
			apijson.Field{Name: "target", Value: apijson.String(target)},
			apijson.Field{Name: kind, Value: apijson.String(value)},
		))
	}
	return apijson.Array(values...)
}

func parseRisks(input string) apijson.Value {
	return riskArray(parseList(input), validRealmRisk)
}

func riskArray(flags []string, valid func(string) bool) apijson.Value {
	var values []apijson.Value
	seen := make(map[string]bool)
	for _, flag := range flags {
		if !valid(flag) {
			panic("invalid risk flag")
		}
		if seen[flag] {
			panic("duplicate risk flag")
		}
		seen[flag] = true
		values = append(values, apijson.String(flag))
	}
	return apijson.Array(values...)
}

func validRealmRisk(flag string) bool {
	switch flag {
	case "payable", "mutates-state", "admin-only", "experimental", "deprecated":
		return true
	default:
		return false
	}
}

func validFunctionRisk(flag string) bool {
	switch flag {
	case "payable", "moves-funds", "grows-storage", "admin-only":
		return true
	default:
		return false
	}
}

func validTarget(target string) bool {
	if len(target) == 0 || len(target) > 96 {
		return false
	}
	for _, part := range strings.Split(target, ".") {
		if len(part) == 0 {
			return false
		}
		for i := 0; i < len(part); i++ {
			c := part[i]
			if !asciiLetter(c) && c != '_' && (i == 0 || c < '0' || c > '9') {
				return false
			}
		}
	}
	return true
}

func validUnit(unit string) bool {
	if len(unit) == 0 || len(unit) > 32 || (unit != "%" && !asciiLetter(unit[0])) {
		return false
	}
	for i := 0; i < len(unit); i++ {
		c := unit[i]
		if !asciiLetter(c) && (c < '0' || c > '9') && !strings.ContainsRune("%/_-", rune(c)) {
			return false
		}
	}
	return true
}

func asciiLetter(c byte) bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

func validWidget(widget string) bool {
	switch widget {
	case "text", "textarea", "number", "checkbox", "address", "amount":
		return true
	default:
		return false
	}
}
