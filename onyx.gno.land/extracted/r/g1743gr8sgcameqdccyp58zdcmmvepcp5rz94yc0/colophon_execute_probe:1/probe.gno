package colophon_execute_probe
import (
    "chain/runtime"
    "strconv"
    "strings"
    "gno.land/r/g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0/colophon"
    "gno.land/r/g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0/colophon_target"
)
func ExecuteBefore(cur realm, prID, specID, nextVersion int64, nextFee string, validThrough int64) {
    if cur.Previous().Address().String() != "g1743gr8sgcameqdccyp58zdcmmvepcp5rz94yc0" { panic("proof signer required") }
    ok, note := colophon.ExecutePR(cross(cur), prID)
    if !ok { panic(note) }
    spec := colophon.GetSpecJSON(specID)
    fee, found := colophon_target.GetGovernedParam("FeeBps")
    if !strings.Contains(spec, ",\"version\":" + strconv.FormatInt(nextVersion,10) + ",\"content\":") ||
        !strings.Contains(spec, "@param[FeeBps] = " + nextFee) || !found || fee != nextFee {
        panic("Colophon proof did not observe both product writes")
    }
    if runtime.ChainHeight() > validThrough {
        panic("Colophon ExecutePR proof: spec and target writes observed; deadline expired")
    }
}
