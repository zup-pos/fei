local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local oldGui = playerGui:FindFirstChild("QuickLoader")
if oldGui then oldGui:Destroy() end

local SCRIPT_LIST = {
    { name = "多功能脚本", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/feitian.txt" },
    { name = "绘制与吸附", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/绘制与吸附.txt" },
    { name = "强制跳跃", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/强制跳跃.txt" },
    { name = "次元斩", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/次元斩.txt" },
    { name = "记录传送", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/记录传送.txt" },
    { name = "生物描边", url = "https://raw.githubusercontent.com/zup-pos/fei/refs/heads/main/生物描边.txt" },
}

local MIRRORS = {
    { "主(gh-proxy)",       "https://gh-proxy.org/%s" },
    { "备1(githubproxy)",   "https://githubproxy.cc/%s" },
    { "备2(ghproxy)",       "https://ghproxy.net/%s" },
    { "备3(raw.gitmirror)", nil },
    { "备4(raw.ihtw)",      "https://raw.ihtw.moe/%s" },
    { "备5(gh.llkk.cc)",    "https://gh.llkk.cc/%s" },
    { "直连",               "%s" },
}

local TIMEOUT = 8
local MIN_SIZE = 30
local MAX_LOG_LINES = 80
local CACHE_TIMEOUT = 10

local lastBestMirror = nil
local lastBestTime = 0
local logCount = 0
local testing = false
local scriptStatus = {}

local function new(class, props, parent)
    local obj = Instance.new(class)
    for k, v in pairs(props) do obj[k] = v end
    obj.Parent = parent
    return obj
end

-- URL 编码（处理中文文件名）
local function encodeUrl(url)
    return (url:gsub("[^\x21-\x7E]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

-- URL 解码
local function urlDecode(s)
    return (s:gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end):gsub("+", " "))
end

-- 纯 Lua Base64 解码
local function base64Decode(data)
    local b = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    data = data:gsub("%s+", ""):gsub("[^" .. b .. "=]", "")
    return (data:gsub(".", function(x)
        if x == "=" then return "" end
        local r, f = "", (b:find(x, 1, true) - 1)
        for i = 6, 1, -1 do
            r = r .. (f % 2^i - f % 2^(i - 1) > 0 and "1" or "0")
        end
        return r
    end):gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
        if #x ~= 8 then return "" end
        local c = 0
        for i = 1, 8 do
            c = c + (x:sub(i, i) == "1" and 2^(8 - i) or 0)
        end
        return string.char(c)
    end))
end

-- HTML 实体解码
local HTML_ENTITIES = {
    ["&lt;"] = "<", ["&gt;"] = ">", ["&amp;"] = "&",
    ["&quot;"] = '"', ["&#39;"] = "'", ["&apos;"] = "'", ["&nbsp;"] = " "
}

local function decodeHtmlEntities(s)
    s = s:gsub("&#x(%x+);", function(h) return string.char((tonumber(h, 16) or 32) % 256) end)
    s = s:gsub("&#(%d+);", function(d) return string.char((tonumber(d) or 32) % 256) end)
    for k, v in pairs(HTML_ENTITIES) do
        s = s:gsub(k, v)
    end
    return s
end

local function unescapeJsonString(s)
    return (s:gsub("\\(.)", function(c)
        if c == "n" then return "\n"
        elseif c == "r" then return "\r"
        elseif c == "t" then return "\t"
        elseif c == '"' then return '"'
        elseif c == "\\" then return "\\"
        else return c end
    end))
end

-- 从 JSON 提取代码
local function extractFromJson(s)
    local ok, tbl = pcall(function() return HttpService:JSONDecode(s) end)
    if ok and type(tbl) == "table" then
        local keys = {"code", "script", "content", "source", "lua", "raw", "data", "result"}
        for _, k in ipairs(keys) do
            if type(tbl[k]) == "string" and #tbl[k] >= MIN_SIZE then
                return tbl[k]
            end
        end
        for _, v in pairs(tbl) do
            if type(v) == "string" and #v >= MIN_SIZE then
                return v
            end
        end
    end
    local body = s:match('"[%w_]+"%s*:%s*"((?:[^"\\]|\\.)*)"')
    if body and #body >= MIN_SIZE then
        return unescapeJsonString(body)
    end
    return nil
end

-- 多格式兼容清洗
local function normalizeScript(raw)
    if type(raw) ~= "string" then return nil, "返回内容非字符串" end
    local s = raw

    -- 去除 UTF-8 BOM / 零宽字符
    if s:sub(1, 3) == "\239\187\191" then s = s:sub(4) end
    s = s:gsub("\226\128\139", ""):gsub("\226\128\140", ""):gsub("\226\128\141", "")
    s = s:gsub("^\r?\n", "")

    -- 去除 markdown 代码块
    local md = s:match("^%s*```[%w_%-]*%s*\n(.-)\n```%s*$")
    if md and #md >= MIN_SIZE then
        s = md
    end

    -- HTML / XML 包装提取
    if s:match("^%s*<") then
        local xml = s:match('<ProtectedString[^>]*name="Source"[^>]*>(.-)</ProtectedString>')
        local scriptBody = xml or s:match("<script[^>]*>(.-)</script>")
            or s:match("<pre[^>]*>(.-)</pre>")
            or s:match("<code[^>]*>(.-)</code>")

        if scriptBody and #scriptBody >= MIN_SIZE then
            return normalizeScript(decodeHtmlEntities(scriptBody))
        end
        return nil, "内容为 HTML/XML 错误页"
    end

    -- JSON 包装
    if s:match("^%s*{") and s:match("}%s*$") then
        local extracted = extractFromJson(s)
        if extracted then
            return normalizeScript(extracted)
        end
    end

    -- Base64 / DataURI 包装
    local b64Body = s:match("^data:[^,]*base64,(.+)$") or s:match("^base64:(.+)$")
    if b64Body then
        local decoded = base64Decode(b64Body)
        if decoded and #decoded >= MIN_SIZE then
            return normalizeScript(decoded)
        end
    elseif #s >= 64 and not s:find("[\r\n]") and s:match("^[%w%+/=]+$") then
        local decoded = base64Decode(s)
        if decoded and #decoded >= MIN_SIZE then
            local head = decoded:sub(1, 100):lower()
            if not head:match("^%s*<") then
                return normalizeScript(decoded)
            end
        end
    end

    -- 纯 URL 编码内容
    if not s:find("\n") and s:find("%%[0-9A-Fa-f][0-9A-Fa-f]") then
        local decoded = urlDecode(s)
        if decoded and #decoded >= MIN_SIZE and decoded ~= s then
            return normalizeScript(decoded)
        end
    end

    -- 清理开头控制字符
    s = s:gsub("^[%z\1-\8\11\12\14-\31\127]+", "")
    s = s:gsub("^%s+", "")

    if #s < MIN_SIZE then return nil, "内容过短" end
    if s:sub(1, 1) == "<" then return nil, "内容以 < 开头，疑似HTML" end

    return s
end

-- 清洗 + 编译校验（不执行）
local function prepareScript(raw)
    local code, err = normalizeScript(raw)
    if not code then return nil, nil, err end
    local fn, compileErr = loadstring(code)
    if not fn then
        return nil, nil, "编译失败: " .. tostring(compileErr)
    end
    return code, fn, nil
end

-- 彻底修复漂移的拖动函数
local function makeDraggable(targetFrame, dragHandle)
    local dragging = false
    local dragInput = nil
    local dragStart = nil
    local startOffsetX = 0
    local startOffsetY = 0

    dragHandle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            if dragging then return end
            dragging = true
            dragInput = input
            dragStart = Vector2.new(input.Position.X, input.Position.Y)
            startOffsetX = targetFrame.Position.X.Offset
            startOffsetY = targetFrame.Position.Y.Offset
        end
    end)

    UIS.InputChanged:Connect(function(input)
        if not dragging or input ~= dragInput then return end
        local delta = Vector2.new(input.Position.X, input.Position.Y) - dragStart
        local vp = workspace.CurrentCamera.ViewportSize
        local fSize = targetFrame.AbsoluteSize

        local newX = math.clamp(startOffsetX + delta.X, 0, math.max(0, vp.X - fSize.X))
        local newY = math.clamp(startOffsetY + delta.Y, 0, math.max(0, vp.Y - fSize.Y))

        targetFrame.Position = UDim2.fromOffset(newX, newY)
    end)

    UIS.InputEnded:Connect(function(input)
        if input == dragInput then
            dragging = false
            dragInput = nil
        end
    end)
end

local gui = new("ScreenGui", {
    Name = "QuickLoader",
    ResetOnSpawn = false,
    IgnoreGuiInset = true,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling
}, playerGui)

local vp = workspace.CurrentCamera.ViewportSize

local panel = new("Frame", {
    Size = UDim2.new(0, 280, 0, 340),
    Position = UDim2.fromOffset(vp.X - 290, 10),
    BackgroundColor3 = Color3.fromRGB(30, 30, 38),
    BorderSizePixel = 0,
    Active = true,
    ClipsDescendants = true,
    ZIndex = 10
}, gui)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, panel)
new("UIStroke", { Color = Color3.fromRGB(80, 80, 100), Thickness = 1, Transparency = 0.5 }, panel)

local titleBar = new("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundColor3 = Color3.fromRGB(38, 38, 48), BorderSizePixel = 0, ZIndex = 11 }, panel)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, titleBar)
new("Frame", { Size = UDim2.new(1, 0, 0, 15), Position = UDim2.new(0, 0, 1, -15), BackgroundColor3 = Color3.fromRGB(38, 38, 48), BorderSizePixel = 0, ZIndex = 11 }, titleBar)
new("TextLabel", { Size = UDim2.new(1, -40, 1, 0), Position = UDim2.new(0, 16, 0, 0), BackgroundTransparency = 1, Text = "⚡ 速启动中心", TextColor3 = Color3.fromRGB(240, 240, 255), Font = Enum.Font.GothamBold, TextSize = 14, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 12 }, titleBar)

local minBtn = new("TextButton", { Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -32, 0.5, -12), BackgroundColor3 = Color3.fromRGB(255, 95, 86), Text = "×", TextColor3 = Color3.fromRGB(150, 50, 50), Font = Enum.Font.GothamBold, TextSize = 16, AutoButtonColor = false, ZIndex = 12 }, titleBar)
new("UICorner", { CornerRadius = UDim.new(0, 6) }, minBtn)

makeDraggable(panel, titleBar)

local contentContainer = new("Frame", { Size = UDim2.new(1, 0, 1, -40), Position = UDim2.new(0, 0, 0, 40), BackgroundTransparency = 1, ZIndex = 11 }, panel)

local btnRow = new("Frame", { Size = UDim2.new(1, -24, 0, 42), Position = UDim2.new(0, 12, 0, 8), BackgroundTransparency = 1, ZIndex = 11 }, contentContainer)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, btnRow)

new("TextLabel", { Size = UDim2.new(1, -24, 0, 18), Position = UDim2.new(0, 12, 0, 58), BackgroundTransparency = 1, Text = "运行日志", TextColor3 = Color3.fromRGB(140, 140, 160), Font = Enum.Font.GothamBold, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 11 }, contentContainer)

local logFrame = new("Frame", { Size = UDim2.new(1, -24, 1, -86), Position = UDim2.new(0, 12, 0, 78), BackgroundColor3 = Color3.fromRGB(20, 20, 26), BorderSizePixel = 0, ZIndex = 11 }, contentContainer)
new("UICorner", { CornerRadius = UDim.new(0, 8) }, logFrame)
new("UIStroke", { Color = Color3.fromRGB(50, 50, 60), Thickness = 1 }, logFrame)

local logScroll = new("ScrollingFrame", { Size = UDim2.new(1, -10, 1, -10), Position = UDim2.new(0, 5, 0, 5), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = Color3.fromRGB(100, 100, 120), CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 12 }, logFrame)
new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, logScroll)
new("UIPadding", { PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }, logScroll)

local popup = new("Frame", {
    Size = UDim2.new(0, 240, 0, 220),
    Position = UDim2.fromOffset(vp.X / 2 - 120, vp.Y / 2 - 110),
    BackgroundColor3 = Color3.fromRGB(35, 35, 45),
    BorderSizePixel = 0,
    Visible = false,
    ZIndex = 20
}, gui)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, popup)
new("UIStroke", { Color = Color3.fromRGB(100, 100, 130), Thickness = 1.5 }, popup)

local popTitleBar = new("Frame", { Size = UDim2.new(1, 0, 0, 36), BackgroundColor3 = Color3.fromRGB(45, 45, 55), BorderSizePixel = 0, ZIndex = 21 }, popup)
new("UICorner", { CornerRadius = UDim.new(0, 12) }, popTitleBar)
new("Frame", { Size = UDim2.new(1, 0, 0, 12), Position = UDim2.new(0, 0, 1, -12), BackgroundColor3 = Color3.fromRGB(45, 45, 55), BorderSizePixel = 0, ZIndex = 21 }, popTitleBar)

new("TextLabel", { Size = UDim2.new(1, -50, 1, 0), Position = UDim2.new(0, 16, 0, 0), BackgroundTransparency = 1, Text = "📜 选择脚本", TextColor3 = Color3.fromRGB(220, 220, 230), Font = Enum.Font.GothamBold, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 22 }, popTitleBar)

local closePopBtn = new("TextButton", { Size = UDim2.new(0, 24, 0, 24), Position = UDim2.new(1, -32, 0.5, -12), BackgroundColor3 = Color3.fromRGB(90, 90, 110), Text = "✕", TextColor3 = Color3.fromRGB(200, 200, 220), Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = false, ZIndex = 22 }, popTitleBar)
new("UICorner", { CornerRadius = UDim.new(0, 6) }, closePopBtn)

makeDraggable(popup, popTitleBar)

local selList = new("ScrollingFrame", { Size = UDim2.new(1, -20, 1, -46), Position = UDim2.new(0, 10, 0, 40), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = Color3.fromRGB(100, 100, 120), CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 22 }, popup)
new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, selList)

local function togglePopup(show)
    local target = show
    if target == nil then target = not popup.Visible end
    popup.Visible = target
    if target then
        popup.Position = UDim2.fromOffset(vp.X / 2 - 120, vp.Y / 2 - 110)
    end
end
closePopBtn.MouseButton1Click:Connect(function() togglePopup(false) end)

local COLORS = {
    info = Color3.fromRGB(180, 180, 220), success = Color3.fromRGB(100, 230, 120),
    error = Color3.fromRGB(255, 110, 110), warn = Color3.fromRGB(255, 200, 100),
    race = Color3.fromRGB(140, 180, 255), cache = Color3.fromRGB(255, 220, 100)
}

local function log(msg, level, prefix)
    prefix = prefix and ("[" .. prefix .. "] ") or ""
    logCount = logCount + 1
    if logCount > MAX_LOG_LINES then
        local oldest = logScroll:FindFirstChildWhichIsA("Frame")
        if oldest then oldest:Destroy() end
    end

    local wasAtTop = logScroll.CanvasPosition.Y <= 20

    local row = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = -logCount, ZIndex = 12 }, logScroll)
    new("TextLabel", { Size = UDim2.new(0, 50, 0, 16), BackgroundTransparency = 1, Text = os.date("%H:%M:%S"), TextColor3 = Color3.fromRGB(100, 100, 120), Font = Enum.Font.Code, TextSize = 10, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 13 }, row)
    new("TextLabel", { Size = UDim2.new(1, -55, 0, 0), Position = UDim2.new(0, 55, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Text = prefix .. msg, TextColor3 = COLORS[level] or COLORS.info, Font = Enum.Font.Gotham, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Left, TextWrapped = true, ZIndex = 13 }, row)

    if wasAtTop then
        task.defer(function()
            logScroll.CanvasPosition = Vector2.new(0, 0)
        end)
    end

    print("[速启动] " .. prefix .. msg)
end

local function buildUrl(mirror, url)
    local encoded = encodeUrl(url)
    if mirror[2] == nil then
        return encoded:gsub("raw%.githubusercontent%.com", "raw.gitmirror.com")
    elseif mirror[2] == "%s" then
        return encoded
    end
    return string.format(mirror[2], encoded)
end

local function doSpeedTest()
    if testing then return end
    testing = true
    local targetBtn = btnRow:FindFirstChild("btn1")
    if targetBtn then targetBtn.Text = "⏳ 测速中"; targetBtn.Active = false; targetBtn.TextColor3 = Color3.fromRGB(150, 150, 150) end

    log("开始全量并发测速...", "info", "测速")
    local results, pending = {}, #MIRRORS
    local testUrl = SCRIPT_LIST[1].url

    task.spawn(function()
        for i, m in ipairs(MIRRORS) do
            task.spawn(function()
                local t0 = os.clock()
                local ok, data = pcall(function() return game:HttpGet(buildUrl(m, testUrl), true) end)
                local code, fn = nil, nil
                if ok and data then
                    code, fn = prepareScript(data)
                end
                if code and fn then
                    results[i] = { name = m[1], ok = true, time = os.clock() - t0, mirror = m }
                else
                    results[i] = { name = m[1], ok = false, time = os.clock() - t0 }
                end
                pending = pending - 1
            end)
        end

        local deadline = os.clock() + TIMEOUT
        while pending > 0 and os.clock() < deadline do task.wait(0.05) end

        local validResults = {}
        for i, res in pairs(results) do
            table.insert(validResults, res or { name = MIRRORS[i][1], ok = false, time = TIMEOUT })
        end
        table.sort(validResults, function(a, b)
            if a.ok and not b.ok then return true end
            if not a.ok and b.ok then return false end
            return a.time < b.time
        end)

        local best = validResults[1]
        if best and best.ok then
            lastBestMirror = best.mirror
            lastBestTime = os.clock()
            local listText = "\n"
            for i, res in ipairs(validResults) do
                local icon = (i == 1) and "🏆 " or "🔸 "
                listText = listText .. string.format("%s%s (%s)\n", icon, res.name, res.ok and (math.floor(res.time * 1000) .. "ms") or "无效/超时")
            end
            log("测速完毕:" .. listText, "success", "测速")
        else
            log("所有节点均未返回有效Lua脚本", "error", "测速")
            lastBestMirror = nil
        end
        testing = false
        if targetBtn then targetBtn.Text = "⚡ 测速"; targetBtn.Active = true; targetBtn.TextColor3 = Color3.fromRGB(255, 255, 255) end
    end)
end

local function raceDownload(url, prefix)
    -- 缓存命中也要校验格式与语法
    if lastBestMirror and (os.clock() - lastBestTime <= CACHE_TIMEOUT) then
        log("命中缓存: " .. lastBestMirror[1], "cache", prefix)
        local t0 = os.clock()
        local ok, raw = pcall(function() return game:HttpGet(buildUrl(lastBestMirror, url), true) end)
        local code, fn = nil, nil
        if ok and raw then
            code, fn = prepareScript(raw)
        end
        if code and fn then
            lastBestTime = os.clock()
            return {
                name = lastBestMirror[1] .. "(缓存)",
                data = raw,
                code = code,
                fn = fn,
                elapsed = os.clock() - t0
            }
        else
            log("缓存节点返回无效/HTML内容，自动重新竞速", "warn", prefix)
            lastBestMirror = nil
        end
    end

    local winner, done = nil, false
    local deadline = os.clock() + TIMEOUT

    for _, m in ipairs(MIRRORS) do
        task.spawn(function()
            local t0 = os.clock()
            local ok, raw = pcall(function() return game:HttpGet(buildUrl(m, url), true) end)
            if done or not ok or not raw then return end

            local code, fn = prepareScript(raw)
            if code and fn then
                done = true
                winner = {
                    name = m[1],
                    data = raw,
                    code = code,
                    fn = fn,
                    elapsed = os.clock() - t0
                }
                lastBestMirror = m
                lastBestTime = os.clock()
                log(string.format("🏆 %s (%.2fs)", m[1], winner.elapsed), "race", prefix)
            end
        end)
    end

    while not done and os.clock() < deadline do task.wait(0.05) end
    return winner, winner and nil or "所有节点均未返回可编译的Lua内容"
end

local function resetBtnState(url, name)
    local b = selList:FindFirstChild(url)
    if b then
        b.Active = true
        b.TextTransparency = 0
        b.Text = "🚀 " .. name
        b.BackgroundColor3 = Color3.fromRGB(60, 140, 220)
    end
end

local function loadScript(scriptInfo)
    local url, name = scriptInfo.url, scriptInfo.name
    if scriptStatus[url] == "loading" then log("正在加载，请等待...", "warn", name) return end
    if scriptStatus[url] == "loaded" then log("该脚本已加载", "warn", name) return end

    scriptStatus[url] = "loading"
    togglePopup(false)

    local targetBtn = selList:FindFirstChild(url)
    if targetBtn then
        targetBtn.Active = false
        targetBtn.TextTransparency = 0.5
        targetBtn.Text = "⏳ 加载中"
        targetBtn.BackgroundColor3 = Color3.fromRGB(100, 100, 100)
    end

    log("开始加载...", "info", name)
    local winner, err = raceDownload(url, name)
    if not winner then
        log(err or "竞速失败", "error", name)
        scriptStatus[url] = "error"
        resetBtnState(url, name)
        return
    end

    local ok, retOrErr = pcall(winner.fn)
    if not ok then
        log("执行出错: " .. tostring(retOrErr), "error", name)
        scriptStatus[url] = "error"
        resetBtnState(url, name)
        return
    end

    -- 如果脚本顶层 return 了一个函数，自动执行它
    if type(retOrErr) == "function" then
        local ok2, err2 = pcall(retOrErr)
        if not ok2 then
            log("执行返回函数出错: " .. tostring(err2), "error", name)
            scriptStatus[url] = "error"
            resetBtnState(url, name)
            return
        end
    end

    log(string.format("🎉 加载成功！(%s, %.2fs)", winner.name, winner.elapsed), "success", name)
    scriptStatus[url] = "loaded"
    if targetBtn then
        targetBtn.Active = false
        targetBtn.TextTransparency = 0.5
        targetBtn.Text = "✅ 已加载"
        targetBtn.BackgroundColor3 = Color3.fromRGB(50, 150, 80)
    end
end

local function makeMainBtn(text, color, order, name)
    local b = new("TextButton", { Size = UDim2.new(1/3, -6, 1, 0), BackgroundColor3 = color, Text = text, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = false, LayoutOrder = order, Name = name, ZIndex = 12 }, btnRow)
    new("UICorner", { CornerRadius = UDim.new(0, 8) }, b)
    return b
end

local btnTest = makeMainBtn("⚡ 测速", Color3.fromRGB(200, 150, 50), 1, "btn1")
local btnSelect = makeMainBtn("📜 脚本", Color3.fromRGB(60, 180, 120), 2, "btn2")
local btnExit = makeMainBtn("❌ 退出", Color3.fromRGB(220, 80, 80), 3, "btn3")

btnTest.MouseButton1Click:Connect(function() task.spawn(doSpeedTest) end)
btnSelect.MouseButton1Click:Connect(function() togglePopup() end)
btnExit.MouseButton1Click:Connect(function() log("正在退出...", "warn"); task.wait(0.2); if gui.Parent then gui:Destroy() end end)

for i, scriptInfo in ipairs(SCRIPT_LIST) do
    local btn = new("TextButton", { Size = UDim2.new(1, 0, 0, 42), BackgroundColor3 = Color3.fromRGB(50, 120, 200), Text = "🚀 " .. scriptInfo.name, TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 13, AutoButtonColor = false, LayoutOrder = i, Name = scriptInfo.url, ZIndex = 22 }, selList)
    new("UICorner", { CornerRadius = UDim.new(0, 6) }, btn)
    btn.MouseButton1Click:Connect(function() task.spawn(loadScript, scriptInfo) end)
end

local minimized, savedSize = false, panel.Size
minBtn.MouseButton1Click:Connect(function()
    minimized = not minimized
    if minimized then
        savedSize = panel.Size
        contentContainer.Visible = false
        panel.Size = UDim2.new(0, 280, 0, 40)
        togglePopup(false)
        minBtn.Text = "□"; minBtn.BackgroundColor3 = Color3.fromRGB(90, 90, 130)
    else
        panel.Size = savedSize
        contentContainer.Visible = true
        minBtn.Text = "×"; minBtn.BackgroundColor3 = Color3.fromRGB(255, 95, 86)
    end
end)

log("系统已就绪（多格式兼容版）", "success")