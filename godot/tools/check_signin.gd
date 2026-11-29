extends SceneTree
## Tries the first screen's sign-in against a running server, as a player would type it (nothing is saved, and this
## computer's own character is never read: a made-up one stands in for it).
##   godot --headless --path godot --script res://tools/check_signin.gd -- --server HOST:PORT --taken NAME
## NAME must be a name some other identity holds on that server.

const Join := preload("res://scripts/join.gd")

func _init() -> void:
	var args := {}
	var u := OS.get_cmdline_user_args()
	for i in range(0, u.size() - 1, 2):
		args[u[i].trim_prefix("--")] = u[i + 1]
	await process_frame
	var j = Join.new()
	root.add_child(j)
	await process_frame
	var lib = ClassDB.instantiate("MmoClient")
	var mine: String = lib.new_identity()
	j.local_override = mine
	var server := String(args["server"])
	if args.has("mine"):
		# --mine HEX --name NAME --pass P: the character HEX holds NAME on the server. Stage "set" prints the line
		# the game would say to give it the passphrase; stage "open" signs in from another computer.
		var who := String(args["name"])
		var pw := String(args["pass"]).replace("_", " ")
		var key0: String = lib.identity_from_passphrase(who, pw)
		if String(args.get("stage", "set")) == "set":
			j.local_override = String(args["mine"])
			var got: Array = await j._sign_in(server, who, pw)
			var want := "/account wrap " + String(lib.wrap_identity(key0, String(args["mine"])))
			var good := String(got[0]) == "" and String(got[1]) == "" and String(got[2]) == want
			print("%s this computer's character is given the passphrase: %s" % ["PASS" if good else "FAIL", str(got)])
			print("SAY %s" % String(got[2]))
			quit(0 if good else 1)
		else:
			j.local_override = mine
			var got2: Array = await j._sign_in(server, who, pw)
			var good2 := String(got2[0]) == "" and String(got2[1]) == String(args["mine"])
			print("%s another computer opens it with the passphrase: %s" % ["PASS" if good2 else "FAIL", str(got2)])
			var bad: Array = await j._sign_in(server, who, "not the passphrase")
			var good3 := String(bad[0]).contains("Wrong passphrase")
			print("%s and not with a wrong one: %s" % ["PASS" if good3 else "FAIL", str(bad)])
			quit(0 if good2 and good3 else 1)
		return
	var taken := String(args["taken"])
	var free := "Nobody%d" % (randi() % 100000)
	var ok := true
	var check := func(what: String, got: Array, want_err: String, want_id: String, want_say: bool) -> void:
		var good: bool = (String(got[0]).contains(want_err) if want_err != "" else String(got[0]) == "") and String(got[1]) == want_id and (String(got[2]) != "") == want_say
		print("%s %s: %s" % ["PASS" if good else "FAIL", what, str(got)])
		ok = ok and good
	check.call("a free name, no passphrase: this computer's", await j._sign_in(server, free, ""), "", "", false)
	var key: String = lib.identity_from_passphrase(free, "correct horse battery")
	check.call("a free name with a passphrase: a passphrase account", await j._sign_in(server, free, "correct horse battery"), "", key, false)
	check.call("too short a passphrase", await j._sign_in(server, free, "short"), "eight characters", "", false)
	var code: String = lib.recovery_code(mine)
	check.call("a recovery code for a free name", await j._sign_in(server, free, code), "", mine, false)
	check.call("someone else's name, no passphrase", await j._sign_in(server, taken, ""), "someone's already", "", false)
	check.call("someone else's name, a wrong passphrase", await j._sign_in(server, taken, "not their passphrase at all"), "Wrong passphrase", "", false)
	check.call("someone else's name, our recovery code", await j._sign_in(server, taken, code), "not", "", false)
	print("SIGNIN %s" % ("OK" if ok else "FAILED"))
	lib.free()
	quit(0 if ok else 1)
