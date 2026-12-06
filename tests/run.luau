-- The plugin's tests, in Lune (https://lune-org.github.io): `lune run tests/run` from the repo root (`npm test`).
-- Runs the pure-logic specs, then compiles every plugin source file, since nothing else parses the Roblox-only
-- files (App, Control, Panel...) before Studio loads them.

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local failed = 0

print("== tests/match.spec.luau")
failed += require("./match.spec")

print("\n== tests/hub.spec.luau")
failed += require("./hub.spec")

print("\n== syntax check")
local function check(dir: string)
	for _, name in fs.readDir(dir) do
		local path = `{dir}/{name}`
		if fs.isDir(path) then
			check(path)
		elseif string.match(name, "%.luau$") then
			local ok, err = pcall(luau.compile, fs.readFile(path))
			if ok then
				print(`ok   {path}`)
			else
				failed += 1
				print(`FAIL {path}\n     {err}`)
			end
		end
	end
end
check("src")

if failed > 0 then
	print(`\n{failed} failed`)
	process.exit(1)
end
print("\nall passed")
