-- =============================================================================
--  UNNAMED  —  Da Hood
--  Luau / executor-side. No key, no remote config, no telemetry.
--  Feature surface mirrored from the UE Da Hood config index list.
--  Hooks:  __namecall  -> MainEvent "ShootGun" rewriting
--          __index     -> Mouse.Hit / Target / UnitRay
--  Modules: aimbot, silent aim, ragebot, esp, chams, desync, fake position,
--           void, reach / kill aura, auto stomp, movement, gun exploits, hud.
--  Executors with drawing + hookmetamethod + firetouchinterest.
-- =============================================================================

local cloneref    = cloneref or function(o) return o end
local Players     = cloneref(game:GetService("Players"))
local RunService  = cloneref(game:GetService("RunService"))
local UIS         = cloneref(game:GetService("UserInputService"))
local RS          = cloneref(game:GetService("ReplicatedStorage"))
local Lighting    = cloneref(game:GetService("Lighting"))
local Tween       = game:GetService("TweenService")
local Http        = game:GetService("HttpService")
local LP          = Players.LocalPlayer
local Cam         = workspace.CurrentCamera
local checkcaller = checkcaller or function() return false end
local getnamecallmethod = getnamecallmethod or function() return "" end
local typeof      = typeof or type
local MainEvent   = RS:FindFirstChild("MainEvent")
if not MainEvent then
    local ok, ev = pcall(function() return RS:WaitForChild("MainEvent", 30) end)
    MainEvent = ok and ev or nil
end

local function notify(title, text)
    task.spawn(function()
        pcall(function()
            game:GetService("StarterGui"):SetCore("SendNotification", {
                Title = title, Text = text, Duration = 4
            })
        end)
    end)
end

-- ---------------------------------------------------------------------------
-- flags — idx names kept identical to the UE config so pastes map 1:1
-- ---------------------------------------------------------------------------
local F = {
    -- aimbot
    aimbot_toggle = false, aimbot_keybind = "H", aimbot_keymode = "Toggle",
    aimbot_radius = 220, aimbot_smoothing = 65, aimbot_part = "Head",
    aimbot_prediction = 1.0, aimbot_showfov = true, aimbot_fov_fill = true,
    aimbot_fov_outline = true, aimbot_closestpart = false, aimbot_matchy = false,
    -- silent
    silent_toggle = false, silent_keybind = "E", silent_keymode = "Hold",
    silent_radius = 160, silent_hitchance = 100, silent_part = "Head",
    silent_prediction = 1.8, silent_showfov = true, silent_fov_fill = true,
    silent_fov_outline = true, silent_generic = true, silent_closestpart = false,
    silent_matchy = false,
    -- ragebot
    ragebot_enabled = false, ragebot_keybind = "X", ragebot_part = "Head",
    ragebot_predict = true, ragebot_prediction_multiplier = 3.2,
    ragebot_resolver = true, ragebot_kill_nearby = false, ragebot_void_out = 0,
    ragebot_rpm = 600, ragebot_range = 350,
    -- visuals
    esp_box = true, esp_name = true, esp_healthbar = true, esp_distance = true,
    esp_weapon = false, esp_chams = false, esp_fill = false, esp_maxdist = 1000,
    esp_tracer = true, target_highlight = true, local_highlight = true,
    crosshair_enabled = true, custom_tracer_enabled = false,
    -- desync / protection
    desync_enabled = false, protection_fake_position = false,
    fake_keybind = "Z", desync_x = 3.0, desync_y = 0, desync_z = 0,
    desync_yaw = 0, desync_roll = 0,
    character_prot_void = false, character_prot_void_spam = false,
    character_prot_anti_stomp = true,
    character_prot_void_in = 0.19, character_prot_void_out = 0.08,
    character_prot_voidkeybind = "Y",
    -- movement
    movement_walkspeed = false, movement_walkspeedvalue = 22,
    movement_jumppower = false, movement_jumppowervalue = 50,
    movement_fly = false, movement_flykeybind = "F", movement_flyvalue = 60,
    movement_velocity = false, movement_velocityvalue = 209,
    movement_velocitykeybind = "C", movement_noclip = false,
    movement_noclipkeybind = "N",
    -- exploits
    exploits_extra_pellet = false, exploits_manipulation = true,
    exploits_reach = true, kill_aura_enabled = false, kill_aura_keybind = "J",
    kill_aura_range = 30, auto_stomp_enabled = false, auto_stomp_delay = 0.25,
    auto_stomp_range = 18, auto_stomp_keybind = "Q",
    auto_armor_enabled = false, auto_mask_enabled = false,
    auto_armor_type = "[High-Medium Armor] - $2513", auto_mask_type = "[Skull Mask] - $66",
    gun_fullauto = false, gun_autoreload = false,
    -- misc
    strafe_enabled = false, strafe_keybind = "V", strafe_predict = true,
    strafe_rotation = 2.4,
    indicator_server_enabled = true, indicator_manipulated = true,
    chat_spy_enabled = false, chat_spam_enabled = false,
    chat_spam_text = "unnamed", chat_spam_delay = 1,
    lighting_fullbright = true, lighting_clocktime = 12,
    skybox_enabled = false, camera_fov_changer = false, camera_fov_value = 100,
    -- targeting
    targeting_visibleonly = true, targeting_ignorecrew = true,
    targeting_whitelist = {}, targeting_sticky = true,
}

local PARTS = { "Head", "UpperTorso", "HumanoidRootPart", "LowerTorso" }

-- ---------------------------------------------------------------------------
-- character helpers
-- ---------------------------------------------------------------------------
local function playersFolder()
    return workspace:FindFirstChild("Players")
end

local function charModel(plr)
    local folder = playersFolder()
    if folder then
        local m = folder:FindFirstChild(plr.Name)
        if m and m:FindFirstChild("HumanoidRootPart") then return m end
    end
    return plr.Character
end

local function me() return charModel(LP) end
local function root()
    local c = me()
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function hum()
    local c = me()
    return c and c:FindFirstChildOfClass("Humanoid")
end
local function alive(plr)
    local c = charModel(plr)
    if not c then return false end
    local h = c:FindFirstChildOfClass("Humanoid")
    return h ~= nil and h.Health > 0
end

local whitelist = {}
local friendCache = {}

task.spawn(function()
    while task.wait(60) do
        local ok, list = pcall(function() return Players:GetFriendsAsync(LP.UserId) end)
        if ok and list then
            local fresh = {}
            local guard = 0
            while guard < 50 do
                guard += 1
                for _, item in ipairs(list:GetCurrentPage()) do
                    fresh[item.Id] = true
                end
                if list.IsFinished then break end
                local advanced = pcall(function() list:AdvanceToNextPageAsync() end)
                if not advanced then break end
            end
            friendCache = fresh
        end
    end
end)

local function isEnemy(plr)
    if plr == LP or not alive(plr) then return false end
    if whitelist[plr.Name] then return false end
    if F.targeting_ignorecrew and friendCache[plr.UserId] then return false end
    return true
end

local function partOf(model, p)
    if type(p) == "number" then return model:FindFirstChild(PARTS[p] or "Head") end
    return model:FindFirstChild(p or "Head")
end

local function aimPoint(model, partIdx, prediction)
    local p = partOf(model, partIdx)
    if not p then return nil end
    local pos = p.Position
    if prediction and prediction > 0 then
        pos = pos + p.AssemblyLinearVelocity / math.max(prediction, 0.01) * 0.06
    end
    return pos, p
end

-- ---------------------------------------------------------------------------
-- screen space
-- ---------------------------------------------------------------------------
local function w2s(pos)
    local v, on = Cam:WorldToViewportPoint(pos)
    if not on then return nil end
    return Vector2.new(v.X, v.Y)
end

local function mousePos()
    return UIS:GetMouseLocation()
end

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true

local function visible(model, part)
    local c = me()
    local filter = { LP.Character }
    if c then table.insert(filter, c) end
    rayParams.FilterDescendantsInstances = filter
    local origin = Cam.CFrame.Position
    local hit = workspace:Raycast(origin, part.Position - origin, rayParams)
    if not hit then return true end
    return hit.Instance:IsDescendantOf(model)
end

-- ---------------------------------------------------------------------------
-- target acquisition
-- ---------------------------------------------------------------------------
local function bestTarget(radius, partIdx, prediction, requireVisible)
    local origin = mousePos()
    local best, bestScore = nil, math.huge
    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local model = charModel(plr)
            local pos, part = aimPoint(model, partIdx, prediction)
            if pos then
                local dist = (pos - Cam.CFrame.Position).Magnitude
                if dist <= 1000 then
                    local sp = w2s(pos)
                    if sp then
                        local score
                        if F.aimbot_closestpart or F.silent_closestpart then
                            score = dist
                        else
                            score = (sp - Vector2.new(origin.X, origin.Y + 18)).Magnitude
                        end
                        if score <= radius then
                            local ok = (not requireVisible) or visible(model, part)
                            if ok and score < bestScore then
                                bestScore = score
                                best = { plr = plr, model = model, part = part,
                                         pos = pos, screen = sp, dist = dist }
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local currentTarget = nil

-- ---------------------------------------------------------------------------
-- shoot
-- ---------------------------------------------------------------------------
local function equippedGun()
    local c = me()
    if not c then return nil end
    local tool = c:FindFirstChildOfClass("Tool")
    if tool and tool:FindFirstChild("Handle") then return tool end
    return nil
end

local function shootAt(target)
    if not MainEvent or not target then return end
    local gun = equippedGun()
    if not gun then return end
    local r = root()
    if not r then return end
    local handle = gun:FindFirstChild("Handle")
    local hitPart = target.part or target.model:FindFirstChild("Head")
    if not hitPart then return end
    local origin = handle.Position
    local hitPos = hitPart.Position
    local shots = F.exploits_extra_pellet and 2 or 1
    for _ = 1, shots do
        local ok, err = pcall(function()
            MainEvent:FireServer("ShootGun", handle, origin, hitPos, hitPart,
                Vector3.new(0, 0, -1), workspace:GetServerTimeNow())
        end)
        if not ok and err then
            -- older builds omit the timestamp
            pcall(function()
                MainEvent:FireServer("ShootGun", handle, origin, hitPos, hitPart,
                    Vector3.new(0, 0, -1))
            end)
        end
    end
end

-- ---------------------------------------------------------------------------
-- silent aim hooks
-- ---------------------------------------------------------------------------
local silentTarget = nil

local function silentResolve()
    if not F.silent_toggle then return nil end
    if math.random(1, 100) > F.silent_hitchance then return nil end
    local t = bestTarget(F.silent_radius, F.silent_part, F.silent_prediction,
        F.targeting_visibleonly)
    return t
end

do
    local hookMM = hookmetamethod or (function(obj, name, fn)
        local mt = getrawmetatable(obj)
        setreadonly(mt, false)
        local old = mt[name]
        mt[name] = fn
        setreadonly(mt, true)
        return old
    end)

    -- __namecall : rewrite outgoing fire calls
    local oldNamecall
    oldNamecall = hookMM(game, "__namecall", function(self, ...)
        local method = getnamecallmethod()
        if not checkcaller() and F.silent_toggle
            and (method == "FireServer" or method == "InvokeServer") then
            local args = table.pack(...)
            if args.n > 1 and self == MainEvent and args[1] == "ShootGun" then
                local t = silentResolve()
                if t then
                    local hitPart = partOf(t.model, F.silent_part) or t.part
                    if hitPart then
                        args[4] = hitPart.Position
                        args[5] = hitPart
                        if args[6] ~= nil and typeof(args[6]) == "Vector3" then
                            args[6] = Vector3.new(0, 0, -1)
                        end
                        silentTarget = t
                    end
                end
            elseif args.n > 1 and F.silent_generic then
                local n = tostring(self.Name)
                if n:match("[Ss]hoot") or n:match("[Gg]un") or n:match("[Hh]it")
                    or n:match("[Ff]ire") then
                    local t = silentResolve()
                    if t then
                        local hitPart = partOf(t.model, F.silent_part) or t.part
                        if hitPart then
                            for i = 2, args.n do
                                local v = args[i]
                                if typeof(v) == "Vector3" then
                                    args[i] = hitPart.Position
                                elseif typeof(v) == "CFrame" then
                                    args[i] = CFrame.new(hitPart.Position)
                                elseif typeof(v) == "Instance" and v:IsA("BasePart") then
                                    args[i] = hitPart
                                end
                            end
                            silentTarget = t
                        end
                    end
                end
            end
            return oldNamecall(self, table.unpack(args, 1, args.n))
        end
        return oldNamecall(self, ...)
    end)

    -- __index : mouse ray override for client-side hit detection
    local mouse = LP:GetMouse()
    local oldIndex
    oldIndex = hookMM(game, "__index", function(self, key)
        if not checkcaller() and F.silent_toggle and self == mouse then
            local t = silentResolve()
            if t then
                if key == "Hit" then
                    return CFrame.new(t.pos)
                elseif key == "Target" then
                    return t.part
                elseif key == "UnitRay" then
                    local origin = Cam.CFrame.Position
                    return Ray.new(origin, (t.pos - origin).Unit)
                elseif key == "Origin" then
                    return Cam.CFrame.Position
                end
            end
        end
        return oldIndex(self, key)
    end)
end

-- ---------------------------------------------------------------------------
-- drawing helpers
-- ---------------------------------------------------------------------------
local drawings = {}
local function dnew(class)
    local ok, obj = pcall(function() return Drawing.new(class) end)
    if ok and obj then
        table.insert(drawings, obj)
        obj.Visible = false
        return obj
    end
end

local espCache = {}
local fovAim = dnew("Circle")
local fovSilent = dnew("Circle")
local tracerLine = dnew("Line")
local crossH = dnew("Line")
local crossV = dnew("Line")

-- ---------------------------------------------------------------------------
-- esp / chams
-- ---------------------------------------------------------------------------
local chamsCache = {}

local function cham(plr, on)
    local model = charModel(plr)
    if not model then return end
    local hl = chamsCache[plr]
    if on then
        if not hl or not hl.Parent then
            hl = Instance.new("Highlight")
            hl.Name = "unnamed_cham"
            hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            hl.FillColor = Color3.fromRGB(120, 40, 220)
            hl.OutlineColor = Color3.fromRGB(255, 255, 255)
            hl.FillTransparency = 0.6
            hl.Parent = model
            chamsCache[plr] = hl
        end
    elseif hl then
        hl:Destroy()
        chamsCache[plr] = nil
    end
end

local function espUpdate()
    local visibleSet = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LP then
            local model = charModel(plr)
            local r = model and model:FindFirstChild("HumanoidRootPart")
            local h = model and model:FindFirstChildOfClass("Humanoid")
            if model and r and h and h.Health > 0 and isEnemy(plr) then
                local dist = (r.Position - Cam.CFrame.Position).Magnitude
                if dist <= F.esp_maxdist then
                    local cache = espCache[plr]
                    if not cache then
                        cache = {
                            box = dnew("Square"), fill = dnew("Square"),
                            name = dnew("Text"), dist = dnew("Text"),
                            hp = dnew("Square"), hpbg = dnew("Square"),
                        }
                        espCache[plr] = cache
                    end
                    visibleSet[plr] = true
                    local head = model:FindFirstChild("Head")
                    local torso = model:FindFirstChild("UpperTorso")
                    local legs = model:FindFirstChild("RightFoot") or model:FindFirstChild("LowerTorso")
                    if head and torso and legs then
                        local top = w2s(head.Position + Vector3.new(0, 0.8, 0))
                        local bottom = w2s(legs.Position - Vector3.new(0, 0.6, 0))
                        if top and bottom then
                            local height = math.abs(bottom.Y - top.Y)
                            local width = height * 0.55
                            local x = top.X - width / 2
                            local y = math.min(top.Y, bottom.Y)
                            if cache.box then
                                cache.box.Size = Vector2.new(width, height)
                                cache.box.Position = Vector2.new(x, y)
                                cache.box.Color = Color3.fromRGB(200, 60, 255)
                                cache.box.Thickness = 1
                                cache.box.Visible = F.esp_box
                            end
                            if cache.fill then
                                cache.fill.Size = Vector2.new(width, height)
                                cache.fill.Position = Vector2.new(x, y)
                                cache.fill.Color = Color3.fromRGB(90, 20, 140)
                                cache.fill.Filled = true
                                cache.fill.Transparency = 0.75
                                cache.fill.Visible = F.esp_fill
                            end
                            local hp = h.Health / math.max(h.MaxHealth, 1)
                            if cache.hpbg and cache.hp then
                                cache.hpbg.Size = Vector2.new(3, height)
                                cache.hpbg.Position = Vector2.new(x - 6, y)
                                cache.hpbg.Color = Color3.fromRGB(30, 30, 30)
                                cache.hpbg.Filled = true
                                cache.hpbg.Visible = F.esp_healthbar
                                cache.hp.Size = Vector2.new(3, height * hp)
                                cache.hp.Position = Vector2.new(x - 6, y + height * (1 - hp))
                                cache.hp.Color = Color3.fromRGB(60, 255, 120):Lerp(
                                    Color3.fromRGB(255, 40, 40), 1 - hp)
                                cache.hp.Filled = true
                                cache.hp.Visible = F.esp_healthbar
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
                                cache.dist.Text = string.format("%d m", math.floor(dist))
                                cache.dist.Size = 12
                                cache.dist.Center = true
                                cache.dist.Outline = true
                                cache.dist.Color = Color3.fromRGB(190, 190, 190)
                                cache.dist.Position = Vector2.new(x + width / 2, y + height + 2)
                                cache.dist.Visible = F.esp_distance
                            end
                        end
                    end
                    cham(plr, F.esp_chams)
                end
            end
        end
    end
    for plr, cache in pairs(espCache) do
        if not visibleSet[plr] then
            for _, d in pairs(cache) do
                if d then d.Visible = false end
            end
            cham(plr, false)
        end
    end
end

-- ---------------------------------------------------------------------------
-- fov + crosshair
-- ---------------------------------------------------------------------------
local function hud()
    local center = Vector2.new(Cam.ViewportSize.X / 2, Cam.ViewportSize.Y / 2)
    local mp = mousePos()
    if fovAim then
        fovAim.Position = mp
        fovAim.Radius = F.aimbot_radius / 2
        fovAim.Thickness = 1
        fovAim.Color = Color3.fromRGB(200, 60, 255)
        fovAim.Filled = false
        fovAim.Visible = F.aimbot_toggle and (F.aimbot_showfov)
    end
    if fovSilent then
        fovSilent.Position = mp
        fovSilent.Radius = F.silent_radius / 2
        fovSilent.Thickness = 1
        fovSilent.Color = Color3.fromRGB(255, 255, 255)
        fovSilent.Filled = false
        fovSilent.Visible = F.silent_showfov and F.silent_toggle
    end
    if crossH and crossV then
        crossH.From = Vector2.new(center.X - 6, center.Y)
        crossH.To = Vector2.new(center.X + 6, center.Y)
        crossV.From = Vector2.new(center.X, center.Y - 6)
        crossV.To = Vector2.new(center.X, center.Y + 6)
        for _, d in ipairs({ crossH, crossV }) do
            d.Thickness = 1
            d.Color = Color3.fromRGB(255, 255, 255)
            d.Visible = F.crosshair_enabled
        end
    end
    if tracerLine then
        local t = currentTarget
        tracerLine.Visible = false
        if F.esp_tracer and t and t.screen then
            tracerLine.From = Vector2.new(center.X, Cam.ViewportSize.Y)
            tracerLine.To = t.screen
            tracerLine.Thickness = 1.5
            tracerLine.Color = Color3.fromRGB(255, 60, 60)
            tracerLine.Visible = true
        end
    end
end

-- ---------------------------------------------------------------------------
-- aimbot
-- ---------------------------------------------------------------------------
local aimAngle = nil
RunService.RenderStepped:Connect(function(dt)
    if F.aimbot_toggle then
        local t = bestTarget(F.aimbot_radius, F.aimbot_part, F.aimbot_prediction,
            F.targeting_visibleonly)
        currentTarget = t
        if t then
            local goal = CFrame.lookAt(Cam.CFrame.Position, t.pos)
            local alpha = math.clamp((1 - F.aimbot_smoothing / 100) * 0.5, 0.01, 0.6)
            if F.aimbot_smoothing >= 99 then
                alpha = 1
            end
            Cam.CFrame = Cam.CFrame:Lerp(goal, math.clamp(alpha * (dt * 60), 0.01, 1))
        end
    else
        currentTarget = nil
    end
    pcall(espUpdate)
    pcall(hud)
end)

-- ---------------------------------------------------------------------------
-- ragebot
-- ---------------------------------------------------------------------------
task.spawn(function()
    while true do
        task.wait(math.clamp(60 / math.max(F.ragebot_rpm, 60), 0.01, 1))
        if F.ragebot_enabled and MainEvent then
            local t = bestTarget(F.ragebot_range, F.ragebot_part,
                F.ragebot_predict and F.ragebot_prediction_multiplier or 0, false)
            if t then
                currentTarget = t
                shootAt(t)
                local vo = F.ragebot_void_out
                if vo == true then vo = 0.07 end
                if type(vo) == "number" and vo > 0 then
                    local r = root()
                    if r then
                        local store = r.CFrame
                        r.CFrame = CFrame.new(r.Position - Vector3.new(0, 4, 0))
                        task.wait(vo)
                        r.CFrame = store
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- kill aura / reach
-- ---------------------------------------------------------------------------
task.spawn(function()
    while task.wait(0.01) do
        if F.exploits_reach and firetouchinterest then
            local ok = pcall(function()
                local c = me()
                if not c then return end
                local be = c:FindFirstChild("BodyEffects")
                local atk = be and be:FindFirstChild("Attacking")
                if not (atk and atk.Value) then return end
                local tool = c:FindFirstChildOfClass("Tool")
                local source = tool and tool:FindFirstChild("Handle")
                for _, plr in ipairs(Players:GetPlayers()) do
                    if isEnemy(plr) then
                        local m = charModel(plr)
                        local torso = m and m:FindFirstChild("UpperTorso")
                        if torso and (torso.Position - c.HumanoidRootPart.Position).Magnitude
                            <= (F.kill_aura_enabled and F.kill_aura_range or 50) then
                            if source then
                                firetouchinterest(source, torso, 0)
                            else
                                for _, n in ipairs({ "LeftHand", "RightHand",
                                    "LeftFoot", "RightFoot" }) do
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
        if F.auto_stomp_enabled and MainEvent then
            local r = root()
            if r then
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr ~= LP then
                        local m = charModel(plr)
                        local be = m and m:FindFirstChild("BodyEffects")
                        local ko = be and be:FindFirstChild("K.O")
                        local torso = m and m:FindFirstChild("UpperTorso")
                        if ko and ko.Value and torso
                            and (torso.Position - r.Position).Magnitude <= F.auto_stomp_range then
                            local store = r.CFrame
                            r.CFrame = torso.CFrame * CFrame.new(0, 3, 0)
                            pcall(function() MainEvent:FireServer("Stomp") end)
                            task.wait(F.auto_stomp_delay)
                            r.CFrame = store
                        end
                    end
                end
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- void + fake position + desync + indicators
-- ---------------------------------------------------------------------------
local function voidOut(duration)
    local r = root()
    if not r then return end
    local store = r.CFrame
    r.CFrame = CFrame.new(r.Position.X, -1000, r.Position.Z)
    task.wait(duration or F.character_prot_void_out)
    if r and r.Parent then r.CFrame = store end
end

task.spawn(function()
    while task.wait(0.05) do
        if F.character_prot_void_spam then
            voidOut(F.character_prot_void_in)
        end
        local h = hum()
        if F.character_prot_anti_stomp and h and h.Health > 0 and h.Health <= 6 then
            voidOut(0.2)
        end
    end
end)

local realCF = nil
local serverPart = nil

task.spawn(function()
    while task.wait(0.5) do
        if F.indicator_server_enabled then
            if not serverPart or not serverPart.Parent then
                serverPart = Instance.new("Part")
                serverPart.Name = "unnamed_server_view"
                serverPart.Size = Vector3.new(1, 1, 1)
                serverPart.Transparency = 1
                serverPart.Anchored = true
                serverPart.CanCollide = false
                serverPart.Parent = workspace
                local bb = Instance.new("BillboardGui")
                bb.Size = UDim2.fromOffset(120, 24)
                bb.AlwaysOnTop = true
                bb.Parent = serverPart
                local tx = Instance.new("TextLabel")
                tx.Size = UDim2.fromScale(1, 1)
                tx.BackgroundTransparency = 1
                tx.TextScaled = true
                tx.TextColor3 = Color3.fromRGB(255, 80, 80)
                tx.Font = Enum.Font.Code
                tx.Text = "SERVER VIEW"
                tx.Parent = bb
            end
            if realCF then
                serverPart.CFrame = CFrame.new(realCF.Position)
            else
                serverPart.CFrame = CFrame.new(0, -1000, 0)
            end
        elseif serverPart then
            serverPart:Destroy()
            serverPart = nil
        end
    end
end)

RunService.Stepped:Connect(function()
    if not (F.desync_enabled or F.protection_fake_position) then return end
    local r = root()
    if not r then return end
    realCF = r.CFrame
    local off = CFrame.new(
        F.protection_fake_position and F.desync_x or 0,
        F.desync_y, F.desync_z
    ) * CFrame.Angles(
        math.rad(F.desync_roll * math.random()),
        math.rad(F.desync_yaw * math.random()),
        0
    )
    r.CFrame = realCF * off
end)

RunService.Heartbeat:Connect(function()
    if not (F.desync_enabled or F.protection_fake_position) then return end
    local r = root()
    if r and realCF then r.CFrame = realCF end
end)

-- ---------------------------------------------------------------------------
-- movement
-- ---------------------------------------------------------------------------
local flyBV, flyBG
local velocityBV
local lastPos = nil

task.spawn(function()
    while task.wait(0.1) do
        local c = me()
        local h = c and c:FindFirstChildOfClass("Humanoid")
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if h and r then
            h.WalkSpeed = F.movement_walkspeed and F.movement_walkspeedvalue or 16
            h.JumpPower = F.movement_jumppower and F.movement_jumppowervalue or 50
            h.UseJumpPower = true
            -- noclip
            if F.movement_noclip then
                for _, p in ipairs(c:GetDescendants()) do
                    if p:IsA("BasePart") then p.CanCollide = false end
                end
            end
            -- fly
            if F.movement_fly then
                if not flyBV or not flyBV.Parent then
                    flyBV = Instance.new("BodyVelocity")
                    flyBV.MaxForce = Vector3.new(1e5, 1e5, 1e5)
                    flyBV.Parent = r
                    flyBG = Instance.new("BodyGyro")
                    flyBG.MaxTorque = Vector3.new(1e5, 1e5, 1e5)
                    flyBG.P = 1000
                    flyBG.Parent = r
                end
                local dir = Vector3.zero
                local uc = Cam.CFrame
                if UIS:IsKeyDown(Enum.KeyCode.W) then dir += uc.LookVector end
                if UIS:IsKeyDown(Enum.KeyCode.S) then dir -= uc.LookVector end
                if UIS:IsKeyDown(Enum.KeyCode.A) then dir -= uc.RightVector end
                if UIS:IsKeyDown(Enum.KeyCode.D) then dir += uc.RightVector end
                if UIS:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.new(0, 1, 0) end
                flyBV.Velocity = dir.Magnitude > 0 and dir.Unit * F.movement_flyvalue or Vector3.zero
                flyBG.CFrame = uc
            elseif flyBV then
                flyBV:Destroy()
                flyBV = nil
                if flyBG then flyBG:Destroy() flyBG = nil end
            end
            -- velocity walk
            if F.movement_velocity then
                if not velocityBV or not velocityBV.Parent then
                    velocityBV = Instance.new("BodyVelocity")
                    velocityBV.MaxForce = Vector3.new(1e4, 0, 1e4)
                    velocityBV.Parent = r
                end
                local mv = h.MoveDirection
                velocityBV.Velocity = mv * F.movement_velocityvalue
            elseif velocityBV then
                velocityBV:Destroy()
                velocityBV = nil
            end
            -- strafe jitter (anti-aim on movement)
            if F.strafe_enabled then
                local ang = math.rad(F.strafe_rotation * math.random(-40, 40))
                r.CFrame = r.CFrame * CFrame.Angles(0, ang, 0)
            end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- anti stomp fallback: bag / mask / armor
-- ---------------------------------------------------------------------------
local function buyAndEquip(name)
    local ignored = workspace:FindFirstChild("Ignored")
    local shop = ignored and ignored:FindFirstChild("Shop")
    if not shop then return end
    local item = shop:FindFirstChild(name)
    if not item then
        for _, v in ipairs(shop:GetChildren()) do
            if v.Name:lower():find(name:lower(), 1, true) then
                item = v
                break
            end
        end
    end
    if not item then return end
    local cd = item:FindFirstChild("ClickDetector")
    if not cd then return end
    local r = root()
    if r and item:FindFirstChildWhichIsA("BasePart") then
        local store = r.CFrame
        r.CFrame = item:FindFirstChildWhichIsA("BasePart").CFrame + Vector3.new(0, 3, 0)
        task.wait(0.2)
        pcall(function() fireclickdetector(cd) end)
        task.wait(0.2)
        r.CFrame = store
    else
        pcall(function() fireclickdetector(cd) end)
    end
end

task.spawn(function()
    while task.wait(1) do
        if F.auto_armor_enabled then
            local c = me()
            local has = c and (c:FindFirstChild("[High-Medium Armor]")
                or c:FindFirstChild("[Low Armor]"))
            if not has then buyAndEquip("Armor") end
        end
        if F.auto_mask_enabled then
            local c = me()
            local has = c and (c:FindFirstChild("[Skull Mask]") or c:FindFirstChild("[Mask]"))
            if not has then buyAndEquip("Mask") end
        end
    end
end)

-- ---------------------------------------------------------------------------
-- chat spy / spam
-- ---------------------------------------------------------------------------
local function chatSay(msg)
    pcall(function()
        local ev = RS:FindFirstChild("DefaultChatSystemChatEvents")
        if ev then ev.SayMessageRequest:FireServer(msg, "All") end
    end)
end

task.spawn(function()
    while task.wait(F.chat_spam_delay) do
        if F.chat_spam_enabled and F.chat_spam_text ~= "" then
            chatSay(F.chat_spam_text)
        end
    end
end)

task.spawn(function()
    local hooked = {}
    while task.wait(3) do
        pcall(function()
            local tc = game:GetService("TextChatService")
            if not tc then return end
            for _, ch in ipairs(tc:FindFirstChild("TextChannels"):GetChildren()) do
                if not hooked[ch] then
                    hooked[ch] = true
                    ch.MessageReceived:Connect(function(msg)
                        if F.chat_spy_enabled and msg.Text ~= "" then
                            print("[unnamed chat]", msg.TextSource and
                                msg.TextSource.Name or "?", ":", msg.Text)
                        end
                    end)
                end
            end
        end)
    end
end)

-- ---------------------------------------------------------------------------
-- lighting / camera
-- ---------------------------------------------------------------------------
local function applyLighting()
    Lighting.Brightness = F.lighting_fullbright and 3 or 1
    Lighting.ClockTime = F.lighting_clocktime
    Lighting.FogEnd = F.lighting_fullbright and 1e5 or 1000
    Lighting.GlobalShadows = not F.lighting_fullbright
    if F.skybox_enabled then
        if not Lighting:FindFirstChildOfClass("Sky") then
            local sky = Instance.new("Sky")
            sky.Parent = Lighting
        end
    else
        local sky = Lighting:FindFirstChildOfClass("Sky")
        if sky then sky:Destroy() end
    end
    Cam.FieldOfView = F.camera_fov_changer and F.camera_fov_value or 70
end
applyLighting()
task.spawn(function()
    while task.wait(2) do applyLighting() end
end)

-- ---------------------------------------------------------------------------
-- keybinds
-- ---------------------------------------------------------------------------
local KB = {}
local registerBinds
local function keyEnum(name)
    if type(name) ~= "string" then return nil end
    if name:sub(1, 4) == "Key " then name = name:gsub(" ", "") end
    local ok, e = pcall(function() return Enum.KeyCode[name] end)
    if ok then return e end
    return nil
end

local function bind(flag, keyName, mode)
    local code = keyEnum(keyName)
    if not code then return end
    KB[code] = { flag = flag, mode = mode or "Toggle" }
end

registerBinds = function()
    KB = {}
    bind("aimbot_toggle", F.aimbot_keybind, F.aimbot_keymode)
    bind("silent_toggle", F.silent_keybind, F.silent_keymode)
    bind("ragebot_enabled", F.ragebot_keybind, "Toggle")
    bind("kill_aura_enabled", F.kill_aura_keybind, "Toggle")
    bind("auto_stomp_enabled", F.auto_stomp_keybind, "Toggle")
    bind("movement_fly", F.movement_flykeybind, "Toggle")
    bind("movement_velocity", F.movement_velocitykeybind, "Toggle")
    bind("movement_noclip", F.movement_noclipkeybind, "Toggle")
    bind("protection_fake_position", F.fake_keybind, "Toggle")
    bind("character_prot_void_spam", F.character_prot_voidkeybind, "Toggle")
    bind("strafe_enabled", F.strafe_keybind, "Toggle")
end
registerBinds()

UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    local b = KB[input.KeyCode]
    if b then
        if b.mode == "Toggle" then
            F[b.flag] = not F[b.flag]
        else
            F[b.flag] = true
        end
    end
end)
UIS.InputEnded:Connect(function(input)
    local b = KB[input.KeyCode]
    if b and b.mode == "Hold" then F[b.flag] = false end
end)

-- ---------------------------------------------------------------------------
-- ui
-- ---------------------------------------------------------------------------
local gethuiSafe = gethui or function() return game:GetService("CoreGui") end
local gui = Instance.new("ScreenGui")
gui.Name = "unnamed_dahood"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function() gui.Parent = gethuiSafe() end)
if not gui.Parent then gui.Parent = LP:WaitForChild("PlayerGui") end

local win = Instance.new("Frame")
win.Size = UDim2.fromOffset(560, 420)
win.Position = UDim2.fromOffset(120, 120)
win.BackgroundColor3 = Color3.fromRGB(14, 14, 16)
win.BorderSizePixel = 0
win.Active = true
win.Parent = gui
local winCorner = Instance.new("UICorner")
winCorner.CornerRadius = UDim.new(0, 6)
winCorner.Parent = win
local winStroke = Instance.new("UIStroke")
winStroke.Color = Color3.fromRGB(120, 40, 200)
winStroke.Thickness = 1
winStroke.Parent = win

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, 0, 0, 28)
title.BackgroundColor3 = Color3.fromRGB(22, 22, 26)
title.BorderSizePixel = 0
title.Text = "  unnamed  |  da hood"
title.TextColor3 = Color3.fromRGB(230, 230, 240)
title.Font = Enum.Font.Code
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = win

local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(0, 110, 1, -28)
tabBar.Position = UDim2.new(0, 0, 0, 28)
tabBar.BackgroundColor3 = Color3.fromRGB(18, 18, 21)
tabBar.BorderSizePixel = 0
tabBar.Parent = win
local tabLayout = Instance.new("UIListLayout")
tabLayout.Padding = UDim.new(0, 1)
tabLayout.SortOrder = Enum.SortOrder.LayoutOrder
tabLayout.Parent = tabBar

local content = Instance.new("Frame")
content.Size = UDim2.new(1, -110, 1, -28)
content.Position = UDim2.new(0, 110, 0, 28)
content.BackgroundTransparency = 1
content.Parent = win

local pages = {}
local activePage = nil
local function page(name)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 26)
    btn.BackgroundColor3 = Color3.fromRGB(18, 18, 21)
    btn.BorderSizePixel = 0
    btn.Text = name
    btn.Font = Enum.Font.Code
    btn.TextSize = 12
    btn.TextColor3 = Color3.fromRGB(150, 150, 165)
    btn.AutoButtonColor = false
    btn.Parent = tabBar
    local list = Instance.new("ScrollingFrame")
    list.Size = UDim2.fromScale(1, 1)
    list.BackgroundTransparency = 1
    list.BorderSizePixel = 0
    list.ScrollBarThickness = 2
    list.CanvasSize = UDim2.new(0, 0, 0, 0)
    list.AutomaticCanvasSize = Enum.AutomaticSize.Y
    list.Visible = false
    list.Parent = content
    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingTop = UDim.new(0, 6)
    pad.Parent = list
    local layout = Instance.new("UIListLayout")
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = list
    pages[name] = list
    btn.MouseButton1Click:Connect(function()
        for n, l in pairs(pages) do l.Visible = (n == name) end
        for _, b in ipairs(tabBar:GetChildren()) do
            if b:IsA("TextButton") then
                b.TextColor3 = b.Text == name and Color3.fromRGB(230, 230, 240)
                    or Color3.fromRGB(150, 150, 165)
            end
        end
    end)
    if not activePage then
        activePage = name
        list.Visible = true
        btn.TextColor3 = Color3.fromRGB(230, 230, 240)
    end
    return list
end

local function frame(parent)
    local f = Instance.new("Frame")
    f.Size = UDim2.new(1, -14, 0, 0)
    f.AutomaticSize = Enum.AutomaticSize.Y
    f.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
    f.BorderSizePixel = 0
    f.Parent = parent
    local c = Instance.new("UICorner") c.CornerRadius = UDim.new(0, 4) c.Parent = f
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

local function sectionLabel(parent, text)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, 0, 0, 18)
    l.BackgroundTransparency = 1
    l.Text = text
    l.Font = Enum.Font.Code
    l.TextSize = 11
    l.TextColor3 = Color3.fromRGB(200, 60, 255)
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = parent
    return l
end

local function toggle(parent, label, flag, cb)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 20)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent
    local t = Instance.new("TextLabel")
    t.Size = UDim2.new(1, -30, 1, 0)
    t.BackgroundTransparency = 1
    t.Text = label
    t.Font = Enum.Font.Code
    t.TextSize = 12
    t.TextColor3 = Color3.fromRGB(200, 200, 210)
    t.TextXAlignment = Enum.TextXAlignment.Left
    t.Parent = row
    local dot = Instance.new("Frame")
    dot.Size = UDim2.fromOffset(10, 10)
    dot.Position = UDim2.new(1, -14, 0.5, -5)
    dot.BackgroundColor3 = F[flag] and Color3.fromRGB(200, 60, 255)
        or Color3.fromRGB(60, 60, 70)
    dot.Parent = row
    local dc = Instance.new("UICorner") dc.CornerRadius = UDim.new(1, 0) dc.Parent = dot
    row.MouseButton1Click:Connect(function()
        F[flag] = not F[flag]
        dot.BackgroundColor3 = F[flag] and Color3.fromRGB(200, 60, 255)
            or Color3.fromRGB(60, 60, 70)
        if cb then cb(F[flag]) end
    end)
end

local function slider(parent, label, flag, min, max, cb)
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -10, 0, 30)
    row.BackgroundTransparency = 1
    row.Parent = parent
    local t = Instance.new("TextLabel")
    t.Size = UDim2.new(1, 0, 0, 14)
    t.BackgroundTransparency = 1
    t.Text = label .. ": " .. tostring(F[flag])
    t.Font = Enum.Font.Code
    t.TextSize = 11
    t.TextColor3 = Color3.fromRGB(180, 180, 195)
    t.TextXAlignment = Enum.TextXAlignment.Left
    t.Parent = row
    local bar = Instance.new("Frame")
    bar.Size = UDim2.new(1, -4, 0, 4)
    bar.Position = UDim2.new(0, 0, 0, 20)
    bar.BackgroundColor3 = Color3.fromRGB(45, 45, 55)
    bar.Parent = row
    local fill = Instance.new("Frame")
    fill.Size = UDim2.fromScale((F[flag] - min) / (max - min), 1)
    fill.BackgroundColor3 = Color3.fromRGB(200, 60, 255)
    fill.BorderSizePixel = 0
    fill.Parent = bar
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
                / bar.AbsoluteSize.X, 0, 1)
            local v = math.floor(min + (max - min) * rel)
            F[flag] = v
            t.Text = label .. ": " .. tostring(v)
            fill.Size = UDim2.fromScale(rel, 1)
            if cb then cb(v) end
        end
    end)
end

local function cycle(parent, label, flag, options, cb)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 20)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent
    local t = Instance.new("TextLabel")
    t.Size = UDim2.new(1, 0, 1, 0)
    t.BackgroundTransparency = 1
    t.Text = label .. ": " .. tostring(F[flag])
    t.Font = Enum.Font.Code
    t.TextSize = 12
    t.TextColor3 = Color3.fromRGB(200, 200, 210)
    t.TextXAlignment = Enum.TextXAlignment.Left
    t.Parent = row
    row.MouseButton1Click:Connect(function()
        local idx = 1
        for i, v in ipairs(options) do
            if tostring(v) == tostring(F[flag]) then idx = i end
        end
        idx = idx % #options + 1
        F[flag] = options[idx]
        t.Text = label .. ": " .. tostring(options[idx])
        if cb then cb(options[idx]) end
    end)
end

local function keyPicker(parent, label, flag)
    local row = Instance.new("TextButton")
    row.Size = UDim2.new(1, -10, 0, 20)
    row.BackgroundTransparency = 1
    row.Text = ""
    row.Parent = parent
    local t = Instance.new("TextLabel")
    t.Size = UDim2.new(1, 0, 1, 0)
    t.BackgroundTransparency = 1
    t.Text = label .. ": " .. tostring(F[flag])
    t.Font = Enum.Font.Code
    t.TextSize = 12
    t.TextColor3 = Color3.fromRGB(200, 200, 210)
    t.TextXAlignment = Enum.TextXAlignment.Left
    t.Parent = row
    local waiting = false
    row.MouseButton1Click:Connect(function() waiting = true end)
    UIS.InputBegan:Connect(function(input)
        if waiting and input.UserInputType == Enum.UserInputType.Keyboard then
            F[flag] = input.KeyCode.Name
            t.Text = label .. ": " .. F[flag]
            waiting = false
            registerBinds()
        end
    end)
end

local function button(parent, label, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -10, 0, 24)
    b.BackgroundColor3 = Color3.fromRGB(40, 20, 55)
    b.BorderSizePixel = 0
    b.Text = label
    b.Font = Enum.Font.Code
    b.TextSize = 12
    b.TextColor3 = Color3.fromRGB(230, 230, 240)
    b.Parent = parent
    local c = Instance.new("UICorner") c.CornerRadius = UDim.new(0, 4) c.Parent = b
    b.MouseButton1Click:Connect(cb)
end

-- drag
do
    local dragging, dragStart, startPos
    title.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            dragStart = i.Position
            startPos = win.Position
        end
    end)
    UIS.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            local d = i.Position - dragStart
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
    local p = page("aimbot")
    local s = frame(p)
    sectionLabel(s, "aimbot")
    toggle(s, "enabled", "aimbot_toggle")
    slider(s, "fov radius", "aimbot_radius", 20, 800)
    slider(s, "smoothing", "aimbot_smoothing", 1, 100)
    cycle(s, "hit part", "aimbot_part", PARTS)
    slider(s, "prediction", "aimbot_prediction", 0, 20)
    toggle(s, "show fov", "aimbot_showfov")
    toggle(s, "visible only", "targeting_visibleonly")
    toggle(s, "ignore friends", "targeting_ignorecrew")
    keyPicker(s, "keybind", "aimbot_keybind")

    local s2 = frame(p)
    sectionLabel(s2, "ragebot")
    toggle(s2, "enabled", "ragebot_enabled")
    slider(s2, "range", "ragebot_range", 20, 800)
    slider(s2, "rpm", "ragebot_rpm", 60, 2000)
    cycle(s2, "hit part", "ragebot_part", PARTS)
    toggle(s2, "predict", "ragebot_predict")
    slider(s2, "prediction mult", "ragebot_prediction_multiplier", 0, 20)
    toggle(s2, "resolver", "ragebot_resolver")
    toggle(s2, "void out", "ragebot_void_out")
    keyPicker(s2, "keybind", "ragebot_keybind")
end

do
    local p = page("silent")
    local s = frame(p)
    sectionLabel(s, "silent aim")
    toggle(s, "enabled", "silent_toggle")
    slider(s, "fov radius", "silent_radius", 20, 600)
    slider(s, "hitchance %", "silent_hitchance", 1, 100)
    cycle(s, "hit part", "silent_part", PARTS)
    slider(s, "prediction", "silent_prediction", 0, 20)
    toggle(s, "show fov", "silent_showfov")
    toggle(s, "generic remotes", "silent_generic")
    keyPicker(s, "keybind", "silent_keybind")

    local s2 = frame(p)
    sectionLabel(s2, "manipulation")
    toggle(s2, "extra pellet", "exploits_extra_pellet")
    toggle(s2, "shoot manipulation", "exploits_manipulation")
    toggle(s2, "reach", "exploits_reach")
    toggle(s2, "kill aura", "kill_aura_enabled")
    slider(s2, "kill aura range", "kill_aura_range", 5, 200)
    toggle(s2, "auto stomp", "auto_stomp_enabled")
    slider(s2, "stomp delay (1/100 s)", "auto_stomp_delay", 0, 100,
        function(v) F.auto_stomp_delay = v / 100 end)
end

do
    local p = page("visuals")
    local s = frame(p)
    sectionLabel(s, "esp")
    toggle(s, "box", "esp_box")
    toggle(s, "fill", "esp_fill")
    toggle(s, "name", "esp_name")
    toggle(s, "healthbar", "esp_healthbar")
    toggle(s, "distance", "esp_distance")
    toggle(s, "chams", "esp_chams")
    toggle(s, "target tracer", "esp_tracer")
    slider(s, "max distance", "esp_maxdist", 100, 5000)

    local s2 = frame(p)
    sectionLabel(s2, "hud")
    toggle(s2, "crosshair", "crosshair_enabled")
    toggle(s2, "server view", "indicator_server_enabled")
    toggle(s2, "fullbright", "lighting_fullbright")
    toggle(s2, "remove skybox", "skybox_enabled")
    toggle(s2, "camera fov", "camera_fov_changer")
    slider(s2, "fov value", "camera_fov_value", 40, 140)
end

do
    local p = page("movement")
    local s = frame(p)
    sectionLabel(s, "movement")
    toggle(s, "walkspeed", "movement_walkspeed")
    slider(s, "walk value", "movement_walkspeedvalue", 16, 300)
    toggle(s, "jumppower", "movement_jumppower")
    slider(s, "jump value", "movement_jumppowervalue", 50, 400)
    toggle(s, "fly", "movement_fly")
    slider(s, "fly speed", "movement_flyvalue", 10, 400)
    toggle(s, "velocity bypass", "movement_velocity")
    slider(s, "velocity", "movement_velocityvalue", 16, 600)
    toggle(s, "noclip", "movement_noclip")

    local s2 = frame(p)
    sectionLabel(s2, "protection")
    toggle(s2, "anti stomp", "character_prot_anti_stomp")
    toggle(s2, "void spam", "character_prot_void_spam")
    toggle(s2, "fake position", "protection_fake_position")
    slider(s2, "fake offset", "desync_x", 0, 40)
    toggle(s2, "desync", "desync_enabled")
    slider(s2, "desync yaw", "desync_yaw", 0, 360)
    slider(s2, "desync roll", "desync_roll", 0, 360)
end

do
    local p = page("exploits")
    local s = frame(p)
    sectionLabel(s, "auto")
    toggle(s, "auto armor", "auto_armor_enabled")
    toggle(s, "auto mask", "auto_mask_enabled")
    toggle(s, "chat spam", "chat_spam_enabled")
    toggle(s, "chat spy", "chat_spy_enabled")
    button(s, "void now", function() voidOut(0.2) end)
    button(s, "rejoin", function()
        pcall(function()
            game:GetService("TeleportService"):Teleport(game.PlaceId, LP)
        end)
    end)
end

do
    local p = page("config")
    local s = frame(p)
    sectionLabel(s, "config")
    button(s, "save -> unnamed.cfg", function()
        if writefile then
            local ok = pcall(function() writefile("unnamed.cfg", Http:JSONEncode(F)) end)
            notify("unnamed", ok and "config saved" or "save failed")
        else
            notify("unnamed", "writefile unavailable")
        end
    end)
    button(s, "load <- unnamed.cfg", function()
        if readfile and isfile and isfile("unnamed.cfg") then
            local ok, data = pcall(function()
                return Http:JSONDecode(readfile("unnamed.cfg"))
            end)
            if ok and type(data) == "table" then
                for k, v in pairs(data) do
                    if F[k] ~= nil then F[k] = v end
                end
                registerBinds()
                notify("unnamed", "config loaded")
            end
        else
            notify("unnamed", "no config file")
        end
    end)
    button(s, "paste UE config", function()
        if not setclipboard then return end
        pcall(function()
            local raw = setclipboard and getclipboard and getclipboard()
            if type(raw) ~= "string" then return end
            local data = Http:JSONDecode(raw)
            if data and data.objects then
                for _, o in ipairs(data.objects) do
                    local idx = o.idx
                    if idx and F[idx] ~= nil and o.value ~= nil then
                        if type(F[idx]) == type(o.value) then
                            if type(o.value) == "number" and idx:find("delay") then
                                F[idx] = o.value / 1000
                            else
                                F[idx] = o.value
                            end
                        end
                    end
                end
                registerBinds()
                notify("unnamed", "UE paste mapped")
            end
        end)
    end)
    button(s, "unload", function()
        F.aimbot_toggle = false
        F.silent_toggle = false
        F.ragebot_enabled = false
        F.character_prot_void_spam = false
        F.movement_fly = false
        for _, d in ipairs(drawings) do pcall(function() d:Remove() end) end
        for plr in pairs(chamsCache) do cham(plr, false) end
        if serverPart then serverPart:Destroy() end
        gui:Destroy()
        getgenv().unnamed_loaded = false
        notify("unnamed", "unloaded")
    end)
end

-- menu keybind
UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    if input.KeyCode == Enum.KeyCode.RightShift then
        win.Visible = not win.Visible
    end
end)

getgenv().unnamed_loaded = true
getgenv().DaHoodSettings = F          -- compat with legacy UE-aware snippets
getgenv().Aiming = { TargetPart = "Head", FOV = F.silent_radius, ShowFOV = true }
notify("unnamed", "loaded — right shift toggles menu")
print("[unnamed] da hood build loaded")
