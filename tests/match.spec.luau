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

test("pickSaved: a published place takes its experience's pairing", function()
	local mine = { url = "https://mine", token = "a", universeId = GAME }
	local legacy = { url = "https://legacy", token = "b" }
	local saved, source = Match.pickSaved({ experience = mine, legacy = legacy }, GAME)
	assert(saved, "picked")
	eq(saved.url, "https://mine")
	eq(source, "experience")
end)

test("pickSaved: the old shared pairing only when it doesn't say it's another experience's", function()
	local legacy = { url = "https://legacy", token = "b" }
	local saved, source = Match.pickSaved({ legacy = legacy }, GAME)
	assert(saved, "picked")
	eq(source, "legacy")
	local foreign = { url = "https://legacy", token = "b", universeId = 999 }
	eq(Match.pickSaved({ legacy = foreign }, GAME), nil, "another experience's")
	eq(Match.pickSaved({ unpublished = foreign }, GAME), nil, "another experience's (local key)")
end)

test("pickSaved: an unpublished place offers the last pairing, else an older one", function()
	local last = { url = "https://last", token = "a", universeId = GAME }
	local legacy = { url = "https://legacy", token = "b" }
	local saved, source = Match.pickSaved({ last = last, legacy = legacy }, 0)
	assert(saved, "picked")
	eq(source, "last")
	local _, olderSource = Match.pickSaved({ legacy = legacy }, 0)
	eq(olderSource, "legacy")
	eq(Match.pickSaved({}, 0), nil, "nothing saved")
end)

test("pickSaved: the last pairing is never used by a published place of another experience", function()
	local last = { url = "https://last", token = "a", universeId = 999 }
	eq(Match.pickSaved({ last = last }, GAME), nil)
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

test("adoptTo: an older pairing moves to the experience its serve names", function()
	eq(Match.adoptTo("legacy", hello(999, 5), false), 999)
	eq(Match.adoptTo("unpublished", hello(GAME, PLACE), false), GAME)
	eq(Match.adoptTo("legacy", hello(999, 5), true), nil, "that experience has a pairing already")
	eq(Match.adoptTo("legacy", hello(0, 0), false), nil, "a hello without an experience")
	eq(Match.adoptTo("experience", hello(GAME, PLACE), false), nil, "already per experience")
	eq(Match.adoptTo("last", hello(GAME, PLACE), false), nil)
	eq(Match.adoptTo(nil, hello(GAME, PLACE), false), nil)
end)

test("forgetAction: an unpublished place never deletes an experience's pairing", function()
	eq(Match.forgetAction("last", 0), "forgetLast")
	eq(Match.forgetAction("experience", GAME), "delete")
	eq(Match.forgetAction("legacy", GAME), "delete")
	eq(Match.forgetAction("legacy", 0), "delete")
	eq(Match.forgetAction("unpublished", 0), "delete")
	eq(Match.forgetAction(nil, GAME), nil, "nothing this place considers")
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

test("scenario: a new place of another experience with the old shared pairing saved", function()
	-- 0.7.1 saved one pairing for all places; it answers as the older experience's serve
	local saved = Match.pickSaved({ legacy = { url = REMOTE.url, token = "t" } }, GAME)
	assert(saved, "the old pairing is considered (it doesn't say whose it is yet)")
	local remoteOne = { port = REMOTE, hello = hello(999, 5, 1, "Older"), remote = true }
	local localOne = { port = 34880, hello = hello(GAME, PLACE, 2, "New"), remote = false }
	local server, kind = Match.choose({ localOne, remoteOne }, GAME, PLACE)
	eq(server, localOne, "this computer's serve for the new place")
	eq(kind, "match")
	eq(Match.choose({ remoteOne }, GAME, PLACE), nil, "never offered, never synced")
	-- once it answers, it moves to the older experience's key and this place stops considering it
	local target = Match.adoptTo("legacy", remoteOne.hello, false)
	eq(target, 999, "moved to its experience")
	local moved = Match.fillSaved({ url = REMOTE.url, token = "t" }, remoteOne.hello)
	eq(Match.pickSaved({ last = moved }, GAME), nil, "not this place's")
	-- and "Use this computer's serve" in the new place has nothing of the older one's to delete
	eq(Match.forgetAction(select(2, Match.pickSaved({ last = moved }, GAME)), GAME), nil)
end)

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

test("scenario: a new unpublished place with a pairing saved", function()
	local saved, source = Match.pickSaved({ last = { url = REMOTE.url, token = "t", universeId = 999 } }, 0)
	assert(saved, "offered")
	eq(source, "last")
	local remoteOne = { port = REMOTE, hello = hello(999, 5), remote = true }
	local _, kind = Match.choose({ remoteOne }, 0, 0)
	eq(Match.maySync(kind, false, false, true), false, "needs Connect anyway")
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
