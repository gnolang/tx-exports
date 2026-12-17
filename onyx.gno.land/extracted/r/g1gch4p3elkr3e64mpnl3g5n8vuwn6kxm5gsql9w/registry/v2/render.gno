package registry

import (
	"strconv"
	"strings"

	"gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v2"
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
		"## Providers",
		"",
		"| Realm | Version | State | Capabilities | Requires |",
		"| --- | --- | --- | --- | --- |",
	}
	for _, manifest := range manifests {
		lines = append(lines, providerRow(manifest))
	}
	lines = append(lines,
		"",
		"## Compositions",
		"",
		"| Receipt | Composer | Result | Steps |",
		"| --- | --- | --- | --- |",
	)
	visible := 0
	for index := len(receipts) - 1; index >= 0 && visible < renderReceipts; index-- {
		lines = append(lines, receiptRow(receipts[index]))
		visible = visible + 1
	}
	return strings.Join(lines, "\n")
}

func Counts() (int, int) {
	return len(manifests), len(receipts)
}

func renderReceipt(prefix string) string {
	for index := len(receipts) - 1; index >= 0; index-- {
		receipt := receipts[index]
		if !strings.HasPrefix(string(receipt.ID), prefix) {
			continue
		}
		lines := []string{
			"# Composition Receipt",
			"",
			"- ID: `" + displayText(string(receipt.ID)) + "`",
			"- Composer: `" + displayText(string(receipt.Composer)) + "`",
			"- Origin: `" + displayText(receipt.Origin) + "`",
			"- Result: **" + receipt.Result.Status.String() + "**",
		}
		if receipt.Result.Failure != nil {
			lines = append(lines, "- Failure: `"+receipt.Result.Failure.Code.String()+"` "+displayText(receipt.Result.Failure.Subject)+" — "+displayText(receipt.Result.Failure.Detail))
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
	return "# Composition Receipt\n\nNot found"
}

func providerRow(manifest xrealm.Manifest) string {
	return "| `" + displayText(string(manifest.Realm)) + "` | " + manifest.Version.String() + " | " + stateText(manifest) + " | " + capabilityText(manifest.Provides) + " | " + requirementText(manifest.Requires) + " |"
}

func receiptRow(receipt xrealm.Receipt) string {
	short := displayText(string(receipt.ID))
	if len(short) > 12 {
		short = short[:12]
	}
	return "| [`" + short + "`](:" + short + ") | `" + displayText(string(receipt.Composer)) + "` | " + receipt.Result.Status.String() + " | " + strconv.Itoa(len(receipt.Steps)) + " |"
}

func stepRow(step xrealm.Step) string {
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
		case '.', '_', '-', '/', ':', '#', '@', '{', '}':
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
