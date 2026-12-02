package hireling

func OpenDispute(cur realm, jobID uint64, evidence string) uint64 {
	panic(notImplemented)
}

func Vote(cur realm, disputeID uint64, choice, reason string) {
	panic(notImplemented)
}

func Resolve(cur realm, disputeID uint64) {
	panic(notImplemented)
}

func QueueCouncilChange(cur realm, member address, add bool) uint64 {
	panic(notImplemented)
}

func ApplyCouncilChange(cur realm, changeID uint64) {
	panic(notImplemented)
}
