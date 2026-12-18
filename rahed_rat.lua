-- =============================================================================
--  RAHED RAT  |  Da Hood
--  Luau / executor-side.  No key, no webhook, no telemetry.
--
--  Remote map (Da Hood, current builds):
--    ReplicatedStorage.MainEvent:FireServer("Shoot", {
--        { {Normal=, Instance=, Position=} x5 },   -- pellet hits
--        { {thePart=, theOffset=} x5 },            -- attachment
--        origin, origin, workspace:GetServerTimeNow()
--    })
--    MainEvent:FireServer("ShootGun", handle, origin, hitPos, hitPart, normal[, time])  -- legacy
--    MainEvent:FireServer("Reload", tool)
--    MainEvent:FireServer("Stomp")
--
--  Character map: workspace.Players[name] mirror, character.BodyEffects
--  { "K.O", "Attacking", "Reload", "Movement", "Defense", "Armor", "Block" }
--  Gun tool children: Handle, Ammo, Range, ShootingCooldown
-- =============================================================================

if not game:IsLoaded() then game.Loaded:Wait() end

local Players    = game:GetService("Players")
local RS         = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UIS        = game:GetService("UserInputService")
local Lighting   = game:GetService("Lighting")
local Http       = game:GetService("HttpService")
local LP         = Players.LocalPlayer

local function notify(title, text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification",
            { Title = title, Text = text, Duration = 3 })
    end)
    print(("[rahed rat] %s :: %s"):format(title, text))
end

local MainEvent
for _ = 1, 200 do
    MainEvent = RS:FindFirstChild("MainEvent")
    if MainEvent then break end
    task.wait(0.1)
end
if not MainEvent then
    notify("rahed rat", "MainEvent missing - wrong game or not loaded")
    return
end

-- ---------------------------------------------------------------------------
-- flags
-- ---------------------------------------------------------------------------
local F = {
    -- aim
    aim_enabled = false, aim_key = "H", aim_fov = 200, aim_smooth = 45,
    aim_part = "Head", aim_prediction = 0.14, aim_visible = true, aim_show_fov = true,
    -- silent
    silent_enabled = false, silent_key = "E", silent_fov = 180,
    silent_part = "Head", silent_chance = 100, silent_wallcheck = true,
    silent_prediction = 0.14, silent_show_fov = true,
    -- trigger
    trigger_enabled = false, trigger_px = 18, trigger_delay = 0.06,
    -- rage
    rage_enabled = false, rage_key = "X", rage_part = "Head",
    rage_range = 300, rage_visible = true, rage_respect_cooldown = true,
    -- combat misc
    reach_enabled = true, reach_range = 45,
    stomp_enabled = false, stomp_key = "Q", stomp_range = 16, stomp_delay = 0.15,
    autoreload = true, kocheck = true, forcefield_check = true,
    -- visuals
    esp_box = true, esp_name = true, esp_hp = true, esp_dist = true,
    esp_chams = false, esp_fill = false, esp_max = 900, esp_tracer = false,
    -- movement
    speed_enabled = false, speed_value = 24,
    jump_enabled = false, jump_value = 50,
    fly_enabled = false, fly_key = "F", fly_speed = 55,
    noclip_enabled = false, noclip_key = "N",
    stamina_enabled = false,
    -- protection
    antivoid = true, antistomp = false,
    -- misc
    fullbright = true, chat_spam = false, chat_text = "rahed rat",
}

local PARTS = { "Head", "UpperTorso", "HumanoidRootPart", "LowerTorso" }

-- ---------------------------------------------------------------------------
-- character / player helpers
-- ---------------------------------------------------------------------------
local function mirror(plr)
    local folder = workspace:FindFirstChild("Players")
    local m = folder and folder:FindFirstChild(plr.Name)
    if m and m:FindFirstChild("HumanoidRootPart") then return m end
    return nil
end

local function charOf(plr)
    plr = plr or LP
    local c = plr.Character
    if c and c:FindFirstChild("HumanoidRootPart") then return c end
    return mirror(plr)
end

local function myChar() return charOf(LP) end
local function myRoot()
    local c = myChar()
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function myHum()
    local c = myChar()
    return c and c:FindFirstChildOfClass("Humanoid")
end

local function effects(c)
    return c and c:FindFirstChild("BodyEffects")
end

local function flagOf(c, name)
    local be = effects(c)
    local v = be and be:FindFirstChild(name)
    return v and v.Value
end

local function isKO(c) return flagOf(c, "K.O") == true end
local function isReloading(c) return flagOf(c, "Reload") == true end
local function isAttacking(c) return flagOf(c, "Attacking") == true end

local function hasForcefield(c)
    return c ~= nil and c:FindFirstChildOfClass("ForceField") ~= nil
end

local function dead(c)
    local h = c and c:FindFirstChildOfClass("Humanoid")
    return (not h) or h.Health <= 0
end

-- ---------------------------------------------------------------------------
-- gun helpers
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

local function ammoLeft(gun)
    local a = gun and gun:FindFirstChild("Ammo")
    return a and a.Value or 0
end

local function reload(gun)
    if not gun then return end
    pcall(function() MainEvent:FireServer("Reload", gun) end)
end

local function gunReady(gun)
    if not gun then return false end
    if isReloading(myChar()) then return false end
    local ammo = ammoLeft(gun)
    if ammo <= 0 then
        if F.autoreload then reload(gun) end
        return false
    end
    return true
end

-- ---------------------------------------------------------------------------
-- shooting
-- ---------------------------------------------------------------------------
local function makeShootArgs(origin, part)
    local pos = part.Position
    local pellets, attachments = {}, {}
    for i = 1, 5 do
        pellets[i] = { Normal = pos, Instance = part, Position = pos }
        attachments[i] = { thePart = part, theOffset = Vector3.zero }
    end
    return { pellets, attachments, origin, origin, workspace:GetServerTimeNow() }
end

local shootMode = "modern" -- "modern" | "legacy"

local function shootPart(gun, part)
    if not gun or not part or not gun.Parent then return false end
    local handle = gun:FindFirstChild("Handle")
    if not handle then return false end
    local origin = handle.Position

    if shootMode == "modern" then
        local ok = pcall(function()
            MainEvent:FireServer("Shoot", makeShootArgs(origin, part))
        end)
        if ok then return true end
        shootMode = "legacy"
    end

    local ok2 = pcall(function()
        MainEvent:FireServer("ShootGun", handle, origin, part.Position, part,
            Vector3.new(0, 0, -1), workspace:GetServerTimeNow())
    end)
    return ok2
end

local function fireAt(target)
    if not target then return false end
    local gun = getGun()
    if not gun then return false end
    if F.autoreload and ammoLeft(gun) <= 0 then reload(gun) end
    if not gunReady(gun) then return false end
    return shootPart(gun, target.part)
end

-- ---------------------------------------------------------------------------
-- target acquisition
-- ---------------------------------------------------------------------------
local rayParams = RaycastParams.new()
pcall(function() rayParams.FilterType = Enum.RaycastFilterType.Exclude end)
pcall(function() rayParams.FilterType = Enum.RaycastFilterType.Blacklist end)
rayParams.IgnoreWater = true

local function buildFilter(extra)
    local list = { }
    local c = myChar()
    if c then table.insert(list, c) end
    local ignored = workspace:FindFirstChild("Ignored")
    if ignored then table.insert(list, ignored) end
    local bush = workspace:FindFirstChild("Bush")
    if bush then table.insert(list, bush) end
    local vehicles = workspace:FindFirstChild("Vehicles")
    if vehicles then table.insert(list, vehicles) end
    if extra then
        for _, v in ipairs(extra) do
            if v then table.insert(list, v) end
        end
    end
    return list
end

local function canSee(model, part)
    rayParams.FilterDescendantsInstances = buildFilter({ model })
    local origin = workspace.CurrentCamera.CFrame.Position
    local hit = workspace:Raycast(origin, part.Position - origin, rayParams)
    if not hit then return true end
    return hit.Instance:IsDescendantOf(model)
end

local function mouseXY()
    local m = LP:GetMouse()
    return Vector2.new(m.X, m.Y)
end

local function screenOf(pos)
    local cam = workspace.CurrentCamera
    local sp, on = cam:WorldToViewportPoint(pos)
    if not on then return nil end
    return Vector2.new(sp.X, sp.Y)
end

local function candidates(fov, partName, visibleOnly, includeKO)
    local cam = workspace.CurrentCamera
    local cursor = mouseXY()
    local out = {}

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP then
            local c = charOf(plr)
            if c and not dead(c) then
                local okTarget = true
                if not includeKO and F.kocheck and isKO(c) then okTarget = false end
                if F.forcefield_check and hasForcefield(c) then okTarget = false end
                if okTarget then
                    local part = c:FindFirstChild(partName) or c:FindFirstChild("Head")
                    if part then
                        local screen = screenOf(part.Position)
                        if screen then
                            local px = (screen - cursor).Magnitude
                            if px <= fov then
                                local dist = (part.Position - cam.CFrame.Position).Magnitude
                                if (not visibleOnly) or canSee(c, part) then
                                    table.insert(out, {
                                        plr = plr, char = c, part = part,
                                        screen = screen, dist = dist, px = px,
                                    })
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    table.sort(out, function(a, b) return a.px < b.px end)
    return out
end

local function bestInRange(maxDist)
    local list = candidates(9999, F.rage_part, F.rage_visible, false)
    for _, t in ipairs(list) do
        if t.dist <= maxDist then return t end
    end
    return nil
end

local currentTarget = nil

-- ---------------------------------------------------------------------------
-- silent aim hooks
-- ---------------------------------------------------------------------------
local function isCaller()
    return checkcaller ~= nil and checkcaller() or false
end

local silentTarget = nil

local hookOK = pcall(function()
    local getMethod = getnamecallmethod or function() return "" end

    local oldNamecall
    oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
        if isCaller() then return oldNamecall(self, ...) end

        local method = getMethod()
        if not F.silent_enabled or (method ~= "FireServer" and method ~= "InvokeServer") then
            return oldNamecall(self, ...)
        end

        if self ~= MainEvent then return oldNamecall(self, ...) end

        local a = table.pack(...)
        local cmd = a[1]
        local ok, err = pcall(function()
            local t = candidates(F.silent_fov, F.silent_part, F.silent_wallcheck, false)[1]
            if not t then return end
            if math.random(1, 100) > F.silent_chance then return end
            local part = t.part
            local pos = part.Position

            if cmd == "Shoot" and typeof(a[2]) == "table" then
                local payload = a[2]
                for i = 1, 5 do
                    local p = typeof(payload[1]) == "table" and payload[1][i]
                    if typeof(p) == "table" then
                        p.Position = pos
                        p.Instance = part
                        p.Normal = pos
                    end
                    local q = typeof(payload[2]) == "table" and payload[2][i]
                    if typeof(q) == "table" then
                        q.thePart = part
                        q.theOffset = Vector3.zero
                    end
                end
                if typeof(payload[3]) == "Vector3" then payload[3] = pos end
                silentTarget = t
            elseif cmd == "ShootGun" then
                a[4] = pos
                a[5] = part
                if typeof(a[6]) == "Vector3" then a[6] = Vector3.new(0, 0, -1) end
                silentTarget = t
            end
        end)
        if not ok and err then
            warn("[rahed rat] silent hook: " .. tostring(err))
        end

        if cmd == "Shoot" or cmd == "ShootGun" then
            return oldNamecall(self, table.unpack(a, 1, a.n))
        end
        return oldNamecall(self, ...)
    end)
end)

-- mouse ray override for client-side hit detection
pcall(function()
    local mouse = LP:GetMouse()
    local oldIndex
    oldIndex = hookmetamethod(game, "__index", function(self, key)
        if not isCaller() and F.silent_enabled and self == mouse then
            local ok, res = pcall(function()
                local t = candidates(F.silent_fov, F.silent_part, F.silent_wallcheck, false)[1]
                if not t then return nil end
                if key == "Hit" then return CFrame.new(t.part.Position) end
                if key == "Target" then return t.part end
                if key == "UnitRay" then
                    local origin = workspace.CurrentCamera.CFrame.Position
                    return Ray.new(origin, (t.part.Position - origin).Unit)
                end
                return nil
            end)
            if ok and res ~= nil then return res end
        end
        return oldIndex(self, key)
    end)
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
local fovAim = dnew("Circle")
local fovSilent = dnew("Circle")
local tracer = dnew("Line")
local crossH = dnew("Line")
local crossV = dnew("Line")
local targetInfo = dnew("Text")

local function cham(plr, on)
    local c = charOf(plr)
    if not c then return end
    local hl = c:FindFirstChild("rahed_cham")
    if on and not hl then
        local h = Instance.new("Highlight")
        h.Name = "rahed_cham"
        h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        h.FillColor = Color3.fromRGB(160, 30, 30)
        h.OutlineColor = Color3.fromRGB(255, 255, 255)
        h.FillTransparency = 0.65
        h.Parent = c
    elseif (not on) and hl then
        hl:Destroy()
    end
end

local function espFrame()
    local cam = workspace.CurrentCamera
    local alive = {}

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP then
            local c = charOf(plr)
            if c and not dead(c) then
                local root = c:FindFirstChild("HumanoidRootPart")
                local head = c:FindFirstChild("Head")
                if root and head then
                    local dist = (root.Position - cam.CFrame.Position).Magnitude
                    if dist <= F.esp_max then
                        alive[plr] = true
                        local cache = espCache[plr]
                        if not cache then
                            cache = {
                                box = dnew("Square"), fill = dnew("Square"),
                                name = dnew("Text"), hp = dnew("Square"),
                                hpbg = dnew("Square"), dist = dnew("Text"),
                            }
                            espCache[plr] = cache
                        end
                        local top = screenOf(head.Position + Vector3.new(0, 0.9, 0))
                        local foot = c:FindFirstChild("RightFoot") or c:FindFirstChild("LowerTorso")
                        local bottom = foot and screenOf(foot.Position - Vector3.new(0, 0.5, 0))
                        if top and bottom then
                            local h = math.max(math.abs(bottom.Y - top.Y), 6)
                            local w = h * 0.5
                            local x = top.X - w / 2
                            local y = math.min(top.Y, bottom.Y)
                            if cache.box then
                                cache.box.Size = Vector2.new(w, h)
                                cache.box.Position = Vector2.new(x, y)
                                cache.box.Thickness = 1
                                cache.box.Color = Color3.fromRGB(255, 60, 60)
                                cache.box.Visible = F.esp_box
                            end
                            if cache.fill then
                                cache.fill.Size = Vector2.new(w, h)
                                cache.fill.Position = Vector2.new(x, y)
                                cache.fill.Filled = true
                                cache.fill.Transparency = 0.8
                                cache.fill.Color = Color3.fromRGB(140, 20, 20)
                                cache.fill.Visible = F.esp_fill and F.esp_box
                            end
                            local hum = c:FindFirstChildOfClass("Humanoid")
                            if hum and cache.hp and cache.hpbg then
                                local frac = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
                                cache.hpbg.Size = Vector2.new(2, h)
                                cache.hpbg.Position = Vector2.new(x - 4, y)
                                cache.hpbg.Filled = true
                                cache.hpbg.Color = Color3.fromRGB(25, 25, 25)
                                cache.hpbg.Visible = F.esp_hp
                                cache.hp.Size = Vector2.new(2, h * frac)
                                cache.hp.Position = Vector2.new(x - 4, y + h * (1 - frac))
                                cache.hp.Filled = true
                                cache.hp.Color = Color3.fromRGB(255, 80, 80):Lerp(
                                    Color3.fromRGB(90, 255, 120), frac)
                                cache.hp.Visible = F.esp_hp
                            end
                            if cache.name then
                                cache.name.Text = plr.Name
                                cache.name.Size = 13
                                cache.name.Center = true
                                cache.name.Outline = true
                                cache.name.Color = Color3.fromRGB(255, 255, 255)
                                cache.name.Position = Vector2.new(x + w / 2, y - 15)
                                cache.name.Visible = F.esp_name
                            end
                            if cache.dist then
                                cache.dist.Text = ("%d m"):format(math.floor(dist))
                                cache.dist.Size = 11
                                cache.dist.Center = true
                                cache.dist.Outline = true
                                cache.dist.Color = Color3.fromRGB(200, 200, 200)
                                cache.dist.Position = Vector2.new(x + w / 2, y + h + 1)
                                cache.dist.Visible = F.esp_dist
                            end
                        end
                        cham(plr, F.esp_chams)
                    end
                end
            end
        end
    end

    for plr, cache in pairs(espCache) do
        if not alive[plr] then
            for _, d in pairs(cache) do
                if d then d.Visible = false end
            end
            cham(plr, false)
        end
    end
end

local function hud()
    local cam = workspace.CurrentCamera
    local cursor = mouseXY()
    local center = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)

    if fovAim then
        fovAim.Position = cursor
        fovAim.Radius = F.aim_fov
        fovAim.Thickness = 1
        fovAim.Filled = false
        fovAim.Color = Color3.fromRGB(255, 60, 60)
        fovAim.Visible = F.aim_enabled and F.aim_show_fov
    end
    if fovSilent then
        fovSilent.Position = cursor
        fovSilent.Radius = F.silent_fov
        fovSilent.Thickness = 1
        fovSilent.Filled = false
        fovSilent.Color = Color3.fromRGB(255, 255, 255)
        fovSilent.Visible = F.silent_enabled and F.silent_show_fov
    end
    if crossH and crossV then
        crossH.From = Vector2.new(center.X - 5, center.Y)
        crossH.To = Vector2.new(center.X + 5, center.Y)
        crossV.From = Vector2.new(center.X, center.Y - 5)
        crossV.To = Vector2.new(center.X, center.Y + 5)
        crossH.Thickness = 1
        crossV.Thickness = 1
        crossH.Color = Color3.fromRGB(255, 255, 255)
        crossV.Color = Color3.fromRGB(255, 255, 255)
        crossH.Visible = true
        crossV.Visible = true
    end
    if tracer then
        tracer.Visible = false
        if F.esp_tracer and currentTarget and currentTarget.screen then
            tracer.From = Vector2.new(center.X, cam.ViewportSize.Y)
            tracer.To = currentTarget.screen
            tracer.Thickness = 1
            tracer.Color = Color3.fromRGB(255, 60, 60)
            tracer.Visible = true
        end
    end
    if targetInfo then
        targetInfo.Visible = false
        if currentTarget then
            local hum = currentTarget.char:FindFirstChildOfClass("Humanoid")
            targetInfo.Text = ("%s  %d hp  %d m")
                :format(currentTarget.plr.Name,
                    hum and math.floor(hum.Health) or 0,
                    math.floor(currentTarget.dist))
            targetInfo.Size = 12
            targetInfo.Color = Color3.fromRGB(255, 200, 200)
            targetInfo.Outline = true
            targetInfo.Position = Vector2.new(20, 60)
            targetInfo.Visible = true
        end
    end
end

-- ---------------------------------------------------------------------------
-- aimbot (camera priority, runs after the default camera update)
-- ---------------------------------------------------------------------------
RunService:BindToRenderStep("rahed_aim", Enum.RenderPriority.Camera.Value + 1, function(dt)
    local cam = workspace.CurrentCamera
    if F.aim_enabled then
        local list = candidates(F.aim_fov, F.aim_part, F.aim_visible, false)
        local t = list[1]
        currentTarget = t
        if t then
            local pos = t.part.Position
            if F.aim_prediction > 0 then
                pos = pos + t.part.AssemblyLinearVelocity * F.aim_prediction
            end
            local goal = CFrame.lookAt(cam.CFrame.Position, pos)
            local alpha = 1 - math.clamp(F.aim_smooth / 100, 0, 0.97)
            cam.CFrame = cam.CFrame:Lerp(goal, math.clamp(alpha * dt * 18, 0.02, 1))
        end
    elseif not F.rage_enabled then
        currentTarget = nil
    end
end)

RunService.RenderStepped:Connect(function()
    local ok, err = pcall(espFrame)
    if not ok then warn("[rahed rat] esp: " .. tostring(err)) end
    pcall(hud)
end)

-- ---------------------------------------------------------------------------
-- triggerbot
-- ---------------------------------------------------------------------------
local lastTrigger = 0
RunService.Heartbeat:Connect(function()
    if not F.trigger_enabled then return end
    if os.clock() - lastTrigger < F.trigger_delay then return end
    local t = candidates(F.trigger_px, F.aim_part, true, false)[1]
    if t and fireAt(t) then
        lastTrigger = os.clock()
    end
end)

-- ---------------------------------------------------------------------------
-- ragebot
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.01) do
        if F.rage_enabled then
            local gun = getGun()
            if gun then
                local cooldown = gunNum(gun, "ShootingCooldown", 0.1)
                local range = math.min(F.rage_range, gunNum(gun, "Range", F.rage_range))
                if not F.rage_respect_cooldown then cooldown = 0.02 end
                local t = bestInRange(range)
                if t then
                    currentTarget = t
                    if fireAt(t) then
                        task.wait(math.max(cooldown, 0.02))
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- reach / kill aura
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
                        if torso and not dead(tc)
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
    while task.wait(0.1) do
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
                                task.wait(F.stomp_delay)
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
-- movement
-- ---------------------------------------------------------------------------
local flyBV, flyBG, speedBV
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
                local be = effects(c)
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
                    flyBG.P = 2000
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

-- ---------------------------------------------------------------------------
-- protection
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.25) do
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

-- ---------------------------------------------------------------------------
-- lighting / chat
-- ---------------------------------------------------------------------------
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
local KEYMAP = {}
local syncers = {}

local function keyEnum(name)
    if type(name) ~= "string" or name == "" then return nil end
    local ok, code = pcall(function() return Enum.KeyCode[name] end)
    if ok then return code end
    return nil
end

local function rebuildBinds()
    KEYMAP = {}
    local pairsList = {
        { "aim_enabled", F.aim_key },
        { "silent_enabled", F.silent_key },
        { "rage_enabled", F.rage_key },
        { "stomp_enabled", F.stomp_key },
        { "fly_enabled", F.fly_key },
        { "noclip_enabled", F.noclip_key },
    }
    for _, pair in ipairs(pairsList) do
        local code = keyEnum(pair[2])
        if code then KEYMAP[code] = pair[1] end
    end
end

local function syncAll()
    for _, fn in ipairs(syncers) do pcall(fn) end
end

rebuildBinds()

UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    local flag = KEYMAP[input.KeyCode]
    if flag then
        F[flag] = not F[flag]
        syncAll()
    end
end)

-- ---------------------------------------------------------------------------
-- ui
-- ---------------------------------------------------------------------------
local gui = Instance.new("ScreenGui")
gui.Name = "rahed_rat"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
local okParent = pcall(function()
    gui.Parent = gethui and gethui() or game:GetService("CoreGui")
end)
if not okParent or not gui.Parent then
    gui.Parent = LP:WaitForChild("PlayerGui")
end

local win = Instance.new("Frame")
win.Size = UDim2.fromOffset(520, 400)
win.Position = UDim2.fromOffset(140, 120)
win.BackgroundColor3 = Color3.fromRGB(15, 15, 17)
win.BorderSizePixel = 0
win.Active = true
win.Visible = true
win.Parent = gui

local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 6)
corner.Parent = win

local stroke = Instance.new("UIStroke")
stroke.Color = Color3.fromRGB(180, 30, 30)
stroke.Thickness = 1
stroke.Parent = win

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, 0, 0, 26)
title.BackgroundColor3 = Color3.fromRGB(22, 22, 25)
title.BorderSizePixel = 0
title.Text = "   rahed rat  |  da hood"
title.Font = Enum.Font.Code
title.TextSize = 13
title.TextColor3 = Color3.fromRGB(240, 240, 240)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = win

local tabs = Instance.new("Frame")
tabs.Size = UDim2.new(0, 104, 1, -26)
tabs.Position = UDim2.new(0, 0, 0, 26)
tabs.BackgroundColor3 = Color3.fromRGB(19, 19, 22)
tabs.BorderSizePixel = 0
tabs.Parent = win
local tabLayout = Instance.new("UIListLayout")
tabLayout.Padding = UDim.new(0, 1)
tabLayout.Parent = tabs

local body = Instance.new("Frame")
body.Size = UDim2.new(1, -104, 1, -26)
body.Position = UDim2.new(0, 104, 0, 26)
body.BackgroundTransparency = 1
body.Parent = win

local pages, currentPage = {}, nil

local function makePage(name)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 24)
    btn.BackgroundColor3 = Color3.fromRGB(19, 19, 22)
    btn.BorderSizePixel = 0
    btn.Text = name
    btn.Font = Enum.Font.Code
    btn.TextSize = 12
    btn.TextColor3 = Color3.fromRGB(140, 140, 150)
    btn.AutoButtonColor = false
    btn.Parent = tabs

    local list = Instance.new("ScrollingFrame")
    list.Size = UDim2.fromScale(1, 1)
    list.BackgroundTransparency = 1
    list.BorderSizePixel = 0
    list.ScrollBarThickness = 2
    list.CanvasSize = UDim2.new()
    list.AutomaticCanvasSize = Enum.AutomaticSize.Y
    list.Visible = false
    list.Parent = body

    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingTop = UDim.new(0, 6)
    pad.Parent = list

    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 3)
    layout.Parent = list

    pages[name] = list

    btn.MouseButton1Click:Connect(function()
        for n, l in pairs(pages) do l.Visible = (n == name) end
        for _, b in ipairs(tabs:GetChildren()) do
            if b:IsA("TextButton") then
                b.TextColor3 = (b.Text == name) and Color3.fromRGB(240, 240, 240)
                    or Color3.fromRGB(140, 140, 150)
            end
        end
    end)

    if not currentPage then
        currentPage = name
        list.Visible = true
        btn.TextColor3 = Color3.fromRGB(240, 240, 240)
    end
    return list
end

local function group(parent)
    local f = Instance.new("Frame")
    f.Size = UDim2.new(1, -16, 0, 0)
    f.AutomaticSize = Enum.AutomaticSize.Y
    f.BackgroundColor3 = Color3.fromRGB(21, 21, 24)
    f.BorderSizePixel = 0
    f.Parent = parent
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 4)
    c.Parent = f
    local p = Instance.new("UIPadding")
    p.PaddingTop = UDim.new(0, 4)
    p.PaddingBottom = UDim.new(0, 4)
    p.PaddingLeft = UDim.new(0, 6)
    p.Parent = f
    local l = Instance.new("UIListLayout")
    l.Padding = UDim.new(0, 3)
    l.Parent = f
    return f
end

local function label(parent, text)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 0, 16)
    l.BackgroundTransparency = 1
    l.Text = text
    l.Font = Enum.Font.Code
    l.TextSize = 11
    l.TextColor3 = Color3.fromRGB(255, 70, 70)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = parent
end

local function toggle(parent, text, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 19)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -24, 1, 0)
    l.BackgroundTransparency = 1
    l.Text = text
    l.Font = Enum.Font.Code
    l.TextSize = 11
    l.TextColor3 = Color3.fromRGB(205, 205, 212)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local dot = Instance.new("Frame")
    dot.Size = UDim2.fromOffset(8, 8)
    dot.Position = UDim2.new(1, -12, 0.5, -4)
    dot.Parent = row
    local dc = Instance.new("UICorner")
    dc.CornerRadius = UDim.new(1, 0)
    dc.Parent = dot

    local function paint()
        dot.BackgroundColor3 = F[flag] and Color3.fromRGB(220, 50, 50)
            or Color3.fromRGB(55, 55, 62)
    end
    paint()

    row.MouseButton1Click:Connect(function()
        F[flag] = not F[flag]
        paint()
    end)
    table.insert(syncers, paint)
end

local function slider(parent, text, flag, min, max, step)
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -10, 0, 28)
    row.BackgroundTransparency = 1
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 0, 13)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = 10
    l.TextColor3 = Color3.fromRGB(170, 170, 180)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local bar = Instance.new("Frame")
    bar.Size = UDim2.new(1, -4, 0, 3)
    bar.Position = UDim2.new(0, 0, 0, 19)
    bar.BackgroundColor3 = Color3.fromRGB(45, 45, 52)
    bar.Parent = row

    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = Color3.fromRGB(200, 45, 45)
    fill.BorderSizePixel = 0
    fill.Parent = bar

    local function paint()
        local frac = (F[flag] - min) / math.max(max - min, 1)
        frac = math.clamp(frac, 0, 1)
        fill.Size = UDim2.fromScale(frac, 1)
        local shown = F[flag]
        if step and step < 1 then
            l.Text = ("%s: %.2f"):format(text, shown)
        else
            l.Text = ("%s: %d"):format(text, math.floor(shown))
        end
    end
    paint()
    table.insert(syncers, paint)

    local dragging = false
    bar.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = true end
    end)
    bar.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end)
    UIS.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            local rel = math.clamp((i.Position.X - bar.AbsolutePosition.X)
                / math.max(bar.AbsoluteSize.X, 1), 0, 1)
            local raw = min + (max - min) * rel
            if step and step > 0 then
                raw = math.floor(raw / step + 0.5) * step
            end
            F[flag] = raw
            paint()
        end
    end)
end

local function cycle(parent, text, flag, options)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 19)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = 11
    l.TextColor3 = Color3.fromRGB(205, 205, 212)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local function paint()
        l.Text = ("%s: %s"):format(text, tostring(F[flag]))
    end
    paint()
    table.insert(syncers, paint)

    row.MouseButton1Click:Connect(function()
        local idx = 1
        for i, v in ipairs(options) do
            if tostring(v) == tostring(F[flag]) then idx = i end
        end
        idx = idx % #options + 1
        F[flag] = options[idx]
        paint()
    end)
end

local function keyPicker(parent, text, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 19)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent

    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 1, 0)
    l.BackgroundTransparency = 1
    l.Font = Enum.Font.Code
    l.TextSize = 11
    l.TextColor3 = Color3.fromRGB(205, 205, 212)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = row

    local waiting = false
    local function paint()
        l.Text = ("%s: %s"):format(text, tostring(F[flag]))
    end
    paint()

    row.MouseButton1Click:Connect(function() waiting = true end)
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
    b.Size = UDim2.new(1, -10, 0, 22)
    b.BackgroundColor3 = Color3.fromRGB(48, 20, 20)
    b.BorderSizePixel = 0
    b.Text = text
    b.Font = Enum.Font.Code
    b.TextSize = 11
    b.TextColor3 = Color3.fromRGB(240, 240, 240)
    b.Parent = parent
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 4)
    c.Parent = b
    b.MouseButton1Click:Connect(cb)
end

-- drag
do
    local dragging, startPos, startInput
    title.InputBegan:Connect(function(i)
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

-- pages
do
    local p = makePage("aim")
    local g = group(p)
    label(g, "aimbot")
    toggle(g, "enabled", "aim_enabled")
    slider(g, "fov", "aim_fov", 20, 600, 1)
    slider(g, "smoothing", "aim_smooth", 1, 100, 1)
    toggle(g, "visible only", "aim_visible")
    cycle(g, "part", "aim_part", PARTS)
    slider(g, "prediction", "aim_prediction", 0, 0.5, 0.01)
    keyPicker(g, "key", "aim_key")

    local g2 = group(p)
    label(g2, "triggerbot")
    toggle(g2, "enabled", "trigger_enabled")
    slider(g2, "radius px", "trigger_px", 4, 60, 1)
    slider(g2, "delay", "trigger_delay", 0.02, 0.5, 0.01)
end

do
    local p = makePage("silent")
    local g = group(p)
    label(g, "silent aim")
    toggle(g, "enabled", "silent_enabled")
    slider(g, "fov", "silent_fov", 20, 600, 1)
    slider(g, "hitchance %", "silent_chance", 1, 100, 1)
    toggle(g, "wall check", "silent_wallcheck")
    cycle(g, "part", "silent_part", PARTS)
    keyPicker(g, "key", "silent_key")

    local g2 = group(p)
    label(g2, "ragebot")
    toggle(g2, "enabled", "rage_enabled")
    slider(g2, "range", "rage_range", 30, 500, 1)
    cycle(g2, "part", "rage_part", PARTS)
    toggle(g2, "visible only", "rage_visible")
    toggle(g2, "gun cooldown", "rage_respect_cooldown")
    keyPicker(g2, "key", "rage_key")
end

do
    local p = makePage("visuals")
    local g = group(p)
    label(g, "esp")
    toggle(g, "box", "esp_box")
    toggle(g, "fill", "esp_fill")
    toggle(g, "name", "esp_name")
    toggle(g, "health", "esp_hp")
    toggle(g, "distance", "esp_dist")
    toggle(g, "chams", "esp_chams")
    toggle(g, "tracer", "esp_tracer")
    slider(g, "max dist", "esp_max", 100, 3000, 10)

    local g2 = group(p)
    label(g2, "world")
    toggle(g2, "fullbright", "fullbright")
    toggle(g2, "chat spam", "chat_spam")
end

do
    local p = makePage("combat")
    local g = group(p)
    label(g, "melee")
    toggle(g, "reach", "reach_enabled")
    slider(g, "reach range", "reach_range", 10, 60, 1)
    toggle(g, "auto stomp", "stomp_enabled")
    slider(g, "stomp range", "stomp_range", 5, 40, 1)
    keyPicker(g, "stomp key", "stomp_key")

    local g2 = group(p)
    label(g2, "gun")
    toggle(g2, "auto reload", "autoreload")
    toggle(g2, "ko check", "kocheck")
    toggle(g2, "forcefield check", "forcefield_check")
    button(g2, "flip shoot mode (" .. shootMode .. ")", function()
        shootMode = (shootMode == "modern") and "legacy" or "modern"
        notify("rahed rat", "shoot mode: " .. shootMode)
    end)
end

do
    local p = makePage("move")
    local g = group(p)
    label(g, "movement")
    toggle(g, "speed", "speed_enabled")
    slider(g, "speed value", "speed_value", 16, 60, 1)
    toggle(g, "jump", "jump_enabled")
    slider(g, "jump value", "jump_value", 50, 200, 1)
    toggle(g, "fly", "fly_enabled")
    slider(g, "fly speed", "fly_speed", 10, 200, 1)
    toggle(g, "noclip", "noclip_enabled")
    toggle(g, "infinite stamina", "stamina_enabled")
    keyPicker(g, "fly key", "fly_key")
    keyPicker(g, "noclip key", "noclip_key")

    local g2 = group(p)
    label(g2, "protection")
    toggle(g2, "anti void", "antivoid")
    toggle(g2, "anti stomp", "antistomp")
end

do
    local p = makePage("misc")
    local g = group(p)
    label(g, "info")
    button(g, "dump state", function()
        local gun = getGun()
        print("==== rahed rat ====")
        print("shoot mode :", shootMode)
        print("hook ok    :", tostring(hookOK))
        print("main event :", tostring(MainEvent))
        print("gun        :", gun and gun.Name or "none")
        if gun then
            print("  ammo :", ammoLeft(gun), " range:", gunNum(gun, "Range", -1),
                " cooldown:", gunNum(gun, "ShootingCooldown", -1))
        end
        print("players    :", #Players:GetPlayers())
        print("visible    :", #candidates(F.aim_fov, "Head", false, false))
        print("ko on me   :", tostring(isKO(myChar())))
    end)
    button(g, "unload", function()
        F.aim_enabled = false
        F.silent_enabled = false
        F.rage_enabled = false
        for _, d in ipairs(drawings) do pcall(function() d:Remove() end) end
        for _, plr in ipairs(Players:GetPlayers()) do cham(plr, false) end
        if flyBV then flyBV:Destroy() end
        if flyBG then flyBG:Destroy() end
        if speedBV then speedBV:Destroy() end
        pcall(function() RunService:UnbindFromRenderStep("rahed_aim") end)
        gui:Destroy()
        getgenv().rahed_rat = false
        notify("rahed rat", "unloaded")
    end)
end

UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    if input.KeyCode == Enum.KeyCode.RightShift then
        win.Visible = not win.Visible
    end
end)

getgenv().rahed_rat = true
notify("rahed rat", ("loaded - %d players, gun: %s")
    :format(#Players:GetPlayers(), getGun() and getGun().Name or "none"))
