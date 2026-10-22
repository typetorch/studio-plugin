--!strict
-- TypeTorch Studio plugin: attaches Studio to `typetorch serve` by itself and keeps it synced (see README.md).
-- A copy of this plugin saved into a place (e.g. dropped into Workspace) runs as a game Script with no `plugin`: it
-- must do nothing there, or App.start errors on plugin.Unloading.
if (plugin :: Plugin?) == nil then
	warn(`{script.Parent:GetFullName()} is a copy of the TypeTorch Studio plugin inside the place; it does nothing here, delete it`)
	return
end

local App = require(script.Parent.TypeTorch.App)

App.start(plugin)
