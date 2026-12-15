package comped

// Policy is a project's rulebook: the built-in rules followed by the
// project's own.
type Policy struct {
	rules     []Rule
	voucherPK []byte
	realmPath string
}

// NewPolicy builds a policy. voucherPK is the project's raw ed25519 voucher
// key (nil when vouchers are not used); realmPath is the sponsor realm's
// path, bound into every voucher.
func NewPolicy(realmPath string, voucherPK []byte, custom ...Rule) *Policy {
	rules := BuiltinRules()
	rules = append(rules, custom...)
	return &Policy{rules: rules, voucherPK: voucherPK, realmPath: realmPath}
}

// SetVoucherKey replaces the voucher key.
func (p *Policy) SetVoucherKey(pk []byte) { p.voucherPK = pk }

// Rules returns the rule names in order.
func (p *Policy) Rules() []string {
	out := make([]string, 0, len(p.rules))
	for _, r := range p.rules {
		out = append(out, r.Name())
	}
	return out
}

// Identify checks the request's voucher and sets req.Identity: the
// voucher's identity when one is given and valid, the address otherwise.
// A voucher that is given but invalid refuses: it would let a person pick
// a fresh identity and with it a fresh allowance.
func (p *Policy) Identify(req *Request, cfg Config) *Refusal {
	if req.Voucher == nil {
		req.Identity = "addr:" + req.User.String()
		if cfg.RequireVoucher {
			return refuse(CodeVoucherMissing, "voucher", "")
		}
		return nil
	}
	req.Identity = "addr:" + req.User.String()
	if r := verifyVoucher(req.Voucher, p.voucherPK, p.realmPath, req.User, req.Now.Unix()); r != nil {
		return r
	}
	req.Identity = "id:" + req.Voucher.Identity
	return nil
}

// Evaluate runs every rule in order and returns the first refusal, or nil.
// It changes nothing.
func (p *Policy) Evaluate(req Request, cfg Config, l *Ledger) *Refusal {
	for _, r := range p.rules {
		if ref := r.Check(req, cfg, l); ref != nil {
			if ref.Rule == "" {
				ref.Rule = r.Name()
			}
			return ref
		}
	}
	return nil
}
