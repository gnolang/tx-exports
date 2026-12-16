package chit

import "testing"

const (
	addrA = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	addrB = address("g1c0j899h88nwyvnzvh5jagpq6fkkyuj76nld6t0")
)

func TestValidateSplitsRejects(t *testing.T) {
	five := make([]Split, MaxReceivers+1)
	for i := range five {
		five[i] = Split{Receiver: addrA, BPS: 1}
	}
	cases := []struct {
		name   string
		splits []Split
		want   error
	}{
		{"empty", nil, ErrNoReceivers},
		{"one over the cap", five, ErrTooManyReceivers},
		{"invalid address", []Split{{Receiver: address("nope"), BPS: 10000}}, ErrInvalidReceiver},
		{"zero share", []Split{{addrA, 10000}, {addrB, 0}}, ErrZeroShare},
		{"duplicate", []Split{{addrA, 5000}, {addrA, 5000}}, ErrDuplicateReceiver},
		{"under 100%", []Split{{addrA, 4000}, {addrB, 5000}}, ErrSharesNotTotal},
		{"over 100%", []Split{{addrA, 6000}, {addrB, 5000}}, ErrSharesNotTotal},
		{"share above 100%", []Split{{addrA, 4294967295}}, ErrSharesNotTotal},
		// without the per-share cap the uint32 sum would wrap to exactly 10000
		{"shares that wrap to 100%", []Split{{addrA, 4294967295}, {addrB, 10001}}, ErrSharesNotTotal},
	}
	for _, c := range cases {
		if err := ValidateSplits(c.splits); err != c.want {
			t.Errorf("%s: want %v, got %v", c.name, c.want, err)
		}
	}
}

func TestDistributeAddsUpExactly(t *testing.T) {
	splits := []Split{{addrA, 3333}, {addrB, 6667}}
	amounts := []int64{0, 1, 2, 9999, 10000, 10001, 1234567, 9223372036854775807}
	for _, amount := range amounts {
		parts, err := Distribute(amount, splits)
		if err != nil {
			t.Fatalf("amount %d: %v", amount, err)
		}
		var sum int64
		for _, p := range parts {
			if p < 0 {
				t.Fatalf("amount %d: negative part %d", amount, p)
			}
			sum += p
		}
		if sum != amount {
			t.Fatalf("amount %d: parts add up to %d", amount, sum)
		}
	}
}

func TestDistributeRemainderGoesToFirst(t *testing.T) {
	parts, err := Distribute(10, []Split{{addrA, 3333}, {addrB, 6667}})
	if err != nil {
		t.Fatal(err)
	}
	// 10*3333/10000 = 3 (rest 0.333), 10*6667/10000 = 6 (rest 0.667): 1 left over
	if parts[0] != 4 || parts[1] != 6 {
		t.Fatalf("got %v, want [4 6]", parts)
	}
}

func TestDistributeSingleReceiverGetsAll(t *testing.T) {
	parts, err := Distribute(777, []Split{{addrA, 10000}})
	if err != nil {
		t.Fatal(err)
	}
	if len(parts) != 1 || parts[0] != 777 {
		t.Fatalf("got %v", parts)
	}
}

func TestDistributeRejectsBadInput(t *testing.T) {
	if _, err := Distribute(-1, []Split{{addrA, 10000}}); err != ErrNegativeAmount {
		t.Fatalf("negative amount: got %v", err)
	}
	if _, err := Distribute(100, nil); err != ErrNoReceivers {
		t.Fatalf("no receivers: got %v", err)
	}
}

func TestValidateSplitsRejectsOtherSpellingsOfOneAccount(t *testing.T) {
	// The same account as addrA, in uppercase and with a bech32m checksum.
	upper := address("G1JG8MTUTU9KHHFWC4NXMUHCPFTF0PAJDHFVSQF5")
	bech32m := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhusqvvk")
	cases := []struct {
		name   string
		splits []Split
	}{
		{"uppercase alone", []Split{{upper, 10000}}},
		{"bech32m alone", []Split{{bech32m, 10000}}},
		{"canonical plus uppercase", []Split{{addrA, 5000}, {upper, 5000}}},
		{"canonical plus bech32m", []Split{{addrA, 5000}, {bech32m, 5000}}},
	}
	for _, c := range cases {
		if err := ValidateSplits(c.splits); err != ErrNonCanonical {
			t.Errorf("%s: want ErrNonCanonical, got %v", c.name, err)
		}
	}
}

func TestDistributeMaxReceivers(t *testing.T) {
	splits := []Split{
		{address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"), 2500},
		{address("g1c0j899h88nwyvnzvh5jagpq6fkkyuj76nld6t0"), 2500},
		{address("g1rfznvu6qfa0sc76cplk5wpqexvefqccjunady0"), 2500},
		{address("g18e22n23g462drp4pyszyl6e6mwxkaylthgeeq4"), 2500},
	}
	if len(splits) != MaxReceivers {
		t.Fatalf("test expects %d receivers, cap is %d", len(splits), MaxReceivers)
	}
	if err := ValidateSplits(splits); err != nil {
		t.Fatalf("valid splits rejected: %v", err)
	}
	parts, err := Distribute(1000000, splits)
	if err != nil {
		t.Fatal(err)
	}
	for i, p := range parts {
		if p != 250000 {
			t.Fatalf("part %d: got %d, want 250000", i, p)
		}
	}
}
