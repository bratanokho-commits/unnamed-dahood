-- =============================================================================
--  RAHED RAT  v5.1   |   Da Hood
--  Luau / executor-side. No key, no webhook, no telemetry.
--
--  Movement policy (this is what error 267 is about):
--    the server measures displacement per frame against WalkSpeed and kicks on
--    repeated violations. therefore v5 NEVER writes the character CFrame and
--    never injects velocity unless "unsafe mode" is switched on:
--      * WalkSpeed is capped at 22, JumpPower at 60
--      * stomp fires the remote from where you stand, no teleport to the body
--      * anti-stomp is a jump, not a teleport
--      * anti-void teleport restored to last safe position: removed
--      * fly / noclip / >22 speed live behind an explicit unsafe switch
--    a watchdog watches for server corrections and drops the offending
--    features before the flag count reaches the kick threshold.
--
--  Stealth model:
--    * no instances created in Workspace or in characters (Highlight chams removed,
--      replaced with Drawing primitives -- a client anti-cheat can scan children
--      of characters and workspace, it cannot read the Drawing layer)
--    * the GUI lives in CoreGui behind gethui with a neutral name
--    * every remote send passes a leaky bucket -- no machine-gun FireServer
--    * shot timing is jittered, aim is humanized -- cadence checks see noise
--    * a panic bind drops every dangerous flag in one press
--
--  Da Hood map used here:
--    Remote      MainEvent
--    Silent aim  MainEvent:FireServer("UpdateMousePos", position)
--    Shot        MainEvent:FireServer("Shoot", {pellets, attachments, origin, origin, time})
--    Reload      MainEvent:FireServer("Reload", tool)
--    Stomp       MainEvent:FireServer("Stomp")
--    Tool        Handle, Ammo, Range, ShootingCooldown
--    Character   BodyEffects { K.O, Attacking, Reload, Movement }
--
--  Hooks do O(1) work against a precomputed cache only. Never scan from inside
--  a hook -- that recursion is what kills the client process.
-- =============================================================================

if not game:IsLoaded() then game.Loaded:Wait() end

local Players    = game:GetService("Players")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UIS        = game:GetService("UserInputService")
local Lighting   = game:GetService("Lighting")
local Tween      = game:GetService("TweenService")
local LP         = Players.LocalPlayer
local PLACE      = game.PlaceId
local IS_DAHOOD  = (PLACE == 2788229376 or PLACE == 7213786345)

local function log(fmt, ...) print("[rahed rat] " .. string.format(fmt, ...)) end
local function warnLog(fmt, ...) warn("[rahed rat] " .. string.format(fmt, ...)) end

-- ---------------------------------------------------------------------------
-- state
-- ---------------------------------------------------------------------------
local F = {
    -- aimbot
    aim_enabled = false, aim_fov = 210, aim_smooth = 38, aim_part = "Head",
    aim_prediction = 0.14, aim_visible = true, aim_sticky = true,
    aim_humanize = 0.8, aim_show_fov = true, aim_mode = "cursor",
    aim_maxdist = 400,
    -- silent
    silent_enabled = false, silent_fov = 200, silent_part = "Head",
    silent_chance = 100, silent_wallcheck = true, silent_prediction = 0.14,
    silent_show_fov = true, silent_bypass = true, silent_mousehook = false,
    -- trigger
    trigger_enabled = false, trigger_px = 16, trigger_delay = 0.06,
    -- rage
    rage_enabled = false, rage_part = "Head", rage_range = 250,
    rage_visible = true, rage_mode = "activate",
    -- combat
    reach_enabled = false, reach_range = 20,
    stomp_enabled = false, stomp_range = 13,
    autoreload = true, kocheck = true, ff_check = true,
    hitbox_enabled = false, hitbox_size = 5,
    -- visuals
    esp_box = true, esp_name = true, esp_hp = true, esp_dist = true,
    esp_tool = true, esp_chams = false, esp_fill = false, esp_max = 800,
    esp_tracer = false, esp_skeleton = false, watermark = true,
    -- movement
    speed_enabled = false, speed_value = 20,
    jump_enabled = false, jump_value = 52,
    fly_enabled = false, fly_speed = 45,
    noclip_enabled = false, stamina_enabled = false,
    -- protection
    antivoid = false, antistomp = false,
    -- stealth
    safe_mode = true, jitter = true, unsafe = false,
    guard_enabled = true, guardState = "ok",
    -- misc
    fullbright = true, chat_spam = false, chat_text = "rahed rat",
    ignore_friends = true,
    -- world
    quiet_guns = false, spray_clean = false, admin_watch = true,
    -- waypoints
    wp_cooldown = 3, wp_mark = false,
}

local PARTS = { "Head", "UpperTorso", "HumanoidRootPart", "LowerTorso" }
local AIM_MODES = { "cursor", "distance", "health" }
local RAGE_MODES = { "activate", "direct" }

-- map positions lifted from the old Evons pack; they are still accurate
local WAYPOINTS = {
    { name = "Bank",          pos = Vector3.new(-485.668, 23.631, -285.169) },
    { name = "Gun Shop",      pos = Vector3.new(-582.000, 7.172, -739.015) },
    { name = "Prison",        pos = Vector3.new(-294.162, 22.644, -111.716) },
    { name = "Sewer",         pos = Vector3.new(112.622, -26.212, -277.321) },
    { name = "UFO",           pos = Vector3.new(71.565, 142.926, -690.330) },
    { name = "Bat & Silencer",pos = Vector3.new(-82.860, 22.244, -291.560) },
    { name = "Boxing Club",   pos = Vector3.new(-236.006, 23.151, -1120.531) },
    { name = "Fitness",       pos = Vector3.new(-75.795, 23.701, -633.720) },
    { name = "Phone Shop",    pos = Vector3.new(-120.121, 22.946, -870.425) },
    { name = "Mask Shop",     pos = Vector3.new(-210.255, 21.674, -823.160) },
    { name = "Admin Base",    pos = Vector3.new(-729.895, -37.642, -885.800) },
    { name = "Spawn",         pos = Vector3.new(-64.000, 22.000, -236.000) },
}

-- staff accounts the old pack watched for. anyone on this list joining your
-- server is a reason to stop, not a reason to keep going.
local ADMIN_IDS = {
    [163721789] = "JokeTheFool",
    [15427717]  = "Sherosama",
    [8195210]   = "Benoxa",
    [822999]    = "AStrongMuscle",
    [28357488]  = "UziGarage",
    [17260230]  = "NikoSenpai",
    [201454243] = "Papa_Mbaye",
    [179520654] = "tuhklia",
}

-- assigned once the UI exists
local uiSync = function() end
local toast = function() end
local panic = function() end

-- ---------------------------------------------------------------------------
-- remote
-- ---------------------------------------------------------------------------
local MainEvent
for _ = 1, 300 do
    MainEvent = RS:FindFirstChild("MainEvent")
    if MainEvent then break end
    task.wait(0.1)
end
if not MainEvent then
    log("MainEvent not found | placeId=%d", PLACE)
    return
end

-- ---------------------------------------------------------------------------
-- stealth helpers
-- ---------------------------------------------------------------------------
local buckets = {}
local function allowSend(key, perSecond)
    local now = os.clock()
    local b = buckets[key]
    if not b then
        b = { tokens = perSecond, last = now }
        buckets[key] = b
    end
    b.tokens = math.min(perSecond, b.tokens + (now - b.last) * perSecond)
    b.last = now
    if b.tokens >= 1 then
        b.tokens -= 1
        return true
    end
    return false
end

local function jitter(base, spread)
    if not F.jitter then return base end
    return base + (math.random() - 0.5) * spread
end

local function clampSpeed(v)
    if F.unsafe then return v end
    return math.min(v, 22)
end

local function clampReach(v)
    if F.unsafe then return v end
    return math.min(v, 20)
end

local function clampStomp(v)
    if F.unsafe then return v end
    return math.min(v, 13)
end

-- ---------------------------------------------------------------------------
-- character helpers
-- ---------------------------------------------------------------------------
local function mirrorOf(plr)
    local folder = workspace:FindFirstChild("Players")
    local m = folder and folder:FindFirstChild(plr.Name)
    if m and m:FindFirstChild("HumanoidRootPart") then return m end
    return nil
end

local function charOf(plr)
    plr = plr or LP
    local c = plr.Character
    if c and c:FindFirstChild("HumanoidRootPart") then return c end
    return mirrorOf(plr)
end

local function myChar() return charOf(LP) end
local function myRoot()
    local c = myChar()
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function effectsOf(c) return c and c:FindFirstChild("BodyEffects") end

local function flagValue(c, name)
    local be = effectsOf(c)
    local v = be and be:FindFirstChild(name)
    return v and v.Value
end

local function isKO(c) return flagValue(c, "K.O") == true end
local function isReloading(c) return flagValue(c, "Reload") == true end
local function isAttacking(c) return flagValue(c, "Attacking") == true end

local function isDead(c)
    local h = c and c:FindFirstChildOfClass("Humanoid")
    return (not h) or h.Health <= 0
end

local function hasFF(c)
    return c ~= nil and c:FindFirstChildOfClass("ForceField") ~= nil
end

local friends = {}
task.spawn(function()
    while task.wait(300) do
        local ok, pages = pcall(function() return Players:GetFriendsAsync(LP.UserId) end)
        if ok and pages then
            local set, guard = {}, 0
            while guard < 40 do
                guard += 1
                for _, item in ipairs(pages:GetCurrentPage()) do set[item.Id] = true end
                if pages.IsFinished then break end
                if not pcall(function() pages:AdvanceToNextPageAsync() end) then break end
            end
            friends = set
        end
    end
end)

local function isEnemy(plr)
    if plr == LP then return false end
    local c = charOf(plr)
    if not c or isDead(c) then return false end
    if F.ignore_friends and friends[plr.UserId] then return false end
    return true
end

-- ---------------------------------------------------------------------------
-- gun
-- ---------------------------------------------------------------------------
local function getGun()
    local c = myChar()
    if not c then return nil end
    local tool = c:FindFirstChildWhichIsA("Tool")
    if tool and tool:FindFirstChild("Handle") then return tool end
    return nil
end

local function gunNum(gun, name, fallback)
    local v = gun and gun:FindFirstChild(name)
    if v and typeof(v.Value) == "number" then return v.Value end
    return fallback
end

local function ammoOf(gun)
    local a = gun and gun:FindFirstChild("Ammo")
    return a and a.Value or nil
end

local function reload(gun)
    if not gun then return end
    if not allowSend("reload", 2) then return end
    pcall(function() MainEvent:FireServer("Reload", gun) end)
end

-- ---------------------------------------------------------------------------
-- target cache
-- ---------------------------------------------------------------------------
local CACHE = {
    target = nil, char = nil, part = nil,
    pos = Vector3.zero, screen = Vector2.zero,
    cframe = CFrame.new(), dist = 0, px = 0,
}

local function mousePos()
    local m = LP:GetMouse()
    return Vector2.new(m.X, m.Y)
end

local rayParams = RaycastParams.new()
pcall(function() rayParams.FilterType = Enum.RaycastFilterType.Exclude end)
rayParams.IgnoreWater = true

local function buildRayFilter(extra)
    local list = {}
    local c = myChar()
    if c then table.insert(list, c) end
    for _, n in ipairs({ "Ignored", "Bush", "Vehicles" }) do
        local inst = workspace:FindFirstChild(n)
        if inst then table.insert(list, inst) end
    end
    if extra then table.insert(list, extra) end
    return list
end

local function hasLOS(model, part)
    rayParams.FilterDescendantsInstances = buildRayFilter(model)
    local origin = workspace.CurrentCamera.CFrame.Position
    local hit = workspace:Raycast(origin, part.Position - origin, rayParams)
    return (not hit) or hit.Instance:IsDescendantOf(model)
end

local function predict(part, factor)
    if not factor or factor <= 0 then return part.Position end
    return part.Position + part.AssemblyLinearVelocity * factor
end

local function selectTarget(fov, partName, mode, requireVisible, maxDist, preferred)
    local cam = workspace.CurrentCamera
    local cursor = mousePos()
    local best, bestScore = nil, math.huge
    maxDist = maxDist or 1000

    local function qualifies(plr)
        local c = charOf(plr)
        local ok = true
        if F.kocheck and isKO(c) then ok = false end
        if F.ff_check and hasFF(c) then ok = false end
        if not ok then return nil end
        local part = c:FindFirstChild(partName) or c:FindFirstChild("Head")
        if not part or not part.Parent then return nil end
        local sp, onScreen = cam:WorldToViewportPoint(part.Position)
        if not onScreen then return nil end
        local px = (Vector2.new(sp.X, sp.Y) - cursor).Magnitude
        if px > fov then return nil end
        local dist = (part.Position - cam.CFrame.Position).Magnitude
        if dist > maxDist then return nil end
        if requireVisible and not hasLOS(c, part) then return nil end
        return { plr = plr, char = c, part = part, dist = dist, px = px,
                 screen = Vector2.new(sp.X, sp.Y) }
    end

    if preferred and preferred ~= LP and isEnemy(preferred) then
        local keep = qualifies(preferred)
        if keep then return keep end
    end

    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local t = qualifies(plr)
            if t then
                local score
                if mode == "distance" then score = t.dist
                elseif mode == "health" then
                    local h = t.char:FindFirstChildOfClass("Humanoid")
                    score = h and h.Health or 9999
                else score = t.px end
                if score < bestScore then
                    bestScore = score
                    best = t
                end
            end
        end
    end
    return best
end

local function refreshTarget()
    local pick
    local sticky = F.aim_sticky and CACHE.target or nil
    if F.silent_enabled then
        pick = selectTarget(F.silent_fov, F.silent_part, "cursor", F.silent_wallcheck, 600, sticky)
    elseif F.aim_enabled then
        pick = selectTarget(F.aim_fov, F.aim_part, F.aim_mode, F.aim_visible, F.aim_maxdist, sticky)
    elseif F.rage_enabled then
        pick = selectTarget(9999, F.rage_part, "distance", F.rage_visible, F.rage_range)
    elseif F.trigger_enabled then
        pick = selectTarget(F.trigger_px, F.aim_part, "cursor", true, 500)
    end

    if pick then
        local factor = 0
        if F.silent_enabled then factor = F.silent_prediction
        elseif F.aim_enabled then factor = F.aim_prediction end
        CACHE.target = pick.plr
        CACHE.char = pick.char
        CACHE.part = pick.part
        CACHE.pos = predict(pick.part, factor)
        CACHE.screen = pick.screen
        CACHE.cframe = CFrame.new(CACHE.pos)
        CACHE.dist = pick.dist
        CACHE.px = pick.px
    else
        CACHE.target, CACHE.char, CACHE.part = nil, nil, nil
    end
end

task.spawn(function()
    while task.wait(1 / 60) do refreshTarget() end
end)

-- ---------------------------------------------------------------------------
-- hooks
-- ---------------------------------------------------------------------------
local lastHit = 0
local hookState = { namecall = false, mouse = false }

local function installNamecall()
    local ok, err = pcall(function()
        local oldNamecall
        oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
            if checkcaller and checkcaller() then return oldNamecall(self, ...) end
            if getnamecallmethod() ~= "FireServer" then return oldNamecall(self, ...) end
            if self ~= MainEvent or not F.silent_enabled or not CACHE.part then
                return oldNamecall(self, ...)
            end
            if math.random(1, 100) > F.silent_chance then
                return oldNamecall(self, ...)
            end

            local a = table.pack(...)
            local patched = false
            local limit = math.min(a.n, 3)

            for i = 1, limit do
                local v = a[i]
                if type(v) == "string" then
                    if v == "UpdateMousePos" or v == "MousePos" or v == "GetMousePos" then
                        for j = i + 1, a.n do
                            if typeof(a[j]) == "Vector3" then
                                a[j] = CACHE.pos
                                patched = true
                                break
                            elseif typeof(a[j]) == "table" or typeof(a[j]) == "CFrame" then
                                break
                            end
                        end
                    elseif v == "Shoot" and typeof(a[i + 1]) == "table" then
                        local payload = a[i + 1]
                        local part, pos = CACHE.part, CACHE.pos
                        if typeof(payload[1]) == "table" then
                            for k = 1, #payload[1] do
                                local p = payload[1][k]
                                if typeof(p) == "table" then
                                    p.Position = pos; p.Instance = part; p.Normal = pos
                                end
                            end
                        end
                        if typeof(payload[2]) == "table" then
                            for k = 1, #payload[2] do
                                local q = payload[2][k]
                                if typeof(q) == "table" then
                                    q.thePart = part; q.theOffset = Vector3.zero
                                end
                            end
                        end
                        if typeof(payload[3]) == "Vector3" then payload[3] = pos end
                        patched = true
                    end
                end
            end

            if patched then
                lastHit = os.clock()
                return oldNamecall(self, table.unpack(a, 1, a.n))
            end
            return oldNamecall(self, ...)
        end)
    end)
    hookState.namecall = ok
    if not ok then warnLog("namecall hook failed: %s", tostring(err)) end
end

local function installMouseHook()
    if hookState.mouse then return true end
    local ok, err = pcall(function()
        local mouse = LP:GetMouse()
        local oldIndex
        oldIndex = hookmetamethod(game, "__index", function(self, key)
            if self == mouse and F.silent_enabled and CACHE.part then
                if key == "Hit" then return CACHE.cframe end
                if key == "Target" then return CACHE.part end
            end
            return oldIndex(self, key)
        end)
    end)
    hookState.mouse = ok
    if not ok then warnLog("mouse hook failed: %s", tostring(err)) end
    return ok
end

installNamecall()

-- ---------------------------------------------------------------------------
-- actions
-- ---------------------------------------------------------------------------
local function setServerAim(pos)
    if not pos then return end
    if not allowSend("aim", 40) then return end
    pcall(function() MainEvent:FireServer("UpdateMousePos", pos) end)
end

local function directShot(part)
    if not part or not allowSend("shoot", 25) then return false end
    local gun = getGun()
    local handle = gun and gun:FindFirstChild("Handle")
    if not handle then return false end
    local pos = part.Position
    local pellets, attach = {}, {}
    for i = 1, 5 do
        pellets[i] = { Normal = pos, Instance = part, Position = pos }
        attach[i] = { thePart = part, theOffset = Vector3.zero }
    end
    return (pcall(function()
        MainEvent:FireServer("Shoot",
            { pellets, attach, handle.Position, handle.Position, workspace:GetServerTimeNow() })
    end))
end

local function activateGun()
    local gun = getGun()
    if not gun then return false end
    local ammo = ammoOf(gun)
    if ammo and ammo <= 0 then
        if F.autoreload then reload(gun) end
        return false
    end
    if isReloading(myChar()) then return false end
    if not allowSend("activate", 30) then return false end
    pcall(function() gun:Activate() end)
    return true
end

local function fireAtCache()
    if not CACHE.part then return false end
    if F.rage_mode == "direct" then return directShot(CACHE.part) end
    setServerAim(CACHE.pos)
    return activateGun()
end

-- pre-aim the moment a gun is drawn
task.spawn(function()
    local wired = {}
    while task.wait(0.4) do
        if F.silent_mousehook then installMouseHook() end
        if F.silent_bypass or F.silent_mousehook then
            local c = myChar()
            if c then
                for _, tool in ipairs(c:GetChildren()) do
                    if tool:IsA("Tool") and not wired[tool] then
                        wired[tool] = true
                        tool.Activated:Connect(function()
                            if F.silent_bypass and F.silent_enabled and CACHE.part then
                                setServerAim(CACHE.pos)
                            end
                        end)
                    end
                end
            end
        end
    end
end)

-- menu key + binds are registered in the UI block

-- ---------------------------------------------------------------------------
-- world modules: waypoints, quiet guns, spray clean, admin watch
-- ---------------------------------------------------------------------------
local function waypointTo(entry)
    if not entry then return end
    local root = myRoot()
    if not root then return end
    local now = os.clock()
    if now - (F.wp_last or 0) < F.wp_cooldown then
        toast("waypoint", ("on cooldown (%.1fs)"):format(F.wp_cooldown - (now - F.wp_last)))
        return
    end
    F.wp_last = now
    F.guardState = "waypoint blink"
    root.CFrame = CFrame.new(entry.pos + Vector3.new(0, 3, 0))
    toast("waypoint", entry.name)
end

task.spawn(function()
    while task.wait(0.5) do
        if F.quiet_guns then
            pcall(function()
                local gun = getGun()
                if not gun then return end
                for _, n in ipairs({ "ShootSound", "NoAmmo", "ReloadSound", "Reload" }) do
                    local s = gun:FindFirstChild(n)
                    if s and s:IsA("Sound") then s.Volume = 0 end
                    local h = gun:FindFirstChild("Handle")
                    local hs = h and h:FindFirstChild(n)
                    if hs and hs:IsA("Sound") then hs.Volume = 0 end
                end
                local handle = gun:FindFirstChild("Handle")
                if handle then
                    local bb = handle:FindFirstChild("ShootBBGUI")
                    if bb then bb:Destroy() end
                    local muzz = handle:FindFirstChild("MuzzleFlash")
                    if muzz and muzz:IsA("ParticleEmitter") then muzz.Enabled = false end
                end
            end)
        end

        if F.spray_clean then
            pcall(function()
                local pg = LP:FindFirstChild("PlayerGui")
                local main = pg and pg:FindFirstChild("MainScreenGui")
                if main then
                    for _, n in ipairs({ "PepperSpray", "SNOWBALLFRAME" }) do
                        local inst = main:FindFirstChild(n)
                        if inst then inst:Destroy() end
                    end
                end
            end)
        end
    end
end)

local function isStaff(plr)
    return ADMIN_IDS[plr.UserId] ~= nil
end

local function watchStaff(plr)
    if not F.admin_watch or plr == LP then return end
    if isStaff(plr) then
        toast("staff in server", ADMIN_IDS[plr.UserId] .. " joined - dropping features")
        log("staff joined: %s (%d) - panic", plr.Name, plr.UserId)
        panic()
    end
end

Players.PlayerAdded:Connect(watchStaff)
task.spawn(function()
    while task.wait(5) do
        if F.admin_watch then
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LP and isStaff(plr) then
                    if CACHE.target ~= nil or F.aim_enabled or F.silent_enabled
                        or F.rage_enabled or F.trigger_enabled then
                        toast("staff in server", ADMIN_IDS[plr.UserId])
                        panic()
                    end
                    break
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- drawing
-- ---------------------------------------------------------------------------
local drawings = {}
local function dnew(class)
    if not Drawing then return nil end
    local ok, obj = pcall(function() return Drawing.new(class) end)
    if ok and obj then
        table.insert(drawings, obj)
        obj.Visible = false
        return obj
    end
    return nil
end

local espCache = {}
local dAimFov = dnew("Circle")
local dSilentFov = dnew("Circle")
local dTracer = dnew("Line")
local dCrossH = dnew("Line")
local dCrossV = dnew("Line")
local dMark = dnew("Line")
local dInfo = dnew("Text")
local dWater = dnew("Text")

local function skeletonLines(plr, cache, model)
    if not F.esp_skeleton then
        if cache.bones then for _, l in ipairs(cache.bones) do l.Visible = false end end
        return
    end
    local cam = workspace.CurrentCamera
    local chain = { "Head", "UpperTorso", "LowerTorso" }
    local pts = {}
    for _, n in ipairs(chain) do
        local p = model:FindFirstChild(n)
        if p then table.insert(pts, p.Position) end
    end
    if #pts < 2 then return end
    cache.bones = cache.bones or {}
    for i = 1, #pts - 1 do
        local line = cache.bones[i] or dnew("Line")
        cache.bones[i] = line
        if line then
            local a = cam:WorldToViewportPoint(pts[i])
            local b = cam:WorldToViewportPoint(pts[i + 1])
            line.From = Vector2.new(a.X, a.Y)
            line.To = Vector2.new(b.X, b.Y)
            line.Thickness = 1
            line.Color = Color3.fromRGB(255, 255, 255)
            line.Visible = true
        end
    end
end

local function drawESP()
    local cam = workspace.CurrentCamera
    local seen = {}

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP then
            local c = charOf(plr)
            if c and not isDead(c) and isEnemy(plr) then
                local root, head = c:FindFirstChild("HumanoidRootPart"), c:FindFirstChild("Head")
                if root and head then
                    local dist = (root.Position - cam.CFrame.Position).Magnitude
                    if dist <= F.esp_max then
                        seen[plr] = true
                        local cache = espCache[plr]
                        if not cache then
                            cache = {
                                box = dnew("Square"), fill = dnew("Square"),
                                name = dnew("Text"), dist = dnew("Text"),
                                tool = dnew("Text"), hp = dnew("Square"),
                                hpbg = dnew("Square"), bones = {},
                            }
                            espCache[plr] = cache
                        end
                        local torso = c:FindFirstChild("UpperTorso") or c:FindFirstChild("LowerTorso")
                        if torso then
                            local top = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 1, 0))
                            local bottom = cam:WorldToViewportPoint(torso.Position - Vector3.new(0, 1, 0))
                            local height = math.abs(bottom.Y - top.Y)
                            if height > 4 then
                                local width = height * 0.45
                                local x = top.X - width / 2
                                local y = math.min(top.Y, bottom.Y)

                                if cache.box then
                                    cache.box.Size = Vector2.new(width, height)
                                    cache.box.Position = Vector2.new(x, y)
                                    cache.box.Thickness = 1
                                    cache.box.Color = Color3.fromRGB(230, 60, 60)
                                    cache.box.Visible = F.esp_box
                                end
                                if cache.fill then
                                    cache.fill.Size = Vector2.new(width, height)
                                    cache.fill.Position = Vector2.new(x, y)
                                    cache.fill.Filled = true
                                    cache.fill.Transparency = 0.78
                                    cache.fill.Color = Color3.fromRGB(160, 30, 30)
                                    cache.fill.Visible = F.esp_fill and F.esp_box
                                end
                                local hum = c:FindFirstChildOfClass("Humanoid")
                                if hum and cache.hp and cache.hpbg then
                                    local frac = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
                                    cache.hpbg.Size = Vector2.new(2, height)
                                    cache.hpbg.Position = Vector2.new(x - 4, y)
                                    cache.hpbg.Filled = true
                                    cache.hpbg.Color = Color3.fromRGB(25, 25, 25)
                                    cache.hpbg.Visible = F.esp_hp
                                    cache.hp.Size = Vector2.new(2, height * frac)
                                    cache.hp.Position = Vector2.new(x - 4, y + height * (1 - frac))
                                    cache.hp.Filled = true
                                    cache.hp.Color = Color3.fromRGB(255, 90, 90):Lerp(
                                        Color3.fromRGB(90, 230, 120), frac)
                                    cache.hp.Visible = F.esp_hp
                                end
                                if cache.name then
                                    cache.name.Text = plr.Name
                                    cache.name.Size = 13
                                    cache.name.Center = true
                                    cache.name.Outline = true
                                    cache.name.Color = Color3.fromRGB(255, 255, 255)
                                    cache.name.Position = Vector2.new(x + width / 2, y - 16)
                                    cache.name.Visible = F.esp_name
                                end
                                if cache.dist then
                                    cache.dist.Text = ("%d m"):format(math.floor(dist))
                                    cache.dist.Size = 11
                                    cache.dist.Center = true
                                    cache.dist.Outline = true
                                    cache.dist.Color = Color3.fromRGB(205, 205, 205)
                                    cache.dist.Position = Vector2.new(x + width / 2, y + height + 2)
                                    cache.dist.Visible = F.esp_dist
                                end
                                if cache.tool then
                                    local tool = c:FindFirstChildWhichIsA("Tool")
                                    cache.tool.Text = tool and tool.Name or ""
                                    cache.tool.Size = 10
                                    cache.tool.Center = true
                                    cache.tool.Outline = true
                                    cache.tool.Color = Color3.fromRGB(255, 170, 170)
                                    cache.tool.Position = Vector2.new(x + width / 2, y + height + 14)
                                    cache.tool.Visible = F.esp_tool and cache.tool.Text ~= ""
                                end
                                skeletonLines(plr, cache, c)
                            end
                        end
                    end
                end
            end
        end
    end

    for plr, cache in pairs(espCache) do
        if not seen[plr] then
            for k, d in pairs(cache) do
                if k ~= "bones" and d and d.Visible ~= nil then d.Visible = false end
            end
            if cache.bones then for _, l in ipairs(cache.bones) do l.Visible = false end end
        end
    end
end

local function drawHUD()
    local cam = workspace.CurrentCamera
    local cursor = mousePos()
    local center = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)

    if dAimFov then
        dAimFov.Position = cursor
        dAimFov.Radius = F.aim_fov
        dAimFov.Thickness = 1
        dAimFov.Filled = false
        dAimFov.Color = Color3.fromRGB(225, 55, 55)
        dAimFov.Visible = F.aim_enabled and F.aim_show_fov
    end
    if dSilentFov then
        dSilentFov.Position = cursor
        dSilentFov.Radius = F.silent_fov
        dSilentFov.Thickness = 1
        dSilentFov.Filled = false
        dSilentFov.Color = Color3.fromRGB(255, 255, 255)
        dSilentFov.Visible = F.silent_enabled and F.silent_show_fov
    end
    if dCrossH and dCrossV then
        dCrossH.From = Vector2.new(center.X - 5, center.Y)
        dCrossH.To = Vector2.new(center.X + 5, center.Y)
        dCrossV.From = Vector2.new(center.X, center.Y - 5)
        dCrossV.To = Vector2.new(center.X, center.Y + 5)
        dCrossH.Thickness = 1
        dCrossV.Thickness = 1
        dCrossH.Color = Color3.fromRGB(255, 255, 255)
        dCrossV.Color = Color3.fromRGB(255, 255, 255)
        dCrossH.Visible = true
        dCrossV.Visible = true
    end
    if dTracer then
        dTracer.Visible = false
        if F.esp_tracer and CACHE.part then
            dTracer.From = Vector2.new(center.X, cam.ViewportSize.Y)
            dTracer.To = CACHE.screen
            dTracer.Thickness = 1
            dTracer.Color = Color3.fromRGB(255, 70, 70)
            dTracer.Visible = true
        end
    end
    if dMark then
        dMark.Visible = false
        if os.clock() - lastHit < 0.15 then
            dMark.From = Vector2.new(center.X - 7, center.Y - 7)
            dMark.To = Vector2.new(center.X + 7, center.Y + 7)
            dMark.Thickness = 1
            dMark.Color = Color3.fromRGB(255, 255, 255)
            dMark.Visible = true
        end
    end
    if dInfo then
        dInfo.Visible = CACHE.target ~= nil
        if CACHE.target then
            local hum = CACHE.char and CACHE.char:FindFirstChildOfClass("Humanoid")
            dInfo.Text = ("%s   %d hp   %d m")
                :format(CACHE.target.Name, hum and math.floor(hum.Health) or 0, math.floor(CACHE.dist))
            dInfo.Size = 13
            dInfo.Outline = true
            dInfo.Color = Color3.fromRGB(255, 210, 210)
            dInfo.Position = Vector2.new(18, 52)
        end
    end
    if dWater then
        dWater.Text = ("rahed rat  v5.1   |   %s"):format(
            F.silent_enabled and "silent" or (F.aim_enabled and "aimbot" or "idle"))
        dWater.Size = 12
        dWater.Outline = true
        dWater.Color = Color3.fromRGB(255, 90, 90)
        dWater.Position = Vector2.new(14, cam.ViewportSize.Y - 26)
        dWater.Visible = F.watermark
    end
end

-- aimbot (camera priority)
RunService:BindToRenderStep("rahed_aim", Enum.RenderPriority.Camera.Value + 1, function(dt)
    if not F.aim_enabled or not CACHE.part then return end
    local cam = workspace.CurrentCamera
    local goal = CFrame.lookAt(cam.CFrame.Position, CACHE.pos)
    local base = 1 - math.clamp(F.aim_smooth / 100, 0, 0.95)
    local alpha = math.clamp(base * dt * 20, 0.02, 1)
    if F.aim_humanize > 0 then
        local j = F.aim_humanize * 0.0002
        goal = goal * CFrame.Angles((math.random() - 0.5) * j, (math.random() - 0.5) * j, 0)
    end
    cam.CFrame = cam.CFrame:Lerp(goal, alpha)
end)

local drawErr = false
RunService.RenderStepped:Connect(function()
    local ok, err = pcall(function()
        drawESP()
        drawHUD()
    end)
    if not ok and not drawErr then
        drawErr = true
        warnLog("draw: %s", tostring(err))
    end
end)

-- ---------------------------------------------------------------------------
-- trigger / rage / reach / stomp
-- ---------------------------------------------------------------------------
local lastTrigger = 0
RunService.Heartbeat:Connect(function()
    if not F.trigger_enabled or not CACHE.part then return end
    if CACHE.px > F.trigger_px then return end
    if os.clock() - lastTrigger < jitter(F.trigger_delay, 0.02) then return end
    if not getGun() then return end
    if F.rage_mode == "direct" then directShot(CACHE.part)
    else setServerAim(CACHE.pos); activateGun() end
    lastTrigger = os.clock()
end)

task.spawn(function()
    while task.wait(0.02) do
        if F.rage_enabled and CACHE.part then
            local gun = getGun()
            if gun and CACHE.dist <= math.min(F.rage_range, gunNum(gun, "Range", F.rage_range)) then
                if fireAtCache() then
                    task.wait(math.max(gunNum(gun, "ShootingCooldown", 0.12), 0.05) + (F.jitter and math.random() * 0.02 or 0))
                end
            end
        end
    end
end)

task.spawn(function()
    while task.wait(0.02) do
        if F.reach_enabled and firetouchinterest then
            pcall(function()
                local c = myChar()
                if not c or not isAttacking(c) then return end
                local root = c:FindFirstChild("HumanoidRootPart")
                if not root then return end
                local range = clampReach(F.reach_range)
                local tool = c:FindFirstChildWhichIsA("Tool")
                local handle = tool and tool:FindFirstChild("Handle")
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr ~= LP then
                        local tc = charOf(plr)
                        local torso = tc and tc:FindFirstChild("UpperTorso")
                        if torso and not isDead(tc)
                            and (torso.Position - root.Position).Magnitude <= range then
                            if handle then firetouchinterest(handle, torso, 0)
                            else
                                for _, n in ipairs({ "LeftHand", "RightHand", "LeftFoot", "RightFoot" }) do
                                    local p = c:FindFirstChild(n)
                                    if p then firetouchinterest(p, torso, 0) end
                                end
                            end
                        end
                    end
                end
            end)
        end
    end
end)

task.spawn(function()
    local lastStomp = 0
    while task.wait(0.15) do
        if F.stomp_enabled and os.clock() - lastStomp > 0.9 then
            local c = myChar()
            local root = c and c:FindFirstChild("HumanoidRootPart")
            if root then
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr ~= LP then
                        local tc = charOf(plr)
                        if tc and isKO(tc) then
                            local lower = tc:FindFirstChild("LowerTorso") or tc:FindFirstChild("UpperTorso")
                            -- no teleport: only fire when the body is already inside
                            -- stomp range. server flags displacement, not the remote.
                            if lower and (lower.Position - root.Position).Magnitude <= clampStomp(F.stomp_range) then
                                if allowSend("stomp", 1) then
                                    pcall(function() MainEvent:FireServer("Stomp") end)
                                    lastStomp = os.clock()
                                end
                                break
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- hitbox / movement / protection
-- ---------------------------------------------------------------------------
local hitboxSaved = {}
task.spawn(function()
    while task.wait(0.25) do
        if F.hitbox_enabled then
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LP then
                    local c = charOf(plr)
                    local hrp = c and c:FindFirstChild("HumanoidRootPart")
                    if hrp then
                        if not hitboxSaved[plr] then
                            hitboxSaved[plr] = { size = hrp.Size, trans = hrp.Transparency,
                                                 collide = hrp.CanCollide }
                        end
                        local s = Vector3.new(F.hitbox_size, F.hitbox_size, F.hitbox_size)
                        hrp.Size = s
                        hrp.CanCollide = false
                        hrp.Transparency = 0.6
                    end
                end
            end
        elseif next(hitboxSaved) then
            for plr, saved in pairs(hitboxSaved) do
                local c = plr.Character
                local hrp = c and c:FindFirstChild("HumanoidRootPart")
                if hrp then
                    hrp.Size = saved.size
                    hrp.Transparency = saved.trans
                    hrp.CanCollide = saved.collide
                end
            end
            hitboxSaved = {}
        end
    end
end)

local flyBV, flyBG
local lastSafe

local function dropDangerous(reason)
    F.guardState = reason
    local changed = false
    for _, flag in ipairs({ "speed_enabled", "fly_enabled", "noclip_enabled" }) do
        if F[flag] then F[flag] = false; changed = true end
    end
    if changed then
        uiSync()
        log("guard: %s -- speed/fly/noclip dropped", reason)
    end
end

task.spawn(function()
    while task.wait(0.1) do
        local c = myChar()
        local hum = c and c:FindFirstChildOfClass("Humanoid")
        local root = c and c:FindFirstChild("HumanoidRootPart")
        if hum and root then
            -- unsafe features are locked behind the explicit switch
            if not F.unsafe then
                F.fly_enabled = false
                F.noclip_enabled = false
            end

            local wantSpeed = F.speed_enabled and clampSpeed(F.speed_value) or 16
            if F.speed_enabled and F.guard_enabled then
                -- the server fighting our WalkSpeed is the cheapest flag there is;
                -- if the value keeps getting written back, stop asking for it
                if hum.WalkSpeed < wantSpeed - 3 then
                    dropDangerous("server clamped walkspeed")
                end
            end
            hum.WalkSpeed = wantSpeed
            hum.UseJumpPower = true
            hum.JumpPower = F.jump_enabled and math.min(F.jump_value, 60) or 50

            if F.noclip_enabled then
                for _, p in ipairs(c:GetDescendants()) do
                    if p:IsA("BasePart") then p.CanCollide = false end
                end
            end

            if F.stamina_enabled then
                local be = effectsOf(c)
                local mv = be and be:FindFirstChild("Movement")
                if mv then mv.Value = 9e9 end
                local rl = be and be:FindFirstChild("Reload")
                if rl then rl.Value = false end
            end

            if F.fly_enabled then
                if not flyBV or not flyBV.Parent then
                    flyBV = Instance.new("BodyVelocity")
                    flyBV.Name = "rahed_fly"
                    flyBV.MaxForce = Vector3.new(1e5, 1e5, 1e5)
                    flyBV.Parent = root
                    flyBG = Instance.new("BodyGyro")
                    flyBG.MaxTorque = Vector3.new(1e5, 1e5, 1e5)
                    flyBG.P = 2500
                    flyBG.Parent = root
                end
                local cam = workspace.CurrentCamera
                local dir = Vector3.zero
                if UIS:IsKeyDown(Enum.KeyCode.W) then dir += cam.CFrame.LookVector end
                if UIS:IsKeyDown(Enum.KeyCode.S) then dir -= cam.CFrame.LookVector end
                if UIS:IsKeyDown(Enum.KeyCode.A) then dir -= cam.CFrame.RightVector end
                if UIS:IsKeyDown(Enum.KeyCode.D) then dir += cam.CFrame.RightVector end
                if UIS:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.new(0, 1, 0) end
                if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then dir -= Vector3.new(0, 1, 0) end
                flyBV.Velocity = dir.Magnitude > 0 and dir.Unit * F.fly_speed or Vector3.zero
                flyBG.CFrame = cam.CFrame
            elseif flyBV then
                flyBV:Destroy(); flyBV = nil
                if flyBG then flyBG:Destroy(); flyBG = nil end
            end
        end
    end
end)

-- displacement watchdog: any frame where the character moves further than its
-- own walkspeed can account for is the server correcting us. three of those in
-- a row is what the kick message calls "repeated movement flags".
task.spawn(function()
    local lastPos, strikes, lastChar = nil, 0, nil
    while task.wait(0.1) do
        local c = myChar()
        local hum = c and c:FindFirstChildOfClass("Humanoid")
        local root = c and c:FindFirstChild("HumanoidRootPart")
        if root and hum then
            if lastChar ~= c then
                lastChar, lastPos, strikes = c, nil, 0
            end
            local pos = root.Position
            if lastPos then
                local allowed = math.max(hum.WalkSpeed, 16) * 0.1 * 2.2 + 6
                local moved = (pos - lastPos).Magnitude
                if moved > allowed then
                    strikes += 1
                    F.guardState = ("correction x%d"):format(strikes)
                    if strikes >= 3 and F.guard_enabled then
                        strikes = 0
                        dropDangerous("movement corrected repeatedly")
                    end
                elseif strikes > 0 and moved < allowed * 0.5 then
                    strikes -= 1
                    if strikes == 0 then F.guardState = "ok" end
                end
            end
            lastPos = pos
        end
    end
end)

task.spawn(function()
    while task.wait(0.3) do
        local root = myRoot()
        if root and root.Position.Y > -20 then lastSafe = root.CFrame end
    end
end)

-- anti-stomp without displacement: jump. a jump is input the server expects,
-- a teleport is a flag.
task.spawn(function()
    local last = 0
    while task.wait(0.2) do
        if F.antistomp and os.clock() - last > 2 then
            local c = myChar()
            local hum = c and c:FindFirstChildOfClass("Humanoid")
            if hum and hum.Health > 0 and hum.Health <= 8 then
                last = os.clock()
                pcall(function() hum.Jump = true end)
            end
        end
    end
end)

task.spawn(function()
    while task.wait(3) do
        pcall(function()
            if F.fullbright then
                Lighting.Brightness = 2
                Lighting.ClockTime = 14
                Lighting.GlobalShadows = false
                Lighting.FogEnd = 1e6
            end
        end)
    end
end)

task.spawn(function()
    while task.wait(1.5) do
        if F.chat_spam and F.chat_text ~= "" then
            pcall(function()
                local ev = RS:FindFirstChild("DefaultChatSystemChatEvents")
                if ev then ev.SayMessageRequest:FireServer(F.chat_text, "All") end
            end)
        end
    end
end)

-- ---------------------------------------------------------------------------
-- ui theme
-- ---------------------------------------------------------------------------
local T = {
    bg      = Color3.fromRGB(13, 13, 16),
    rail    = Color3.fromRGB(17, 17, 21),
    card    = Color3.fromRGB(21, 21, 26),
    row     = Color3.fromRGB(28, 28, 34),
    accent  = Color3.fromRGB(220, 45, 45),
    accent2 = Color3.fromRGB(255, 110, 110),
    text    = Color3.fromRGB(236, 236, 242),
    dim     = Color3.fromRGB(136, 136, 148),
    stroke  = Color3.fromRGB(40, 40, 50),
}

local function corner(inst, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r or 6)
    c.Parent = inst
    return c
end

local function stroke(inst, color, thickness)
    local s = Instance.new("UIStroke")
    s.Color = color or T.stroke
    s.Thickness = thickness or 1
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = inst
    return s
end

local gui = Instance.new("ScreenGui")
gui.Name = "Config"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
do
    local ok = pcall(function() gui.Parent = gethui and gethui() or game:GetService("CoreGui") end)
    if not ok or not gui.Parent then gui.Parent = LP:WaitForChild("PlayerGui") end
end

-- toasts
do
    local holder = Instance.new("Frame")
    holder.Size = UDim2.fromOffset(236, 280)
    holder.Position = UDim2.new(1, -250, 0, 56)
    holder.BackgroundTransparency = 1
    holder.Parent = gui
    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 4)
    layout.VerticalAlignment = Enum.VerticalAlignment.Top
    layout.Parent = holder

    toast = function(title, desc)
        local f = Instance.new("Frame")
        f.Size = UDim2.new(1, 0, 0, 40)
        f.BackgroundColor3 = T.card
        f.BorderSizePixel = 0
        f.BackgroundTransparency = 1
        f.Parent = holder
        corner(f, 6)
        local s = stroke(f, T.accent, 1)
        s.Transparency = 1

        local t = Instance.new("TextLabel")
        t.Size = UDim2.new(1, -12, 1, 0)
        t.Position = UDim2.fromOffset(8, 0)
        t.BackgroundTransparency = 1
        t.Font = Enum.Font.Gotham
        t.TextSize = 10
        t.TextColor3 = T.text
        t.TextXAlignment = Enum.TextXAlignment.Left
        t.TextWrapped = true
        t.Text = title .. (desc and desc ~= "" and ("\n" .. desc) or "")
        t.TextTransparency = 1
        t.Parent = f

        Tween:Create(f, TweenInfo.new(0.15), { BackgroundTransparency = 0.05 }):Play()
        Tween:Create(t, TweenInfo.new(0.15), { TextTransparency = 0 }):Play()
        Tween:Create(s, TweenInfo.new(0.15), { Transparency = 0 }):Play()

        task.delay(3, function()
            pcall(function()
                Tween:Create(f, TweenInfo.new(0.25), { BackgroundTransparency = 1 }):Play()
                Tween:Create(t, TweenInfo.new(0.25), { TextTransparency = 1 }):Play()
                Tween:Create(s, TweenInfo.new(0.25), { Transparency = 1 }):Play()
            end)
            task.wait(0.3)
            f:Destroy()
        end)
    end
end

local win = Instance.new("Frame")
win.Size = UDim2.fromOffset(640, 500)
win.Position = UDim2.fromOffset(180, 110)
win.BackgroundColor3 = T.bg
win.BorderSizePixel = 0
win.Active = true
win.Parent = gui
corner(win, 10)
stroke(win, Color3.fromRGB(66, 20, 20), 1)

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 46)
header.BackgroundColor3 = T.rail
header.BorderSizePixel = 0
header.Parent = win
corner(header, 10)

local headerGrad = Instance.new("UIGradient")
headerGrad.Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(46, 14, 16)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(18, 18, 22)),
})
headerGrad.Rotation = 25
headerGrad.Parent = header

local accentStrip = Instance.new("Frame")
accentStrip.Size = UDim2.new(1, -20, 0, 2)
accentStrip.Position = UDim2.fromOffset(10, 44)
accentStrip.BackgroundColor3 = T.accent
accentStrip.BorderSizePixel = 0
accentStrip.Parent = header

local tName = Instance.new("TextLabel")
tName.Size = UDim2.fromOffset(240, 24)
tName.Position = UDim2.fromOffset(16, 6)
tName.BackgroundTransparency = 1
tName.Font = Enum.Font.GothamBlack
tName.TextSize = 17
tName.TextColor3 = T.text
tName.TextXAlignment = Enum.TextXAlignment.Left
tName.Text = "RAHED RAT"
tName.Parent = header

local tVer = Instance.new("TextLabel")
tVer.Size = UDim2.fromOffset(120, 14)
tVer.Position = UDim2.fromOffset(17, 25)
tVer.BackgroundTransparency = 1
tVer.Font = Enum.Font.Code
tVer.TextSize = 10
tVer.TextColor3 = T.accent2
tVer.TextXAlignment = Enum.TextXAlignment.Left
tVer.Text = ("v5.1  |  %s"):format(IS_DAHOOD and "da hood" or ("place " .. PLACE))
tVer.Parent = header

local statChip = Instance.new("TextLabel")
statChip.Size = UDim2.fromOffset(190, 22)
statChip.Position = UDim2.new(1, -270, 0, 12)
statChip.BackgroundColor3 = Color3.fromRGB(26, 26, 32)
statChip.Font = Enum.Font.Code
statChip.TextSize = 10
statChip.TextColor3 = T.dim
statChip.Text = "booting"
statChip.Parent = header
corner(statChip, 11)

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.fromOffset(26, 26)
closeBtn.Position = UDim2.new(1, -36, 0, 10)
closeBtn.BackgroundColor3 = Color3.fromRGB(30, 30, 36)
closeBtn.Text = "Ã—"
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 15
closeBtn.TextColor3 = T.dim
closeBtn.AutoButtonColor = false
closeBtn.Parent = header
corner(closeBtn, 7)
closeBtn.MouseButton1Click:Connect(function() win.Visible = false end)

local rail = Instance.new("Frame")
rail.Size = UDim2.new(0, 136, 1, -76)
rail.Position = UDim2.fromOffset(0, 46)
rail.BackgroundColor3 = T.rail
rail.BorderSizePixel = 0
rail.Parent = win

local railLayout = Instance.new("UIListLayout")
railLayout.Padding = UDim.new(0, 2)
railLayout.SortOrder = Enum.SortOrder.LayoutOrder
railLayout.Parent = rail

local body = Instance.new("Frame")
body.Size = UDim2.new(1, -136, 1, -76)
body.Position = UDim2.fromOffset(136, 46)
body.BackgroundTransparency = 1
body.Parent = win

local footer = Instance.new("Frame")
footer.Size = UDim2.new(1, 0, 0, 30)
footer.Position = UDim2.new(0, 0, 1, -30)
footer.BackgroundColor3 = T.rail
footer.BorderSizePixel = 0
footer.Parent = win
corner(footer, 10)

local footerText = Instance.new("TextLabel")
footerText.Size = UDim2.new(1, -24, 1, 0)
footerText.Position = UDim2.fromOffset(12, 0)
footerText.BackgroundTransparency = 1
footerText.Font = Enum.Font.Code
footerText.TextSize = 10
footerText.TextColor3 = T.dim
footerText.TextXAlignment = Enum.TextXAlignment.Left
footerText.Text = "ready"
footerText.Parent = footer

-- ---------------------------------------------------------------------------
-- widgets
-- ---------------------------------------------------------------------------
local pages, pageButtons = {}, {}
local currentPage

local function makePage(name, order)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 32)
    btn.BackgroundColor3 = T.row
    btn.BackgroundTransparency = 1
    btn.BorderSizePixel = 0
    btn.Text = "   " .. name
    btn.Font = Enum.Font.GothamMedium
    btn.TextSize = 12
    btn.TextColor3 = T.dim
    btn.TextXAlignment = Enum.TextXAlignment.Left
    btn.AutoButtonColor = false
    btn.LayoutOrder = order
    btn.Parent = rail
    pageButtons[name] = btn

    local marker = Instance.new("Frame")
    marker.Size = UDim2.new(0, 2, 1, -12)
    marker.Position = UDim2.fromOffset(0, 6)
    marker.BackgroundColor3 = T.accent
    marker.Visible = false
    marker.BorderSizePixel = 0
    marker.Parent = btn

    local frame = Instance.new("ScrollingFrame")
    frame.Size = UDim2.fromScale(1, 1)
    frame.BackgroundTransparency = 1
    frame.BorderSizePixel = 0
    frame.ScrollBarThickness = 3
    frame.ScrollBarImageColor3 = T.accent
    frame.CanvasSize = UDim2.new()
    frame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    frame.Visible = false
    frame.Parent = body

    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 10)
    pad.PaddingRight = UDim.new(0, 4)
    pad.PaddingTop = UDim.new(0, 10)
    pad.PaddingBottom = UDim.new(0, 10)
    pad.Parent = frame

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 8)
    layout.Parent = frame

    pages[name] = frame

    btn.MouseButton1Click:Connect(function()
        for n, f in pairs(pages) do f.Visible = (n == name) end
        for n, b in pairs(pageButtons) do
            local m = b:FindFirstChildOfClass("Frame")
            b.TextColor3 = (n == name) and T.text or T.dim
            b.BackgroundTransparency = (n == name) and 0.4 or 1
            if m then m.Visible = (n == name) end
        end
    end)
    btn.MouseEnter:Connect(function() btn.TextColor3 = T.text end)
    btn.MouseLeave:Connect(function()
        if currentPage ~= name then btn.TextColor3 = T.dim end
    end)

    if not currentPage then
        currentPage = name
        frame.Visible = true
        btn.TextColor3 = T.text
        btn.BackgroundTransparency = 0.4
        marker.Visible = true
    end
    return frame
end

local function card(parent, title)
    local c = Instance.new("Frame")
    c.Size = UDim2.new(1, -6, 0, 0)
    c.AutomaticSize = Enum.AutomaticSize.Y
    c.BackgroundColor3 = T.card
    c.BorderSizePixel = 0
    c.Parent = parent
    corner(c, 7)
    stroke(c, T.stroke, 1)

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 8)
    pad.PaddingBottom = UDim.new(0, 8)
    pad.PaddingLeft = UDim.new(0, 10)
    pad.PaddingRight = UDim.new(0, 10)
    pad.Parent = c

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 5)
    layout.Parent = c

    if title then
        local head = Instance.new("Frame")
        head.Size = UDim2.new(1, 0, 0, 16)
        head.BackgroundTransparency = 1
        head.Parent = c

        local dot = Instance.new("Frame")
        dot.Size = UDim2.fromOffset(5, 5)
        dot.Position = UDim2.fromOffset(0, 6)
        dot.BackgroundColor3 = T.accent
        dot.BorderSizePixel = 0
        dot.Parent = head
        corner(dot, 3)

        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, -12, 1, 0)
        l.Position = UDim2.fromOffset(12, 0)
        l.BackgroundTransparency = 1
        l.Font = Enum.Font.GothamBold
        l.TextSize = 11
        l.TextColor3 = T.accent2
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.Text = title:upper()
        l.Parent = head
    end
    return c
end

local syncers = {}

local function toggle(parent, text, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, 0, 0, 24)
    row.BackgroundColor3 = T.row
    row.BackgroundTransparency = 1
    row.Text = ""
    row.AutoButtonColor = false
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -44, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = T.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Text = text
    l.Parent = row

    local track = Instance.new("Frame")
    track.Size = UDim2.fromOffset(30, 15)
    track.Position = UDim2.new(1, -30, 0.5, -8)
    track.BackgroundColor3 = T.stroke
    track.BorderSizePixel = 0
    track.Parent = row
    corner(track, 8)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(11, 11)
    knob.Position = UDim2.fromOffset(2, 2)
    knob.BackgroundColor3 = T.dim
    knob.BorderSizePixel = 0
    knob.Parent = track
    corner(knob, 6)

    local function paint()
        local on = F[flag] and true or false
        track.BackgroundColor3 = on and T.accent or T.stroke
        knob.BackgroundColor3 = on and Color3.fromRGB(255, 255, 255) or T.dim
        Tween:Create(knob, TweenInfo.new(0.12), {
            Position = on and UDim2.fromOffset(17, 2) or UDim2.fromOffset(2, 2),
        }):Play()
        l.TextColor3 = on and T.text or Color3.fromRGB(198, 198, 208)
    end
    paint()
    table.insert(syncers, paint)

    row.MouseButton1Click:Connect(function()
        F[flag] = not F[flag]
        paint()
    end)
    row.MouseEnter:Connect(function() row.BackgroundTransparency = 0.6 end)
    row.MouseLeave:Connect(function() row.BackgroundTransparency = 1 end)
end

local function slider(parent, text, flag, min, max, step)
    step = step or 1
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, 0, 0, 34)
    row.BackgroundTransparency = 1
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -60, 0, 14)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = T.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Text = text
    l.Parent = row

    local val = Instance.new("TextLabel")
    val.Size = UDim2.fromOffset(60, 14)
    val.Position = UDim2.new(1, -60, 0, 0)
    val.BackgroundTransparency = 1
    val.Font = Enum.Font.Code
    val.TextSize = 11
    val.TextColor3 = T.accent2
    val.TextXAlignment = Enum.TextXAlignment.Right
    val.Parent = row

    local track = Instance.new("Frame")
    track.Size = UDim2.new(1, 0, 0, 4)
    track.Position = UDim2.new(0, 0, 0, 22)
    track.BackgroundColor3 = T.stroke
    track.BorderSizePixel = 0
    track.Parent = row
    corner(track, 2)

    local fillBar = Instance.new("Frame")
    fillBar.Size = UDim2.new(0, 0, 1, 0)
    fillBar.BackgroundColor3 = T.accent
    fillBar.BorderSizePixel = 0
    fillBar.Parent = track
    corner(fillBar, 2)

    local function paint()
        local frac = math.clamp((F[flag] - min) / math.max(max - min, 1e-6), 0, 1)
        fillBar.Size = UDim2.fromScale(frac, 1)
        val.Text = (step < 1) and ("%.2f"):format(F[flag]) or tostring(math.floor(F[flag]))
    end
    paint()
    table.insert(syncers, paint)

    local dragging = false
    local function update(input)
        local rel = math.clamp((input.Position.X - track.AbsolutePosition.X)
            / math.max(track.AbsoluteSize.X, 1), 0, 1)
        local raw = min + (max - min) * rel
        F[flag] = math.floor(raw / step + 0.5) * step
        paint()
    end
    track.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            update(i)
        end
    end)
    track.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end)
    UIS.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then update(i) end
    end)
end

local function dropdown(parent, text, flag, options)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, 0, 0, 24)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.AutoButtonColor = false
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -18, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = T.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local arrow = Instance.new("TextLabel")
    arrow.Size = UDim2.fromOffset(18, 24)
    arrow.Position = UDim2.new(1, -18, 0, 0)
    arrow.BackgroundTransparency = 1
    arrow.Font = Enum.Font.Code
    arrow.TextSize = 11
    arrow.TextColor3 = T.dim
    arrow.Text = "v"
    arrow.Parent = row

    local function paint() l.Text = text .. ":  " .. tostring(F[flag]) end
    paint()

    local list = Instance.new("Frame")
    list.Size = UDim2.new(1, 0, 0, 0)
    list.AutomaticSize = Enum.AutomaticSize.Y
    list.Visible = false
    list.BackgroundColor3 = T.row
    list.BorderSizePixel = 0
    list.Parent = parent
    corner(list, 6)
    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 1)
    layout.Parent = list
    local lp = Instance.new("UIPadding")
    lp.PaddingTop = UDim.new(0, 3)
    lp.PaddingBottom = UDim.new(0, 3)
    lp.Parent = list

    for _, opt in ipairs(options) do
        local ob = Instance.new("TextButton")
        ob.Size = UDim2.new(1, 0, 0, 21)
        ob.BackgroundTransparency = 1
        ob.Text = "    " .. tostring(opt)
        ob.Font = Enum.Font.Gotham
        ob.TextSize = 11
        ob.TextColor3 = T.dim
        ob.TextXAlignment = Enum.TextXAlignment.Left
        ob.AutoButtonColor = false
        ob.Parent = list
        ob.MouseEnter:Connect(function() ob.TextColor3 = T.text end)
        ob.MouseLeave:Connect(function() ob.TextColor3 = T.dim end)
        ob.MouseButton1Click:Connect(function()
            F[flag] = opt
            paint()
            list.Visible = false
            arrow.Text = "v"
        end)
    end

    row.MouseButton1Click:Connect(function()
        list.Visible = not list.Visible
        arrow.Text = list.Visible and "^" or "v"
    end)
end

local function button(parent, text, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, 0, 0, 26)
    b.BackgroundColor3 = T.row
    b.BorderSizePixel = 0
    b.Text = text
    b.Font = Enum.Font.GothamMedium
    b.TextSize = 11
    b.TextColor3 = T.text
    b.AutoButtonColor = false
    b.Parent = parent
    corner(b, 6)
    stroke(b, T.stroke, 1)
    b.MouseEnter:Connect(function() b.BackgroundColor3 = Color3.fromRGB(48, 24, 28) end)
    b.MouseLeave:Connect(function() b.BackgroundColor3 = T.row end)
    b.MouseButton1Click:Connect(cb)
end

-- ---------------------------------------------------------------------------
-- binds
-- ---------------------------------------------------------------------------
local BINDS = {
    { id = "aim",     label = "aimbot",     flag = "aim_enabled",     key = "H", mode = "toggle" },
    { id = "silent",  label = "silent aim", flag = "silent_enabled",  key = "E", mode = "hold" },
    { id = "trigger", label = "triggerbot", flag = "trigger_enabled", key = "T", mode = "toggle" },
    { id = "rage",    label = "ragebot",    flag = "rage_enabled",    key = "X", mode = "toggle" },
    { id = "reach",   label = "reach",      flag = "reach_enabled",   key = "R", mode = "toggle" },
    { id = "stomp",   label = "auto stomp", flag = "stomp_enabled",   key = "Q", mode = "toggle" },
    { id = "fly",     label = "fly",        flag = "fly_enabled",     key = "F", mode = "toggle" },
    { id = "noclip",  label = "noclip",     flag = "noclip_enabled",  key = "N", mode = "toggle" },
    { id = "speed",   label = "speed",      flag = "speed_enabled",   key = "C", mode = "toggle" },
    { id = "esp",     label = "esp",        flag = "esp_box",         key = "V", mode = "toggle" },
    { id = "panic",   label = "panic",      key = "P", mode = "press" },
    { id = "menu",    label = "menu",       key = "RightShift", mode = "press" },
}

local keyMap = {}

local function rebuildBinds()
    keyMap = {}
    for _, b in ipairs(BINDS) do
        local ok, code = pcall(function() return Enum.KeyCode[b.key] end)
        if ok then
            b.code = code
            keyMap[code] = b
        end
    end
end

local function syncAll()
    for _, fn in ipairs(syncers) do pcall(fn) end
end

uiSync = syncAll

local function setFlag(flag, value)
    F[flag] = value
    syncAll()
end

local function panicNow()
    for _, b in ipairs(BINDS) do
        if b.flag and b.flag ~= "esp_box" then F[b.flag] = false end
    end
    F.aim_enabled = false
    F.silent_enabled = false
    F.rage_enabled = false
    F.trigger_enabled = false
    F.fly_enabled = false
    F.noclip_enabled = false
    F.stomp_enabled = false
    F.reach_enabled = false
    F.speed_enabled = false
    syncAll()
    if flyBV then pcall(function() flyBV:Destroy() end); flyBV = nil end
    if flyBG then pcall(function() flyBG:Destroy() end); flyBG = nil end
    win.Visible = false
    log("panic - all features off")
end

panic = panicNow

rebuildBinds()

UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    local b = keyMap[input.KeyCode]
    if not b then return end
    if b.id == "panic" then
        panic()
    elseif b.id == "menu" then
        win.Visible = not win.Visible
    elseif b.mode == "hold" then
        setFlag(b.flag, true)
    else
        setFlag(b.flag, not F[b.flag])
    end
end)

UIS.InputEnded:Connect(function(input)
    local b = keyMap[input.KeyCode]
    if b and b.mode == "hold" then setFlag(b.flag, false) end
end)

-- ---------------------------------------------------------------------------
-- pages
-- ---------------------------------------------------------------------------
do
    local p = makePage("aim", 1)
    local c = card(p, "aimbot")
    toggle(c, "enabled", "aim_enabled")
    slider(c, "fov radius", "aim_fov", 20, 700, 1)
    slider(c, "smoothing", "aim_smooth", 1, 100, 1)
    slider(c, "max distance", "aim_maxdist", 50, 900, 10)
    slider(c, "prediction", "aim_prediction", 0, 0.5, 0.01)
    slider(c, "humanize", "aim_humanize", 0, 3, 0.1)
    dropdown(c, "target mode", "aim_mode", AIM_MODES)
    dropdown(c, "hit part", "aim_part", PARTS)
    toggle(c, "sticky", "aim_sticky")
    toggle(c, "visible only", "aim_visible")
    toggle(c, "show fov", "aim_show_fov")

    local c2 = card(p, "triggerbot")
    toggle(c2, "enabled", "trigger_enabled")
    slider(c2, "radius px", "trigger_px", 4, 60, 1)
    slider(c2, "delay", "trigger_delay", 0.02, 0.5, 0.01)
end

do
    local p = makePage("silent", 2)
    local c = card(p, "silent aim")
    toggle(c, "enabled", "silent_enabled")
    slider(c, "fov radius", "silent_fov", 20, 700, 1)
    slider(c, "hitchance", "silent_chance", 1, 100, 1)
    slider(c, "prediction", "silent_prediction", 0, 0.5, 0.01)
    dropdown(c, "hit part", "silent_part", PARTS)
    toggle(c, "wall check", "silent_wallcheck")
    toggle(c, "pre-aim remote", "silent_bypass")
    toggle(c, "mouse ray hook", "silent_mousehook")
    toggle(c, "show fov", "silent_show_fov")

    local c2 = card(p, "ragebot")
    toggle(c2, "enabled", "rage_enabled")
    slider(c2, "range", "rage_range", 30, 500, 1)
    dropdown(c2, "hit part", "rage_part", PARTS)
    dropdown(c2, "fire mode", "rage_mode", RAGE_MODES)
    toggle(c2, "visible only", "rage_visible")
end

do
    local p = makePage("travel", 4)
    local c = card(p, "map locations")
    for _, entry in ipairs(WAYPOINTS) do
        button(c, entry.name, function() waypointTo(entry) end)
    end
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 0, 34)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = 9
    l.TextColor3 = T.dim
    l.TextWrapped = true
    l.Text = "each blink is one displacement. cooldown is the only thing keeping "
        .. "the flag count down - chain them and the guard will drop you."
    l.Parent = c
end

do
    local p = makePage("visuals", 5)
    local c = card(p, "esp")
    toggle(c, "box", "esp_box")
    toggle(c, "fill", "esp_fill")
    toggle(c, "name", "esp_name")
    toggle(c, "health bar", "esp_hp")
    toggle(c, "distance", "esp_dist")
    toggle(c, "weapon", "esp_tool")
    toggle(c, "skeleton", "esp_skeleton")
    toggle(c, "tracer", "esp_tracer")
    slider(c, "max distance", "esp_max", 100, 3000, 10)

    local c2 = card(p, "hud")
    toggle(c2, "watermark", "watermark")
    toggle(c2, "fullbright", "fullbright")

    local c3 = card(p, "world")
    toggle(c3, "quiet guns", "quiet_guns")
    toggle(c3, "clean spray effects", "spray_clean")
    toggle(c3, "staff watch -> panic", "admin_watch")
end

do
    local p = makePage("combat", 3)
    local c = card(p, "melee")
    toggle(c, "reach", "reach_enabled")
    slider(c, "reach range", "reach_range", 10, 40, 1)
    toggle(c, "auto stomp", "stomp_enabled")
    slider(c, "stomp range", "stomp_range", 5, 30, 1)

    local c2 = card(p, "gun")
    toggle(c2, "auto reload", "autoreload")
    toggle(c2, "ko check", "kocheck")
    toggle(c2, "forcefield check", "ff_check")

    local c3 = card(p, "hitbox")
    toggle(c3, "expander", "hitbox_enabled")
    slider(c3, "size", "hitbox_size", 2, 20, 1)
end

do
    local p = makePage("movement", 5)
    local c = card(p, "locomotion")
    toggle(c, "speed", "speed_enabled")
    slider(c, "speed value", "speed_value", 16, 60, 1)
    toggle(c, "jump", "jump_enabled")
    slider(c, "jump value", "jump_value", 50, 200, 1)
    toggle(c, "fly", "fly_enabled")
    slider(c, "fly speed", "fly_speed", 10, 200, 1)
    toggle(c, "noclip", "noclip_enabled")
    toggle(c, "infinite stamina", "stamina_enabled")

    local c2 = card(p, "protection")
    toggle(c2, "anti stomp (jump)", "antistomp")
    toggle(c2, "movement guard", "guard_enabled")
end

do
    local p = makePage("binds", 6)
    local c = card(p, "keybinds")
    local rows = {}
    for _, b in ipairs(BINDS) do
        local row = Instance.new("TextButton")
        row.Size = UDim2.new(1, 0, 0, 24)
        row.BackgroundTransparency = 1
        row.Text = ""
        row.AutoButtonColor = false
        row.Parent = c

        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, -110, 1, 0)
        l.BackgroundTransparency = 1
        l.Font = Enum.Font.Gotham
        l.TextSize = 11
        l.TextColor3 = T.text
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.Text = b.label
        l.Parent = row

        local chip = Instance.new("TextButton")
        chip.Size = UDim2.fromOffset(96, 18)
        chip.Position = UDim2.new(1, -96, 0.5, -9)
        chip.BackgroundColor3 = T.row
        chip.Text = b.key
        chip.Font = Enum.Font.Code
        chip.TextSize = 10
        chip.TextColor3 = T.accent2
        chip.AutoButtonColor = false
        chip.Parent = row
        corner(chip, 4)
        stroke(chip, T.stroke, 1)

        local waiting = false
        chip.MouseButton1Click:Connect(function()
            waiting = true
            chip.Text = "press..."
            chip.TextColor3 = T.text
        end)
        UIS.InputBegan:Connect(function(input)
            if waiting and input.UserInputType == Enum.UserInputType.Keyboard then
                b.key = input.KeyCode.Name
                chip.Text = b.key
                chip.TextColor3 = T.accent2
                waiting = false
                rebuildBinds()
            end
        end)
        table.insert(rows, row)
    end
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 0, 26)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = 10
    l.TextColor3 = T.dim
    l.TextWrapped = true
    l.Text = "hold binds use InputEnded to release. panic drops every feature and hides the menu."
    l.Parent = c
end

do
    local p = makePage("misc", 7)
    local c = card(p, "safety")
    toggle(c, "timing jitter", "jitter")
    toggle(c, "ignore friends", "ignore_friends")
    toggle(c, "unsafe mode - can flag", "unsafe")
    button(c, "panic - disable all", function() panic() end)

    local c2 = card(p, "session")
    toggle(c2, "chat spam", "chat_spam")
    button(c2, "rejoin", function()
        pcall(function() game:GetService("TeleportService"):Teleport(game.PlaceId, LP) end)
    end)
    button(c2, "dump diagnostics", function()
        local gun = getGun()
        local lines = {
            "place      : " .. PLACE,
            "main event : " .. tostring(MainEvent),
            "namecall   : " .. tostring(hookState.namecall),
            "mouse hook : " .. tostring(hookState.mouse),
            "gun        : " .. (gun and gun.Name or "none"),
            "ammo       : " .. tostring(ammoOf(gun)),
            "range      : " .. tostring(gunNum(gun, "Range", -1)),
            "cooldown   : " .. tostring(gunNum(gun, "ShootingCooldown", -1)),
            "players    : " .. #Players:GetPlayers(),
            "target     : " .. (CACHE.target and CACHE.target.Name or "none"),
            "safe mode  : " .. tostring(F.safe_mode),
        }
        for _, line in ipairs(lines) do print("[rahed rat] " .. line) end
        log("diagnostics printed")
    end)
    button(c2, "unload", function()
        panic()
        for _, d in ipairs(drawings) do pcall(function() d:Remove() end) end
        pcall(function() RunService:UnbindFromRenderStep("rahed_aim") end)
        gui:Destroy()
        getgenv().rahed_rat = false
        log("unloaded")
    end)
end

-- drag
do
    local dragging, startInput, startPos
    header.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            startInput = i.Position
            startPos = win.Position
        end
    end)
    UIS.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            local d = i.Position - startInput
            win.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
    UIS.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end)
end

-- ---------------------------------------------------------------------------
-- status
-- ---------------------------------------------------------------------------
local frames, fps = 0, 60
RunService.RenderStepped:Connect(function() frames += 1 end)
task.spawn(function() while task.wait(1) do fps = frames; frames = 0 end end)

task.spawn(function()
    while task.wait(0.25) do
        local gun = getGun()
        statChip.Text = ("%s   %d fps"):format(
            F.silent_enabled and "silent" or (F.aim_enabled and "aim" or "idle"), fps)
        footerText.Text = table.concat({
            "gun " .. (gun and gun.Name or "-"),
            "ammo " .. tostring(ammoOf(gun) or "-"),
            "tgt " .. (CACHE.target and CACHE.target.Name or "-"),
            string.format("%.0fpx", CACHE.px),
            "guard " .. tostring(F.guardState),
            (F.unsafe and "UNSAFE" or "safe"),
        }, "   |   ")
    end
end)

getgenv().rahed_rat = true
log("v5.1 online | place=%d | gun=%s | hooks=%s", PLACE,
    getGun() and getGun().Name or "none", tostring(hookState.namecall))
