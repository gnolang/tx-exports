package demo

import (
	"strings"

	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"
)

const registryPath = xrealm.RealmPath("gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v3")

func Render(path string) string {
	if path != "" {
		return "# Composer\n\nUnknown path"
	}
	return "# Cross-Realm Composer\n\n" +
		"Composes `echov2` and `vault` through the registry, verifies both snapshots, then records a receipt.\n\n" +
		"- Consumer: `" + displayText(string(realmPath)) + "` v" + ConsumerManifest().Version.String() + "\n" +
		"- Last receipt: " + lastReceiptText() + "\n" +
		"- Registry: `" + displayText(string(registryPath)) + "`\n"
}

func displayText(value string) string {
	parts := []string{}
	for _, character := range value {
		if validDisplayRune(character) {
			parts = append(parts, string(character))
			continue
		}
		parts = append(parts, "_")
	}
	return strings.Join(parts, "")
}

func validDisplayRune(character rune) bool {
	if character >= 'a' && character <= 'z' {
		return true
	}
	if character >= 'A' && character <= 'Z' {
		return true
	}
	if character >= '0' && character <= '9' {
		return true
	}
	return character == '.' || character == '/' || character == '-'
}

func lastReceiptText() string {
	if lastReceipt == "" {
		return "none"
	}
	id := string(lastReceipt)
	if !validCompositionID(id) {
		return "`invalid`"
	}
	return "`" + id + "`"
}

func validCompositionID(id string) bool {
	if len(id) != 64 {
		return false
	}
	for _, character := range id {
		if character >= '0' && character <= '9' {
			continue
		}
		if character >= 'a' && character <= 'f' {
			continue
		}
		return false
	}
	return true
}

func LastReceipt() xrealm.CompositionID {
	return lastReceipt
}

func LastPassedReceipt() xrealm.CompositionID {
	return lastPassedReceipt
}

func LastRejectedReceipt() xrealm.CompositionID {
	return lastRejectedReceipt
}
