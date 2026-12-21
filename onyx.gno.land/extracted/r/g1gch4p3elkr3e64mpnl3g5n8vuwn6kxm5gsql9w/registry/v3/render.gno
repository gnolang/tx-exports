package registry

import (
	"strconv"
	"strings"

	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"
)

func Render(path string) string {
	if path != "" {
		return renderReceipt(displayText(path))
	}
	lines := []string{
		"# Cross-Realm Registry",
		"",
		"Providers publish typed manifests. Composers resolve capabilities and record receipts.",
		"",
		"Receipts are composer-declared: the registry authenticates authorship and sealing, not the truth of the claimed steps.",
		"",
		"## Providers",
		"",
		"| Realm | Version | State | Capabilities | Requires |",
		"| --- | --- | --- | --- | --- |",
	}
	for _, manifest := range renderManifests() {
		lines = append(lines, providerRow(manifest))
	}
	lines = append(lines,
		"",
		"## Compositions",
		"",
		"| Receipt | Composer | Result | Steps |",
		"| --- | --- | --- | --- |",
	)
	for _, receipt := range renderLatestReceipts() {
		lines = append(lines, receiptRow(receipt))
	}
	return strings.Join(lines, "\n")
}

func renderManifests() []xrealm.Manifest {
	if len(manifests) <= renderReceipts {
		return manifests
	}
	return manifests[len(manifests)-renderReceipts:]
}

func renderLatestReceipts() []xrealm.Receipt {
	latest := []xrealm.Receipt{}
	for index := len(receipts) - 1; index >= 0 && len(latest) < renderReceipts; index-- {
		latest = append(latest, receipts[index])
	}
	return latest
}

func Counts() (int, int) {
	return len(manifests), len(receipts)
}

const minCompositionPrefix = 16

func renderReceipt(prefix string) string {
	if len(prefix) < minCompositionPrefix {
		return "# Composition Receipt\n\nPrefix must be at least 16 hex characters"
	}
	matches := []int{}
	for index := len(receipts) - 1; index >= 0; index-- {
		if !strings.HasPrefix(string(receipts[index].ID), prefix) {
			continue
		}
		matches = append(matches, index)
	}
	if len(matches) == 0 {
		return "# Composition Receipt\n\nNot found"
	}
	if len(matches) > 1 && prefix != string(receipts[matches[0]].ID) {
		lines := []string{"# Composition Receipt", "", "Multiple receipts match the prefix:", ""}
		for _, index := range matches {
			lines = append(lines, "- `"+displayText(string(receipts[index].ID))+"`")
		}
		return strings.Join(lines, "\n")
	}
	receipt := receipts[matches[0]]
	lines := []string{
		"# Composition Receipt",
		"",
		"- ID: `" + displayText(string(receipt.ID)) + "`",
		"- Composer: `" + displayText(string(receipt.Composer)) + "`",
		"- Origin: `" + displayText(receipt.Origin) + "`",
		"- Claimed: composer-declared composition; registry authenticates authorship only",
		"- Result: **" + receipt.Result.Status.String() + "**",
	}
	if receipt.Result.Failure != nil {
		lines = append(lines, "- Failure: `"+receipt.Result.Failure.Code.String()+"` `"+displayText(receipt.Result.Failure.Subject)+"` — `"+displayText(receipt.Result.Failure.Detail)+"`")
	}
	lines = append(lines,
		"",
		"## Steps",
		"",
		"| Provider | Capability | Version | Status | Failure |",
		"| --- | --- | --- | --- | --- |",
	)
	for _, step := range receipt.Steps {
		lines = append(lines, stepRow(step))
	}
	return strings.Join(lines, "\n")
}

func providerRow(manifest xrealm.Manifest) string {
	return "| `" + displayText(string(manifest.Realm)) + "` | " + manifest.Version.String() + " | " + stateText(manifest) + " | " + capabilityText(manifest.Provides) + " | " + requirementText(manifest.Requires) + " |"
}

func receiptRow(receipt xrealm.Receipt) string {
	id := displayText(string(receipt.ID))
	short := id
	if len(short) > 12 {
		short = short[:12]
	}
	return "| [`" + short + "`](:" + id + ") | `" + displayText(string(receipt.Composer)) + "` | " + receipt.Result.Status.String() + " | " + strconv.Itoa(len(receipt.Steps)) + " |"
}

func stepRow(step xrealm.Step) string {
	if isDeprecated(step.Provider, step.Version) {
		return "| `" + displayText(string(step.Provider)) + "` | `" + displayText(string(step.Capability)) + "` | " + step.Version.String() + " | " + step.Status.String() + " (provider since deprecated) | " + step.Failure.String() + " |"
	}
	return "| `" + displayText(string(step.Provider)) + "` | `" + displayText(string(step.Capability)) + "` | " + step.Version.String() + " | " + step.Status.String() + " | " + step.Failure.String() + " |"
}

func stateText(manifest xrealm.Manifest) string {
	if isDeprecated(manifest.Realm, manifest.Version) {
		return "deprecated"
	}
	return "active"
}

func capabilityText(capabilities []xrealm.Capability) string {
	parts := []string{}
	for _, capability := range capabilities {
		parts = append(parts, "`"+displayText(string(capability.Name))+"` ("+capability.Mode.String()+")")
	}
	return strings.Join(parts, ", ")
}

func requirementText(requirements []xrealm.Requirement) string {
	parts := []string{}
	for _, requirement := range requirements {
		parts = append(parts, "`"+displayText(string(requirement.Name))+"` ≥ "+requirement.MinVersion.String())
	}
	return strings.Join(parts, ", ")
}

func displayText(value string) string {
	parts := []string{}
	for _, character := range value {
		allowed := character >= 'a' && character <= 'z'
		allowed = allowed || character >= 'A' && character <= 'Z'
		allowed = allowed || character >= '0' && character <= '9'
		switch character {
		case '.', '/', '-':
			allowed = true
		}
		if allowed {
			parts = append(parts, string(character))
			continue
		}
		parts = append(parts, "_")
	}
	return strings.Join(parts, "")
}
