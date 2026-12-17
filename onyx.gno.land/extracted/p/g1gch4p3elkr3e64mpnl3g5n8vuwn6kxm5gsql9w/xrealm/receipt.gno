package xrealm

import "strings"

func (receipt Receipt) Validate() Outcome {
	if !validRealmPath(receipt.Composer) {
		return Failed(ErrReceiptInvalid, string(receipt.Composer), "composer must be a gno.land/r/ path")
	}
	if receipt.Origin == "" {
		return Failed(ErrReceiptInvalid, "origin", "origin must not be empty")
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
		string(receipt.Composer),
		receipt.Origin,
		receipt.Result.Status.String(),
		failureCodeText(receipt.Result.Failure),
	}
	for _, step := range receipt.Steps {
		builder = append(builder, step.canonical())
	}
	return strings.Join(builder, "|")
}

func (step Step) canonical() string {
	return strings.Join([]string{
		string(step.Provider),
		string(step.Capability),
		step.Version.String(),
		step.Status.String(),
		step.Failure.String(),
		string(step.Before),
		string(step.After),
	}, ":")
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
	if step.Status == StatusPassed && step.Failure != ErrNone {
		return Failed(ErrReceiptInvalid, string(step.Provider), "passed step can not carry a failure code")
	}
	return Passed()
}

func failureCodeText(failure *Failure) string {
	if failure == nil {
		return "none"
	}
	return failure.Code.String()
}
