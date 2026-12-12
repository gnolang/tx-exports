package undercroft

// trapdoor is room #0, under the tavern. It hands every newcomer a lantern.
type trapdoor struct{}

func (t *trapdoor) Look(v *Visit) string {
	if !v.Has(v.Item("lantern")) {
		v.Give("lantern", 1)
		v.Say("The barkeep leans down through the hatch and hands you a lantern. \"You'll want this.\"")
	}
	return "Worn steps lead down from the tavern into a low brick vault. Through the floorboards above you " +
		"hear mugs, a fiddle, somebody losing at dice.\n\n" +
		"Tunnels leave in every direction someone has bothered to dig. Each room beyond this hatch is its " +
		"own realm, written and deployed by a different hand. Read the walls before you trust them."
}

func (t *trapdoor) Verbs() []string { return []string{"look"} }

// chamber is a text-only room carved by a visitor.
type chamber struct {
	text string
}

func (c *chamber) Look(v *Visit) string { return c.text }
