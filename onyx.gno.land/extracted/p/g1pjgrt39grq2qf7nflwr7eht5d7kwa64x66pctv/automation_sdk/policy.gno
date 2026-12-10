package automation_sdk

const MinInterval int64 = 60
const MaxInterval int64 = 31536000

// Validate checks the numeric bounds of a scheduled native-token payment.
func Validate(amount, max, total, interval, first, expires int64) bool {
	return amount > 0 && max >= amount && total >= max &&
		interval >= MinInterval && interval <= MaxInterval && first > 0 && expires > first
}

// CanPay checks spending without overflowing the lifetime budget.
func CanPay(amount, max, total, spent, balance int64) bool {
	return amount > 0 && amount <= max && spent >= 0 &&
		total >= amount && spent <= total-amount && balance >= amount
}
