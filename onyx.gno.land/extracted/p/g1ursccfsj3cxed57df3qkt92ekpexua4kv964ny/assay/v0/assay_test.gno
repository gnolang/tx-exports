package assay

import "testing"

var (
	alice = address("g1ursccfsj3cxed57df3qkt92ekpexua4kv964ny")
	bob   = address("g13pg0d9pjr29kt5mufv07x49r0f83slqzcl6327")
)

func TestIsValid(t *testing.T) {
	a := Attestation{Issuer: alice, Subject: bob, Schema: "x"}
	if !a.IsValid(100) {
		t.Fatal("attestation without expiry should be valid")
	}

	a.Expiry = 200
	if !a.IsValid(199) {
		t.Fatal("attestation should be valid before expiry")
	}
	if a.IsValid(200) {
		t.Fatal("attestation should be invalid at its expiry time")
	}
	if a.IsValid(500) {
		t.Fatal("attestation should be invalid after expiry")
	}

	a.Expiry = 0
	a.Revoked = true
	if a.IsValid(1) {
		t.Fatal("revoked attestation should be invalid")
	}
}

func TestValidateSchema(t *testing.T) {
	good := []string{"kyc-basic", "namespace.owner", "a", "v1_level2"}
	for _, name := range good {
		if err := ValidateSchema(name); err != nil {
			t.Fatal("expected valid schema name: " + name)
		}
	}

	long := ""
	for i := 0; i < MaxSchemaLen+1; i++ {
		long += "a"
	}
	bad := []string{"", "Has-Upper", "has space", "pipe|char", long}
	for _, name := range bad {
		if err := ValidateSchema(name); err == nil {
			t.Fatal("expected invalid schema name: " + name)
		}
	}
}

func TestValidateData(t *testing.T) {
	if err := ValidateData("level=1"); err != nil {
		t.Fatal("short data should be valid")
	}
	long := ""
	for i := 0; i < MaxDataLen+1; i++ {
		long += "x"
	}
	if err := ValidateData(long); err == nil {
		t.Fatal("over-long data should be rejected")
	}
}

func TestKeyAndPrefix(t *testing.T) {
	key := Key(bob, "kyc-basic", alice)
	start, end := SubjectPrefix(bob)
	if !(start <= key && key < end) {
		t.Fatal("key for subject must fall inside the subject prefix range")
	}

	other := Key(alice, "kyc-basic", bob)
	if start <= other && other < end {
		t.Fatal("key for another subject must fall outside the range")
	}
}
