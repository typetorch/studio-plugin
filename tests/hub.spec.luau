-- Tests for the serve hub side of src/TypeTorch/Match.luau: one pairing per PC (cli `typetorch serve --remote` 0.16+,
-- one gateway and one tunnel per PC). Run: `npm test`, or `lune run tests/run` from the repo root.

local Match = require("../src/TypeTorch/Match")

local tests: { { name: string, fn: () -> () } } = {}
local function test(name: string, fn: () -> ())
	table.insert(tests, { name = name, fn = fn })
end

local function eq(actual: any, expected: any, what: string?)
	if actual ~= expected then
		error(`{what or "value"}: expected {tostring(expected)}, got {tostring(actual)}`, 2)
	end
end

local function contains(text: string?, part: string)
	if type(text) ~= "string" or not string.find(text, part, 1, true) then
		error(`expected {tostring(text)} to contain "{part}"`, 2)
	end
end

local function hello(universeId: number, placeId: number, pid: number, project: string)
	return { app = "typetorch-serve", project = project, universeId = universeId, placeId = placeId, pid = pid }
end

local HUB_URL = "https://owner-pc.trycloudflare.com"
local EXP_A, LOBBY, MATCH = 100, 101, 102
local EXP_B, B_PLACE = 200, 201
local EXP_C, C_PLACE = 300, 301

local function ref(project: string, universeId: number, placeId: number)
	return { project = project, universeId = universeId, placeId = placeId }
end

-- A fake hub (cli src/serve/remote.ts resolveTarget): `running` maps "<u>/<p>" to the serve's hello, `grant` is the
-- device's ("all" or refs). Answers like Control.probe with the place header, read by Match.hubProbe.
local function fakeHub(running: { [string]: any }, grant: any)
	local function allows(universeId: number, placeId: number): boolean
		if grant == "all" then
			return true
		end
		for _, g in grant do
			if g.universeId == universeId and g.placeId == placeId then
				return true
			end
		end
		return false
	end
	local function coversExperience(universeId: number): boolean
		if grant == "all" then
			return true
		end
		for _, g in grant do
			if g.universeId == universeId then
				return true
			end
		end
		return false
	end
	return function(gameId: number, placeId: number): (string, any, number?)
		if not coversExperience(gameId) then
			return "refused", "this device isn't allowed", 403
		end
		local exact = running[`{gameId}/{placeId}`]
		local same = {}
		for key, serve in running do
			if serve.universeId == gameId then
				table.insert(same, serve)
			end
		end
		local serve = exact or (if #same == 1 then same[1] else nil)
		if serve and allows(serve.universeId, serve.placeId) then
			return "ok", serve
		end
		if not allows(gameId, placeId) then
			return "refused", "this device isn't allowed", 403
		end
		return "refused", "no serve running", 404
	end
end

-- What the plugin does on opening a place (App's discover): the candidates, each asked with the place header, a
-- hub's statuses read by Match.hubProbe, then the first that serves the place.
local function open(list, hubs: { [string]: any }, gameId: number, placeId: number)
	local asked = 0
	local function answer(saved): (string, any)
		asked += 1
		local hub = hubs[saved.url]
		if hub == nil then
			return "dead", "HTTP 530"
		end
		local probe, detail, status = hub(gameId, placeId)
		return Match.hubProbe(probe, status, saved.hub), detail
	end
	local saved, found, problem, repair = Match.select(Match.candidates(list, gameId, placeId), answer, gameId, placeId)
	return saved, found, problem, repair, asked
end

local function hubInfo(projects)
	return { device = { name = "Alice", label = "Alice#a1b2c3" }, projects = projects }
end

local function deepSame(a: any, b: any): boolean
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	for key, value in a do
		if not deepSame(value, b[key]) then
			return false
		end
	end
	for key in b do
		if a[key] == nil then
			return false
		end
	end
	return true
end

-- parsing

test("parseHub: a hub's answer, and nothing else", function()
	local info = Match.parseHub({
		app = "typetorch-hub",
		device = { name = "Alice", label = "Alice#a1b2c3" },
		projects = { ref("A", EXP_A, LOBBY), { project = "bad", universeId = 0, placeId = 1 }, "x" },
	})
	assert(info, "parsed")
	eq(info.device.label, "Alice#a1b2c3")
	eq(#info.projects, 1, "bad projects dropped")
	eq(Match.parseHub({ app = "typetorch-serve" }), nil)
	eq(Match.parseHub({ app = "typetorch-hub" }), nil, "no device")
	eq(Match.parseHub({ error = "not found" }), nil)
	eq(Match.parseHub(nil), nil)
end)

test("parseGrant: all, a list, or nothing", function()
	eq(Match.parseGrant("all"), "all")
	eq(#(Match.parseGrant({ ref("A", EXP_A, LOBBY) }) :: any), 1)
	eq(Match.parseGrant(nil), nil)
	eq(Match.parseGrant("some"), nil)
end)

test("parsePairings: a hub pairing keeps its hub fields through a re-read (and has no place)", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({ ref("A", EXP_A, LOBBY) }), { ref("A", EXP_A, LOBBY) }, 7)
	local list = Match.parsePairings({ saved, { url = HUB_URL, token = "tok", hub = true, universeId = 5, placeId = 6 } })
	eq(list[1].hub, true)
	eq(list[1].pairedAt, 7)
	eq(list[1].device.label, "Alice#a1b2c3")
	eq(#list[1].projects, 1)
	eq(#(list[1].grant :: any), 1)
	eq(list[2].universeId, nil, "a hub entry is never pinned")
	assert(deepSame(Match.parsePairings(list), list), "stable through another re-read")
end)

-- the contract

test("placeHeader and rojoAddress: the place for a hub, the old forms otherwise", function()
	eq(Match.placeHeader(EXP_A, LOBBY), `{EXP_A}/{LOBBY}`)
	eq(Match.placeHeader(0, 0), nil, "unpublished: no header (the hub refuses 0)")
	eq(Match.placeHeader(EXP_A, 0), nil)
	eq(Match.rojoAddress(HUB_URL, "tok", true, EXP_A, LOBBY), `{HUB_URL}/r/tok/p/{EXP_A}-{LOBBY}`)
	eq(Match.rojoAddress(HUB_URL, "tok", false, EXP_A, LOBBY), `{HUB_URL}/r/tok`, "an older serve")
	eq(Match.rojoAddress(HUB_URL, "tok", nil, EXP_A, LOBBY), `{HUB_URL}/r/tok`)
	eq(Match.rojoAddress(HUB_URL, "tok", true, 0, 0), `{HUB_URL}/r/tok`, "unpublished")
	local endpoint = Match.endpoint({ url = HUB_URL, token = "tok", hub = true })
	eq(endpoint.hub, true)
	eq(endpoint.url, HUB_URL)
end)

test("hubProbe: a hub's 403 / 404 / 409; an older serve's errors stay refused", function()
	eq(Match.hubProbe("refused", 403, true), "denied")
	eq(Match.hubProbe("refused", 404, true), "notRunning")
	eq(Match.hubProbe("refused", 409, true), "ambiguous")
	eq(Match.hubProbe("refused", 401, true), "refused", "an unknown token is still refused")
	eq(Match.hubProbe("refused", 400, true), "refused")
	eq(Match.hubProbe("refused", 403, false), "refused", "an older serve")
	eq(Match.hubProbe("refused", 404, nil), "refused")
	eq(Match.hubProbe("dead", nil, true), "dead")
	eq(Match.hubProbe("ok", 200, true), "ok")
end)

test("afterProbe: a hub that answered 403 / 404 is alive: rechecked, never backed off", function()
	for _, probe in { "denied", "notRunning", "ambiguous" } do
		local failures, delay = Match.afterProbe(probe, false, 4)
		eq(failures, 0, probe)
		eq(delay, Match.REMOTE_RECHECK, probe)
	end
end)

-- messages

test("describeRemote: 403 names the device and the grant command", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({}), nil, 1)
	local text = Match.describeRemote(HUB_URL, "denied", "x", EXP_B, B_PLACE, saved)
	contains(text, "isn't allowed to use this place")
	contains(text, `experience {EXP_B}, place {B_PLACE}`)
	contains(text, "typetorch serve devices grant Alice#a1b2c3 <project>")
	contains(text, `{EXP_B}/{B_PLACE}`)
	contains(text, "owner-pc.trycloudflare.com")
	eq(Match.needsRepair("denied", saved), false, "Re-pair isn't the fix")
end)

test("describeRemote: 404 says no serve runs for this place, and to start one", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)
	local text = Match.describeRemote(HUB_URL, "notRunning", "x", EXP_A, MATCH, saved)
	contains(text, "No serve running for this place")
	contains(text, "on owner-pc.trycloudflare.com")
	contains(text, "typetorch serve --remote")
	eq(Match.needsRepair("notRunning", saved), false)
end)

test("describeRemote: 409 asks to update the plugin; unpublished asks to publish", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)
	contains(Match.describeRemote(HUB_URL, "ambiguous", "2 serves", EXP_A, LOBBY, saved), "update the TypeTorch Studio plugin")
	contains(Match.describeRemote(HUB_URL, "ambiguous", "several", 0, 0, saved), "publish this place")
end)

test("describeRemote: a hub's dead tunnel still says re-pair (once per PC)", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)
	contains(Match.describeRemote(HUB_URL, "dead", "HTTP 530", EXP_A, LOBBY, saved), "isn't answering")
	eq(Match.needsRepair("dead", saved), true)
end)

test("describeHub: the device and the running projects it may use", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({ ref("A-lobby", EXP_A, LOBBY), ref("B", EXP_B, B_PLACE) }), "all", 1)
	local text = Match.describeHub(saved)
	contains(text, "Alice#a1b2c3")
	contains(text, `A-lobby ({EXP_A}/{LOBBY})`)
	contains(text, `B ({EXP_B}/{B_PLACE})`)
	contains(Match.describeHub(Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)), "none running")
	eq(Match.describeHub({ url = "https://old", token = "t" }), nil, "an older serve's pairing")
	eq(Match.describeHub(nil), nil)
end)

-- scenarios

test("scenario: one hub pairing serves three places across two experiences without re-pairing", function()
	local grant = { ref("A-lobby", EXP_A, LOBBY), ref("A-match", EXP_A, MATCH), ref("B", EXP_B, B_PLACE) }
	local running = {
		[`{EXP_A}/{LOBBY}`] = hello(EXP_A, LOBBY, 1, "A-lobby"),
		[`{EXP_A}/{MATCH}`] = hello(EXP_A, MATCH, 2, "A-match"),
		[`{EXP_B}/{B_PLACE}`] = hello(EXP_B, B_PLACE, 3, "B"),
	}
	local hubs = { [HUB_URL] = fakeHub(running, grant) }
	-- paired once, in the lobby
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({ grant[1], grant[2], grant[3] }), grant, 1)
	local list = Match.upsert({}, saved)
	local before = Match.parsePairings(list)
	for round = 1, 3 do
		for _, place in { { EXP_A, LOBBY, 1 }, { EXP_B, B_PLACE, 3 }, { EXP_A, MATCH, 2 } } do
			local used, found, problem = open(list, hubs, place[1], place[2])
			assert(used, `round {round}: place {place[2]} found nothing ({tostring(problem)})`)
			eq(used.url, HUB_URL, `round {round}: place {place[2]}`)
			eq(found.pid, place[3], `round {round}: place {place[2]}'s own serve`)
			eq(Match.classify(found, place[1], place[2], true), "match")
			eq(
				Match.rojoAddress(used.url, used.token, used.hub, place[1], place[2]),
				`{HUB_URL}/r/tok/p/{place[1]}-{place[2]}`
			)
			-- what App does with every hello: the pairing stays as it was (never pinned to the place)
			local learned, changed = Match.learn(list, HUB_URL, found)
			eq(changed, false, `round {round}: place {place[2]}: learn changed nothing`)
			list = learned
		end
	end
	eq(#list, 1, "still one pairing")
	assert(deepSame(Match.parsePairings(list), before), "the stored list is unchanged")
end)

test("scenario: a granted project that isn't running yet: 404, kept asked, used once it starts", function()
	local grant = { ref("A-lobby", EXP_A, LOBBY), ref("C", EXP_C, C_PLACE) }
	local running = { [`{EXP_A}/{LOBBY}`] = hello(EXP_A, LOBBY, 1, "A-lobby") }
	local hubs = { [HUB_URL] = fakeHub(running, grant) }
	local list = { Match.hubSaved(HUB_URL, "tok", hubInfo({ grant[1] }), grant, 1) }
	eq(#Match.candidates(list, EXP_C, C_PLACE), 1, "asked from C (granted, not running)")
	local used, _, problem, repair = open(list, hubs, EXP_C, C_PLACE)
	eq(used, nil)
	contains(problem, "No serve running for this place")
	eq(repair, false)
	running[`{EXP_C}/{C_PLACE}`] = hello(EXP_C, C_PLACE, 9, "C")
	used = open(list, hubs, EXP_C, C_PLACE)
	assert(used, "C starts: the same pairing serves it")
	eq(used.url, HUB_URL)
end)

test("scenario: a place the device isn't granted: 403 names the device; a later grant needs no re-pair", function()
	local grant = { ref("A-lobby", EXP_A, LOBBY) }
	local running = {
		[`{EXP_A}/{LOBBY}`] = hello(EXP_A, LOBBY, 1, "A-lobby"),
		[`{EXP_B}/{B_PLACE}`] = hello(EXP_B, B_PLACE, 3, "B"),
	}
	local hubs = { [HUB_URL] = fakeHub(running, grant) }
	local list = { Match.hubSaved(HUB_URL, "tok", hubInfo({ grant[1] }), grant, 1) }
	local candidates = Match.candidates(list, EXP_B, B_PLACE)
	eq(#candidates, 1, "a hub is asked from every published place")
	local used, _, problem, repair = open(list, hubs, EXP_B, B_PLACE)
	eq(used, nil)
	contains(problem, "typetorch serve devices grant Alice#a1b2c3")
	eq(repair, false)
	-- the owner grants B: the same pairing works on the next ask
	table.insert(grant, ref("B", EXP_B, B_PLACE))
	used = open(list, hubs, EXP_B, B_PLACE)
	assert(used, "granted later")
	eq(used.url, HUB_URL)
end)

test("scenario: the hub falls back to the experience's only serve, for another place: never synced", function()
	local running = { [`{EXP_A}/{LOBBY}`] = hello(EXP_A, LOBBY, 1, "A-lobby") }
	local hubs = { [HUB_URL] = fakeHub(running, "all") }
	local list = { Match.hubSaved(HUB_URL, "tok", hubInfo({ ref("A-lobby", EXP_A, LOBBY) }), "all", 1) }
	local used, _, problem, repair = open(list, hubs, EXP_A, MATCH)
	eq(used, nil, "the lobby's serve isn't used for the match place")
	contains(problem, "No serve running for this place")
	contains(problem, "A-lobby")
	eq(repair, false)
	-- and choose never offers it
	local remote = { port = Match.endpoint(list[1]), hello = running[`{EXP_A}/{LOBBY}`], remote = true }
	local chosen = Match.choose({ remote }, EXP_A, MATCH)
	eq(chosen, nil)
end)

test("scenario: this computer's serve for the place still wins over the hub", function()
	local hubHello = hello(EXP_A, LOBBY, 1, "A-lobby")
	local remote = { port = { url = HUB_URL, token = "tok", hub = true }, hello = hubHello, remote = true }
	local localOne = { port = 34880, hello = hello(EXP_A, LOBBY, 50, "A-lobby"), remote = false }
	eq(Match.choose({ localOne, remote }, EXP_A, LOBBY), localOne)
	eq(Match.choose({ remote }, EXP_A, LOBBY), remote)
end)

test("scenario: a dead hub tunnel is kept and flagged; another pairing for the place is still used", function()
	local old = { url = "https://lobby-old", token = "o", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 }
	local hub = Match.hubSaved(HUB_URL, "tok", hubInfo({ ref("A-lobby", EXP_A, LOBBY) }), "all", 5)
	local list = Match.upsert(Match.upsert({}, old), hub)
	eq(#list, 2, "a hub pairing doesn't evict a per-place one")
	-- the hub's tunnel is dead; the older serve still answers
	local hubs = {
		["https://lobby-old"] = function()
			return "ok", hello(EXP_A, LOBBY, 4, "A-lobby")
		end,
	}
	local used, _, problem = open(list, hubs, EXP_A, LOBBY)
	assert(used, "the older pairing serves it")
	eq(used.url, "https://lobby-old")
	eq(problem, nil)
	-- with nothing else, the hub's dead tunnel is named and Re-pair offered
	local _, _, deadProblem, repair = open({ hub }, {}, EXP_A, LOBBY)
	contains(deadProblem, "isn't answering")
	eq(repair, true)
	eq(#Match.remove(list, HUB_URL), 1, "Forget drops only the hub pairing")
end)

test("scenario: after updating, a dead 0.7.2 pairing for the place doesn't hide the hub's 403", function()
	local old = { url = "https://b-old", token = "o", universeId = EXP_B, placeId = B_PLACE, pairedAt = 9 }
	local hub = Match.hubSaved(HUB_URL, "tok", hubInfo({ ref("A-lobby", EXP_A, LOBBY) }), { ref("A-lobby", EXP_A, LOBBY) }, 5)
	local list = { old, hub }
	local order = Match.candidates(list, EXP_B, B_PLACE)
	eq(order[1].url, "https://b-old", "the dead pairing is asked first")
	local hubs = { [HUB_URL] = fakeHub({ [`{EXP_B}/{B_PLACE}`] = hello(EXP_B, B_PLACE, 3, "B") }, { ref("A-lobby", EXP_A, LOBBY) }) }
	local used, _, problem, repair = open(list, hubs, EXP_B, B_PLACE)
	eq(used, nil)
	contains(problem, "typetorch serve devices grant Alice#a1b2c3")
	eq(repair, false)
	local _, _, _, _, about = Match.select(order, function(saved)
		return if saved == hub then "denied" else "dead", "x"
	end, EXP_B, B_PLACE)
	eq(about and about.url, HUB_URL, "Re-pair and Forget act on the pairing the line is about")
	-- with only dead pairings, the first one's line (and Re-pair) as before
	local _, _, deadProblem, deadRepair = open({ old }, {}, EXP_B, B_PLACE)
	contains(deadProblem, "isn't answering")
	eq(deadRepair, true)
end)

test("describeRemote: an unpublished place with nothing running on the hub", function()
	local saved = Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)
	local text = Match.describeRemote(HUB_URL, "notRunning", "x", 0, 0, saved)
	contains(text, "No serve running on owner-pc.trycloudflare.com")
	assert(not string.find(text :: string, "experience 0", 1, true), "no experience 0")
end)

test("scenario: re-pairing the same hub replaces its pairing; a per-place pairing never evicts it", function()
	local hub = Match.hubSaved(HUB_URL, "tok", hubInfo({}), "all", 1)
	local list = Match.upsert({}, hub)
	list = Match.upsert(list, Match.hubSaved(HUB_URL, "tok2", hubInfo({}), "all", 2))
	eq(#list, 1)
	eq(list[1].token, "tok2")
	list = Match.upsert(list, { url = "https://other", token = "x", universeId = EXP_A, placeId = LOBBY, pairedAt = 3 })
	eq(#list, 2)
end)

test("applyHub: an older serve's pairing turns into the PC's hub pairing (unpinned) once its owner updates", function()
	local list = { { url = HUB_URL, token = "tok", universeId = EXP_A, placeId = LOBBY, project = "A-lobby", pairedAt = 3 } }
	eq(#Match.candidates(list, EXP_B, B_PLACE), 0, "pinned to the lobby before")
	local updated, changed = Match.applyHub(list, HUB_URL, hubInfo({ ref("A-lobby", EXP_A, LOBBY), ref("B", EXP_B, B_PLACE) }))
	eq(changed, true)
	eq(updated[1].hub, true)
	eq(updated[1].universeId, nil)
	eq(updated[1].token, "tok", "the same token (the hub migrated it)")
	eq(updated[1].pairedAt, 3)
	eq(#Match.candidates(updated, EXP_B, B_PLACE), 1, "asked from B now")
	local again, changedAgain = Match.applyHub(updated, HUB_URL, hubInfo({ ref("A-lobby", EXP_A, LOBBY), ref("B", EXP_B, B_PLACE) }))
	eq(changedAgain, false, "the same answer changes nothing")
	eq(again, updated)
	local _, other = Match.applyHub(updated, "https://nope", hubInfo({}))
	eq(other, false)
end)

test("candidates: hubs covering the experience first, other hubs last; never another experience's per-place entry", function()
	local list = {
		{ url = "https://b", token = "", universeId = EXP_B, placeId = B_PLACE, pairedAt = 9 },
		{ url = "https://a-old", token = "", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 },
		Match.hubSaved("https://hub-other", "", hubInfo({ ref("C", EXP_C, C_PLACE) }), { ref("C", EXP_C, C_PLACE) }, 8),
		Match.hubSaved("https://hub-a", "", hubInfo({}), { ref("A-lobby", EXP_A, LOBBY) }, 5),
	}
	local order = Match.candidates(list, EXP_A, LOBBY)
	eq(#order, 3)
	eq(order[1].url, "https://hub-a", "covers A, newer than the old entry")
	eq(order[2].url, "https://a-old")
	eq(order[3].url, "https://hub-other", "asked last: it may have been granted A since")
	eq(Match.hubCovers(list[3], EXP_C), true)
	eq(Match.hubCovers(list[3], EXP_A), false)
	eq(Match.hubCovers(Match.hubSaved("u", "", hubInfo({}), "all", 1), EXP_B), true)
	eq(Match.hubCovers(list[1], EXP_B), false, "not a hub")
end)

test("old non-hub serve: unchanged (pinned on first hello, refused stays refused, old Rojo path)", function()
	local saved = { url = "https://old", token = "t" }
	local filled, changed = Match.fillSaved(saved, hello(EXP_A, LOBBY, 1, "A"))
	eq(changed, true)
	eq(filled.universeId, EXP_A)
	eq(filled.hub, nil)
	eq(#Match.candidates({ filled }, EXP_B, B_PLACE), 0, "never asked from another experience")
	eq(Match.hubProbe("refused", 403, filled.hub), "refused")
	contains(Match.describeRemote(filled.url, "refused", "unknown device", EXP_A, LOBBY, filled), "turned this Studio's pairing down")
	eq(Match.needsRepair("refused", filled), true)
	contains(
		Match.describeRemote(filled.url, "ok", hello(EXP_A, MATCH, 1, "A-match"), EXP_A, LOBBY, filled),
		"Re-pair with this project's link"
	)
	eq(Match.rojoAddress(filled.url, filled.token, filled.hub, EXP_A, LOBBY), "https://old/r/t")
	eq(Match.describeHub(filled), nil)
end)

local failed = 0
for _, case in tests do
	local ok, err = pcall(case.fn)
	if ok then
		print(`ok   {case.name}`)
	else
		failed += 1
		print(`FAIL {case.name}\n     {err}`)
	end
end
print(`\n{#tests - failed} passed, {failed} failed`)
return failed
