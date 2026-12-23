-- Which version of a map to build, from the map files that exist.

local Versions = {}

local MOST_DIGITS = 6 -- longer numbers are dates, and not exact in Lua

---The newest version among map files, 0 without any.
---@param files string[]
---@param base string File name of the map without a version, "my_map".
---@return integer
function Versions.newest(files, base)
	local newest = 0
	for _, path in ipairs(files) do
		local name, number = path:lower():match("([^/\\]+)_(%d+)%.sd[z7]$")
		if name == base and #number <= MOST_DIGITS then
			newest = math.max(newest, tonumber(number) --[[@as integer]])
		end
	end
	return newest
end

---A project builds over its own newest file, but never over one from anywhere else.
---@param newest integer
---@param isOwn boolean The project has written the newest file.
---@return integer version
---@return boolean replaces
function Versions.next(newest, isOwn)
	if newest > 0 and isOwn then
		return newest, true
	end
	return newest + 1, false
end

return Versions
