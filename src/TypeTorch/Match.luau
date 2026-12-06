--!strict
-- Which serve a Studio may sync from, as pure functions (no game, plugin or HttpService), so tests run them in Lune
-- (tests/match.spec.luau). App.luau feeds them the open place's ids (game.GameId, game.PlaceId), the hellos that
-- discovery found and the pairings saved in the plugin settings.
--
-- The rules:
-- - A local serve (this computer's) matches when its universeId is the place's experience; among those, the one whose
--   placeId is the open place (or names none) wins, then a matching remote, then a local one for another place.
-- - A paired remote serve matches only when its hello is for the open place: the same experience and, when the hello
--   names a place, the same place (another place of the experience is another project). A saved pairing is never
--   trusted for what it was saved under: its hello decides each time.
-- - An unpublished place (GameId 0) matches nothing: any serve there needs a click on "Connect anyway".
-- - Nothing that doesn't match is synced without that click (Match.maySync), and a remote for another experience or
--   place isn't even offered: the Server card says whose it is, with Re-pair and Use this computer's serve.

local Match = {}

-- Back-off for a paired remote that doesn't answer or isn't for this place: seconds before the next try.
Match.REMOTE_RETRY_FIRST = 2
Match.REMOTE_RETRY_MAX = 60
-- A remote that answers but isn't for this place: asked again this often (it may be re-pointed, or accepted).
Match.REMOTE_RECHECK = 10

export type Hello = {
	app: string?,
	project: string?,
	universeId: number?,
	placeId: number?,
	pid: number?,
	[string]: any,
}

-- A pairing as saved in the plugin settings. universeId / placeId / project come from the first hello that matched
-- (older saves have only url and token).
export type Saved = {
	url: string,
	token: string,
	universeId: number?,
	placeId: number?,
	project: string?,
}

-- "match": sync by itself. "otherPlace": the same experience, another place (another project). "otherExperience".
-- "unpublished": the open place has no experience to compare.
export type Kind = "match" | "otherPlace" | "otherExperience" | "unpublished"

export type Candidate = { port: any, hello: Hello, remote: boolean? }

local function positive(value: any): number?
	return if type(value) == "number" and value > 0 then value else nil
end

-- How `hello` relates to the open place. `remote`: a paired serve, where the place must match too.
function Match.classify(hello: Hello, gameId: number, placeId: number, remote: boolean?): Kind
	if gameId == 0 then
		return "unpublished"
	end
	if hello.universeId ~= gameId then
		return "otherExperience"
	end
	local helloPlace = positive(hello.placeId)
	-- An unknown placeId (missing or 0) is not a mismatch.
	if remote and helloPlace and placeId ~= 0 and helloPlace ~= placeId then
		return "otherPlace"
	end
	return "match"
end

-- Whether a local serve is for this very place: its experience, and its placeId is the place's or names none.
function Match.isExact(hello: Hello, gameId: number, placeId: number): boolean
	if Match.classify(hello, gameId, placeId, false) ~= "match" then
		return false
	end
	local helloPlace = positive(hello.placeId)
	return helloPlace == nil or helloPlace == placeId
end

-- Which candidate to attach to, and how it relates to the place. A local serve for this very place first, then a
-- matching remote, then a local serve for another place of the experience. Without a match, the one to offer behind
-- "Connect anyway": the only local serve, or (in an unpublished place only) the remote when no local serve runs;
-- `anyway` (an agent asked) offers the first local one even among several. A remote for another experience or place
-- is never offered. Returns (nil, nil) when there is nothing to offer.
function Match.choose(found: { Candidate }, gameId: number, placeId: number, anyway: boolean?): (Candidate?, Kind?)
	local locals = {}
	local remoteOne = nil
	local sameExperience = nil
	for _, candidate in found do
		if candidate.remote then
			remoteOne = remoteOne or candidate
		else
			table.insert(locals, candidate)
			if Match.isExact(candidate.hello, gameId, placeId) then
				return candidate, "match"
			end
			if Match.classify(candidate.hello, gameId, placeId, false) == "match" then
				sameExperience = sameExperience or candidate
			end
		end
	end
	local remoteKind = if remoteOne then Match.classify(remoteOne.hello, gameId, placeId, true) else nil
	if remoteOne and remoteKind == "match" then
		return remoteOne, "match"
	end
	if sameExperience then
		return sameExperience, "match"
	end
	local offer = if anyway and #locals > 0
		then locals[1]
		elseif #locals == 1 then locals[1]
		elseif #locals == 0 and remoteKind == "unpublished" then remoteOne
		else nil
	if not offer then
		return nil, nil
	end
	return offer, Match.classify(offer.hello, gameId, placeId, offer.remote)
end

-- Whether a Rojo sync may start: a match, or a serve the user accepted by hand ("Connect anyway" for that serve). A
-- remote can be accepted only in an unpublished place (one for another experience or place never syncs: re-pair).
-- `anyway` (an agent's reconnect with anyway) accepts a local serve only: a remote one always takes a click.
function Match.maySync(kind: Kind?, accepted: boolean?, anyway: boolean?, remote: boolean?): boolean
	if kind == "match" then
		return true
	end
	if kind == nil then
		return false
	end
	if remote then
		return kind == "unpublished" and accepted == true
	end
	return accepted == true or anyway == true
end

-- One serve, for "Connect anyway": its endpoint (URL or port) and its process, so a restarted serve asks again.
function Match.serverId(endpoint: any, hello: Hello): string
	local where = if type(endpoint) == "table" then tostring(endpoint.url) else tostring(endpoint)
	return `{where}|{tostring(hello.pid)}`
end

-- A saved pairing, or nil when the value isn't one.
function Match.parseSaved(value: any): Saved?
	if type(value) ~= "table" or type(value.url) ~= "string" or type(value.token) ~= "string" then
		return nil
	end
	return {
		url = value.url,
		token = value.token,
		universeId = positive(value.universeId),
		placeId = positive(value.placeId),
		project = if type(value.project) == "string" then value.project else nil,
	}
end

-- The saved pairing with what a hello says it is for filled in. Returns (saved, changed). Only for a hello that
-- matched the open place, or the first hello right after pairing.
function Match.fillSaved(saved: Saved, hello: Hello): (Saved, boolean)
	local universeId = positive(hello.universeId)
	local placeId = positive(hello.placeId)
	local project = if type(hello.project) == "string" then hello.project else nil
	local filled: Saved = {
		url = saved.url,
		token = saved.token,
		universeId = saved.universeId or universeId,
		placeId = saved.placeId or placeId,
		project = project or saved.project,
	}
	local changed = filled.universeId ~= saved.universeId
		or filled.placeId ~= saved.placeId
		or filled.project ~= saved.project
	return filled, changed
end

-- Whether a saved pairing could be for the open place without asking it: one that says it's for another experience
-- is never probed from this place.
function Match.savedFits(saved: Saved, gameId: number): boolean
	return gameId == 0 or saved.universeId == nil or saved.universeId == gameId
end

export type SavedSources = {
	experience: any, -- TypeTorch_remote_<GameId>
	last: any, -- the pairing made last (TypeTorch_remote_<its universeId>), for unpublished places
	legacy: any, -- TypeTorch_remote: the one pairing all places shared before 0.7.2
	unpublished: any, -- TypeTorch_remote_local: an unpublished place's pairing (unreleased builds)
}

-- Which saved pairing the open place considers, and where it came from ("experience", "last", "legacy",
-- "unpublished"). A published place takes its experience's, else an older shared one that doesn't say it's for
-- another experience. An unpublished place gets the last pairing (or an older one), only ever as an option.
function Match.pickSaved(sources: SavedSources, gameId: number): (Saved?, string?)
	local order = if gameId ~= 0
		then { "experience", "legacy", "unpublished" }
		else { "last", "legacy", "unpublished" }
	for _, source in order do
		local saved = Match.parseSaved((sources :: any)[source])
		if saved and Match.savedFits(saved, gameId) then
			return saved, source
		end
	end
	return nil, nil
end

-- Seconds to wait before asking a remote again after `failures` tries in a row that got no serve.
function Match.remoteDelay(failures: number): number
	if failures <= 0 then
		return 0
	end
	return math.min(Match.REMOTE_RETRY_FIRST * 2 ^ (failures - 1), Match.REMOTE_RETRY_MAX)
end

-- After asking a remote (`probe` from Control.probe, `matched`: its hello is for this place): the failures in a row
-- and the seconds until the next try. No answer backs off (Match.remoteDelay); a serve for this place is asked on
-- every probe; one for another place every REMOTE_RECHECK seconds.
function Match.afterProbe(probe: string, matched: boolean, failures: number): (number, number)
	if probe == "ok" then
		return 0, if matched then 0 else Match.REMOTE_RECHECK
	end
	return failures + 1, Match.remoteDelay(failures + 1)
end

-- Where a pairing found under an older key ("legacy", "unpublished": Match.pickSaved's source) moves once its serve
-- answers: the experience its hello names, unless that experience has a pairing already (`taken`), when it stays.
-- Returns the universeId to move it to, or nil.
function Match.adoptTo(source: string?, hello: Hello, taken: boolean): number?
	if source ~= "legacy" and source ~= "unpublished" then
		return nil
	end
	local universeId = positive(hello.universeId)
	if not universeId or taken then
		return nil
	end
	return universeId
end

-- What "Use this computer's serve" clears for a pairing from `source`: an unpublished place only stops offering the
-- last pairing ("forgetLast", its experience keeps it); otherwise the pairing itself is deleted ("delete"). Never
-- anything for a pairing this place doesn't consider (nil source).
function Match.forgetAction(source: string?, gameId: number): string?
	if source == nil then
		return nil
	end
	if source == "last" and gameId == 0 then
		return "forgetLast"
	end
	return "delete"
end

local function placeText(hello: Hello): string
	local universe = if positive(hello.universeId) then tostring(hello.universeId) else "?"
	local place = if positive(hello.placeId) then tostring(hello.placeId) else "?"
	return `{hello.project or "a project"} (experience {universe}, place {place})`
end

-- The Server card's line about a paired remote. `probe`: "dead" (no answer, or not a serve: a quick tunnel whose serve
-- restarted answers with Cloudflare's error page), "refused" (a serve that turned the pairing down), or "ok" with its
-- hello. Returns nil when the remote is the one in use (or nothing needs saying).
function Match.describeRemote(url: string, probe: string, detail: any, gameId: number, placeId: number): string?
	if probe == "dead" then
		return `The tunnel {url} isn't answering (serve was restarted or stopped). Re-pair with the new link, or use this computer's serve.`
	end
	if probe == "refused" then
		return `{url} turned this Studio's pairing down ({tostring(detail)}). Re-pair with a new link, or use this computer's serve.`
	end
	local hello = detail :: Hello
	local kind = Match.classify(hello, gameId, placeId, true)
	if kind == "match" then
		return nil
	end
	if kind == "unpublished" then
		return `That serve is for {placeText(hello)}; this place isn't published. Connect anyway to sync it here, re-pair, or use this computer's serve.`
	end
	return `That serve is for {placeText(hello)}; this place is {placeId} (experience {gameId}). Re-pair with this project's link, or use this computer's serve.`
end

return Match
