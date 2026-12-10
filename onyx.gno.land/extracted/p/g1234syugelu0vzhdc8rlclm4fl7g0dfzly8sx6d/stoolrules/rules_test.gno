package stoolrules

import "testing"

func TestValidateTopic(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"", ErrTopicLen},
		{"abcdefg", ErrTopicLen},
		{"abcdefgh", ""},
		{repeat("a", 80), ""},
		{repeat("a", 81), ErrTopicLen},
		{" hello!!", ErrTopicEdge},
		{"hello!! ", ErrTopicEdge},
		{"hello  there", ErrTopicGap},
		{"hello\nthere", ErrTopicChar},
		{"hello|there", ErrTopicChar},
		{"hello`there", ErrTopicChar},
		{"hello[there", ErrTopicChar},
		{"café talk", ErrTopicChar},
		{"Hello, world!", ""},
		{"review my realm", ""},
		{"Q&A: what's next?", ""},
		{"room #4 - pair?", ""},
	}
	for _, tc := range cases {
		got := ValidateTopic(tc.in)
		if got != tc.want {
			t.Fatalf("ValidateTopic(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestValidateNote(t *testing.T) {
	if ValidateNote("") != ErrNoteLen {
		t.Fatal("empty note")
	}
	if ValidateNote("a") != "" {
		t.Fatal("single letter")
	}
	if ValidateNote(repeat("b", 240)) != "" {
		t.Fatal("240")
	}
	if ValidateNote(repeat("b", 241)) != ErrNoteLen {
		t.Fatal("241")
	}
	if ValidateNote("hi\n") != ErrNoteChar {
		t.Fatal("newline")
	}
	if ValidateNote("hi  there") != ErrNoteGap {
		t.Fatal("gap")
	}
	if ValidateNote("See you at 4.") != "" {
		t.Fatal("sentence")
	}
}

func TestValidateName(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"", ErrNameLen},
		{"A", ErrNameLen},
		{"Ab", ""},
		{repeat("n", 20), ""},
		{repeat("n", 21), ErrNameLen},
		{" Ada", ErrNameEdge},
		{"Ada ", ErrNameEdge},
		{"Ada  B", ErrNameGap},
		{"ada!", ErrNameChar},
		{"Ada.B", ErrNameChar},
		{"-ada", ErrNameStart},
		{"_ada", ErrNameStart},
		{"ada-1", ""},
		{"Ada_B", ""},
		{"Ada B", ""},
		{"n9", ""},
	}
	for _, tc := range cases {
		got := ValidateName(tc.in)
		if got != tc.want {
			t.Fatalf("ValidateName(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestValidateSeatsAndMinutes(t *testing.T) {
	if ValidateSeats(1) != ErrSeats || ValidateSeats(9) != ErrSeats {
		t.Fatal("seats bounds")
	}
	if ValidateSeats(2) != "" || ValidateSeats(8) != "" {
		t.Fatal("seats ok")
	}
	if ValidateMinutes(14) != ErrMinutes || ValidateMinutes(241) != ErrMinutes {
		t.Fatal("minutes bounds")
	}
	if ValidateMinutes(15) != "" || ValidateMinutes(240) != "" {
		t.Fatal("minutes ok")
	}
	if ValidateMinutes(0) != ErrMinutes || ValidateSeats(0) != ErrSeats {
		t.Fatal("zero")
	}
}

func TestClock(t *testing.T) {
	opened := int64(1_000_000)
	deadline := Deadline(opened, 15)
	if deadline != opened+900 {
		t.Fatalf("deadline %d", deadline)
	}
	if LifeLimit(opened) != opened+int64(MaxLifeMinutes)*60 {
		t.Fatal("life")
	}
	if !Cooled(true, deadline, opened) {
		t.Fatal("closed should be cooled")
	}
	if Cooled(false, deadline, deadline) != true {
		t.Fatal("exact deadline is cooled")
	}
	if Cooled(false, deadline, deadline-1) {
		t.Fatal("one second early is still open")
	}

	next, err := ExtendDeadline(opened, deadline, opened, 15)
	if err != "" || next != deadline+900 {
		t.Fatalf("extend got %d %q", next, err)
	}
	// 15 + 240 would pass the 240 minute life.
	_, err = ExtendDeadline(opened, deadline, opened, 240)
	if err != ErrLife {
		t.Fatalf("life cap %q", err)
	}
	// Opened for the full life: no extension fits.
	full := Deadline(opened, 240)
	_, err = ExtendDeadline(opened, full, opened, 15)
	if err != ErrLife {
		t.Fatalf("full life %q", err)
	}
	_, err = ExtendDeadline(opened, deadline, deadline, 15)
	if err != ErrNotOpen {
		t.Fatalf("cooled extend %q", err)
	}
	_, err = ExtendDeadline(opened, deadline, opened, 14)
	if err != ErrMinutes {
		t.Fatalf("short extend %q", err)
	}
	// 225 minutes keeps a 15-minute table inside the life cap.
	next, err = ExtendDeadline(opened, deadline, opened+10, 225)
	if err != "" || next != LifeLimit(opened) {
		t.Fatalf("exact life edge %d %q", next, err)
	}
}

func TestCleanPath(t *testing.T) {
	if CleanPath("") != "" {
		t.Fatal("empty")
	}
	if CleanPath("/table/1") != "table/1" {
		t.Fatal("slash")
	}
	if CleanPath("table/1?x=1") != "table/1" {
		t.Fatal("query")
	}
	if CleanPath("///who/g1") != "who/g1" {
		t.Fatal("slashes")
	}
}

func TestHostCapMessage(t *testing.T) {
	if HostCapMessage() != "you already have 3 open tables" {
		t.Fatal(HostCapMessage())
	}
	if MaxOpenPerHost != 3 || MaxTables != 400 || MaxNotes != 30 {
		t.Fatal("caps drifted")
	}
}

func repeat(s string, n int) string {
	out := ""
	for i := 0; i < n; i++ {
		out += s
	}
	return out
}
