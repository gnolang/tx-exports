package xrealm

import "strings"

const maxReceiptSteps = 32

const maxStepDeltas = 64

const maxOriginLength = 180

const maxFailureSubjectLength = 128

const maxFailureDetailLength = 256

const hashLength = 64

func (receipt Receipt) Validate() Outcome {
	if !validRealmPath(receipt.Composer) {
		return Failed(ErrReceiptInvalid, string(receipt.Composer), "composer must be a gno.land/r/ path")
	}
	if !validOriginCharset(receipt.Origin) {
		return Failed(ErrReceiptInvalid, "origin", "origin contains disallowed characters")
	}
	if !validOrigin(receipt.Origin) {
		return Failed(ErrReceiptInvalid, "origin", "origin must be a realm path or an address")
	}
	if receipt.Result.Status != StatusPassed && receipt.Result.Status != StatusFailed {
		return Failed(ErrReceiptInvalid, "result", "result status must be passed or failed")
	}
	if receipt.Result.Status == StatusFailed && receipt.Result.Failure == nil {
		return Failed(ErrReceiptInvalid, "result", "failed receipt requires a failure")
	}
	if receipt.Result.Status == StatusFailed && receipt.Result.Failure.Code == ErrNone {
		return Failed(ErrReceiptInvalid, "result", "failed receipt requires a failure code")
	}
	if receipt.Result.Status == StatusPassed && receipt.Result.Failure != nil {
		return Failed(ErrReceiptInvalid, "result", "passed receipt can not carry a failure")
	}
	if receipt.Result.Status == StatusPassed && !hasPassedStep(receipt.Steps) {
		return Failed(ErrReceiptInvalid, "result", "passed receipt requires a passed step")
	}
	if receipt.Result.Failure != nil {
		if outcome := validateFailure(receipt.Result.Failure); !outcome.IsOK() {
			return outcome
		}
	}
	if len(receipt.Steps) == 0 {
		return Failed(ErrReceiptInvalid, "steps", "receipt must describe at least one step")
	}
	if len(receipt.Steps) > maxReceiptSteps {
		return Failed(ErrReceiptInvalid, "steps", "receipt step limit reached")
	}
	for _, step := range receipt.Steps {
		if outcome := validateStep(step); !outcome.IsOK() {
			return outcome
		}
	}
	return Passed()
}

func (receipt Receipt) Seal() Receipt {
	requireValidReceipt(receipt)
	receipt.ID = CompositionID(hashText(receipt.canonical()))
	return receipt
}

func (receipt Receipt) IsSealed() bool {
	if !receipt.Validate().IsOK() {
		return false
	}
	return receipt.ID != "" && receipt.ID == CompositionID(hashText(receipt.canonical()))
}

func (receipt Receipt) Clone() Receipt {
	clone := receipt
	clone.Steps = append([]Step{}, receipt.Steps...)
	for index := range clone.Steps {
		clone.Steps[index].Expected = append([]Delta{}, receipt.Steps[index].Expected...)
	}
	if receipt.Result.Failure != nil {
		failure := *receipt.Result.Failure
		clone.Result.Failure = &failure
	}
	return clone
}

func (receipt Receipt) canonical() string {
	builder := []string{
		"xrealm.receipt.v1",
		encodeField(string(receipt.Composer)),
		encodeField(receipt.Origin),
		receipt.Result.Status.String(),
		failureText(receipt.Result.Failure),
	}
	for _, step := range receipt.Steps {
		builder = append(builder, step.canonical())
	}
	return strings.Join(builder, "|")
}

func (step Step) canonical() string {
	return strings.Join([]string{
		encodeField(string(step.Provider)),
		encodeField(string(step.Capability)),
		step.Version.String(),
		step.Status.String(),
		step.Failure.String(),
		encodeField(string(step.Before)),
		encodeField(string(step.After)),
		verifiedText(step.Verified),
		expectedText(step.Expected),
	}, "|")
}

func validateStep(step Step) Outcome {
	if !validRealmPath(step.Provider) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step provider must be a gno.land/r/ path")
	}
	if !validCapabilityName(step.Capability) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step capability must match [a-z0-9._-], max 64")
	}
	if !validVersion(step.Version) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step version components must not be negative")
	}
	if step.Status != StatusPassed && step.Status != StatusFailed {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step status must be passed or failed")
	}
	if step.Failure != ErrNone && !step.Failure.Valid() {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step failure code is out of range")
	}
	if step.Status == StatusFailed && step.Failure == ErrNone {
		return Failed(ErrReceiptInvalid, string(step.Provider), "failed step requires a failure code")
	}
	if step.Status == StatusPassed && step.Failure != ErrNone {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step can not carry a failure code")
	}
	if step.Before != "" && !validHash(step.Before) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step before attestation must be a 64 character lowercase hex hash")
	}
	if step.After != "" && !validHash(step.After) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step after attestation must be a 64 character lowercase hex hash")
	}
	if step.Status == StatusPassed && (step.Before == "" || step.After == "") {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step requires attestation hashes")
	}
	if step.Status == StatusPassed && step.Before == step.After {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step requires a state change")
	}
	if step.Status == StatusPassed && !step.Verified {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step requires a verified postcondition")
	}
	if step.Status == StatusPassed && len(step.Expected) == 0 {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step requires expected deltas")
	}
	if step.Status == StatusFailed && step.Verified {
		return Failed(ErrReceiptInvalid, string(step.Provider), "failed step can not claim a verified postcondition")
	}
	if outcome := validateExpectedDeltas(step.Expected); !outcome.IsOK() {
		return outcome
	}
	return Passed()
}

func validateExpectedDeltas(deltas []Delta) Outcome {
	if len(deltas) > maxStepDeltas {
		return Failed(ErrReceiptInvalid, "delta", "expected delta limit reached")
	}
	if outcome := validateDeltas(deltas); !outcome.IsOK() {
		return Failed(ErrReceiptInvalid, "delta", outcome.Failure.Detail)
	}
	return Passed()
}

func validateFailure(failure *Failure) Outcome {
	if !failure.Code.Valid() || failure.Code == ErrNone {
		return Failed(ErrReceiptInvalid, "result", "failure code is out of range")
	}
	if len(failure.Subject) > maxFailureSubjectLength {
		return Failed(ErrReceiptInvalid, "result", "failure subject limit reached")
	}
	if len(failure.Detail) > maxFailureDetailLength {
		return Failed(ErrReceiptInvalid, "result", "failure detail limit reached")
	}
	return Passed()
}

func requireValidReceipt(receipt Receipt) {
	if outcome := receipt.Validate(); !outcome.IsOK() {
		panic(outcome.Failure)
	}
}

func hasPassedStep(steps []Step) bool {
	for _, step := range steps {
		if step.Status == StatusPassed {
			return true
		}
	}
	return false
}

func validOrigin(value string) bool {
	if len(value) == 0 || len(value) > maxOriginLength {
		return false
	}
	kind, rest, hasPrefix := splitOriginPrefix(value)
	if hasPrefix {
		if kind == "user" {
			return validAddress(rest)
		}
		if kind == "realm" {
			return validRealmPath(RealmPath(rest))
		}
		return false
	}
	if validRealmPath(RealmPath(value)) {
		return true
	}
	return validAddress(value)
}

func validOriginCharset(value string) bool {
	for _, character := range value {
		if character >= 'a' && character <= 'z' {
			continue
		}
		if character >= 'A' && character <= 'Z' {
			continue
		}
		if character >= '0' && character <= '9' {
			continue
		}
		if character == ':' || character == '.' || character == '/' || character == '_' || character == '-' {
			continue
		}
		return false
	}
	return true
}

func splitOriginPrefix(value string) (string, string, bool) {
	if strings.HasPrefix(value, "user:") {
		return "user", strings.TrimPrefix(value, "user:"), true
	}
	if strings.HasPrefix(value, "realm:") {
		return "realm", strings.TrimPrefix(value, "realm:"), true
	}
	return "", value, false
}

func validAddress(value string) bool {
	if len(value) != 40 || !strings.HasPrefix(value, "g1") {
		return false
	}
	for _, character := range value {
		if character >= 'a' && character <= 'z' {
			continue
		}
		if character >= '0' && character <= '9' {
			continue
		}
		return false
	}
	return true
}

func validVersion(version Version) bool {
	return version.Major >= 0 && version.Minor >= 0 && version.Patch >= 0
}

func validHash(value Hash) bool {
	text := string(value)
	if len(text) != hashLength {
		return false
	}
	for _, character := range text {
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

func failureText(failure *Failure) string {
	if failure == nil {
		return "none"
	}
	return failure.Code.String() + "|" + encodeField(failure.Subject) + "|" + encodeField(failure.Detail)
}

func verifiedText(verified bool) string {
	if verified {
		return "verified"
	}
	return "declared"
}

func expectedText(deltas []Delta) string {
	if len(deltas) == 0 {
		return "none"
	}
	parts := []string{}
	for _, delta := range sortedDeltas(deltas) {
		parts = append(parts, encodeField(delta.Key)+":"+int64Text(delta.Value))
	}
	return strings.Join(parts, ",")
}
