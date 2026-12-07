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
-- - A hub pairing (`typetorch serve --remote` with cli 0.16+: one gateway and one tunnel per PC, `GET /tt/hub`) is one
--   pairing for every place its device is granted: it is never pinned to a place, it is asked from every published
--   place with the place in `X-TypeTorch-Place`, and the hub answers with that place's serve, 403 (not granted) or
--   404 (granted, nothing running). The hello that comes back is still classified like any remote's.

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
-- A project as the hub names it (cli src/serve/devices.ts ProjectRef).
export type Ref = { project: string, universeId: number, placeId: number }
-- What a device may use: "all" projects or a list (from `POST /tt/pair`; the owner can change it later).
export type Grant = "all" | { Ref }
export type Device = { name: string, label: string }

export type Saved = {
	url: string,
	token: string,
	universeId: number?,
	placeId: number?,
	project: string?,
	pairedAt: number?, -- os.time() of the pairing (0: moved from an older setting)
	-- A hub pairing (one per PC): never pinned to a place. `grant` from the pairing, `device` and `projects` (the
	-- running projects it may use) from the last `GET /tt/hub`; for the panel and the order of candidates only.
	hub: boolean?,
	grant: Grant?,
	device: Device?,
	projects: { Ref }?,
}

-- What `GET /tt/hub` answers.
export type HubInfo = { device: Device, projects: { Ref } }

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
	local remoteMatch = nil
	local sameExperience = nil
	for _, candidate in found do
		if candidate.remote then
			remoteOne = remoteOne or candidate
			if not remoteMatch and Match.classify(candidate.hello, gameId, placeId, true) == "match" then
				remoteMatch = candidate
			end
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
	if remoteMatch then
		return remoteMatch, "match"
	end
	local remoteKind = if remoteOne then Match.classify(remoteOne.hello, gameId, placeId, true) else nil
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

local function parseRef(value: any): Ref?
	if type(value) ~= "table" or type(value.project) ~= "string" then
		return nil
	end
	local universeId, placeId = positive(value.universeId), positive(value.placeId)
	if not universeId or not placeId then
		return nil
	end
	return { project = value.project, universeId = universeId, placeId = placeId }
end

-- A list of projects ({project, universeId, placeId}), dropping bad items; nil when the value isn't a list.
function Match.parseRefs(value: any): { Ref }?
	if type(value) ~= "table" then
		return nil
	end
	local out = {}
	for _, item in value do
		local ref = parseRef(item)
		if ref then
			table.insert(out, ref)
		end
	end
	return out
end

-- A grant ("all" or a list of projects), or nil.
function Match.parseGrant(value: any): Grant?
	if value == "all" then
		return "all"
	end
	return Match.parseRefs(value)
end

local function parseDevice(value: any): Device?
	if type(value) ~= "table" or type(value.name) ~= "string" or type(value.label) ~= "string" then
		return nil
	end
	return { name = value.name, label = value.label }
end

-- What `GET /tt/hub` answered, or nil when it isn't a hub (an older serve's gateway answers an error).
function Match.parseHub(value: any): HubInfo?
	if type(value) ~= "table" or value.app ~= "typetorch-hub" then
		return nil
	end
	local device = parseDevice(value.device)
	if not device then
		return nil
	end
	return { device = device, projects = Match.parseRefs(value.projects) or {} }
end

-- A saved pairing, or nil when the value isn't one.
function Match.parseSaved(value: any): Saved?
	if type(value) ~= "table" or type(value.url) ~= "string" or type(value.token) ~= "string" then
		return nil
	end
	if value.hub == true then
		return {
			url = value.url,
			token = value.token,
			pairedAt = if type(value.pairedAt) == "number" then value.pairedAt else nil,
			hub = true,
			grant = Match.parseGrant(value.grant),
			device = parseDevice(value.device),
			projects = Match.parseRefs(value.projects),
		}
	end
	return {
		url = value.url,
		token = value.token,
		universeId = positive(value.universeId),
		placeId = positive(value.placeId),
		project = if type(value.project) == "string" then value.project else nil,
		pairedAt = if type(value.pairedAt) == "number" then value.pairedAt else nil,
	}
end

-- The saved pairing with what a hello says it is for filled in. Returns (saved, changed). Only for a hello that
-- matched the open place, or the first hello right after pairing.
function Match.fillSaved(saved: Saved, hello: Hello): (Saved, boolean)
	if saved.hub then
		-- a hub answers for whichever place asks: its pairing is never pinned to one
		return saved, false
	end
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
	return saved.hub == true or gameId == 0 or saved.universeId == nil or saved.universeId == gameId
end

-- Whether a hub pairing is known to cover the open place's experience: granted "all", or a project of that experience
-- in its grant or in the running projects it may use. Only orders the candidates: a hub is asked from every
-- published place, since its owner can grant more at any time (the hub's answer decides).
function Match.hubCovers(saved: Saved, gameId: number): boolean
	if not saved.hub or gameId == 0 then
		return false
	end
	if saved.grant == "all" then
		return true
	end
	for _, list in { saved.grant, saved.projects } do
		if type(list) == "table" then
			for _, ref in list :: { Ref } do
				if ref.universeId == gameId then
					return true
				end
			end
		end
	end
	return false
end

local function sameRefs(a: { Ref }?, b: { Ref }?): boolean
	if a == nil or b == nil then
		return a == b
	end
	if #a ~= #b then
		return false
	end
	for index, ref in a do
		local other = b[index]
		if ref.project ~= other.project or ref.universeId ~= other.universeId or ref.placeId ~= other.placeId then
			return false
		end
	end
	return true
end

local function sameGrant(a: Grant?, b: Grant?): boolean
	if a == "all" or b == "all" then
		return a == b
	end
	return sameRefs(a :: { Ref }?, b :: { Ref }?)
end

-- A hub pairing for `url` (right after `POST /tt/pair`, whose `grant` it keeps), from what `GET /tt/hub` answered.
function Match.hubSaved(url: string, token: string, info: HubInfo, grant: Grant?, pairedAt: number?): Saved
	return {
		url = url,
		token = token,
		pairedAt = pairedAt,
		hub = true,
		grant = grant,
		device = info.device,
		projects = info.projects,
	}
end

-- After `GET /tt/hub` answered for the pairing at `url`: it is a hub (an entry saved for one place by an older plugin
-- or an older serve turns into the PC's hub pairing, unpinned), with its device and running projects. Returns
-- (list, changed).
function Match.applyHub(list: { Saved }, url: string, info: HubInfo): ({ Saved }, boolean)
	local out = {}
	local changed = false
	for _, item in list do
		if item.url == url then
			local updated = Match.hubSaved(item.url, item.token, info, item.grant, item.pairedAt)
			if
				not item.hub
				or item.device == nil
				or item.device.name ~= info.device.name
				or item.device.label ~= info.device.label
				or not sameRefs(item.projects, info.projects)
			then
				changed = true
				table.insert(out, updated)
			else
				table.insert(out, item)
			end
		else
			table.insert(out, item)
		end
	end
	return (if changed then out else list), changed
end

-- The endpoint (Control.Remote) of a saved pairing.
function Match.endpoint(saved: Saved): { url: string, token: string, hub: boolean? }
	return { url = saved.url, token = saved.token, hub = saved.hub }
end

-- `X-TypeTorch-Place: <universeId>/<placeId>` for the open place; nil in an unpublished place (the hub refuses 0).
function Match.placeHeader(gameId: number, placeId: number): string?
	if gameId > 0 and placeId > 0 then
		return `{gameId}/{placeId}`
	end
	return nil
end

-- Rojo's address through a remote gateway. A hub takes the place in the path (Rojo's client sends no headers of its
-- own): `<url>/r/<token>/p/<universeId>-<placeId>`; an older serve, or an unpublished place, `<url>/r/<token>`.
function Match.rojoAddress(url: string, token: string, hub: boolean?, gameId: number, placeId: number): string
	if hub and Match.placeHeader(gameId, placeId) then
		return `{url}/r/{token}/p/{gameId}-{placeId}`
	end
	return `{url}/r/{token}`
end

-- A probe's kind for a hub: its control errors say why it has nothing for this place. 403: the device isn't granted
-- that project ("denied"); 404: granted but no serve runs for it ("notRunning"); 409: it can't pick one serve
-- ("ambiguous": several run and the request named no place). Anything else, and every answer of an older serve, as is.
function Match.hubProbe(probe: string, status: number?, hub: boolean?): string
	if not hub or probe ~= "refused" then
		return probe
	end
	if status == 403 then
		return "denied"
	elseif status == 404 then
		return "notRunning"
	elseif status == 409 then
		return "ambiguous"
	end
	return probe
end

-- Whether the hub (or serve) at the other end answered: it is alive, whatever it said.
local ANSWERED = { ok = true, denied = true, notRunning = true, ambiguous = true }

-- The pairing store: every pairing this plugin made, until Forget, as one list in the plugin settings
-- (TypeTorch_pairings). An entry is for one place: its serve's universeId and placeId (filled in from its hello; an
-- entry moved from an older setting has none until its serve first answers). Pairing again for a place replaces only
-- that place's entry; a dead tunnel's entry is kept (Re-pair replaces it).

-- The saved list, keeping only valid entries.
function Match.parsePairings(value: any): { Saved }
	local list = {}
	if type(value) ~= "table" then
		return list
	end
	for _, item in value do
		local saved = Match.parseSaved(item)
		if saved then
			saved.pairedAt = if type(item.pairedAt) == "number" then item.pairedAt else nil
			table.insert(list, saved)
		end
	end
	return list
end

local function samePlace(a: Saved, b: Saved): boolean
	return not a.hub
		and not b.hub
		and a.universeId ~= nil and a.placeId ~= nil and a.universeId == b.universeId and a.placeId == b.placeId
end

local function copyList(list: { Saved }): { Saved }
	local out = {}
	for _, item in list do
		table.insert(out, item)
	end
	return out
end

-- The list with `entry` saved: it replaces the entry for the same place (same universeId and placeId) or the same
-- url, and nothing else; otherwise it is added. Returns a new list.
function Match.upsert(list: { Saved }, entry: Saved): { Saved }
	local out = {}
	local placed = false
	for _, item in list do
		if samePlace(item, entry) or item.url == entry.url then
			if not placed then
				table.insert(out, entry)
				placed = true
			end
		else
			table.insert(out, item)
		end
	end
	if not placed then
		table.insert(out, entry)
	end
	return out
end

-- The list without the pairing at `url` (Forget). Returns a new list.
function Match.remove(list: { Saved }, url: string): { Saved }
	local out = {}
	for _, item in list do
		if item.url ~= url then
			table.insert(out, item)
		end
	end
	return out
end

-- The saved pairings an open place asks, in order. A published place: the entry for this very place and the hubs that
-- cover its experience (Match.hubCovers), then the other entries of its experience (a serve may say it serves this
-- place too), then entries that don't know their experience yet (moved from older settings), then every other hub
-- (it may have been granted this place since), newest pairing first within each; never another experience's per-place
-- entry. An unpublished place (only ever behind "Connect anyway"): the newest `limit` pairings.
function Match.candidates(list: { Saved }, gameId: number, placeId: number, limit: number?): { Saved }
	local exact, experience, unknown, hubs = {}, {}, {}, {}
	local function newestFirst(a: Saved, b: Saved): boolean
		return (a.pairedAt or 0) > (b.pairedAt or 0)
	end
	if gameId == 0 then
		local all = copyList(list)
		table.sort(all, newestFirst)
		local out = {}
		for index = 1, math.min(#all, limit or 3) do
			table.insert(out, all[index])
		end
		return out
	end
	for _, item in list do
		if item.hub then
			table.insert(if Match.hubCovers(item, gameId) then exact else hubs, item)
		elseif item.universeId == nil then
			table.insert(unknown, item)
		elseif item.universeId == gameId then
			table.insert(if item.placeId == placeId then exact else experience, item)
		end
	end
	table.sort(exact, newestFirst)
	table.sort(experience, newestFirst)
	table.sort(unknown, newestFirst)
	table.sort(hubs, newestFirst)
	local out = exact
	for _, group in { experience, unknown, hubs } do
		for _, item in group do
			table.insert(out, item)
		end
	end
	return out
end

-- Which of the place's pairings (`candidates`, from Match.candidates) to use: asked in order through `answer` (saved
-- -> probe, detail, as Control.probe returns them with a hub's statuses read by Match.hubProbe; App adds the
-- back-off), the first whose serve says it serves this place. In an unpublished place, the first that answers at all
-- (only ever behind "Connect anyway"). Returns (saved, hello) or nil, the Server card's line about the first pairing
-- that didn't fit (nil when one fits), whether Re-pair is the fix for it (not for a hub that answered), and the
-- pairing that line is about.
function Match.select(
	candidates: { Saved },
	answer: (Saved) -> (string, any),
	gameId: number,
	placeId: number
): (Saved?, Hello?, string?, boolean, Saved?)
	local problem, repair, about = nil, false, nil
	for _, saved in candidates do
		local probe, detail = answer(saved)
		local kind = if probe == "ok" then Match.classify(detail, gameId, placeId, true) else nil
		if kind == "match" or kind == "unpublished" then
			return saved, detail, nil, false
		end
		-- the first pairing's line, except that a hub that answered (why it has nothing for this place) says more
		-- than a dead tunnel or a refused token before it
		local hubAnswered = saved.hub == true and ANSWERED[probe] == true
		if problem == nil or (repair and hubAnswered) then
			local line = Match.describeRemote(saved.url, probe, detail, gameId, placeId, saved)
			if line then
				problem = line
				repair = Match.needsRepair(probe, saved)
				about = saved
			end
		end
	end
	return nil, nil, problem, repair, about
end

-- Whether a pairing's problem is fixed by pairing again: a dead tunnel, a refused token, an older serve for another
-- place. A hub that answered (granted elsewhere, nothing running, another place's serve) needs the owner, not a link.
function Match.needsRepair(probe: string, saved: Saved?): boolean
	if saved and saved.hub then
		return probe == "dead" or probe == "refused"
	end
	return true
end

-- After a serve answered for the pairing at `url`: its entry with what the hello says filled in (Match.fillSaved).
-- An entry that now names a place drops an older entry for that same place (this one answers). Returns (list, changed).
function Match.learn(list: { Saved }, url: string, hello: Hello): ({ Saved }, boolean)
	for _, item in list do
		if item.url == url then
			local filled, changed = Match.fillSaved(item, hello)
			if not changed then
				return list, false
			end
			filled.pairedAt = item.pairedAt
			return Match.upsert(Match.remove(list, url), filled), true
		end
	end
	return list, false
end

-- Older settings to move into the store: { [setting name] = value }. 0.7.1 kept one pairing for all places
-- (TypeTorch_remote); unreleased builds one per experience (TypeTorch_remote_<universeId>) or for unpublished places
-- (TypeTorch_remote_local). Their entries are added unless the store has that url (or that place) already. Returns
-- (list, the setting names to clear).
function Match.migrate(list: { Saved }, older: { [string]: any }): ({ Saved }, { string })
	local out = list
	local clear = {}
	local names = {}
	for name in older do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local saved = Match.parseSaved(older[name])
		if saved then
			local known = false
			for _, item in out do
				if item.url == saved.url or samePlace(item, saved) then
					known = true
				end
			end
			if not known then
				saved.pairedAt = 0
				out = Match.upsert(out, saved)
			end
			table.insert(clear, name)
		end
	end
	return out, clear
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
	if ANSWERED[probe] then
		return 0, if matched then 0 else Match.REMOTE_RECHECK
	end
	return failures + 1, Match.remoteDelay(failures + 1)
end

local function placeText(hello: Hello): string
	local universe = if positive(hello.universeId) then tostring(hello.universeId) else "?"
	local place = if positive(hello.placeId) then tostring(hello.placeId) else "?"
	return `{hello.project or "a project"} (experience {universe}, place {place})`
end

local function hostOf(url: string): string
	return string.match(url, "^%a+://([^/]+)") or url
end

-- The Server card's line about a paired remote. `probe`: "dead" (no answer, or not a serve: a quick tunnel whose serve
-- restarted answers with Cloudflare's error page), "refused" (a serve that turned the pairing down), a hub's
-- "denied" / "notRunning" / "ambiguous" (Match.hubProbe), or "ok" with its hello. `saved`: the pairing (a hub's names
-- its device). Returns nil when the remote is the one in use (or nothing needs saying).
function Match.describeRemote(
	url: string,
	probe: string,
	detail: any,
	gameId: number,
	placeId: number,
	saved: Saved?
): string?
	local host = hostOf(url)
	local where = `experience {gameId}, place {placeId}`
	if probe == "denied" then
		local device = if saved and saved.device then saved.device.label else "<device>"
		return `This Studio isn't allowed to use this place ({where}) on {host}: on the owner's PC run \`typetorch serve devices grant {device} <project>\` (<project>: the game's typetorch.json name or {gameId}/{placeId}; the list replaces the device's grant, so name every project it keeps, or all).`
	end
	if probe == "notRunning" then
		if gameId == 0 then
			return `No serve running on {host} for the projects this Studio may use: start \`typetorch serve --remote\` in a game's repo on that PC (or publish this place).`
		end
		return `No serve running for this place ({where}) on {host}: start \`typetorch serve --remote\` in its repo on that PC.`
	end
	if probe == "ambiguous" then
		if gameId == 0 then
			return `Several projects this Studio may use run on {host}: publish this place, or open a published one, so the hub can pick one.`
		end
		return `{host} can't tell which serve this place wants ({tostring(detail)}): update the TypeTorch Studio plugin.`
	end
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
	if saved and saved.hub then
		-- the hub answered with its experience's only serve, for another place: this place's isn't running
		return `No serve running for this place ({where}) on {host} ({placeText(hello)} runs there): start \`typetorch serve --remote\` in this place's repo on that PC.`
	end
	return `That serve is for {placeText(hello)}; this place is {placeId} (experience {gameId}). Re-pair with this project's link, or use this computer's serve.`
end

-- The Server card's line about a hub pairing: the hub's name for this Studio (what the owner's `typetorch serve
-- devices` shows) and the running projects it may use. nil for an older serve's pairing.
function Match.describeHub(saved: Saved?): string?
	if not saved or not saved.hub then
		return nil
	end
	local who = if saved.device then `this Studio is {saved.device.label}` else "this Studio is paired"
	local names = {}
	for _, ref in saved.projects or {} do
		table.insert(names, `{ref.project} ({ref.universeId}/{ref.placeId})`)
	end
	local projects = if #names > 0 then table.concat(names, ", ") else "none running"
	return `One pairing for every project on {hostOf(saved.url)} ({who}). Running projects it may use: {projects}.`
end

return Match
