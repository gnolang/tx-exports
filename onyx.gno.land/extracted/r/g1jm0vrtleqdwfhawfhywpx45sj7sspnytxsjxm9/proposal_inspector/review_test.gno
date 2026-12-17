package proposal_inspector
import "testing"
func TestRecordedAdmissionCases(t *testing.T) {
 a,e := Check(exampleCovered,exampleRoster,exampleCurrent,exampleProposed)
 if e!="" || !a.AlreadyMember || a.CoveredNow || !a.CoveredByProposal { t.Fatal("covered member proof failed") }
 b,e := Check(exampleMissed,exampleRoster,exampleCurrent,exampleProposed)
 if e!="" || b.AlreadyMember || b.CoveredNow || b.CoveredByProposal { t.Fatal("uncovered candidate proof failed") }
 if a.CurrentTierOneCovered!=3 || a.ProjectedTierOneCovered!=6 { t.Fatal("recorded counts changed") }
}
func TestUnrestrictedGate(t *testing.T) {
 a,e:=Check(exampleCovered,exampleRoster,exampleCurrent,nil)
 if e!="" || !a.OpensGate || !a.CoveredByProposal || len(a.KnownLosingAccess)!=0 { t.Fatal("empty list should open the gate") }
}
