package mypint

import "gno.land/r/g1yulezyuwj2d7vmnavpu5a9ee2atwpvhc6zurw4/firstpint"

var cheer = "The barkeep pours the first pint!"

func init(cur realm) {
	firstpint.Graduate(cross(cur), cheer)
}

func Render(_ string) string {
	return "# My first pint\n\n" + cheer
}
