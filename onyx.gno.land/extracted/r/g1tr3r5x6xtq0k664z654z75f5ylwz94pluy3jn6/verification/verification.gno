package verification

// PrecisionSample returns 2^53 + 1 to detect rounding when decoded as a JavaScript number.
func PrecisionSample() int64 {
	return 9007199254740993
}
