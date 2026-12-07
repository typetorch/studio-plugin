--!strict
-- HTTP calls to `typetorch serve`'s control API (cli src/serve/protocol.ts). Every request carries X-TypeTorch: 1.
-- An endpoint is a local port, or a remote serve (`serve --remote` behind a tunnel): its URL and this Studio's device
-- token, sent as `Authorization: Bearer`. Discovery (App.luau) asks the paired remote (Control.probe) and this
-- computer's ports (Control.discoverLocal), and Match.luau decides which one fits the open place.
-- A remote request also names the open place (`X-TypeTorch-Place: <universeId>/<placeId>`): a serve hub (one gateway
-- per PC, cli 0.16+) routes it to that place's serve; an older serve ignores it.

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Match = require(script.Parent.Match)

local Control = {}

-- Must match CONTROL_PORTS in cli src/serve/protocol.ts.
Control.PORTS = { 34880, 34881, 34882, 34883, 34884, 34885, 34886, 34887 }
Control.HOST = "localhost"

-- Studio asks for HTTP permission once per host:port, so discovery never probes the whole range at once: see
-- Control.discover. Ports where a serve has answered are remembered in this plugin setting (they already have
-- permission). App sets Control.settings to the plugin.
Control.settings = nil :: Plugin?
local KNOWN_PORTS_SETTING = "TypeTorchKnownPorts"

-- `hub`: the pairing is a serve hub's (Match.parseHub): Rojo's address names the place.
export type Remote = { url: string, token: string, hub: boolean? }
export type Endpoint = number | Remote

-- Set by App from the plugin's settings (the panel's Server card): the pairing this place considers. It is used only
-- once its hello matches the place (Match.luau); the bridge (serveBridge) accepts any saved pairing.
Control.remote = nil :: Remote?
-- The saved pairing at a url (App), for the bridge: the Play client may use another one than this DataModel picked.
Control.remoteAt = nil :: ((url: any) -> Remote?)?

export type Hello = {
	app: string,
	api: number,
	project: string,
	universeId: number,
	placeId: number,
	rojoPort: number,
	projectFile: string,
	pid: number,
	startedAt: string,
}

-- `https://host/` -> `https://host`
function Control.trimUrl(url: string): string
	url = string.gsub(url, "^%s+", "")
	url = string.gsub(url, "[%s/]+$", "")
	return url
end

-- The open place for a remote's `X-TypeTorch-Place` header (nil in an unpublished place).
function Control.placeHeader(): string?
	return Match.placeHeader(game.GameId, game.PlaceId)
end

-- Where Rojo answers for an endpoint: the local port, or the remote gateway's token path (a hub's names the place).
function Control.rojoUrl(endpoint: Endpoint, hello: Hello): string
	if type(endpoint) == "table" then
		return Match.rojoAddress(endpoint.url, endpoint.token, endpoint.hub, game.GameId, game.PlaceId)
	end
	return `http://{Control.HOST}:{hello.rojoPort}`
end

function Control.describe(endpoint: Endpoint): string
	return if type(endpoint) == "table" then endpoint.url else `port {endpoint}`
end

-- In Play the client DataModel can't make HTTP requests (only the game server can), so the server DataModel's copy
-- of the plugin relays them through a RemoteFunction. Calls carry a key from the plugin settings, which game scripts
-- can't read.
local BRIDGE_NAME = "TypeTorchPluginBridge"
Control.bridgeKey = nil :: (() -> string?)?
Control.viaBridge = false

-- The server side: relays the client copy's requests to serve's control API.
function Control.serveBridge(key: string)
	local bridge = Instance.new("RemoteFunction")
	bridge.Name = BRIDGE_NAME
	bridge.Archivable = false
	bridge.OnServerInvoke = function(_player, sentKey, endpoint, method, path, body)
		if sentKey == key and method == "LOGS" then
			-- The Claude window's "Server logs" in the Play client: this (the playtest server's) log history.
			return true, Control.logHistory()
		end
		if sentKey ~= key or type(method) ~= "string" or type(path) ~= "string" or string.sub(path, 1, 4) ~= "/tt/" then
			return false, "refused"
		end
		if type(endpoint) == "table" then
			endpoint = if Control.remoteAt then Control.remoteAt(endpoint.url) else nil
			if not endpoint then
				return false, "refused"
			end
		elseif not table.find(Control.PORTS, endpoint) then
			return false, "refused"
		end
		return Control.request(endpoint, method, path, body)
	end
	bridge.Parent = ReplicatedStorage
end

local function bridged(endpoint: Endpoint, method: string, path: string, body: any?): (boolean, any, string?, number?)
	local bridge = ReplicatedStorage:FindFirstChild(BRIDGE_NAME)
	if not bridge then
		return false, "waiting for the playtest server"
	end
	-- only the url: the server's copy has the token
	local target = if type(endpoint) == "table" then { url = endpoint.url } else endpoint
	local ok, success, result, failure, status =
		pcall(bridge.InvokeServer, bridge, Control.bridgeKey and Control.bridgeKey(), target, method, path, body)
	if not ok then
		return false, tostring(success)
	end
	return success == true,
		result,
		if type(failure) == "string" then failure else nil,
		if type(status) == "number" then status else nil
end

-- One request; returns (ok, decoded body or error text, failure, HTTP status). Never throws. `failure` says why it
-- failed: "noAnswer" (no HTTP answer at all), "badResponse" (an answer that isn't JSON: not a serve, or a dead quick
-- tunnel's error page) or "http" (a serve's or hub's JSON error, with its status: a hub's 403/404/409, Match.hubProbe).
function Control.request(endpoint: Endpoint, method: string, path: string, body: any?): (boolean, any, string?, number?)
	if Control.viaBridge then
		local ok, result, failure, status = bridged(endpoint, method, path, body)
		return ok, result, if ok then nil else failure or "noAnswer", status
	end
	local headers = { ["X-TypeTorch"] = "1", ["Content-Type"] = "application/json" }
	local url
	if type(endpoint) == "table" then
		url = endpoint.url .. path
		headers.Authorization = `Bearer {endpoint.token}`
		headers["X-TypeTorch-Place"] = Control.placeHeader()
	else
		url = `http://{Control.HOST}:{endpoint}{path}`
	end
	local ok, response = pcall(HttpService.RequestAsync, HttpService, {
		Url = url,
		Method = method,
		Headers = headers,
		Body = if body ~= nil then HttpService:JSONEncode(body) else nil,
	})
	if not ok then
		return false, tostring(response), "noAnswer"
	end
	local decoded
	local decodedOk = pcall(function()
		decoded = HttpService:JSONDecode(response.Body)
	end)
	if not decodedOk then
		return false,
			`bad response from {Control.describe(endpoint)} (HTTP {response.StatusCode})`,
			"badResponse",
			response.StatusCode
	end
	if not response.Success then
		return false,
			if type(decoded) == "table" and decoded.error then decoded.error else `HTTP {response.StatusCode}`,
			"http",
			response.StatusCode
	end
	return true, decoded, nil, response.StatusCode
end

-- The playtest server's log history, from the Play client (through the bridge). Returns (ok, text or error text).
function Control.serverLogs(): (boolean, any)
	return bridged(0, "LOGS", "", nil)
end

-- "My logs" / "Server logs" for the Claude window: about 64 KB, newest lines kept (framework devtools/claude-tools.ts
-- LOG_ATTACH_BYTES and formatLogHistory).
local LOG_ATTACH_BYTES = 64 * 1024
local LOG_KINDS = {
	[Enum.MessageType.MessageOutput] = "print",
	[Enum.MessageType.MessageInfo] = "info",
	[Enum.MessageType.MessageWarning] = "warn",
	[Enum.MessageType.MessageError] = "error",
}

-- This DataModel's log history as text, one `[HH:MM:SS] kind text` line each (UTC), oldest first, keeping the newest
-- lines that fit; a first line says how many older lines were dropped.
function Control.logHistory(): string
	local entries = game:GetService("LogService"):GetLogHistory()
	local lines = {}
	local bytes = 0
	local dropped = 0
	for index = #entries, 1, -1 do
		local entry = entries[index]
		local text = string.gsub(string.gsub(entry.message, "[\r\n]+", " "), "\0", "")
		local line = `[{os.date("!%H:%M:%S", math.floor(entry.timestamp))}] {LOG_KINDS[entry.messageType] or "print"} {text}`
		if bytes + #line + 1 > LOG_ATTACH_BYTES - 64 then
			dropped = index
			break
		end
		table.insert(lines, line)
		bytes += #line + 1
	end
	local ordered = {}
	if dropped > 0 then
		table.insert(ordered, `({dropped} older lines dropped)`)
	end
	for index = #lines, 1, -1 do
		table.insert(ordered, lines[index])
	end
	return table.concat(ordered, "\n")
end

-- serve's Claude event stream (`/tt/claude/stream`, a WebSocket): its URL and headers for an endpoint. A remote serve
-- knows the device's user from its token; locally the user is named in the URL.
function Control.streamTarget(endpoint: Endpoint, userId: number): (string, { [string]: string })
	local headers = { ["X-TypeTorch"] = "1" }
	if type(endpoint) == "table" then
		headers.Authorization = `Bearer {endpoint.token}`
		headers["X-TypeTorch-Place"] = Control.placeHeader()
		local url = string.gsub(endpoint.url, "^http", "ws")
		return `{url}/tt/claude/stream`, headers
	end
	return `ws://{Control.HOST}:{endpoint}/tt/claude/stream?user={userId}`, headers
end

-- Trades a pairing code from `typetorch serve pair` for a device token. `userId`: this Studio's Roblox user, whose
-- prompts the Claude window sends. Returns (ok, token or error text, the device's grant: a hub's answer only).
function Control.pair(url: string, code: string, name: string, userId: number?): (boolean, string, Match.Grant?)
	local ok, response = pcall(HttpService.RequestAsync, HttpService, {
		Url = `{Control.trimUrl(url)}/tt/pair`,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = HttpService:JSONEncode({ code = code, name = name, userId = if userId and userId > 0 then userId else nil }),
	})
	if not ok then
		return false, tostring(response)
	end
	local decoded
	pcall(function()
		decoded = HttpService:JSONDecode(response.Body)
	end)
	if type(decoded) ~= "table" then
		return false, `{url} isn't a typetorch serve --remote (HTTP {response.StatusCode})`
	end
	if not response.Success or type(decoded.token) ~= "string" then
		return false, decoded.error or `HTTP {response.StatusCode}`
	end
	return true, decoded.token, Match.parseGrant(decoded.grant)
end

-- Asks a remote whether it is a serve hub (`GET /tt/hub`): (true, Match.HubInfo: its name for this device and the
-- running projects this device may use), (false, nil) when something answered that isn't a hub (an older serve), or
-- (false, error text) when nothing did.
function Control.hubInfo(remote: Remote): (boolean, any)
	local ok, answer, failure = Control.request(remote, "GET", "/tt/hub")
	local info = if ok then Match.parseHub(answer) else nil
	if info then
		return true, info
	end
	return false, if ok or failure == "http" then nil else answer or "no answer"
end

local function knownPorts(): { [number]: boolean }
	local known = {}
	local ok, saved = pcall(function()
		return Control.settings and Control.settings:GetSetting(KNOWN_PORTS_SETTING)
	end)
	if ok and type(saved) == "table" then
		for _, port in saved do
			if type(port) == "number" then
				known[port] = true
			end
		end
	end
	return known
end

local function rememberPort(known: { [number]: boolean }, port: number)
	if known[port] then
		return
	end
	known[port] = true
	local list = {}
	for _, p in Control.PORTS do
		if known[p] then
			table.insert(list, p)
		end
	end
	pcall(function()
		if Control.settings then
			Control.settings:SetSetting(KNOWN_PORTS_SETTING, list)
		end
	end)
end

local function isServe(ok: boolean, hello: any): boolean
	return ok and type(hello) == "table" and hello.app == "typetorch-serve"
end

-- Asks one endpoint who it is. Returns ("ok", hello), ("dead", error text) when nothing answers or what answers isn't
-- a serve (a quick tunnel whose serve restarted answers with Cloudflare's error page), or ("refused", error text,
-- HTTP status) when a serve or hub answers with an error (e.g. it doesn't know this Studio's token any more; a hub's
-- 403/404/409 are read by Match.hubProbe).
function Control.probe(endpoint: Endpoint): (string, any, number?)
	local ok, hello, failure, status = Control.request(endpoint, "GET", "/tt/hello")
	if isServe(ok, hello) then
		return "ok", hello
	end
	if ok then
		return "dead", "not a typetorch serve"
	end
	return if failure == "http" then "refused" else "dead", hello, status
end

-- Finds the serves on this computer. serve takes the first free control port, so the ports are probed in order, one
-- at a time: the first port, each port after one that answered, and any port a serve answered on before. It stops at
-- the serve for this very place (`gameId` and `placeId`; an unpublished place, 0: never). With one serve running,
-- Studio asks for HTTP permission once (its port), not once per port of the range. `knownOnly` (a remote answers for
-- this place): only ports a serve answered on before, so a Studio that only uses a remote gets no new permission prompt.
function Control.discoverLocal(gameId: number, placeId: number, knownOnly: boolean?): { { port: Endpoint, hello: Hello } }
	local known = knownPorts()
	local found = {}
	local previousAnswered = not knownOnly
	for _, port in Control.PORTS do
		if not previousAnswered and not known[port] then
			continue
		end
		local ok, hello = Control.request(port, "GET", "/tt/hello")
		previousAnswered = isServe(ok, hello) and not knownOnly
		if isServe(ok, hello) then
			rememberPort(known, port)
			table.insert(found, { port = port, hello = hello })
			local helloPlace = if type(hello.placeId) == "number" and hello.placeId > 0 then hello.placeId else nil
			if gameId ~= 0 and hello.universeId == gameId and (helloPlace == nil or helloPlace == placeId) then
				break
			end
		end
	end
	return found
end

return Control
