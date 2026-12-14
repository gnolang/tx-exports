package trustpolicy

type Policy struct {
    ID                   string
    Name                 string
    MinOfficial          int
    MinPeer              int
    RequireOfficial      bool
    AllowPeer            bool
    RequireUnexpired     bool
}

type Result struct {
    Accepted       bool
    OfficialCount  int
    PeerCount      int
    Reason         string
}

func (p Policy) Validate() bool {
    if p.ID == "" || p.Name == "" {
        return false
    }
    if p.MinOfficial < 0 || p.MinPeer < 0 {
        return false
    }
    if p.RequireOfficial && p.MinOfficial == 0 {
        return false
    }
    if !p.AllowPeer && p.MinPeer > 0 {
        return false
    }
    return true
}
