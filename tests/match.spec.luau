-- Tests for src/TypeTorch/Match.luau (which serve a Studio may sync from). Run: `npm test`, or
-- `lune run tests/run` from the repo root.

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

local GAME, PLACE = 111, 222
local function hello(universeId: number?, placeId: number?, pid: number?, project: string?)
	return {
		app = "typetorch-serve",
		project = project or "game",
		universeId = universeId,
		placeId = placeId,
		pid = pid or 1,
	}
end
local REMOTE = { url = "https://old-name.trycloudflare.com", token = "t" }

-- classify

test("classify: same experience and place is a match", function()
	eq(Match.classify(hello(GAME, PLACE), GAME, PLACE, true), "match")
	eq(Match.classify(hello(GAME, PLACE), GAME, PLACE, false), "match")
end)

test("classify: another experience", function()
	eq(Match.classify(hello(999, PLACE), GAME, PLACE, true), "otherExperience")
	eq(Match.classify(hello(999, PLACE), GAME, PLACE, false), "otherExperience")
end)

test("classify: a remote for another place of the experience is another project", function()
	eq(Match.classify(hello(GAME, 333), GAME, PLACE, true), "otherPlace")
end)

test("classify: a local serve matches on the experience alone", function()
	eq(Match.classify(hello(GAME, 333), GAME, PLACE, false), "match")
end)

test("classify: an unknown placeId (missing or 0) is not a mismatch", function()
	eq(Match.classify(hello(GAME, nil), GAME, PLACE, true), "match")
	eq(Match.classify(hello(GAME, 0), GAME, PLACE, true), "match")
end)

test("classify: an unpublished place matches nothing", function()
	eq(Match.classify(hello(GAME, PLACE), 0, 0, true), "unpublished")
	eq(Match.classify(hello(0, 0), 0, 0, false), "unpublished")
end)

-- choose

test("choose: a matching local serve wins over a matching remote", function()
	local localOne = { port = 34880, hello = hello(GAME, PLACE), remote = false }
	local remoteOne = { port = REMOTE, hello = hello(GAME, PLACE), remote = true }
	local server, kind = Match.choose({ remoteOne, localOne }, GAME, PLACE)
	eq(server, localOne, "server")
	eq(kind, "match")
end)

test("choose: the local serve for this very place before another place's of the experience", function()
	local other = { port = 34880, hello = hello(GAME, 333), remote = false }
	local mine = { port = 34881, hello = hello(GAME, PLACE), remote = false }
	eq(Match.choose({ other, mine }, GAME, PLACE), mine)
	eq(Match.choose({ other }, GAME, PLACE), other)
end)

test("choose: a matching remote when no local serve matches", function()
	local localOne = { port = 34880, hello = hello(999, 5), remote = false }
	local remoteOne = { port = REMOTE, hello = hello(GAME, PLACE), remote = true }
	local server, kind = Match.choose({ localOne, remoteOne }, GAME, PLACE)
	eq(server, remoteOne, "server")
	eq(kind, "match")
end)

test("choose: a remote for another experience isn't even offered", function()
	local remoteOne = { port = REMOTE, hello = hello(999, 5), remote = true }
	local server, kind = Match.choose({ remoteOne }, GAME, PLACE)
	eq(server, nil, "server")
	eq(kind, nil, "kind")
	eq(Match.choose({ remoteOne }, GAME, PLACE, true), nil, "not with an agent's anyway either")
end)

test("choose: a remote for another place of the experience isn't offered", function()
	local remoteOne = { port = REMOTE, hello = hello(GAME, 333), remote = true }
	eq(Match.choose({ remoteOne }, GAME, PLACE), nil)
end)

test("choose: a remote exactly for this place wins over a local serve for another place", function()
	local otherPlace = { port = 34880, hello = hello(GAME, 333), remote = false }
	local remoteOne = { port = REMOTE, hello = hello(GAME, PLACE), remote = true }
	eq(Match.choose({ otherPlace, remoteOne }, GAME, PLACE), remoteOne)
	-- without the remote, the other place's local serve still syncs (local serves match on the experience)
	eq(Match.choose({ otherPlace }, GAME, PLACE), otherPlace)
end)

test("isExact: this place, or a hello that names none", function()
	eq(Match.isExact(hello(GAME, PLACE), GAME, PLACE), true)
	eq(Match.isExact(hello(GAME, 0), GAME, PLACE), true)
	eq(Match.isExact(hello(GAME, 333), GAME, PLACE), false)
	eq(Match.isExact(hello(999, PLACE), GAME, PLACE), false)
	eq(Match.isExact(hello(GAME, PLACE), 0, 0), false)
end)

test("choose: a non-matching local serve is offered before a remote", function()
	local localOne = { port = 34880, hello = hello(999, 5), remote = false }
	local remoteOne = { port = REMOTE, hello = hello(888, 6), remote = true }
	local server, kind = Match.choose({ localOne, remoteOne }, GAME, PLACE)
	eq(server, localOne, "server")
	eq(kind, "otherExperience")
end)

test("choose: several non-matching local serves offer nothing (unless an agent asks anyway)", function()
	local a = { port = 34880, hello = hello(901, 1), remote = false }
	local b = { port = 34881, hello = hello(902, 2), remote = false }
	local server = Match.choose({ a, b }, GAME, PLACE)
	eq(server, nil, "server")
	eq(Match.choose({ a, b }, GAME, PLACE, true), a, "anyway")
	eq(Match.choose({}, GAME, PLACE), nil, "nothing found")
end)

test("choose: an unpublished place never gets a match, local or remote", function()
	local remoteOne = { port = REMOTE, hello = hello(GAME, PLACE), remote = true }
	local server, kind = Match.choose({ remoteOne }, 0, 0)
	eq(server, remoteOne, "server")
	eq(kind, "unpublished")
	eq(Match.maySync(kind, false, false, true), false, "maySync")
	eq(Match.maySync(kind, true, false, true), true, "maySync after Connect anyway")
	local localOne = { port = 34880, hello = hello(GAME, PLACE), remote = false }
	local _, localKind = Match.choose({ localOne }, 0, 0)
	eq(localKind, "unpublished")
end)

-- maySync

test("maySync: a match syncs, anything else needs acceptance", function()
	eq(Match.maySync("match", false, false, false), true)
	eq(Match.maySync("match", false, false, true), true)
	eq(Match.maySync("otherExperience", false, false, false), false)
	eq(Match.maySync("otherExperience", true, false, false), true, "accepted local")
	eq(Match.maySync("otherExperience", true, false, true), false, "a remote for another experience, even accepted")
	eq(Match.maySync("otherPlace", true, false, true), false, "a remote for another place, even accepted")
	eq(Match.maySync("unpublished", true, false, true), true, "an accepted remote in an unpublished place")
	eq(Match.maySync(nil, true, true, false), false, "no server")
end)

test("maySync: an agent's anyway accepts a local serve, never a remote one", function()
	eq(Match.maySync("otherExperience", false, true, false), true)
	eq(Match.maySync("otherExperience", false, true, true), false)
	eq(Match.maySync("unpublished", false, true, true), false)
end)

test("serverId: tells endpoints and serve processes apart", function()
	local a = Match.serverId(34880, hello(GAME, PLACE, 10))
	eq(a, "34880|10")
	eq(Match.serverId(REMOTE, hello(GAME, PLACE, 10)), "https://old-name.trycloudflare.com|10")
	eq(a == Match.serverId(34880, hello(GAME, PLACE, 11)), false, "a restarted serve")
end)

-- saved pairings

test("parseSaved: needs url and token; drops bad ids", function()
	eq(Match.parseSaved(nil), nil)
	eq(Match.parseSaved({ url = "x" }), nil)
	eq(Match.parseSaved("x"), nil)
	local saved = Match.parseSaved({ url = "u", token = "t", universeId = 0, placeId = "7", project = 3 })
	assert(saved, "parsed")
	eq(saved.universeId, nil, "universeId")
	eq(saved.placeId, nil, "placeId")
	eq(saved.project, nil, "project")
	local full = Match.parseSaved({ url = "u", token = "t", universeId = GAME, placeId = PLACE, project = "p" })
	assert(full, "parsed")
	eq(full.universeId, GAME)
	eq(full.placeId, PLACE)
end)

test("fillSaved: an old entry gets its ids on first match, and keeps them after", function()
	local filled, changed = Match.fillSaved({ url = "u", token = "t" }, hello(GAME, PLACE, 1, "game"))
	eq(changed, true, "changed")
	eq(filled.universeId, GAME)
	eq(filled.placeId, PLACE)
	eq(filled.project, "game")
	eq(filled.token, "t")
	local again, changedAgain = Match.fillSaved(filled, hello(GAME, PLACE, 2, "game"))
	eq(changedAgain, false, "unchanged")
	eq(again.universeId, GAME)
	-- a saved id is never overwritten by a later hello
	local kept = Match.fillSaved(filled, hello(999, 5))
	eq(kept.universeId, GAME)
	eq(kept.placeId, PLACE)
end)

test("fillSaved: a hello without ids fills nothing", function()
	local filled, changed = Match.fillSaved({ url = "u", token = "t" }, hello(0, 0, 1, nil))
	eq(filled.universeId, nil)
	eq(filled.placeId, nil)
	eq(changed, true, "project from the hello") -- hello() defaults the project name
end)

test("savedFits", function()
	eq(Match.savedFits({ url = "u", token = "t" }, GAME), true)
	eq(Match.savedFits({ url = "u", token = "t", universeId = GAME }, GAME), true)
	eq(Match.savedFits({ url = "u", token = "t", universeId = 999 }, GAME), false)
	eq(Match.savedFits({ url = "u", token = "t", universeId = 999 }, 0), true)
end)

-- the dead remote

test("remoteDelay: backs off to a minute", function()
	eq(Match.remoteDelay(0), 0)
	eq(Match.remoteDelay(1), 2)
	eq(Match.remoteDelay(2), 4)
	eq(Match.remoteDelay(3), 8)
	eq(Match.remoteDelay(6), 60)
	eq(Match.remoteDelay(50), 60)
end)

test("afterProbe: only no answer backs off", function()
	eq(select(1, Match.afterProbe("dead", false, 0)), 1)
	eq(select(2, Match.afterProbe("dead", false, 0)), 2)
	eq(select(2, Match.afterProbe("dead", false, 3)), 16)
	eq(select(2, Match.afterProbe("refused", false, 10)), 60)
	local failures, delay = Match.afterProbe("ok", true, 5)
	eq(failures, 0, "a match resets")
	eq(delay, 0, "and is asked every probe")
	local f2, d2 = Match.afterProbe("ok", false, 5)
	eq(f2, 0, "another place's serve isn't a failure")
	eq(d2, Match.REMOTE_RECHECK, "but is asked less often")
end)

test("describeRemote: a dead tunnel says so plainly", function()
	local text = Match.describeRemote(REMOTE.url, "dead", "HttpError: ConnectFail", GAME, PLACE)
	contains(text, "The tunnel https://old-name.trycloudflare.com isn't answering (serve was restarted or stopped)")
	contains(text, "Re-pair")
	contains(text, "this computer's serve")
end)

test("describeRemote: a refused pairing", function()
	local text = Match.describeRemote(REMOTE.url, "refused", "unknown device", GAME, PLACE)
	contains(text, "unknown device")
	contains(text, "Re-pair")
end)

test("describeRemote: a serve for another experience or place names both", function()
	local text = Match.describeRemote(REMOTE.url, "ok", hello(999, 5, 1, "OtherGame"), GAME, PLACE)
	contains(text, "That serve is for OtherGame (experience 999, place 5); this place is 222 (experience 111)")
	local samePlace = Match.describeRemote(REMOTE.url, "ok", hello(GAME, 333, 1, "Lobby"), GAME, PLACE)
	contains(samePlace, "That serve is for Lobby (experience 111, place 333); this place is 222")
end)

test("describeRemote: nothing to say for this place's serve", function()
	eq(Match.describeRemote(REMOTE.url, "ok", hello(GAME, PLACE), GAME, PLACE), nil)
end)

test("describeRemote: an unpublished place is offered Connect anyway", function()
	contains(Match.describeRemote(REMOTE.url, "ok", hello(GAME, PLACE, 1, "game"), 0, 0), "Connect anyway")
end)

-- the owner's report: a new place must not sync from the older place's tunnel

test("scenario: the older place's tunnel died (serve --remote restarted)", function()
	local text = Match.describeRemote(REMOTE.url, "dead", "HTTP 530", GAME, PLACE)
	contains(text, "isn't answering")
	local failures, delay = 0, 0
	for _ = 1, 10 do
		failures, delay = Match.afterProbe("dead", false, failures)
	end
	eq(delay, Match.REMOTE_RETRY_MAX, "asked once a minute at most")
	-- this computer's serve for the place still wins
	local localOne = { port = 34880, hello = hello(GAME, PLACE), remote = false }
	eq(Match.choose({ localOne }, GAME, PLACE), localOne)
end)


-- the pairing store: every pairing, one per place, until Forget

-- A fake world: tunnel url -> the hello its serve answers, or "dead".
local function world(serves: { [string]: any })
	return function(saved): (string, any)
		local answer = serves[saved.url]
		if answer == nil or answer == "dead" then
			return "dead", "HTTP 530"
		end
		return "ok", answer
	end
end

-- What the plugin does on opening a place: the candidates, then the first that serves it (App's discover).
local function open(list, serves, gameId: number, placeId: number)
	return Match.select(Match.candidates(list, gameId, placeId), world(serves), gameId, placeId)
end

-- Pairing in Studio: the serve's hello right after pairing decides the entry (App.pairRemote).
local function pair(list, url: string, serves, at: number)
	local saved = { url = url, token = "tok-" .. url }
	local answer = serves[url]
	if answer and answer ~= "dead" then
		saved = Match.fillSaved(saved, answer)
	end
	saved.pairedAt = at
	return Match.upsert(list, saved)
end

local EXP_A, LOBBY, MATCH = 100, 101, 102
local EXP_B, B_PLACE = 200, 201
local EXP_C, C_PLACE = 300, 301

test("parsePairings: keeps valid entries and pairedAt", function()
	local list = Match.parsePairings({ { url = "u", token = "t", pairedAt = 5 }, { url = 3 }, "x" })
	eq(#list, 1)
	eq(list[1].pairedAt, 5)
	eq(#Match.parsePairings(nil), 0)
end)

test("upsert: pairing a place replaces only that place's entry", function()
	local a = { url = "https://a", token = "1", universeId = EXP_A, placeId = LOBBY }
	local b = { url = "https://b", token = "2", universeId = EXP_B, placeId = B_PLACE }
	local m = { url = "https://m", token = "3", universeId = EXP_A, placeId = MATCH }
	local list = Match.upsert(Match.upsert(Match.upsert({}, a), b), m)
	eq(#list, 3, "three places, three pairings")
	local again = { url = "https://a2", token = "4", universeId = EXP_A, placeId = LOBBY }
	list = Match.upsert(list, again)
	eq(#list, 3, "re-pairing the lobby replaces only the lobby's")
	local urls = {}
	for _, item in list do
		urls[item.url] = true
	end
	eq(urls["https://a2"], true)
	eq(urls["https://a"], nil, "old lobby entry replaced")
	eq(urls["https://b"], true, "other experience kept")
	eq(urls["https://m"], true, "other place of the experience kept")
end)

test("upsert: an entry that doesn't know its place yet is added, never replaces another place's", function()
	local a = { url = "https://a", token = "1", universeId = EXP_A, placeId = LOBBY }
	local list = Match.upsert({ a }, { url = "https://new", token = "2" })
	eq(#list, 2)
end)

test("remove: Forget drops only that pairing", function()
	local list = {
		{ url = "https://a", token = "1" },
		{ url = "https://b", token = "2" },
	}
	local left = Match.remove(list, "https://a")
	eq(#left, 1)
	eq(left[1].url, "https://b")
	eq(#list, 2, "the input list is unchanged")
end)

test("candidates: this place's first, then its experience's, then unknown; never another experience's", function()
	local list = {
		{ url = "https://b", token = "", universeId = EXP_B, placeId = B_PLACE, pairedAt = 9 },
		{ url = "https://unknown", token = "", pairedAt = 0 },
		{ url = "https://match", token = "", universeId = EXP_A, placeId = MATCH, pairedAt = 8 },
		{ url = "https://lobby", token = "", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 },
	}
	local order = Match.candidates(list, EXP_A, LOBBY)
	eq(#order, 3)
	eq(order[1].url, "https://lobby")
	eq(order[2].url, "https://match")
	eq(order[3].url, "https://unknown")
	local unpublished = Match.candidates(list, 0, 0)
	eq(unpublished[1].url, "https://b", "newest first")
	eq(#unpublished, 3, "at most three")
end)

test("select: a serve of the experience that says it serves this place is used", function()
	-- one serve for the whole experience, paired from the lobby; the match place uses it too
	local list = { { url = "https://one", token = "", universeId = EXP_A, placeId = LOBBY } }
	local serves = { ["https://one"] = hello(EXP_A, 0, 1, "A") } -- names no place: serves them all
	local saved = open(list, serves, EXP_A, MATCH)
	assert(saved, "used")
	eq(saved.url, "https://one")
end)

test("select: another place's serve of the experience isn't used, and says whose it is", function()
	local list = { { url = "https://lobby", token = "", universeId = EXP_A, placeId = LOBBY } }
	local serves = { ["https://lobby"] = hello(EXP_A, LOBBY, 1, "Lobby") }
	local saved, _, problem = open(list, serves, EXP_A, MATCH)
	eq(saved, nil)
	contains(problem, "That serve is for Lobby (experience 100, place 101)")
end)

test("select: a dead pairing is kept and named; another pairing that serves the place is still used", function()
	local list = {
		{ url = "https://dead", token = "", universeId = EXP_A, placeId = MATCH, pairedAt = 2 },
		{ url = "https://all", token = "", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 },
	}
	local serves = { ["https://dead"] = "dead", ["https://all"] = hello(EXP_A, 0) }
	local saved = open(list, serves, EXP_A, MATCH)
	assert(saved, "used")
	eq(saved.url, "https://all")
	local _, _, problem = open(list, { ["https://dead"] = "dead" }, EXP_A, MATCH)
	contains(problem, "The tunnel https://dead isn't answering")
	eq(#list, 2, "nothing dropped")
end)

test("learn: an entry learns its place from its serve; a live one replaces a dead entry for that place", function()
	local list = {
		{ url = "https://dead", token = "", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 },
		{ url = "https://new", token = "", pairedAt = 0 },
		{ url = "https://b", token = "", universeId = EXP_B, placeId = B_PLACE },
	}
	local learned, changed = Match.learn(list, "https://new", hello(EXP_A, LOBBY, 1, "A"))
	eq(changed, true)
	eq(#learned, 2, "the dead lobby entry is replaced by the one that answers for the lobby")
	local _, again = Match.learn(learned, "https://new", hello(EXP_A, LOBBY, 2, "A"))
	eq(again, false, "nothing new")
	local _, other = Match.learn(learned, "https://nope", hello(EXP_A, LOBBY))
	eq(other, false, "unknown url")
end)

test("migrate: older settings move into the list once", function()
	local existing = { { url = "https://kept", token = "", universeId = EXP_B, placeId = B_PLACE } }
	local list, clear = Match.migrate(existing, {
		TypeTorch_remote = { url = "https://legacy", token = "t" },
		TypeTorch_remote_100 = { url = "https://kept", token = "t2" },
		TypeTorch_remote_local = "junk",
	})
	eq(#list, 2, "legacy added, a known url not duplicated")
	eq(#clear, 2, "both valid settings cleared")
	local again, clearAgain = Match.migrate(list, {})
	eq(#again, 2)
	eq(#clearAgain, 0)
end)

-- the owner's report: switching places must never ask to re-pair

test("scenario: several experiences and two places of one, switching back and forth", function()
	local serves = {
		["https://lobby"] = hello(EXP_A, LOBBY, 1, "A-lobby"),
		["https://match"] = hello(EXP_A, MATCH, 2, "A-match"),
		["https://b"] = hello(EXP_B, B_PLACE, 3, "B"),
		["https://c"] = hello(EXP_C, C_PLACE, 4, "C"),
	}
	local list = {}
	list = pair(list, "https://lobby", serves, 1) -- paired in the lobby
	list = pair(list, "https://b", serves, 2) -- then in B
	list = pair(list, "https://match", serves, 3) -- then in A's match place
	list = pair(list, "https://c", serves, 4) -- then in C
	eq(#list, 4, "every pairing kept")
	local places = {
		{ EXP_A, LOBBY, "https://lobby" },
		{ EXP_B, B_PLACE, "https://b" },
		{ EXP_A, MATCH, "https://match" },
		{ EXP_C, C_PLACE, "https://c" },
	}
	for round = 1, 3 do
		for _, place in places do
			local saved, _, problem = open(list, serves, place[1], place[2])
			assert(saved, `round {round}: place {place[2]} found no pairing ({tostring(problem)})`)
			eq(saved.url, place[3], `round {round}: place {place[2]}`)
		end
	end
	-- the match place's serve restarts with a new tunnel: only that place re-pairs, and only its entry changes
	serves["https://match"] = "dead"
	local _, _, problem = open(list, serves, EXP_A, MATCH)
	contains(problem, "isn't answering")
	eq((open(list, serves, EXP_A, LOBBY)).url, "https://lobby", "the lobby is unaffected")
	serves["https://match2"] = hello(EXP_A, MATCH, 5, "A-match")
	list = pair(list, "https://match2", serves, 5)
	eq(#list, 4, "re-pair replaced only the match place's entry")
	for _, place in places do
		local expected = if place[2] == MATCH then "https://match2" else place[3]
		eq((open(list, serves, place[1], place[2])).url, expected, `after re-pair: place {place[2]}`)
	end
end)

test("scenario: the 0.7.1 shared pairing, a new place of another experience", function()
	local list = Match.migrate({}, { TypeTorch_remote = { url = REMOTE.url, token = "t" } })
	local serves = { [REMOTE.url] = hello(999, 5, 1, "Older") }
	-- asked once (it doesn't know its place yet), not used: it serves another experience
	local saved, _, problem = open(list, serves, GAME, PLACE)
	eq(saved, nil)
	contains(problem, "That serve is for Older")
	-- it learns its place, and is no longer even asked from this experience
	list = Match.learn(list, REMOTE.url, serves[REMOTE.url])
	eq(#Match.candidates(list, GAME, PLACE), 0)
	eq((open(list, serves, 999, 5)).url, REMOTE.url, "still used by its own place")
	-- this computer's serve for the new place still wins locally
	local localOne = { port = 34880, hello = hello(GAME, PLACE), remote = false }
	eq(Match.choose({ localOne }, GAME, PLACE), localOne)
end)

test("scenario: an unpublished place offers the newest pairing that answers, behind Connect anyway", function()
	local list = {
		{ url = "https://old", token = "", universeId = EXP_A, placeId = LOBBY, pairedAt = 1 },
		{ url = "https://newest", token = "", universeId = EXP_B, placeId = B_PLACE, pairedAt = 9 },
	}
	local serves = { ["https://old"] = hello(EXP_A, LOBBY), ["https://newest"] = "dead" }
	local saved, found = open(list, serves, 0, 0)
	assert(saved and found, "offered")
	eq(saved.url, "https://old", "the newest that answers")
	local remoteOne = { port = REMOTE, hello = found, remote = true }
	local _, kind = Match.choose({ remoteOne }, 0, 0)
	eq(Match.maySync(kind, false, false, true), false, "needs Connect anyway")
	eq(Match.maySync(kind, true, false, true), true)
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
