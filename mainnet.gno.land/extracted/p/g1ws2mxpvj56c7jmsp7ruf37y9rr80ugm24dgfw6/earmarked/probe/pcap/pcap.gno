package pcap

func Probe(used, cap int64) int64 {
	if used < cap {
		return used
	}
	return cap
}
