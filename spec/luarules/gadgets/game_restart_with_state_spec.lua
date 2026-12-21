---@diagnostic disable: undefined-field
describe("game_restart_with_state teamResources persistence", function()
	it("saves and restores metal and energy including team 0", function()
		local resources = {
			[0] = { metal = 420.5, energy = 1337.25 },
			[1] = { metal = 100.0, energy = 500.0 },
		}
		local restored = {}
		local sentChunks = {}
		local env = {
			gadget = {},
			gadgetHandler = {
				IsSyncedCode = function()
					return true
				end,
				RemoveCallIn = function() end,
			},
			BAR = {
				Utilities = {
					Gametype = {
						IsSinglePlayer = function()
							return true
						end,
					},
				},
			},
			CMD = {
				GUARD = 25,
				ATTACK = 20,
				REPAIR = 40,
				WAIT = 5,
				TIMEWAIT = 6,
				DEATHWAIT = 7,
				SQUADWAIT = 8,
				GATHERWAIT = 9,
				STOP = 0,
				SELFD = 65,
			},
			Game = {
				spawnWarpInFrame = 90,
			},
			UnitDefs = {},
			Spring = {
				GetGameFrame = function()
					return 100
				end,
				GetPlayerInfo = function()
					return "player", true, false
				end,
				GetTeamList = function()
					return { 0, 1 }
				end,
				GetTeamResources = function(teamID, resType)
					local row = resources[teamID]
					if not row then
						return nil
					end
					return resType == "metal" and row.metal or row.energy
				end,
				SetTeamResource = function(teamID, resType, amount)
					restored[teamID] = restored[teamID] or {}
					restored[teamID][resType] = amount
				end,
				GetAllUnits = function()
					return {}
				end,
				Echo = function() end,
			},
			SendToUnsynced = function(tag, chunk)
				if tag == "rws_chunk" then
					sentChunks[#sentChunks + 1] = chunk
				end
			end,
		}
		setmetatable(env, { __index = _G })
		local chunk = assert(loadfile("luarules/gadgets/game_restart_with_state.lua"))
		setfenv(chunk, env)
		chunk()

		env.gadget:RecvLuaMsg("restart_with_state", 0)
		assert.is_true(#sentChunks >= 1)
		local payload = table.concat(sentChunks)

		env.gadget:RecvLuaMsg("rws_restore_begin", 0)
		env.gadget:RecvLuaMsg("rws_restore_chunk:" .. payload, 0)
		env.gadget:RecvLuaMsg("rws_restore_commit", 0)
		env.gadget:GameFrame(100)

		assert.are.equal(420.5, restored[0].m)
		assert.are.equal(1337.25, restored[0].e)
		assert.are.equal(100.0, restored[1].m)
		assert.are.equal(500.0, restored[1].e)
	end)

	it("preserves real transport cargo while skipping script-attached sub-units like corvacct", function()
		local created = {}
		local orders = {}
		local setExp = {}
		local sentChunks = {}
		local currentFrame = 100
		local swappedConID = 500
		local env = {
			gadget = {},
			gadgetHandler = {
				IsSyncedCode = function()
					return true
				end,
				RemoveCallIn = function() end,
			},
			BAR = {
				Utilities = {
					Gametype = {
						IsSinglePlayer = function()
							return true
						end,
					},
				},
			},
			CMD = {
				GUARD = 25,
				ATTACK = 20,
				REPAIR = 40,
				PATROL = 15,
				WAIT = 5,
				TIMEWAIT = 6,
				DEATHWAIT = 7,
				SQUADWAIT = 8,
				GATHERWAIT = 9,
				STOP = 0,
				SELFD = 65,
				ONOFF = 85,
				OPT_SHIFT = 32,
			},
			Game = {
				spawnWarpInFrame = 90,
			},
			UnitDefs = {
				[1] = { name = "armatlas", isFactory = false, isTransport = true, transportCapacity = 1, canFly = true },
				[2] = { name = "armpw", isFactory = false },
				[3] = { name = "corvac", isFactory = false, customParams = { attached_con_turret = "corvacct" } },
				[4] = { name = "corvacct", isFactory = false },
				[5] = {
					name = "legmohocon",
					isFactory = false,
					customParams = {
						attached_con_turret = "legmohoconct",
						attached_con_turret_mex = "legmohoconin",
					},
				},
				[6] = { name = "legmohoconct", isFactory = false },
				[7] = { name = "legmohoconin", isFactory = false },
			},
			UnitDefNames = {
				legmohoconct = { id = 6 },
			},
			Spring = {
				GetGameFrame = function()
					return currentFrame
				end,
				GetPlayerInfo = function()
					return "player", true, false
				end,
				GetTeamList = function()
					return { 0 }
				end,
				GetTeamResources = function()
					return 100
				end,
				SetTeamResource = function() end,
				GetAllUnits = function()
					if currentFrame >= 103 then
						return { swappedConID }
					end
					return { 10, 11, 20, 21, 30, 31 }
				end,
				GetUnitsInCylinder = function()
					return { swappedConID }
				end,
				GetUnitDefID = function(uID)
					local defs = { [10] = 1, [11] = 2, [20] = 3, [21] = 4, [30] = 6, [31] = 7, [swappedConID] = 6 }
					return defs[uID]
				end,
				GetUnitPosition = function(uID)
					if uID == 10 then
						return 512, 80, 768
					elseif uID == 20 then
						return 200, 10, 300
					elseif uID == 30 or uID == swappedConID then
						return 400, 10, 600
					end
					return 0, 0, 0
				end,
				GetUnitTransporter = function(uID)
					if uID == 11 then
						return 10
					elseif uID == 21 then
						return 20
					elseif uID == 31 then
						return 30
					end
					return nil
				end,
				GetGroundHeight = function()
					return 10
				end,
				GetUnitHealth = function()
					return 100, 100, 0, 0, 1
				end,
				GetUnitTeam = function()
					return 0
				end,
				GetUnitHeading = function()
					return 0
				end,
				GetUnitBuildFacing = function()
					return 0
				end,
				GetUnitExperience = function(uID)
					return uID == 30 and 0.75 or 0
				end,
				GetUnitStates = function(uID)
					if uID == 30 then
						return { active = false }
					end
					return {}
				end,
				GetUnitRulesParam = function(uID, key)
					if uID == 30 and key == "pairedUnitID" then
						return 31
					end
					return nil
				end,
				SetUnitRulesParam = function() end,
				GetUnitCommands = function(uID)
					if uID == 30 then
						return { { id = 15, params = { 410, 10, 610 }, options = { coded = 0 } } }
					elseif uID == 20 then
						return { { id = 25, params = { 30 }, options = { coded = 0 } } }
					end
					return {}
				end,
				DestroyUnit = function() end,
				CreateUnit = function(defID, x, y, z)
					created[#created + 1] = { defID = defID, x = x, y = y, z = z }
					return 100 + #created
				end,
				SetUnitHeadingAndUpDir = function() end,
				SetUnitHealth = function() end,
				SetUnitExperience = function(uID, exp)
					setExp[uID] = exp
				end,
				GiveOrderToUnit = function(uID, cmdID, params)
					orders[#orders + 1] = { uID = uID, cmdID = cmdID, params = params }
				end,
				Echo = function() end,
			},
			SendToUnsynced = function(tag, chunk)
				if tag == "rws_chunk" then
					sentChunks[#sentChunks + 1] = chunk
				end
			end,
		}
		setmetatable(env, { __index = _G })
		local chunk = assert(loadfile("luarules/gadgets/game_restart_with_state.lua"))
		setfenv(chunk, env)
		chunk()

		env.gadget:RecvLuaMsg("restart_with_state", 0)
		local payload = table.concat(sentChunks)
		env.gadget:RecvLuaMsg("rws_restore_begin", 0)
		env.gadget:RecvLuaMsg("rws_restore_chunk:" .. payload, 0)
		env.gadget:RecvLuaMsg("rws_restore_commit", 0)
		env.gadget:GameFrame(100)

		-- armatlas (1), armpw cargo (2) at transport pos, corvac (3), and combined legmohocon (5);
		-- attached corvacct (4) and legmohoconin (7) must be skipped.
		assert.are.equal(4, #created)
		assert.are.equal(1, created[1].defID)
		assert.are.equal(2, created[2].defID)
		assert.are.equal(512, created[2].x)
		assert.are.equal(768, created[2].z)
		assert.are.equal(3, created[3].defID)
		assert.are.equal(5, created[4].defID)

		-- Advance past the unit_attached_con_turret_mex swap frame so deferred state/orders run.
		currentFrame = 103
		env.gadget:GameFrame(103)

		assert.are.equal(0.75, setExp[swappedConID])
		local sawOff, sawPatrol, sawRemappedGuard = false, false, false
		for _, o in ipairs(orders) do
			if o.uID == swappedConID and o.cmdID == 85 and o.params[1] == 0 then
				sawOff = true
			elseif o.uID == swappedConID and o.cmdID == 15 then
				sawPatrol = true
			elseif o.uID == 103 and o.cmdID == 25 and o.params[1] == swappedConID then
				sawRemappedGuard = true
			end
		end
		assert.is_true(sawOff)
		assert.is_true(sawPatrol)
		assert.is_true(sawRemappedGuard)
	end)
end)
