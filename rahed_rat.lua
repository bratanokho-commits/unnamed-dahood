-- =============================================================================
--  RAHED RAT  v3   |   Da Hood
--  Luau / executor-side. No key, no webhook, no telemetry.
--
--  Da Hood internals this build is written against:
--    PlaceId      2788229376 (+ VC 7213786345)
--    Remote       ReplicatedStorage.MainEvent
--    Silent aim   MainEvent:FireServer("UpdateMousePos", position)
--                 -- the gun client streams the cursor position here; the server
--                    resolves the hit against it, so this is the real lever.
--    Shot         MainEvent:FireServer("Shoot", {pellets, attachments, origin, origin, time})
--    Reload       MainEvent:FireServer("Reload", tool)
--    Stomp        MainEvent:FireServer("Stomp")
--    Tool fields  Handle, Ammo, Range, ShootingCooldown
--    Character    BodyEffects { K.O, Attacking, Reload, Movement, Armor }
--
--  Hook discipline (this is what crashed the previous build):
--    every hook does O(1) work and reads a precomputed cache only,
--    never calls target acquisition, raycasts, WorldToViewportPoint or
--    any instance indexing from inside the hook.
-- =============================================================================

if not game:IsLoaded() then game.Loaded:Wait() end

local Players    = game:GetService("Players")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UIS        = game:GetService("UserInputService")
local Lighting   = game:GetService("Lighting")
local Tween      = game:GetService("TweenService")
local Http       = game:GetService("HttpService")
local LP         = Players.LocalPlayer

local PLACE = game.PlaceId
local IS_DAHOOD = (PLACE == 2788229376 or PLACE == 7213786345)

-- ---------------------------------------------------------------------------
-- console + toasts
-- ---------------------------------------------------------------------------
local toastStack = {}
local function toast(title, text, color)
    table.insert(toastStack, { title = title, text = text or "", color = color })
end

local function log(fmt, ...)
    print("[rahed rat] " .. string.format(fmt, ...))
end

local function warnLog(fmt, ...)
    warn("[rahed rat] " .. string.format(fmt, ...))
end

-- ---------------------------------------------------------------------------
-- state
-- ---------------------------------------------------------------------------
local F = {
    -- aimbot
    aim_enabled = false, aim_key = "H", aim_fov = 220, aim_smooth = 40,
    aim_part = "Head", aim_prediction = 0.14, aim_visible = true,
    aim_sticky = true, aim_humanize = 0.6, aim_show_fov = true,
    aim_mode = "cursor",
    -- silent
    silent_enabled = false, silent_key = "E", silent_fov = 200,
    silent_part = "Head", silent_chance = 100, silent_wallcheck = true,
    silent_prediction = 0.14, silent_show_fov = true,
    silent_bypass = true, mouse_hook = false,
    -- trigger
    trigger_enabled = false, trigger_px = 16, trigger_delay = 0.05,
    -- rage
    rage_enabled = false, rage_key = "X", rage_part = "Head",
    rage_range = 300, rage_visible = true, rage_mode = "activate",
    -- combat
    reach_enabled = true, reach_range = 40,
    stomp_enabled = false, stomp_key = "Q", stomp_range = 16,
    autoreload = true, kocheck = true, ff_check = true,
    hitbox_enabled = false, hitbox_size = 6,
    -- visuals
    esp_box = true, esp_name = true, esp_hp = true, esp_dist = true,
    esp_tool = true, esp_chams = false, esp_fill = false,
    esp_max = 900, esp_tracer = false, esp_skeleton = false,
    -- movement
    speed_enabled = false, speed_value = 22,
    jump_enabled = false, jump_value = 50,
    fly_enabled = false, fly_key = "F", fly_speed = 55,
    noclip_enabled = false, noclip_key = "N",
    stamina_enabled = false,
    -- protection
    antivoid = true, antistomp = false,
    -- misc
    fullbright = true, chat_spam = false, chat_text = "rahed rat",
    friends_check = true,
}

local PARTS = { "Head", "UpperTorso", "HumanoidRootPart", "LowerTorso" }
local MODES = { "cursor", "distance", "health" }

-- ---------------------------------------------------------------------------
-- services / remote
-- ---------------------------------------------------------------------------
local MainEvent
for _ = 1, 300 do
    MainEvent = RS:FindFirstChild("MainEvent")
    if MainEvent then break end
    task.wait(0.1)
end

if not MainEvent then
    log("MainEvent not found. placeId=%d", PLACE)
    return
end

log("attached | placeId=%d | daHood=%s", PLACE, tostring(IS_DAHOOD))

-- ---------------------------------------------------------------------------
-- character helpers
-- ---------------------------------------------------------------------------
local function mirrorOf(plr)
    local folder = workspace:FindFirstChild("Players")
    if not folder then return nil end
    local m = folder:FindFirstChild(plr.Name)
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

local function effectsOf(c)
    return c and c:FindFirstChild("BodyEffects")
end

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

-- friends cache, refreshed on a slow loop
local friends = {}
task.spawn(function()
    while task.wait(120) do
        local ok, pages = pcall(function() return Players:GetFriendsAsync(LP.UserId) end)
        if ok and pages then
            local set = {}
            local guard = 0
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
    if F.friends_check and friends[plr.UserId] then return false end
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
    if a then return a.Value end
    return nil
end

local function reload(gun)
    if not gun then return end
    pcall(function() MainEvent:FireServer("Reload", gun) end)
end

-- ---------------------------------------------------------------------------
-- target cache (the only place that does real work)
-- ---------------------------------------------------------------------------
local CACHE = {
    target = nil, char = nil, part = nil,
    pos = Vector3.zero, screen = Vector2.zero,
    cframe = CFrame.new(), dist = 0, px = 0, stamp = 0,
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

local function predictPosition(part, factor)
    if not factor or factor <= 0 then return part.Position end
    return part.Position + part.AssemblyLinearVelocity * factor
end

local function selectTarget(fov, partName, mode, requireVisible)
    local cam = workspace.CurrentCamera
    local cursor = mousePos()
    local best, bestScore = nil, math.huge

    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local c = charOf(plr)
            local ok = true
            if F.kocheck and isKO(c) then ok = false end
            if F.ff_check and hasFF(c) then ok = false end
            if ok then
                local part = c:FindFirstChild(partName) or c:FindFirstChild("Head")
                if part and part.Parent then
                    local sp, onScreen = cam:WorldToViewportPoint(part.Position)
                    if onScreen then
                        local px = (Vector2.new(sp.X, sp.Y) - cursor).Magnitude
                        if px <= fov then
                            local dist = (part.Position - cam.CFrame.Position).Magnitude
                            if (not requireVisible) or hasLOS(c, part) then
                                local score
                                if mode == "distance" then
                                    score = dist
                                elseif mode == "health" then
                                    local h = c:FindFirstChildOfClass("Humanoid")
                                    score = h and h.Health or 9999
                                else
                                    score = px
                                end
                                if score < bestScore then
                                    bestScore = score
                                    best = { plr = plr, char = c, part = part,
                                             dist = dist, px = px,
                                             screen = Vector2.new(sp.X, sp.Y) }
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local function refreshTarget()
    local pick
    if F.silent_enabled then
        pick = selectTarget(F.silent_fov, F.silent_part, "cursor", F.silent_wallcheck)
    elseif F.aim_enabled then
        pick = selectTarget(F.aim_fov, F.aim_part, F.aim_mode, F.aim_visible)
    elseif F.rage_enabled then
        pick = selectTarget(9999, F.rage_part, "distance", F.rage_visible)
    elseif F.trigger_enabled then
        pick = selectTarget(F.trigger_px, F.aim_part, "cursor", true)
    end

    if pick then
        local pos = predictPosition(pick.part, F.silent_enabled and F.silent_prediction
            or (F.aim_enabled and F.aim_prediction or 0))
        CACHE.target = pick.plr
        CACHE.char = pick.char
        CACHE.part = pick.part
        CACHE.pos = pos
        CACHE.screen = pick.screen
        CACHE.cframe = CFrame.new(pos)
        CACHE.dist = pick.dist
        CACHE.px = pick.px
        CACHE.stamp = os.clock()
    else
        CACHE.target = nil
        CACHE.char = nil
        CACHE.part = nil
    end
end

task.spawn(function()
    while task.wait(1 / 60) do refreshTarget() end
end)

-- ---------------------------------------------------------------------------
-- hooks  (O(1) only; no acquisition inside)
-- ---------------------------------------------------------------------------
local lastHitmarker = 0
local hookState = { namecall = false, mouse = false }

local function installNamecall()
    local ok, err = pcall(function()
        local oldNamecall
        oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
            if checkcaller and checkcaller() then return oldNamecall(self, ...) end
            if getnamecallmethod() ~= "FireServer" then return oldNamecall(self, ...) end
            if self ~= MainEvent then return oldNamecall(self, ...) end
            if not F.silent_enabled then return oldNamecall(self, ...) end
            if not CACHE.part then return oldNamecall(self, ...) end
            if math.random(1, 100) > F.silent_chance then
                return oldNamecall(self, ...)
            end

            local a = table.pack(...)
            local patched = false

            -- find the command string inside the first three args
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
                        local part = CACHE.part
                        local pos = CACHE.pos
                        if typeof(payload[1]) == "table" then
                            for k = 1, #payload[1] do
                                local p = payload[1][k]
                                if typeof(p) == "table" then
                                    p.Position = pos
                                    p.Instance = part
                                    p.Normal = pos
                                end
                            end
                        end
                        if typeof(payload[2]) == "table" then
                            for k = 1, #payload[2] do
                                local q = payload[2][k]
                                if typeof(q) == "table" then
                                    q.thePart = part
                                    q.theOffset = Vector3.zero
                                end
                            end
                        end
                        if typeof(payload[3]) == "Vector3" then payload[3] = pos end
                        patched = true
                    end
                end
            end

            if patched then
                lastHitmarker = os.clock()
                return oldNamecall(self, table.unpack(a, 1, a.n))
            end
            return oldNamecall(self, ...)
        end)
    end)
    hookState.namecall = ok
    if not ok then warnLog("namecall hook failed: %s", tostring(err)) end
end

-- optional mouse ray override: cached cframe only, zero work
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
-- gun actions
-- ---------------------------------------------------------------------------
local function setServerAim(pos)
    if not pos then return end
    pcall(function() MainEvent:FireServer("UpdateMousePos", pos) end)
end

local function directShot(part)
    if not part then return false end
    local gun = getGun()
    if not gun then return false end
    local handle = gun:FindFirstChild("Handle")
    if not handle then return false end
    local pos = part.Position
    local pellets, attach = {}, {}
    for i = 1, 5 do
        pellets[i] = { Normal = pos, Instance = part, Position = pos }
        attach[i] = { thePart = part, theOffset = Vector3.zero }
    end
    local ok = pcall(function()
        MainEvent:FireServer("Shoot",
            { pellets, attach, handle.Position, handle.Position, workspace:GetServerTimeNow() })
    end)
    return ok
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
    pcall(function() gun:Activate() end)
    return true
end

local function fireAtCache()
    if not CACHE.part then return false end
    if F.rage_mode == "direct" then
        return directShot(CACHE.part)
    end
    setServerAim(CACHE.pos)
    return activateGun()
end

-- pre-aim: push the server-side mouse position the instant a gun is activated.
-- this is the same remote the gun client uses, so the shot leaves already aimed.
task.spawn(function()
    local wired = {}
    while task.wait(0.4) do
        if F.silent_bypass or F.mouse_hook then
            if F.mouse_hook then installMouseHook() end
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
local drawAimFov = dnew("Circle")
local drawSilentFov = dnew("Circle")
local drawTracer = dnew("Line")
local drawCrossH = dnew("Line")
local drawCrossV = dnew("Line")
local drawHitmark = dnew("Line")
local drawTargetInfo = dnew("Text")

local function chamFor(plr, on)
    local c = charOf(plr)
    if not c then return end
    local hl = c:FindFirstChild("rahed_cham")
    if on then
        if not hl then
            local h = Instance.new("Highlight")
            h.Name = "rahed_cham"
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.FillColor = Color3.fromRGB(200, 40, 40)
            h.OutlineColor = Color3.fromRGB(255, 255, 255)
            h.FillTransparency = 0.65
            h.Parent = c
        end
    elseif hl then
        hl:Destroy()
    end
end

local function skeleton(plr, cache, model)
    if not F.esp_skeleton then
        if cache.bones then
            for _, l in ipairs(cache.bones) do l.Visible = false end
        end
        return
    end
    local points = {}
    local order = { "Head", "UpperTorso", "LowerTorso" }
    for _, name in ipairs(order) do
        local p = model:FindFirstChild(name)
        if p then table.insert(points, p.Position) end
    end
    if #points < 2 then return end
    cache.bones = cache.bones or {}
    for i = 1, #points - 1 do
        local line = cache.bones[i]
        if not line then
            line = dnew("Line")
            cache.bones[i] = line
        end
        if line then
            local a = workspace.CurrentCamera:WorldToViewportPoint(points[i])
            local b = workspace.CurrentCamera:WorldToViewportPoint(points[i + 1])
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
                local root = c:FindFirstChild("HumanoidRootPart")
                local head = c:FindFirstChild("Head")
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

                        local hp = c:FindFirstChild("UpperTorso") or c:FindFirstChild("LowerTorso")
                        if hp then
                            local top = cam:WorldToViewportPoint(head.Position + Vector3.new(0, 1, 0))
                            local bottom = cam:WorldToViewportPoint(hp.Position - Vector3.new(0, 1, 0))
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
                                    cache.fill.Transparency = 0.75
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
                                    cache.dist.Color = Color3.fromRGB(210, 210, 210)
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
                                skeleton(plr, cache, c)
                            end
                        end
                        chamFor(plr, F.esp_chams)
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
            if cache.bones then
                for _, l in ipairs(cache.bones) do l.Visible = false end
            end
            chamFor(plr, false)
        end
    end
end

local function drawHUD()
    local cam = workspace.CurrentCamera
    local cursor = mousePos()
    local center = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)

    if drawAimFov then
        drawAimFov.Position = cursor
        drawAimFov.Radius = F.aim_fov
        drawAimFov.Thickness = 1
        drawAimFov.Filled = false
        drawAimFov.Color = Color3.fromRGB(220, 50, 50)
        drawAimFov.Visible = F.aim_enabled and F.aim_show_fov
    end
    if drawSilentFov then
        drawSilentFov.Position = cursor
        drawSilentFov.Radius = F.silent_fov
        drawSilentFov.Thickness = 1
        drawSilentFov.Filled = false
        drawSilentFov.Color = Color3.fromRGB(255, 255, 255)
        drawSilentFov.Visible = F.silent_enabled and F.silent_show_fov
    end
    if drawCrossH and drawCrossV then
        drawCrossH.From = Vector2.new(center.X - 5, center.Y)
        drawCrossH.To = Vector2.new(center.X + 5, center.Y)
        drawCrossV.From = Vector2.new(center.X, center.Y - 5)
        drawCrossV.To = Vector2.new(center.X, center.Y + 5)
        drawCrossH.Thickness = 1
        drawCrossV.Thickness = 1
        drawCrossH.Color = Color3.fromRGB(255, 255, 255)
        drawCrossV.Color = Color3.fromRGB(255, 255, 255)
        drawCrossH.Visible = true
        drawCrossV.Visible = true
    end
    if drawTracer then
        drawTracer.Visible = false
        if F.esp_tracer and CACHE.part then
            drawTracer.From = Vector2.new(center.X, cam.ViewportSize.Y)
            drawTracer.To = CACHE.screen
            drawTracer.Thickness = 1
            drawTracer.Color = Color3.fromRGB(255, 70, 70)
            drawTracer.Visible = true
        end
    end
    if drawHitmark then
        drawHitmark.Visible = false
        if os.clock() - lastHitmarker < 0.15 then
            drawHitmark.From = Vector2.new(center.X - 7, center.Y - 7)
            drawHitmark.To = Vector2.new(center.X + 7, center.Y + 7)
            drawHitmark.Thickness = 1
            drawHitmark.Color = Color3.fromRGB(255, 255, 255)
            drawHitmark.Visible = true
        end
    end
    if drawTargetInfo then
        drawTargetInfo.Visible = CACHE.target ~= nil
        if CACHE.target then
            local hum = CACHE.char and CACHE.char:FindFirstChildOfClass("Humanoid")
            drawTargetInfo.Text = ("%s   %d hp   %d m")
                :format(CACHE.target.Name, hum and math.floor(hum.Health) or 0,
                    math.floor(CACHE.dist))
            drawTargetInfo.Size = 13
            drawTargetInfo.Outline = true
            drawTargetInfo.Color = Color3.fromRGB(255, 210, 210)
            drawTargetInfo.Position = Vector2.new(18, 56)
        end
    end
end

-- ---------------------------------------------------------------------------
-- aimbot: camera runs after the default camera update
-- ---------------------------------------------------------------------------
RunService:BindToRenderStep("rahed_aim", Enum.RenderPriority.Camera.Value + 1, function(dt)
    if not F.aim_enabled or not CACHE.part then return end
    local cam = workspace.CurrentCamera
    local goal = CFrame.lookAt(cam.CFrame.Position, CACHE.pos)
    local base = 1 - math.clamp(F.aim_smooth / 100, 0, 0.95)
    local alpha = math.clamp(base * dt * 20, 0.02, 1)
    if F.aim_humanize > 0 then
        local j = F.aim_humanize * 0.00015
        goal = goal * CFrame.Angles((math.random() - 0.5) * j, (math.random() - 0.5) * j, 0)
    end
    cam.CFrame = cam.CFrame:Lerp(goal, alpha)
end)

local drawErrLogged = false
RunService.RenderStepped:Connect(function()
    local ok, err = pcall(function()
        drawESP()
        drawHUD()
    end)
    if not ok and not drawErrLogged then
        drawErrLogged = true
        warnLog("draw: %s", tostring(err))
    end
end)

-- ---------------------------------------------------------------------------
-- triggerbot
-- ---------------------------------------------------------------------------
local lastTrigger = 0
RunService.Heartbeat:Connect(function()
    if not F.trigger_enabled or not CACHE.part then return end
    if CACHE.px > F.trigger_px then return end
    if os.clock() - lastTrigger < F.trigger_delay then return end
    if not getGun() then return end
    if F.rage_mode == "direct" then
        directShot(CACHE.part)
    else
        setServerAim(CACHE.pos)
        activateGun()
    end
    lastTrigger = os.clock()
end)

-- ---------------------------------------------------------------------------
-- ragebot
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.02) do
        if F.rage_enabled and CACHE.part then
            local gun = getGun()
            if gun then
                local cd = gunNum(gun, "ShootingCooldown", 0.12)
                local range = math.min(F.rage_range, gunNum(gun, "Range", F.rage_range))
                if CACHE.dist <= range then
                    if fireAtCache() then
                        task.wait(math.max(cd, 0.03))
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- reach
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.02) do
        if F.reach_enabled and firetouchinterest then
            pcall(function()
                local c = myChar()
                if not c or not isAttacking(c) then return end
                local root = c:FindFirstChild("HumanoidRootPart")
                if not root then return end
                local tool = c:FindFirstChildWhichIsA("Tool")
                local handle = tool and tool:FindFirstChild("Handle")
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr ~= LP then
                        local tc = charOf(plr)
                        local torso = tc and tc:FindFirstChild("UpperTorso")
                        if torso and not isDead(tc)
                            and (torso.Position - root.Position).Magnitude <= F.reach_range then
                            if handle then
                                firetouchinterest(handle, torso, 0)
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

-- ---------------------------------------------------------------------------
-- auto stomp
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.12) do
        if F.stomp_enabled then
            local c = myChar()
            local root = c and c:FindFirstChild("HumanoidRootPart")
            if root then
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr ~= LP then
                        local tc = charOf(plr)
                        if tc and isKO(tc) then
                            local lower = tc:FindFirstChild("LowerTorso") or tc:FindFirstChild("UpperTorso")
                            if lower and (lower.Position - root.Position).Magnitude <= F.stomp_range then
                                local store = root.CFrame
                                root.CFrame = CFrame.new(lower.Position + Vector3.new(0, 3, 0))
                                pcall(function() MainEvent:FireServer("Stomp") end)
                                task.wait(0.12)
                                if root.Parent then root.CFrame = store end
                            end
                        end
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- hitbox expander
-- ---------------------------------------------------------------------------
local hitboxSaved = {}
task.spawn(function()
    while task.wait(0.2) do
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
                        hrp.Size = Vector3.new(F.hitbox_size, F.hitbox_size, F.hitbox_size)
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

-- ---------------------------------------------------------------------------
-- movement + protection
-- ---------------------------------------------------------------------------
local flyBV, flyBG
local lastSafe = nil

task.spawn(function()
    while task.wait(0.1) do
        local c = myChar()
        local hum = c and c:FindFirstChildOfClass("Humanoid")
        local root = c and c:FindFirstChild("HumanoidRootPart")
        if hum and root then
            hum.WalkSpeed = F.speed_enabled and F.speed_value or 16
            hum.UseJumpPower = true
            hum.JumpPower = F.jump_enabled and F.jump_value or 50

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
                flyBV:Destroy()
                flyBV = nil
                if flyBG then flyBG:Destroy(); flyBG = nil end
            end
        end
    end
end)

task.spawn(function()
    while task.wait(0.3) do
        local root = myRoot()
        if root then
            if root.Position.Y > -20 then lastSafe = root.CFrame end
            if F.antivoid and root.Position.Y < -80 and lastSafe then
                root.CFrame = lastSafe
            end
        end
    end
end)

task.spawn(function()
    while task.wait(0.2) do
        if F.antistomp then
            local c = myChar()
            local hum = c and c:FindFirstChildOfClass("Humanoid")
            local root = c and c:FindFirstChild("HumanoidRootPart")
            if hum and root and hum.Health > 0 and hum.Health <= 8 then
                local store = root.CFrame
                root.CFrame = CFrame.new(root.Position.X, -700, root.Position.Z)
                task.wait(0.15)
                if root.Parent then root.CFrame = store end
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
-- keybinds
-- ---------------------------------------------------------------------------
local BINDS = {}
local syncers = {}

local function keyCode(name)
    if type(name) ~= "string" or name == "" then return nil end
    local ok, code = pcall(function() return Enum.KeyCode[name] end)
    return ok and code or nil
end

local function rebuildBinds()
    BINDS = {}
    local defs = {
        { "aim_enabled", F.aim_key },
        { "silent_enabled", F.silent_key },
        { "rage_enabled", F.rage_key },
        { "stomp_enabled", F.stomp_key },
        { "fly_enabled", F.fly_key },
        { "noclip_enabled", F.noclip_key },
    }
    for _, d in ipairs(defs) do
        local code = keyCode(d[2])
        if code then BINDS[code] = d[1] end
    end
end

local function syncAll()
    for _, fn in ipairs(syncers) do pcall(fn) end
end

rebuildBinds()

UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    local flag = BINDS[input.KeyCode]
    if flag then
        F[flag] = not F[flag]
        syncAll()
    end
end)

-- ---------------------------------------------------------------------------
-- ui
-- ---------------------------------------------------------------------------
local theme = {
    bg      = Color3.fromRGB(15, 15, 18),
    rail    = Color3.fromRGB(18, 18, 22),
    card    = Color3.fromRGB(22, 22, 27),
    row     = Color3.fromRGB(28, 28, 34),
    accent  = Color3.fromRGB(215, 45, 45),
    text    = Color3.fromRGB(236, 236, 242),
    dim     = Color3.fromRGB(138, 138, 150),
    stroke  = Color3.fromRGB(42, 42, 52),
}

local function corner(inst, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r or 6)
    c.Parent = inst
    return c
end

local function stroke(inst, color, thickness)
    local s = Instance.new("UIStroke")
    s.Color = color or theme.stroke
    s.Thickness = thickness or 1
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = inst
    return s
end

local gui = Instance.new("ScreenGui")
gui.Name = "rahed_rat_v3"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
do
    local ok = pcall(function() gui.Parent = gethui and gethui() or game:GetService("CoreGui") end)
    if not ok or not gui.Parent then
        gui.Parent = LP:WaitForChild("PlayerGui")
    end
end

local win = Instance.new("Frame")
win.Size = UDim2.fromOffset(600, 470)
win.Position = UDim2.fromOffset(160, 120)
win.BackgroundColor3 = theme.bg
win.BorderSizePixel = 0
win.Active = true
win.Parent = gui
corner(win, 8)
stroke(win, Color3.fromRGB(70, 20, 20), 1)

local accentBar = Instance.new("Frame")
accentBar.Size = UDim2.new(1, 0, 0, 2)
accentBar.BackgroundColor3 = theme.accent
accentBar.BorderSizePixel = 0
accentBar.Parent = win

local titleBar = Instance.new("Frame")
titleBar.Size = UDim2.new(1, 0, 0, 36)
titleBar.BackgroundTransparency = 1
titleBar.Parent = win

local titleLabel = Instance.new("TextLabel")
titleLabel.Size = UDim2.fromOffset(260, 36)
titleLabel.Position = UDim2.fromOffset(14, 0)
titleLabel.BackgroundTransparency = 1
titleLabel.Font = Enum.Font.GothamBold
titleLabel.TextSize = 15
titleLabel.TextColor3 = theme.text
titleLabel.TextXAlignment = Enum.TextXAlignment.Left
titleLabel.Text = "rahed rat"
titleLabel.Parent = titleBar

local versionLabel = Instance.new("TextLabel")
versionLabel.Size = UDim2.fromOffset(80, 36)
versionLabel.Position = UDim2.fromOffset(104, 0)
versionLabel.BackgroundTransparency = 1
versionLabel.Font = Enum.Font.Code
versionLabel.TextSize = 11
versionLabel.TextColor3 = theme.accent
versionLabel.TextXAlignment = Enum.TextXAlignment.Left
versionLabel.Text = "v3"
versionLabel.Parent = titleBar

local statusChip = Instance.new("TextLabel")
statusChip.Size = UDim2.fromOffset(150, 18)
statusChip.Position = UDim2.new(1, -200, 0, 9)
statusChip.BackgroundColor3 = theme.row
statusChip.Font = Enum.Font.Code
statusChip.TextSize = 10
statusChip.TextColor3 = theme.dim
statusChip.Text = "place " .. PLACE
statusChip.Parent = titleBar
corner(statusChip, 9)

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.fromOffset(24, 24)
closeBtn.Position = UDim2.new(1, -34, 0, 6)
closeBtn.BackgroundColor3 = theme.row
closeBtn.Text = "×"
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 14
closeBtn.TextColor3 = theme.dim
closeBtn.AutoButtonColor = false
closeBtn.Parent = titleBar
corner(closeBtn, 5)
closeBtn.MouseButton1Click:Connect(function() win.Visible = false end)

local rail = Instance.new("Frame")
rail.Size = UDim2.new(0, 128, 1, -60)
rail.Position = UDim2.fromOffset(0, 36)
rail.BackgroundColor3 = theme.rail
rail.BorderSizePixel = 0
rail.Parent = win

local railLayout = Instance.new("UIListLayout")
railLayout.Padding = UDim.new(0, 2)
railLayout.SortOrder = Enum.SortOrder.LayoutOrder
railLayout.Parent = rail

local body = Instance.new("Frame")
body.Size = UDim2.new(1, -128, 1, -60)
body.Position = UDim2.fromOffset(128, 36)
body.BackgroundTransparency = 1
body.Parent = win

local footer = Instance.new("Frame")
footer.Size = UDim2.new(1, 0, 0, 24)
footer.Position = UDim2.new(0, 0, 1, -24)
footer.BackgroundColor3 = theme.rail
footer.BorderSizePixel = 0
footer.Parent = win

local footerText = Instance.new("TextLabel")
footerText.Size = UDim2.new(1, -16, 1, 0)
footerText.Position = UDim2.fromOffset(8, 0)
footerText.BackgroundTransparency = 1
footerText.Font = Enum.Font.Code
footerText.TextSize = 10
footerText.TextColor3 = theme.dim
footerText.TextXAlignment = Enum.TextXAlignment.Left
footerText.Text = "ready"
footerText.Parent = footer

local pages, pageButtons = {}, {}
local currentPage

local function makePage(name)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 30)
    btn.BackgroundColor3 = theme.rail
    btn.BackgroundTransparency = 1
    btn.BorderSizePixel = 0
    btn.Text = "  " .. name
    btn.Font = Enum.Font.Gotham
    btn.TextSize = 12
    btn.TextColor3 = theme.dim
    btn.TextXAlignment = Enum.TextXAlignment.Left
    btn.AutoButtonColor = false
    btn.Parent = rail
    pageButtons[name] = btn

    local frame = Instance.new("ScrollingFrame")
    frame.Size = UDim2.fromScale(1, 1)
    frame.BackgroundTransparency = 1
    frame.BorderSizePixel = 0
    frame.ScrollBarThickness = 3
    frame.ScrollBarImageColor3 = theme.accent
    frame.CanvasSize = UDim2.new()
    frame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    frame.Visible = false
    frame.Parent = body

    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 10)
    pad.PaddingRight = UDim.new(0, 6)
    pad.PaddingTop = UDim.new(0, 8)
    pad.PaddingBottom = UDim.new(0, 8)
    pad.Parent = frame

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 8)
    layout.Parent = frame

    pages[name] = frame

    btn.MouseButton1Click:Connect(function()
        for n, f in pairs(pages) do f.Visible = (n == name) end
        for n, b in pairs(pageButtons) do
            b.TextColor3 = (n == name) and theme.text or theme.dim
            b.BackgroundTransparency = (n == name) and 0 or 1
            b.BackgroundColor3 = theme.row
        end
    end)

    if not currentPage then
        currentPage = name
        frame.Visible = true
        btn.TextColor3 = theme.text
        btn.BackgroundTransparency = 0
        btn.BackgroundColor3 = theme.row
    end
    return frame
end

local function card(parent, title)
    local c = Instance.new("Frame")
    c.Size = UDim2.new(1, -4, 0, 0)
    c.AutomaticSize = Enum.AutomaticSize.Y
    c.BackgroundColor3 = theme.card
    c.BorderSizePixel = 0
    c.Parent = parent
    corner(c, 6)
    stroke(c, theme.stroke, 1)

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingBottom = UDim.new(0, 6)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    pad.Parent = c

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 4)
    layout.Parent = c

    if title then
        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, 0, 0, 16)
        l.BackgroundTransparency = 1
        l.Font = Enum.Font.GothamBold
        l.TextSize = 11
        l.TextColor3 = theme.accent
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.Text = title:upper()
        l.Parent = c
    end
    return c
end

local function toggle(parent, text, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, 0, 0, 22)
    row.BackgroundColor3 = theme.row
    row.BackgroundTransparency = 1
    row.Text = ""
    row.AutoButtonColor = false
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -40, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = theme.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Text = text
    l.Parent = row

    local track = Instance.new("Frame")
    track.Size = UDim2.fromOffset(28, 14)
    track.Position = UDim2.new(1, -28, 0.5, -7)
    track.BackgroundColor3 = theme.stroke
    track.BorderSizePixel = 0
    track.Parent = row
    corner(track, 7)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(10, 10)
    knob.Position = UDim2.fromOffset(2, 2)
    knob.BackgroundColor3 = theme.dim
    knob.BorderSizePixel = 0
    knob.Parent = track
    corner(knob, 5)

    local function paint()
        local on = F[flag] and true or false
        track.BackgroundColor3 = on and theme.accent or theme.stroke
        knob.BackgroundColor3 = on and Color3.fromRGB(255, 255, 255) or theme.dim
        Tween:Create(knob, TweenInfo.new(0.12), {
            Position = on and UDim2.fromOffset(16, 2) or UDim2.fromOffset(2, 2),
        }):Play()
        l.TextColor3 = on and theme.text or Color3.fromRGB(200, 200, 210)
    end
    paint()
    table.insert(syncers, paint)

    row.MouseButton1Click:Connect(function()
        F[flag] = not F[flag]
        paint()
    end)
    row.MouseEnter:Connect(function() row.BackgroundTransparency = 0.65 end)
    row.MouseLeave:Connect(function() row.BackgroundTransparency = 1 end)
end

local function slider(parent, text, flag, min, max, increment)
    increment = increment or 1
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, 0, 0, 32)
    row.BackgroundTransparency = 1
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -50, 0, 14)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = theme.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local v = Instance.new("TextLabel")
    v.Size = UDim2.fromOffset(50, 14)
    v.Position = UDim2.new(1, -50, 0, 0)
    v.BackgroundTransparency = 1
    v.Font = Enum.Font.Code
    v.TextSize = 11
    v.TextColor3 = theme.accent
    v.TextXAlignment = Enum.TextXAlignment.Right
    v.Parent = row

    local track = Instance.new("Frame")
    track.Size = UDim2.new(1, 0, 0, 4)
    track.Position = UDim2.new(0, 0, 0, 20)
    track.BackgroundColor3 = theme.stroke
    track.BorderSizePixel = 0
    track.Parent = row
    corner(track, 2)

    local fillBar = Instance.new("Frame")
    fillBar.Size = UDim2.new(0, 0, 1, 0)
    fillBar.BackgroundColor3 = theme.accent
    fillBar.BorderSizePixel = 0
    fillBar.Parent = track
    corner(fillBar, 2)

    local function paint()
        local frac = math.clamp((F[flag] - min) / math.max(max - min, 1e-6), 0, 1)
        fillBar.Size = UDim2.fromScale(frac, 1)
        l.Text = text
        if increment < 1 then
            v.Text = ("%.2f"):format(F[flag])
        else
            v.Text = tostring(math.floor(F[flag]))
        end
    end
    paint()
    table.insert(syncers, paint)

    local dragging = false
    local function update(input)
        local rel = math.clamp((input.Position.X - track.AbsolutePosition.X)
            / math.max(track.AbsoluteSize.X, 1), 0, 1)
        local raw = min + (max - min) * rel
        raw = math.floor(raw / increment + 0.5) * increment
        F[flag] = raw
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
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            update(i)
        end
    end)
end

local function dropdown(parent, text, flag, options)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, 0, 0, 22)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.AutoButtonColor = false
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -16, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = theme.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local arrow = Instance.new("TextLabel")
    arrow.Size = UDim2.fromOffset(16, 22)
    arrow.Position = UDim2.new(1, -16, 0, 0)
    arrow.BackgroundTransparency = 1
    arrow.Font = Enum.Font.Code
    arrow.TextSize = 11
    arrow.TextColor3 = theme.dim
    arrow.Text = "v"
    arrow.Parent = row

    local function paint()
        l.Text = text .. ":  " .. tostring(F[flag])
    end
    paint()

    local list = Instance.new("Frame")
    list.Size = UDim2.new(1, 0, 0, 0)
    list.AutomaticSize = Enum.AutomaticSize.Y
    list.Visible = false
    list.BackgroundColor3 = theme.row
    list.BorderSizePixel = 0
    list.Parent = parent
    corner(list, 5)
    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 1)
    layout.Parent = list
    local lp = Instance.new("UIPadding")
    lp.PaddingTop = UDim.new(0, 2)
    lp.PaddingBottom = UDim.new(0, 2)
    lp.Parent = list

    for _, opt in ipairs(options) do
        local ob = Instance.new("TextButton")
        ob.Size = UDim2.new(1, 0, 0, 20)
        ob.BackgroundTransparency = 1
        ob.Text = "   " .. tostring(opt)
        ob.Font = Enum.Font.Gotham
        ob.TextSize = 11
        ob.TextColor3 = theme.dim
        ob.TextXAlignment = Enum.TextXAlignment.Left
        ob.AutoButtonColor = false
        ob.Parent = list
        ob.MouseEnter:Connect(function() ob.TextColor3 = theme.text end)
        ob.MouseLeave:Connect(function() ob.TextColor3 = theme.dim end)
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

local function keybind(parent, text, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, 0, 0, 22)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.AutoButtonColor = false
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Gotham
    l.TextSize = 11
    l.TextColor3 = theme.text
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local waiting = false
    local function paint()
        l.Text = text .. ":  " .. (waiting and "[press key]" or tostring(F[flag]))
        l.TextColor3 = waiting and theme.accent or theme.text
    end
    paint()

    row.MouseButton1Click:Connect(function()
        waiting = true
        paint()
    end)
    UIS.InputBegan:Connect(function(input)
        if waiting and input.UserInputType == Enum.UserInputType.Keyboard then
            F[flag] = input.KeyCode.Name
            waiting = false
            paint()
            rebuildBinds()
        end
    end)
end

local function button(parent, text, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, 0, 0, 24)
    b.BackgroundColor3 = theme.row
    b.BorderSizePixel = 0
    b.Text = text
    b.Font = Enum.Font.Gotham
    b.TextSize = 11
    b.TextColor3 = theme.text
    b.AutoButtonColor = false
    b.Parent = parent
    corner(b, 5)
    stroke(b, theme.stroke, 1)
    b.MouseEnter:Connect(function() b.BackgroundColor3 = Color3.fromRGB(46, 26, 30) end)
    b.MouseLeave:Connect(function() b.BackgroundColor3 = theme.row end)
    b.MouseButton1Click:Connect(cb)
end

-- drag window
do
    local dragging, startInput, startPos
    titleBar.InputBegan:Connect(function(i)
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
-- pages content
-- ---------------------------------------------------------------------------
do
    local p = makePage("aim")
    local c = card(p, "aimbot")
    toggle(c, "enabled", "aim_enabled")
    slider(c, "fov radius", "aim_fov", 20, 700, 1)
    slider(c, "smoothing", "aim_smooth", 1, 100, 1)
    dropdown(c, "target mode", "aim_mode", MODES)
    dropdown(c, "hit part", "aim_part", PARTS)
    slider(c, "prediction", "aim_prediction", 0, 0.5, 0.01)
    slider(c, "humanize", "aim_humanize", 0, 3, 0.1)
    toggle(c, "sticky target", "aim_sticky")
    toggle(c, "visible only", "aim_visible")
    toggle(c, "show fov", "aim_show_fov")
    keybind(c, "key", "aim_key")

    local c2 = card(p, "triggerbot")
    toggle(c2, "enabled", "trigger_enabled")
    slider(c2, "radius px", "trigger_px", 4, 60, 1)
    slider(c2, "delay", "trigger_delay", 0.02, 0.5, 0.01)
end

do
    local p = makePage("silent")
    local c = card(p, "silent aim")
    toggle(c, "enabled", "silent_enabled")
    slider(c, "fov radius", "silent_fov", 20, 700, 1)
    slider(c, "hitchance", "silent_chance", 1, 100, 1)
    slider(c, "prediction", "silent_prediction", 0, 0.5, 0.01)
    dropdown(c, "hit part", "silent_part", PARTS)
    toggle(c, "wall check", "silent_wallcheck")
    toggle(c, "show fov", "silent_show_fov")
    toggle(c, "pre-aim remote", "silent_bypass")
    toggle(c, "mouse ray hook", "mouse_hook")
    keybind(c, "key", "silent_key")

    local c2 = card(p, "ragebot")
    toggle(c2, "enabled", "rage_enabled")
    slider(c2, "range", "rage_range", 30, 500, 1)
    dropdown(c2, "hit part", "rage_part", PARTS)
    dropdown(c2, "fire mode", "rage_mode", { "activate", "direct" })
    toggle(c2, "visible only", "rage_visible")
    keybind(c2, "key", "rage_key")
end

do
    local p = makePage("visuals")
    local c = card(p, "esp")
    toggle(c, "box", "esp_box")
    toggle(c, "fill", "esp_fill")
    toggle(c, "name", "esp_name")
    toggle(c, "health bar", "esp_hp")
    toggle(c, "distance", "esp_dist")
    toggle(c, "weapon", "esp_tool")
    toggle(c, "chams", "esp_chams")
    toggle(c, "skeleton", "esp_skeleton")
    toggle(c, "tracer", "esp_tracer")
    slider(c, "max distance", "esp_max", 100, 3000, 10)

    local c2 = card(p, "world")
    toggle(c2, "fullbright", "fullbright")
end

do
    local p = makePage("combat")
    local c = card(p, "melee")
    toggle(c, "reach", "reach_enabled")
    slider(c, "reach range", "reach_range", 10, 60, 1)
    toggle(c, "auto stomp", "stomp_enabled")
    slider(c, "stomp range", "stomp_range", 5, 40, 1)
    keybind(c, "stomp key", "stomp_key")

    local c2 = card(p, "gun")
    toggle(c2, "auto reload", "autoreload")
    toggle(c2, "ko check", "kocheck")
    toggle(c2, "forcefield check", "ff_check")

    local c3 = card(p, "hitbox")
    toggle(c3, "expander", "hitbox_enabled")
    slider(c3, "size", "hitbox_size", 2, 20, 1)
end

do
    local p = makePage("movement")
    local c = card(p, "locomotion")
    toggle(c, "speed", "speed_enabled")
    slider(c, "speed value", "speed_value", 16, 60, 1)
    toggle(c, "jump", "jump_enabled")
    slider(c, "jump value", "jump_value", 50, 200, 1)
    toggle(c, "fly", "fly_enabled")
    slider(c, "fly speed", "fly_speed", 10, 200, 1)
    toggle(c, "noclip", "noclip_enabled")
    toggle(c, "infinite stamina", "stamina_enabled")
    keybind(c, "fly key", "fly_key")
    keybind(c, "noclip key", "noclip_key")

    local c2 = card(p, "protection")
    toggle(c2, "anti void", "antivoid")
    toggle(c2, "anti stomp", "antistomp")
end

do
    local p = makePage("misc")
    local c = card(p, "session")
    toggle(c, "ignore friends", "friends_check")
    toggle(c, "chat spam", "chat_spam")
    button(c, "rejoin", function()
        pcall(function() game:GetService("TeleportService"):Teleport(game.PlaceId, LP) end)
    end)
    button(c, "dump diagnostics", function()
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
            "target px  : " .. string.format("%.1f", CACHE.px),
        }
        for _, line in ipairs(lines) do print("[rahed rat] " .. line) end
        toast("diagnostics", "printed to console")
    end)
    button(c, "unload", function()
        F.aim_enabled = false
        F.silent_enabled = false
        F.rage_enabled = false
        F.fly_enabled = false
        for _, d in ipairs(drawings) do pcall(function() d:Remove() end) end
        for _, plr in ipairs(Players:GetPlayers()) do chamFor(plr, false) end
        if flyBV then flyBV:Destroy() end
        if flyBG then flyBG:Destroy() end
        pcall(function() RunService:UnbindFromRenderStep("rahed_aim") end)
        gui:Destroy()
        getgenv().rahed_rat = false
        print("[rahed rat] unloaded")
    end)
end

-- ---------------------------------------------------------------------------
-- status footer
-- ---------------------------------------------------------------------------
local frameCount, fpsValue = 0, 60
RunService.RenderStepped:Connect(function()
    frameCount += 1
end)

task.spawn(function()
    while task.wait(1) do
        fpsValue = frameCount
        frameCount = 0
    end
end)

task.spawn(function()
    while task.wait(0.25) do
        local gun = getGun()
        local bits = {
            IS_DAHOOD and "dahood" or ("place " .. PLACE),
            "gun: " .. (gun and gun.Name or "-"),
            "ammo: " .. tostring(ammoOf(gun) or "-"),
            "tgt: " .. (CACHE.target and CACHE.target.Name or "-"),
            "px: " .. string.format("%.0f", CACHE.px),
            ("%d fps"):format(fpsValue),
        }
        footerText.Text = table.concat(bits, "   |   ")
    end
end)

-- toasts
local toastHolder = Instance.new("Frame")
toastHolder.Size = UDim2.fromOffset(240, 200)
toastHolder.Position = UDim2.new(1, -252, 0, 60)
toastHolder.BackgroundTransparency = 1
toastHolder.Parent = gui
local toastLayout = Instance.new("UIListLayout")
toastLayout.Padding = UDim.new(0, 4)
toastLayout.Parent = toastHolder

local function flushToasts()
    for _, item in ipairs(toastStack) do
        local f = Instance.new("Frame")
        f.Size = UDim2.new(1, 0, 0, 34)
        f.BackgroundColor3 = theme.card
        f.BorderSizePixel = 0
        f.Parent = toastHolder
        corner(f, 5)
        stroke(f, theme.accent, 1)
        local t = Instance.new("TextLabel")
        t.Size = UDim2.new(1, -10, 1, 0)
        t.Position = UDim2.fromOffset(6, 0)
        t.BackgroundTransparency = 1
        t.Font = Enum.Font.Gotham
        t.TextSize = 10
        t.TextColor3 = theme.text
        t.TextXAlignment = Enum.TextXAlignment.Left
        t.TextWrapped = true
        t.Text = item.title .. (item.text ~= "" and ("\n" .. item.text) or "")
        t.Parent = f
        task.delay(3, function()
            pcall(function()
                Tween:Create(f, TweenInfo.new(0.25), { BackgroundTransparency = 1 }):Play()
                Tween:Create(t, TweenInfo.new(0.25), { TextTransparency = 1 }):Play()
            end)
            task.wait(0.3)
            f:Destroy()
        end)
    end
    toastStack = {}
end

task.spawn(function()
    while task.wait(0.2) do flushToasts() end
end)

-- ---------------------------------------------------------------------------
-- menu key / boot
-- ---------------------------------------------------------------------------
UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    if input.KeyCode == Enum.KeyCode.RightShift then
        win.Visible = not win.Visible
    end
end)

getgenv().rahed_rat = true
toast("rahed rat v3", ("loaded - %d players"):format(#Players:GetPlayers()))
log("v3 online | gun=%s | hooks=%s",
    getGun() and getGun().Name or "none", tostring(hookState.namecall))
