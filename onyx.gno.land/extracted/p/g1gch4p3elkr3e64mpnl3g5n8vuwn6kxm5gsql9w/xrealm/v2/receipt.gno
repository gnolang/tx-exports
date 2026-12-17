package xrealm

import "strings"

func (receipt Receipt) Validate() Outcome {
	if !validRealmPath(receipt.Composer) {
		return Failed(ErrReceiptInvalid, string(receipt.Composer), "composer must be a gno.land/r/ path")
	}
	if receipt.Origin == "" {
		return Failed(ErrReceiptInvalid, "origin", "origin must not be empty")
	}
	if receipt.Result.Status != StatusPassed && receipt.Result.Status != StatusFailed {
		return Failed(ErrReceiptInvalid, "result", "result status must be passed or failed")
	}
	if receipt.Result.Status == StatusFailed && receipt.Result.Failure == nil {
		return Failed(ErrReceiptInvalid, "result", "failed receipt requires a failure")
	}
	if receipt.Result.Status == StatusPassed && receipt.Result.Failure != nil {
		return Failed(ErrReceiptInvalid, "result", "passed receipt can not carry a failure")
	}
	if len(receipt.Steps) == 0 {
		return Failed(ErrReceiptInvalid, "steps", "receipt must describe at least one step")
	}
	for _, step := range receipt.Steps {
		if outcome := validateStep(step); !outcome.IsOK() {
			return outcome
		}
	}
	return Passed()
}

func (receipt Receipt) Seal() Receipt {
	receipt.ID = CompositionID(hashText(receipt.canonical()))
	return receipt
}

func (receipt Receipt) IsSealed() bool {
	return receipt.ID != "" && receipt.ID == CompositionID(hashText(receipt.canonical()))
}

func (receipt Receipt) Clone() Receipt {
	clone := receipt
	clone.Steps = append([]Step{}, receipt.Steps...)
	if receipt.Result.Failure != nil {
		failure := *receipt.Result.Failure
		clone.Result.Failure = &failure
	}
	return clone
}

func (receipt Receipt) canonical() string {
	builder := []string{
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
	}, "|")
}

func validateStep(step Step) Outcome {
	if !validRealmPath(step.Provider) {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step provider must be a gno.land/r/ path")
	}
	if step.Capability == "" {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step capability must not be empty")
	}
	if step.Status == StatusFailed && step.Failure == ErrNone {
		return Failed(ErrReceiptInvalid, string(step.Provider), "failed step requires a failure code")
	}
	if step.Status != StatusPassed && step.Status != StatusFailed {
		return Failed(ErrReceiptInvalid, string(step.Provider), "step status must be passed or failed")
	}
	if step.Status == StatusPassed && (step.Before == "" || step.After == "") {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step requires attestation hashes")
	}
	if step.Status == StatusPassed && step.Failure != ErrNone {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step can not carry a failure code")
	}
	return Passed()
}

func failureText(failure *Failure) string {
	if failure == nil {
		return "none"
	}
	return failure.Code.String() + "|" + encodeField(failure.Subject) + "|" + encodeField(failure.Detail)
}
