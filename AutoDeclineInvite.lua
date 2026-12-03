--[[---------------------------------------------------------------------------
    AutoDeclineInvite - 球门插件
    - 小地图图标：左键快速开关，右键打开设置菜单，左键拖动可移动
    - 开启后自动拒绝所有组队邀请（小队/团队/随机队伍）
-------------------------------------------------------------------------------]]

local ADDON_NAME = ...

local PREFIX = "|cff33ff99[球门插件]|r "
local ICON_TEXTURE = "Interface\\AddOns\\AutoDeclineInvite\\Media\\icon.tga"
-- 系统金圈的圆心比按钮中心略偏右下，这两像素用来把图标挪到圈中间
local ICON_OFFSET_X, ICON_OFFSET_Y = 1, -2
local ADDON_VERSION = "1.120.5"

-- 兼容层：这个客户端可能没有全局 GetItemInfo / IsInGuild
local function GetItemInfoSafe(...)
    if C_Item and C_Item.GetItemInfo then
        return C_Item.GetItemInfo(...)
    end
    if type(GetItemInfo) == "function" then
        return GetItemInfo(...)
    end
end

local function InGuild()
    -- 多路判定，任意一路为真就算在公会（避免某个 API 返回 false 误判）
    if type(IsInGuild) == "function" then
        local ok, v = pcall(IsInGuild)
        if ok and v then return true end
    end
    if C_GuildInfo and type(C_GuildInfo.IsInGuild) == "function" then
        local ok, v = pcall(C_GuildInfo.IsInGuild)
        if ok and v then return true end
    end
    if type(GetNumGuildMembers) == "function" then
        local ok, n = pcall(GetNumGuildMembers)
        if ok and (tonumber(n) or 0) > 0 then return true end
    end
    if type(GetGuildRosterInfo) == "function" then
        local ok, name = pcall(GetGuildRosterInfo, 1)
        if ok and name then return true end
    end
    return false
end
local BUTTON_RADIUS = 76

local DEFAULTS = {
    enabled = false,
    announce = true,
    debug = false,
    autoAcceptFriends = true,
    repBar = true,
    levelAnnounce = true,
    itemAnnounce = false,
    bossLootAnnounce = true,
    announceLocal = false,
    autoInviteWhisper = true,
    inviteKeyword = "123",
    trueshotAlert = true,
    petAlert = true,
    aspectAlert = true,
    trackAlert = false,
    priestBuffAlert = true,     -- 牧师：自身 BUFF 提醒（心灵之火 / 真言术：韧）
    cyberMWAuto = true,
    gatherAlert = false,
    ammoAuto = false,
    ammoItemID = nil,
    ammoStacks = 0,
    palaAuto = false,
    palaKingsCount = 0,
    palaDivinityCount = 0,
    mageAuto = false,
    mageTeleportCount = 0,
    magePortalCount = 0,
    magePowderCount = 0,
    itemGold = 5,
    angle = 200,
    declined = 0,
}

local DB
local minimapButton
local menu
local logFrame
local logPage
local RefreshLog
local OpenLogFrame
local TestLevelAnnounce
local TestItemAnnounce
local GetWatchedFaction
local RepStandingLabel
local BuildMenu
local menuBuildError
local repBar, repBarText, repBarFill
local charState
local playSeedPending = false
local SetEnabled

local MAX_LOG = 200
local LOG_ROWS = 12
local LOG_COLUMNS = { 20, 128, 452 }   -- 时间 / 姓名 / 地图 的起始 x

-- 角色标识：名字-服务器
local function CurrentCharKey()
    local name = UnitName("player") or "unknown"
    local realm = (type(GetRealmName) == "function" and GetRealmName()) or "realm"
    return name .. "-" .. realm
end

local function EnsureDB()
    if type(AutoDeclineInviteDB) ~= "table" then
        AutoDeclineInviteDB = {}
    end
    local root = AutoDeclineInviteDB
    if type(root.chars) ~= "table" then
        root.chars = {}
    end

    local key = CurrentCharKey()
    local charDB = root.chars[key]
    if type(charDB) ~= "table" then
        charDB = {}
        root.chars[key] = charDB
    end

    -- 旧版把配置存在根表：迁移到当前角色一次
    if root.enabled ~= nil or root.levelAnnounce ~= nil or root.ammoStacks ~= nil then
        for k, v in pairs(DEFAULTS) do
            if charDB[k] == nil and root[k] ~= nil then
                charDB[k] = root[k]
            end
        end
        if charDB.log == nil and type(root.log) == "table" then charDB.log = root.log end
        if charDB.play == nil and type(root.play) == "table" then charDB.play = root.play end
        for k in pairs(DEFAULTS) do root[k] = nil end
        root.log, root.play = nil, nil
    end

    DB = charDB
    DB.charKey = key

    for k, value in pairs(DEFAULTS) do
        if DB[k] == nil then
            DB[k] = value
        end
    end
    if type(DB.log) ~= "table" then
        DB.log = {}
    end
    if type(DB.play) ~= "table" then
        DB.play = {}
    end

    -- 弹药默认：组数 0、未选择弹药（迁移一次，清掉旧存档）
    if DB.ammoDefaultsV ~= 1 then
        DB.ammoStacks = 0
        DB.ammoItemID = nil
        DB.ammoName = nil
        DB.ammoDefaultsV = 1
    end

    -- 密语自动邀请默认开启（迁移一次）
    if DB.inviteDefaultsV ~= 1 then
        DB.autoInviteWhisper = true
        DB.inviteDefaultsV = 1
    end

    -- 声望条默认开启（迁移一次）
    if DB.repDefaultsV ~= 1 then
        DB.repBar = true
        DB.repDefaultsV = 1
    end

    -- 声望条：清掉历史位置记录，恢复自动贴合动作条（只做一次）
    if DB.repBarPosV ~= 3 then
        DB.repBarPos = nil
        DB.repBarManual = false
        DB.repBarPosV = 3
    end

    -- 升级通报默认开启（迁移一次）
    if DB.levelDefaultsV ~= 2 then
        DB.levelAnnounce = true
        DB.levelDefaultsV = 2
    end

    -- 通报默认发公会频道（迁移一次）
    if DB.localDefaultsV ~= 2 then
        DB.announceLocal = false
        DB.localDefaultsV = 2
    end

    -- 伤害数字大小默认 1.8（只写一次）
    if DB.textScaleInit ~= 1 then
        SetCVar("WorldTextScale_v2", 1.8)
        DB.textScaleInit = 1
    end
    -- 记住玩家自己设过的值：cvar 在角色登录时可能被别的插件重置成 1.8，
    -- 我们会在加载完成 5 秒后按这个缓存值重新写回去
    if DB.textScaleSaved == nil then
        local cur = (type(GetCVar) == "function") and tonumber(GetCVar("WorldTextScale_v2")) or nil
        DB.textScaleSaved = cur or 1.8
    end

    -- 「自动开关猛禽舞插件CyberMW」默认打勾（老存档迁移一次）
    if DB.cyberMWDefaultsV ~= 1 then
        DB.cyberMWAuto = true
        DB.cyberMWDefaultsV = 1
    end

    -- 职业辅助：所有职业提醒默认打勾（只迁移一次）
    if DB.classDefaultsV ~= 1 then
        DB.trueshotAlert = true
        DB.classDefaultsV = 1
    end
end

local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(msg))
end

---------------------------------------------------------------------------
-- 拒绝邀请：API + 关掉暴雪的邀请弹框
---------------------------------------------------------------------------

local INVITE_POPUPS = { "PARTY_INVITE", "PARTY_INVITE_XREALM", "PARTY_INVITE_LOCATION" }

local function HideInvitePopups()
    if type(StaticPopup_Hide) ~= "function" then return end
    for _, which in ipairs(INVITE_POPUPS) do
        pcall(StaticPopup_Hide, which)
    end
end

local function DeclineInvite()
    if type(DeclineGroup) == "function" then
        pcall(DeclineGroup)
    elseif C_PartyInfo and type(C_PartyInfo.DeclineInvite) == "function" then
        pcall(C_PartyInfo.DeclineInvite)
    end
    HideInvitePopups()
end

-- 有的客户端/界面插件会抢在事件处理之前把邀请框弹出来，这里再补一刀：
-- 只要自动拒绝开着，暴雪邀请框一出现就立刻关掉并拒绝
local popupHooked = false
local lastAutoAcceptAt = 0
local function InstallPopupHook()
    if popupHooked then return end
    if type(hooksecurefunc) ~= "function" or type(StaticPopup_Show) ~= "function" then return end
    popupHooked = true
    hooksecurefunc("StaticPopup_Show", function(which)
        if not DB or not DB.enabled then return end
        if which ~= "PARTY_INVITE" and which ~= "PARTY_INVITE_XREALM" and which ~= "PARTY_INVITE_LOCATION" then
            return
        end
        -- 晚 0.05 秒再动手：先让邀请事件跑完（好友 / 公会成员可能要被自动接受）
        if type(C_Timer) == "table" and C_Timer.After then
            C_Timer.After(0.05, function()
                if not (DB and DB.enabled) then return end
                if GetTime() - lastAutoAcceptAt < 1 then return end
                if type(DeclineGroup) == "function" then
                    pcall(DeclineGroup)
                end
                HideInvitePopups()
            end)
        end
    end)
end

---------------------------------------------------------------------------
-- 白名单：战网好友 / 公会成员 —— 这两种人的邀请自动进组
---------------------------------------------------------------------------

local guildRosterCache

local function BaseName(name)
    if type(name) ~= "string" or name == "" then return nil end
    if type(issecretvalue) == "function" and issecretvalue(name) then return nil end
    return name:match("^([^%-]+)") or name
end

local function RefreshGuildRoster()
    guildRosterCache = nil
    if not InGuild() then return end
    local total = (GetNumGuildMembers and GetNumGuildMembers()) or 0
    local set = {}
    for i = 1, total do
        local fullName = GetGuildRosterInfo(i)
        local base = BaseName(fullName)
        if base and base ~= "" then
            set[base:lower()] = true
        end
    end
    guildRosterCache = set
end

local function IsGuildMember(name)
    local base = BaseName(name)
    if not base then return false end
    if not InGuild() then return false end
    if not guildRosterCache then
        RefreshGuildRoster()
    end
    return guildRosterCache ~= nil and guildRosterCache[base:lower()] == true
end

local function IsBattleNetFriend(name)
    if not (BNGetNumFriends and C_BattleNet and C_BattleNet.GetFriendAccountInfo) then
        return false
    end
    local base = BaseName(name)
    if not base then return false end
    local total = BNGetNumFriends() or 0
    for i = 1, total do
        local ok, info = pcall(C_BattleNet.GetFriendAccountInfo, i)
        if ok and type(info) == "table" then
            local gameInfo = info.gameAccountInfo
            if type(gameInfo) == "table" then
                local charName = gameInfo.characterName
                if type(charName) == "string" and charName ~= ""
                    and charName:lower() == base:lower() then
                    return true
                end
            end
        end
    end
    return false
end

---------------------------------------------------------------------------
-- 拒绝明细：记录 + 查询
---------------------------------------------------------------------------

-- 邀请人职业：先按名字查，再扫一遍姓名板；都查不到就记“未知”
local function ResolveClass(name)
    if type(name) ~= "string" or name == "" then return nil end
    local base = name:match("^([^%-]+)") or name
    local _, class = UnitClass(name)
    if class then return class end
    if base ~= name then
        _, class = UnitClass(base)
        if class then return class end
    end
    -- 公会名单
    if type(GetNumGuildMembers) == "function" and type(GetGuildRosterInfo) == "function" then
        local total = (GetNumGuildMembers()) or 0
        for i = 1, total do
            local ok, gname, _, _, _, _, _, _, _, _, _, classFile = pcall(GetGuildRosterInfo, i)
            if ok and gname and (gname == name or (gname:match("^([^%-]+)") or gname) == base) then
                if classFile and classFile ~= "" then return classFile end
            end
        end
    end

    -- 好友列表（返回的是本地化职业名，反查成英文标记）
    if type(GetNumFriends) == "function" and type(GetFriendInfo) == "function" then
        local total = (GetNumFriends()) or 0
        for i = 1, total do
            local ok, fname, _, classDisplay = pcall(GetFriendInfo, i)
            if ok and fname and (fname == name or (fname:match("^([^%-]+)") or fname) == base) then
                if classDisplay and classDisplay ~= "" then
                    for token, cn in pairs(LOCALIZED_CLASS_NAMES_MALE or {}) do
                        if cn == classDisplay then return token end
                    end
                    for token, cn in pairs(LOCALIZED_CLASS_NAMES_FEMALE or {}) do
                        if cn == classDisplay then return token end
                    end
                end
            end
        end
    end

    if C_NamePlate and C_NamePlate.GetNamePlates then
        local ok, plates = pcall(C_NamePlate.GetNamePlates)
        if ok and type(plates) == "table" then
            for _, plate in ipairs(plates) do
                local token = plate and plate.namePlateUnitToken
                if token and UnitName(token) == base then
                    local _, c = UnitClass(token)
                    if c then return c end
                end
            end
        end
    end
    return nil
end

local function AddLogEntry(inviter)
    DB.log = DB.log or {}
    local zone = GetZoneText()
    if not zone or zone == "" then zone = GetRealZoneText() or "?" end
    local entry = {
        t = time(),
        name = inviter or "?",
        class = ResolveClass(inviter),
        zone = zone or "?",
        char = UnitName("player") or "?",
        charClass = select(2, UnitClass("player")),
    }
    table.insert(DB.log, 1, entry)
    while #DB.log > MAX_LOG do
        table.remove(DB.log)
    end
    if logFrame and logFrame:IsShown() then
        logPage = 1
        RefreshLog()
    end
end

---------------------------------------------------------------------------
-- 状态
---------------------------------------------------------------------------

local function RefreshMenu()
    if not menu then return end
    menu.enableCheck:SetChecked(DB.enabled and true or false)
    menu.announceCheck:SetChecked(DB.announce and true or false)
    if menu.friendCheck then
        menu.friendCheck:SetChecked(DB.autoAcceptFriends and true or false)
    end
    if menu.levelCheck then
        menu.levelCheck:SetChecked(DB.levelAnnounce and true or false)
    end
    if menu.bossCheck then
        menu.bossCheck:SetChecked(DB.bossLootAnnounce and true or false)
    end
    if menu.debugLocalCheck then
        menu.debugLocalCheck:SetChecked(DB.announceLocal and true or false)
    end
    if menu.repCheck then
        menu.repCheck:SetChecked(DB.repBar and true or false)
    end
    -- 设置面板的声望状态文字已按需求移除，这里不再刷新任何诊断文本
    if menu.inviteCheck then
        menu.inviteCheck:SetChecked(DB.autoInviteWhisper and true or false)
    end
    if menu.tsCheck then
        menu.tsCheck:SetChecked(DB.trueshotAlert and true or false)
    end
    if menu.petCheck then
        menu.petCheck:SetChecked(DB.petAlert and true or false)
    end
    if menu.priestBuffCheck then
        menu.priestBuffCheck:SetChecked(DB.priestBuffAlert and true or false)
    end
    if menu.trackCheck then
        menu.trackCheck:SetChecked(DB.trackAlert and true or false)
    end
    if menu.aspectCheck then
        menu.aspectCheck:SetChecked(DB.aspectAlert and true or false)
    end
    if menu.raptorCheck then
        menu.raptorCheck:SetChecked(DB.raptor and true or false)
    end
    if menu.gatherCheck then
        menu.gatherCheck:SetChecked(DB.gatherAlert and true or false)
    end
    if menu.mageCheck then
        menu.mageCheck:SetChecked(DB.mageAuto and true or false)
    end
    if menu.mageTeleBox and not menu.mageTeleBox:HasFocus() then
        menu.mageTeleBox:SetText(tostring(DB.mageTeleportCount or 0))
    end
    if menu.magePortalBox and not menu.magePortalBox:HasFocus() then
        menu.magePortalBox:SetText(tostring(DB.magePortalCount or 0))
    end
    if menu.magePowderBox and not menu.magePowderBox:HasFocus() then
        menu.magePowderBox:SetText(tostring(DB.magePowderCount or 0))
    end
    if menu.palaCheck then
        menu.palaCheck:SetChecked(DB.palaAuto and true or false)
    end
    if menu.palaKingsBox and not menu.palaKingsBox:HasFocus() then
        menu.palaKingsBox:SetText(tostring(DB.palaKingsCount or 0))
    end
    if menu.palaDivBox and not menu.palaDivBox:HasFocus() then
        menu.palaDivBox:SetText(tostring(DB.palaDivinityCount or 0))
    end
    if menu.ammoCheck then
        menu.ammoCheck:SetChecked(DB.ammoAuto and true or false)
    end
    if menu.npBox and not menu.npBox:HasFocus() then
        menu.npBox:SetText(tostring((type(GetCVar) == "function" and GetCVar("nameplateMaxDistance")) or 41))
    end
    if menu.ammoBox and not menu.ammoBox:HasFocus() then
        menu.ammoBox:SetText(tostring(DB.ammoStacks or 0))
    end
    if menu.UpdateAmmoDisplay then
        pcall(menu.UpdateAmmoDisplay)
    end
    if menu.scaleBox and not menu.scaleBox:HasFocus() then
        menu.scaleBox:SetText(string.format("%.1f", tonumber(GetCVar("WorldTextScale_v2")) or 1.8))
    end
    if menu.kwBox and not menu.kwBox:HasFocus() then
        menu.kwBox:SetText(tostring(DB.inviteKeyword or "123"))
    end
    menu.countText:SetText(string.format("已自动拒绝：|cffffd100%d|r 次", DB.declined or 0))
end

local function ToggleMenu()
    if not menu and BuildMenu then
        local ok, err = pcall(BuildMenu)
        if not ok then menuBuildError = tostring(err) end
    end
    if not menu then
        Print("设置窗口不可用：" .. tostring(menuBuildError or "未知错误"))
        return
    end
    if menu:IsShown() then
        menu:Hide()
    else
        local ok, err = pcall(RefreshMenu)
        if not ok then
            local tb = (type(debug) == "table" and debug.traceback) and debug.traceback(tostring(err), 2) or tostring(err)
            Print("刷新设置窗口失败：" .. tostring(tb))
        end
        menu:Show()
    end
end

SetEnabled = function(value, silent)
    DB.enabled = value and true or false
    if minimapButton and minimapButton.icon then
        minimapButton.icon:SetDesaturated(not DB.enabled)
        minimapButton.icon:SetAlpha(DB.enabled and 1 or 0.5)
    end
    RefreshMenu()
    if not silent then
        if DB.enabled then
            Print("已|cff00ff00开启|r：从现在起自动拒绝所有组队邀请。")
        else
            Print("已|cffff5555关闭|r：恢复正常接收组队邀请。")
        end
    end
end

---------------------------------------------------------------------------
-- 升级通报：本级用时
---------------------------------------------------------------------------

local function CharKey()
    return (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

local function EnsureCharState()
    if charState then return charState end
    DB.play = DB.play or {}
    local key = CharKey()
    local st = DB.play[key]
    if type(st) ~= "table" then
        st = {}
        DB.play[key] = st
    end
    st.total = tonumber(st.total) or 0
    st.levelStart = tonumber(st.levelStart) or st.total
    st.sessionStart = time()
    st.kills = tonumber(st.kills) or 0
    st.doubleXP = tonumber(st.doubleXP) or 0
    st.deaths = tonumber(st.deaths) or 0
    if st.lastExhaustion == nil and type(GetXPExhaustion) == "function" then
        st.lastExhaustion = GetXPExhaustion()
    end
    st.level = UnitLevel("player") or 1
    charState = st
    return st
end

-- 满级判定：满级后不再统计击杀
local function MaxPlayerLevel()
    local fn = (C_PlayerInfo and C_PlayerInfo.GetMaxLevelForPlayer) or GetMaxLevelForPlayer
    if type(fn) == "function" then
        local ok, lvl = pcall(fn)
        if ok then lvl = tonumber(lvl) end
        if lvl and lvl > 0 then return lvl end
    end
    if type(MAX_PLAYER_LEVEL) == "number" and MAX_PLAYER_LEVEL > 0 then return MAX_PLAYER_LEVEL end
    return 60
end

local function AtMaxLevel()
    return (UnitLevel("player") or 1) >= MaxPlayerLevel()
end

-- 位标记判断（COMBATLOG_OBJECT_AFFILIATION_*）
-- 注意：这里会被每个战斗日志事件调用，不能每次都 pcall，先把函数缓存下来
local bitBand = (type(bit) == "table" and type(bit.band) == "function") and bit.band or nil
local function HasBit(flags, bitval)
    if type(flags) ~= "number" then return false end
    if bitBand then return bitBand(flags, bitval) ~= 0 end
    return math.floor(flags / bitval) % 2 == 1
end

-- 击杀统计：先记住“我方对哪个怪造成过伤害”，它死亡时再确认，
-- 这样不会把别人杀的怪算进来（本客户端 solo 时不会有 PARTY_KILL）
-- 注意：这个客户端是 1.12 内核，GUID 是 0xF130...（NPC）/0xF140（宠物）/0x0000（玩家），
-- 不是正式服的 "Creature-0-..."，所以不能只按 GUID 前缀判断，改用 type flags 兜底。
local killSeen = {}      -- [guid] = 最近一次我方造成伤害的时间
local killedAt = {}      -- [guid] = 计过数的时间（防止 UNIT_DIED + PARTY_KILL 重复计数）
local killSeenCleanAt = 0

-- COMBATLOG_OBJECT_TYPE_NPC = 0x400，PLAYER = 0x200

local function IsMobUnit(guid, flags)
    if type(guid) ~= "string" or guid == "" then return false end
    if guid:find("^Creature-") or guid:find("^Vehicle-") then return true end   -- 正式服
    if guid:find("^0xF130") or guid:find("^0xF150") then return true end         -- 1.12 NPC/载具
    if guid:find("^Player-") or guid:find("^0x0000") then return false end
    if HasBit(flags, 0x400) and not HasBit(flags, 0x200) then return true end     -- TYPE_NPC 且非玩家
    return false
end

local function KillSeenTouch(destGUID, sourceFlags, destFlags)
    if not IsMobUnit(destGUID, destFlags) then return end
    local ours = HasBit(sourceFlags, 0x1) or HasBit(sourceFlags, 0x2) or HasBit(sourceFlags, 0x4)
    if not ours then return end
    killSeen[destGUID] = GetTime()
end

local function KillSeenConfirm(destGUID)
    local t = killSeen[destGUID]
    if not t then return false end
    killSeen[destGUID] = nil
    return (GetTime() - t) <= 60
end

local function CountKill(destGUID, destFlags)
    if not IsMobUnit(destGUID, destFlags) then return end
    local now = GetTime()
    if killedAt[destGUID] and (now - killedAt[destGUID]) < 5 then return end
    killedAt[destGUID] = now
    local st = EnsureCharState()
    st.kills = (st.kills or 0) + 1
end

local function KillCleanup()
    local now = GetTime()
    if now - killSeenCleanAt < 60 then return end
    killSeenCleanAt = now
    for guid, t in pairs(killSeen) do
        if now - t > 120 then killSeen[guid] = nil end
    end
    for guid, t in pairs(killedAt) do
        if now - t > 120 then killedAt[guid] = nil end
    end
end

local function ResetKillTracking()
    killSeen = {}
    killedAt = {}
    killSeenCleanAt = 0
end

-- 公会内「同职业按等级」排名（升级通报里显示）
local function GuildClassRank(level)
    level = tonumber(level) or (UnitLevel("player") or 0)
    if type(GetGuildRosterInfo) ~= "function" or type(GetNumGuildMembers) ~= "function" then
        return nil
    end
    local token, localized = UnitClass("player")
    if not token then return nil end
    local okNum, num = pcall(GetNumGuildMembers)
    num = (okNum and tonumber(num)) or 0
    if num <= 0 then return nil end
    local total, higher = 0, 0
    for i = 1, num do
        local ok, name, _, _, lvl, cls, _, _, _, _, clsFile = pcall(GetGuildRosterInfo, i)
        if ok and name then
            local isMine = (clsFile and clsFile == token) or (cls and (cls == localized or cls == token))
            if isMine then
                total = total + 1
                lvl = tonumber(lvl) or 0
                if lvl > level then higher = higher + 1 end
            end
        end
    end
    if total == 0 then return nil end
    return higher + 1, total
end

-- 当前角色累计游戏时间（秒）：存档里的累计 + 本次上线到现在
local function PlayElapsedNow()
    local st = EnsureCharState()
    local extra = 0
    if st.sessionStart then
        extra = math.max(0, time() - st.sessionStart)
    end
    return st.total + extra
end

-- 本级（从上一级升上来）已经用掉的时间
local function LevelElapsedNow()
    local st = EnsureCharState()
    local elapsed = PlayElapsedNow() - (st.levelStart or 0)
    if elapsed < 0 then elapsed = 0 end
    return elapsed
end

-- 本次登录已经通报过的物品（同一件只通报一次）
local announcedItems = {}

-- 统一的公会通报出口
-- 金额文字：不用金币贴图（聊天里带 |T 转义会被客户端整条丢弃）
local function CoinText(copper)
    copper = math.max(0, math.floor(tonumber(copper) or 0))
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "金" end
    if s > 0 then parts[#parts + 1] = s .. "银" end
    if c > 0 or #parts == 0 then parts[#parts + 1] = c .. "铜" end
    return table.concat(parts, "")
end

local warnedNoGuild = false

local function SendGuildAnnounce(text)
    if DB and DB.announceLocal then
        Print((tostring(text):gsub("^【[^】]+】", "")))
        return true
    end
    -- 以 GetGuildInfo 为准；拿不到说明真的没公会
    local gname = (type(GetGuildInfo) == "function") and GetGuildInfo("player") or nil
    if not gname and not InGuild() then
        if not warnedNoGuild then
            warnedNoGuild = true
            Print("当前角色不在公会（或公会信息未加载），通报只显示在本地。")
        end
        Print((tostring(text):gsub("^【[^】]+】", "")))
        return true, "no-guild"
    end
    pcall(SendChatMessage, text, "GUILD")
    return true
end

local function SendLevelAnnounce(level, seconds, kills, doubleXP, deaths, isTest)
    local total = math.max(0, math.floor(tonumber(seconds) or 0))
    local hours = math.floor(total / 3600)
    local minutes = math.floor((total % 3600) / 60)
    -- 本职业等级排名（公会内同职业按等级算，比你高的有几个 → 你就是第几个+1）
    local rankText = ""
    local rank, rankTotal = GuildClassRank(level)
    if rank then
        rankText = string.format("，公会职业排名第%d/%d", rank, rankTotal)
    end
    local msg = string.format(
        "【球门通报】各位道友，本座渡劫成功，升级到%d 级！！！用时%d小时%d分钟，本级击杀%d只、双倍经验%d点、死亡%d次%s。",
        tonumber(level) or 0, hours, minutes,
        math.max(0, math.floor(tonumber(kills) or 0)),
        math.max(0, math.floor(tonumber(doubleXP) or 0)),
        math.max(0, math.floor(tonumber(deaths) or 0)),
        rankText)
    if isTest then
        msg = msg .. "[测试]"
    end
    local ok, why = SendGuildAnnounce(msg)
    if not ok and DB and DB.debug then
        Print("[调试] 升级通报未发送：" .. tostring(why))
    end
    return ok, why
end

TestLevelAnnounce = function()
    local st = EnsureCharState()
    SendLevelAnnounce(UnitLevel("player") or 0, LevelElapsedNow(),
        st.kills or 0, st.doubleXP or 0, st.deaths or 0, true)
end

-- 拾取到高价值物品时通报公会（价值按物品的商店售价算）
-- 物品价值（铜）：只用卖商店的售价（GetItemInfo 的 sellPrice）
local function ItemInstant(itemID)
    if not itemID then return nil end
    local fn = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if type(fn) ~= "function" then return nil end
    local ok, _, _, _, _, _, classID = pcall(fn, itemID)
    if ok then return classID end
    return nil
end

local function GetItemValue(link, itemID)
    local _, _, _, _, _, _, _, _, _, _, sellPrice = GetItemInfoSafe(link)
    if (not sellPrice) and itemID then
        _, _, _, _, _, _, _, _, _, _, sellPrice = GetItemInfoSafe(itemID)
    end
    if sellPrice and sellPrice > 0 then
        return sellPrice, "商店售价"
    end
    return nil, nil
end

-- 商人 / 邮箱 / 拍卖行打开时，说明物品不是“打怪捡的”，不通报
local vendorOpen, mailOpen, ahOpen = false, false, false
local suppressUntil = 0

local function FrameVisible(f)
    return f and f.IsShown and f:IsShown()
end

-- 商人是否停在“回购”页（回购的物品要照常通报）
local function MerchantOnBuyback()
    if not (MerchantFrame and MerchantFrame:IsShown()) then return false end
    if type(PanelTemplates_GetSelectedTab) == "function" then
        local ok, tab = pcall(PanelTemplates_GetSelectedTab, MerchantFrame)
        if ok and tab == 2 then return true end
    end
    if MerchantFrame.buybackButton and MerchantFrame.buybackButton.GetChecked
        and MerchantFrame.buybackButton:GetChecked() then
        return true
    end
    if MerchantFrame.selectedTab == 2 then return true end
    return false
end

local function IsSuppressedSource()
    -- 回购页不受限制
    if MerchantOnBuyback() then return false end

    -- 只拦截“商人购买页”，邮箱 / 拍卖行 / 回购 都照常通报
    if FrameVisible(MerchantFrame) then
        suppressUntil = GetTime() + 2
        return true
    end
    if vendorOpen then
        suppressUntil = GetTime() + 2
        return true
    end
    return GetTime() < suppressUntil
end

local lastLootStatus = ""
local lootHistory = {}
local function RememberLoot(msg)
    lootHistory[#lootHistory + 1] = msg
    while #lootHistory > 5 do table.remove(lootHistory, 1) end
end
local lastLootEvent = ""

local QueueAnnounce

local function ProcessLoot(link)
    local itemID = tonumber(link:match("item:(%d+)"))

    -- 有 ID 就直接按 ID 查，一次到位；不等待任何“缓存”
    local itemName, _, quality, _, _, class, subclass, _, equipSlot, _, sellPrice
    if itemID then
        itemName, _, quality, _, _, class, subclass, _, equipSlot, _, sellPrice = GetItemInfoSafe(itemID)
    end
    if not itemName then
        itemName, _, quality, _, _, class, subclass, _, equipSlot, _, sellPrice = GetItemInfoSafe(link)
    end
    if not itemName then
        itemName = link:match("%[(.-)%]") or (itemID and ("物品#" .. itemID)) or "未知物品"
    end

    local isEquip = (class == 2 or class == 4 or (equipSlot and equipSlot ~= ""))
    lastLootStatus = string.format("%s：品质=%s 类型=%s/%s 槽位=%s 售价=%s",
        tostring(itemName), tostring(quality), tostring(class), tostring(subclass),
        tostring(equipSlot), tostring(sellPrice))
    if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
    RememberLoot(lastLootStatus)

    local dedupeKey = itemID or link
    if announcedItems[dedupeKey] then
        lastLootStatus = lastLootStatus .. " → 本次登录已通报过"
        if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
        return
    end

    -- 直接用物品链接本身（链接自带颜色），不要再手动拼 |c，避免出现残缺的 "|c"
    local shown = link

    -- 副本里获得 BOSS 装备（蓝装及以上）：发“球门提醒”，不再发价值通报
    if DB.bossLootAnnounce and type(GetInstanceInfo) == "function" then
        local instName, instType = GetInstanceInfo()
        if instName and instName ~= "" and (instType == "party" or instType == "raid")
            and (tonumber(quality) or 0) >= 3 and not IsSuppressedSource() then
            local msg = string.format("【球门提醒】在%s副本内获得%s装备。", instName, shown)
            local ok, why = SendGuildAnnounce(msg)
            if ok then announcedItems[dedupeKey] = true end
            if DB.debug then
                Print(string.format("[调试] 副本 BOSS 装备：%s（%s）→ %s",
                    tostring(itemName), tostring(instName),
                    ok and "已发球门提醒" or ("未发送：" .. tostring(why))))
            end
            return
        end
    end

    -- 物品价值通报功能已移除，只保留副本 BOSS 装备通报
    do return end

    local value = sellPrice
    local threshold = math.floor(tonumber(DB.itemGold) or DEFAULTS.itemGold) * 10000
    if DB.debug then
        Print(string.format("[调试] 拾取 %s：商店售价 %s 铜，门槛 %d 铜（%d 金）→ %s",
            tostring(itemName), tostring(value or "未知"), threshold,
            math.floor(threshold / 10000),
            (not value) and "价值未知，仍通报" or (value >= threshold and "通报" or "不通报")))
    end

    if value and value < threshold then
        lastLootStatus = lastLootStatus .. string.format(" → 售价 %d 铜，未达门槛 %d 铜", value, threshold)
        if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
        return
    end
    if not value then
        -- 拿不到售价：门槛为 0 时全都通报；否则只通报装备
        local classID = ItemInstant(itemID)
        local equip = isEquip or classID == 2 or classID == 4
        if threshold > 0 and not equip then
            lastLootStatus = lastLootStatus .. " → 非装备且无售价，跳过"
            if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
            return
        end
    end
    if IsSuppressedSource() then
        if DB.debug then
            Print("[调试] 这件物品来自商人 / 邮箱 / 拍卖行，不通报")
        end
        return
    end

    local text
    if value and value > 0 then
        text = string.format("【球门通报】各位道友，本座又得一件宝贝：%s（%s）", shown, CoinText(value))
    else
        -- 没有售价或售价为 0：不带括号，避免出现“0金0银”
        text = string.format("【球门通报】各位道友，本座又得一件宝贝：%s", shown)
    end
    -- 先缓存，等物品真正进背包后再延迟 1 秒发送
    QueueAnnounce(itemID, text, dedupeKey, itemName, value)
    lastLootStatus = string.format("%s：售价 %s 铜 → 等待入包后发送", tostring(itemName), tostring(value or "-"))
    if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
    RememberLoot("入队：" .. text)
end

local function IsMyLoot(looter)
    if type(issecretvalue) == "function" and issecretvalue(looter) then return true end
    local me = UnitName("player")
    if type(issecretvalue) == "function" and issecretvalue(me) then return true end
    if type(looter) ~= "string" or looter == "" then return true end
    if type(me) ~= "string" or me == "" then return true end
    if looter == me then return true end
    if looter:sub(1, #me) == me then return true end
    if me:sub(1, #looter) == looter then return true end
    local function base(n)
        return (tostring(n):match("^([^%s%-]+)")) or tostring(n)
    end
    return base(looter) == base(me)
end

local pendingAnnounces = {}
local announceTicker

local function BagCount(itemID)
    if not itemID then return 0 end
    if type(GetItemCount) == "function" then
        local n = GetItemCount(itemID, false)
        if n and n > 0 then return n end
    end
    local total = 0
    local maxBag = (type(NUM_BAG_SLOTS) == "number" and NUM_BAG_SLOTS) or 4
    for bag = 0, maxBag do
        local slots = (GetContainerNumSlots and GetContainerNumSlots(bag)) or 0
        for slot = 1, slots do
            local link = GetContainerItemLink and GetContainerItemLink(bag, slot)
            if link and tonumber(link:match("item:(%d+)")) == itemID then
                local _, count = GetContainerItemInfo(bag, slot)
                total = total + (tonumber(count) or 1)
            end
        end
    end
    return total
end

local function FlushAnnounce(p)
    local ok, why = SendGuildAnnounce(p.text)
    lastLootStatus = string.format("%s：售价 %s 铜 → %s", tostring(p.name), tostring(p.value or "-"),
        ok and "已通报" or ("未发送 " .. tostring(why)))
    if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
    RememberLoot("发送：" .. p.text .. (ok and "" or ("（失败：" .. tostring(why) .. "）")))
    if ok and p.key then announcedItems[p.key] = true end
    if not ok then Print("物品通报未发送：" .. tostring(why)) end
end

QueueAnnounce = function(itemID, text, key, name, value)
    pendingAnnounces[#pendingAnnounces + 1] = {
        itemID = itemID, text = text, key = key, name = name, value = value,
        queuedAt = GetTime(), readyAt = nil,
    }
    if announceTicker then return end
    announceTicker = CreateFrame("Frame", nil, UIParent)
    announceTicker:SetScript("OnUpdate", function(self, elapsed)
        self.acc = (self.acc or 0) + elapsed
        if self.acc < 0.2 then return end
        self.acc = 0
        local now = GetTime()
        for i = #pendingAnnounces, 1, -1 do
            local p = pendingAnnounces[i]
            local inBags = (not p.itemID) or (BagCount(p.itemID) > 0)
            if inBags then
                p.readyAt = p.readyAt or (now + 1)
            elseif (now - p.queuedAt) > 6 then
                -- 6 秒还没进包（比如直接进了货币/银行），也发出去
                p.readyAt = p.readyAt or now
            end
            if p.readyAt and now >= p.readyAt then
                table.remove(pendingAnnounces, i)
                pcall(FlushAnnounce, p)
            end
        end
    end)
end

-- 5 人本 / 团本：任何人拾取「蓝色品质装备」（图纸除外）都通报
local InstanceLoot = { seen = {} }
function InstanceLoot.SeenRecently(key)
    local t = InstanceLoot.seen[key]
    if t and (GetTime() - t) < 300 then return true end
    InstanceLoot.seen[key] = GetTime()
    return false
end
local function HandleInstanceRareLoot(msg, looter)
    if not (DB and DB.bossLootAnnounce) then return false end

    local instType, instName
    if type(GetInstanceInfo) == "function" then
        local ok, name, itype = pcall(GetInstanceInfo)
        if ok then instName, instType = name, itype end
    end
    if not instType and type(IsInInstance) == "function" then
        local ok, inInst, itype = pcall(IsInInstance)
        if ok and inInst then instType = itype end
    end
    if instType ~= "party" and instType ~= "raid" then
        lastLootStatus = "不在 5 人本/团本（类型=" .. tostring(instType) .. "）"
        return false
    end

    local text = tostring(msg or "")
    local link = text:match("(|Hitem:[^|]-|h%[.-%]|h)")
    if not link then
        local name = text:match("%[(.-)%]")
        if name then
            local _, byNameLink = GetItemInfoSafe(name)
            link = byNameLink
        end
    end
    if not link then
        lastLootStatus = "战利品消息里没有物品链接：" .. text:sub(1, 50)
        return false
    end

    local itemName, _, quality = GetItemInfoSafe(link)
    quality = tonumber(quality)
    if quality ~= 3 then
        lastLootStatus = string.format("品质不是蓝色（%s，quality=%s）", tostring(itemName), tostring(quality))
        return false
    end

    local itemID = tonumber(link:match("|Hitem:(%d+)"))
    local classID = itemID and ItemInstant(itemID) or nil
    if classID ~= 2 and classID ~= 4 then
        lastLootStatus = string.format("不是装备（%s，classID=%s）", tostring(itemName), tostring(classID))
        return false
    end

    local who = (type(looter) == "string" and looter ~= "") and looter or "队友"
    local key = "item#" .. tostring(itemID)   -- 和历史路径共用去重键
    if InstanceLoot.SeenRecently(key) then
        lastLootStatus = "刚通报过：" .. tostring(itemName)
        return true
    end

    local out = InstanceLoot.Message(instName, itemName, link)
    local ok, why = SendGuildAnnounce(out)
    lastLootStatus = string.format("副本蓝装通报：%s → %s",
        tostring(itemName), ok and "已发送" or ("未发送：" .. tostring(why)))
    if DB and DB.debug then Print("[调试] " .. lastLootStatus) end
    return true
end

-- 判断当前是不是 5 人本/团本，返回 类型, 名字
function InstanceLoot.Kind()
    local instType, instName
    if type(GetInstanceInfo) == "function" then
        local ok, name, itype = pcall(GetInstanceInfo)
        if ok then instName, instType = name, itype end
    end
    if not instType and type(IsInInstance) == "function" then
        local ok, inInst, itype = pcall(IsInInstance)
        if ok and inInst then instType = itype end
    end
    return instType, instName
end

-- 蓝色装备？返回 itemID, 名字（不是则 nil）
function InstanceLoot.RareFromLink(link)
    if type(link) ~= "string" then return nil end
    local itemName, _, quality = GetItemInfoSafe(link)
    quality = tonumber(quality)
    if quality ~= 3 then return nil end
    local itemID = tonumber(link:match("|Hitem:(%d+)"))
    local classID = itemID and ItemInstant(itemID) or nil
    if classID ~= 2 and classID ~= 4 then return nil end
    return itemID, itemName
end

-- 统一通报文本：【球门通报】副本名 掉落装备名
function InstanceLoot.Message(instName, itemName, link)
    local disp = itemName
    if type(disp) == "string" and disp ~= "" then
        local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[3]
        local hex = (c and c.hex) or "|cff0070dd"
        disp = hex .. disp .. "|r"
    else
        disp = link or "?"
    end
    return string.format("【球门通报】%s 掉落%s", tostring(instName or "副本"), disp)
end

-- 队伍/团队拾取历史（C_LootHistory）：别人拾取进背包也能看到
function InstanceLoot.History()
    if not (DB and DB.bossLootAnnounce) then return end
    if type(C_LootHistory) ~= "table" then return end
    if type(C_LootHistory.GetNumItems) ~= "function" or type(C_LootHistory.GetItem) ~= "function" then return end
    local instType, instName = InstanceLoot.Kind()
    if instType ~= "party" and instType ~= "raid" then return end
    local okN, n = pcall(C_LootHistory.GetNumItems)
    n = okN and tonumber(n) or 0
    local me = UnitName("player") or ""
    if type(issecretvalue) == "function" and issecretvalue(me) then me = "" end

    -- 诊断：记录历史条目数与最后一条样本（写进 SavedVariables，无需用户输命令）
    local now = GetTime()
    if now - (InstanceLoot.lastDiag or 0) > 15 then
        InstanceLoot.lastDiag = now
        local sample = "-"
        if n > 0 then
            local okS, item = pcall(C_LootHistory.GetItem, n)
            if okS and type(item) == "table" then
                sample = string.format("%s|dest=%s|src=%s", tostring(item.itemLink),
                    tostring(item.destName), tostring(item.sourceName))
            end
        end
        pcall(AlertDiag.Record, "LOOT", string.format("ok=%s n=%s inst=%s sample=%s",
            tostring(okN), tostring(n), tostring(instName), sample))
    end
    for i = 1, n do
        local okI, item = pcall(C_LootHistory.GetItem, i)
        if okI and type(item) == "table" and type(item.itemLink) == "string" then
            local link = item.itemLink
            local dest = item.destName
            if type(issecretvalue) == "function" then
                if issecretvalue(link) then link = nil end
                if issecretvalue(dest) then dest = nil end
            end
            local itemID, itemName = link and InstanceLoot.RareFromLink(link)
            if itemID then
                local who = tostring(dest or "队友")
                if who ~= me then
                    local key = "item#" .. tostring(itemID)
                    if not InstanceLoot.SeenRecently(key) then
                        local out = InstanceLoot.Message(instName, itemName, link)
                        SendGuildAnnounce(out)
                        lastLootStatus = "拾取历史：" .. who .. " → " .. tostring(itemName or itemID)
                        if DB.debug then Print("[调试] " .. out) end
                    end
                end
            end
        end
    end
end

local function HandleLootMessage(msg, looter)
    if type(msg) ~= "string" or msg == "" then return end
    if not IsMyLoot(looter) then
        lastLootStatus = "不是自己捡的（looter=" .. tostring(looter) .. "）"
        if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
        if DB.debug then
            Print(string.format("[调试] 战利品不是自己捡的（%s），忽略", tostring(looter)))
        end
        return
    end
    local link = msg:match("(|Hitem:[^|]-|h%[.-%]|h)")
    if not link then
        -- 有些客户端的 loot 文本里只有 [物品名] 没有超链接，用名字反查链接
        local name = tostring(msg):match("%[(.-)%]")
        if name then
            local _, byNameLink = GetItemInfoSafe(name)
            if byNameLink then
                link = byNameLink
            end
        end
    end
    if not link then
        lastLootStatus = "消息里没有物品链接：" .. tostring(msg):sub(1, 60)
        if menu and menu.lootStatus then menu.lootStatus:SetText("上次拾取：" .. lastLootStatus) end
        if DB.debug then
            Print("[调试] 战利品消息里没有物品链接：" .. tostring(msg):sub(1, 90))
        end
        return
    end
    ProcessLoot(link)
end

---------------------------------------------------------------------------
-- 设置菜单（右键图标打开）
---------------------------------------------------------------------------


---------------------------------------------------------------------------
-- 平面 UI（暗色 + 青色强调，参考 EllesmereUI 的观感）
---------------------------------------------------------------------------

local UI_BG = { 0.035, 0.045, 0.060, 0.97 }
local UI_EDGE = { 0.14, 0.17, 0.21, 1.0 }
local UI_ACCENT = { 0.05, 0.82, 0.62, 1.0 }
local UI_TEXT = { 0.86, 0.88, 0.91, 1.0 }
local UI_MUTED = { 0.55, 0.58, 0.62, 1.0 }

local function PaintPanel(frame)
    -- 先铺一层 WHITE8X8 贴图底，保证任何客户端下都不透明
    local solid = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
    solid:SetAllPoints(frame)
    solid:SetTexture("Interface\\Buttons\\WHITE8X8")
    solid:SetVertexColor(UI_BG[1], UI_BG[2], UI_BG[3], 1)

    -- 平面风：纯色底 + 1px 青边（用 WHITE8X8 走 backdrop，保证不透明）
    if frame.SetBackdrop then
        if not frame:GetBackdrop() then
            frame:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8",
                edgeSize = 1,
            })
        end
        frame:SetBackdropColor(UI_BG[1], UI_BG[2], UI_BG[3], 1)
        frame:SetBackdropBorderColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3], 0.85)
        return
    end
    local edge = frame:CreateTexture(nil, "BACKGROUND")
    edge:SetPoint("TOPLEFT", frame, "TOPLEFT", -1, 1)
    edge:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 1, -1)
    edge:SetColorTexture(UI_EDGE[1], UI_EDGE[2], UI_EDGE[3], UI_EDGE[4])
    local bg = frame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(frame)
    bg:SetColorTexture(UI_BG[1], UI_BG[2], UI_BG[3], UI_BG[4])
    frame.bg = bg
end

local function MakeButton(parent, text, width, height)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, height)

    local edge = b:CreateTexture(nil, "BACKGROUND")
    edge:SetPoint("TOPLEFT", b, "TOPLEFT", -1, 1)
    edge:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 1, -1)
    edge:SetTexture("Interface\\Buttons\\WHITE8X8")
    edge:SetVertexColor(UI_EDGE[1], UI_EDGE[2], UI_EDGE[3], 1)

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(b)
    bg:SetTexture("Interface\\Buttons\\WHITE8X8")
    bg:SetVertexColor(0.07, 0.08, 0.10, 1)

    -- 悬停高亮单独一层，显示/隐藏切换，避免改颜色后回不去
    local hover = b:CreateTexture(nil, "ARTWORK")
    hover:SetAllPoints(b)
    hover:SetTexture("Interface\\Buttons\\WHITE8X8")
    hover:SetVertexColor(0.11, 0.13, 0.16, 1)
    hover:Hide()

    local label = b:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("CENTER", b, "CENTER", 0, 0)
    label:SetText(text)
    label:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

    b.label, b.bg, b.hover = label, bg, hover

    b:SetScript("OnEnter", function()
        hover:Show()
        label:SetTextColor(1, 1, 1)
    end)
    b:SetScript("OnLeave", function()
        hover:Hide()
        label:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])
    end)
    b:SetScript("OnMouseDown", function()
        hover:SetVertexColor(0.04, 0.05, 0.06, 1)
    end)
    b:SetScript("OnMouseUp", function()
        hover:SetVertexColor(0.11, 0.13, 0.16, 1)
    end)
    return b
end

local function MakeCheck(parent, text, y, onClick)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(24, 24)
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, y)
    local label = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    label:SetPoint("LEFT", cb, "RIGHT", 6, 0)
    label:SetText(text)
    label:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])
    cb.label = label
    cb:SetScript("OnClick", onClick)
    return cb
end

local function ResetAll()
    DB.declined = 0
    DB.log = {}
    logPage = 1
    RefreshMenu()
    if logFrame and logFrame:IsShown() then
        RefreshLog()
    end
end

TestItemAnnounce = function()
    local ok, err = pcall(function()
        local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
        local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
        local bestLink, bestValue
        if getSlots and getLink then
            for bag = 0, 4 do
                local slots = getSlots(bag) or 0
                for slot = 1, slots do
                    local link = getLink(bag, slot)
                    if link then
                        local id = tonumber(link:match("item:(%d+)"))
                        local value = GetItemValue(link, id)
                        if value and (not bestValue or value > bestValue) then
                            bestValue, bestLink = value, link
                        end
                    end
                end
            end
        end
        local text, hint
        if bestLink then
            local coin = CoinText(bestValue)
            text = string.format("【球门通报】各位道友，本座又得一件宝贝：%s（%s）[测试]", bestLink, coin)
            hint = "已用背包里卖店价值最高的一件物品发送测试通报。"
        else
            local coin = CoinText(123400)
            text = string.format("【球门通报】各位道友，本座又得一件宝贝：[测试物品]（%s）[测试]", coin)
            hint = "背包里没找到有价格的物品，已发送一条纯文字测试通报。"
        end
        local sent, why = SendGuildAnnounce(text)
        if not sent and DB and DB.debug then
            Print("测试通报未发送：" .. tostring(why))
        end
    end)
    if not ok then
        Print("测试物品通报出错：" .. tostring(err))
    end
end


---------------------------------------------------------------------------
-- BUFF 分配
---------------------------------------------------------------------------


local function SendGroupMessage(text)
    local channel
    if type(IsInRaid) == "function" and IsInRaid() then
        channel = "RAID"
    elseif type(IsInGroup) == "function" and IsInGroup() then
        channel = "PARTY"
    end
    if channel then
        pcall(SendChatMessage, text, channel)
    else
        Print(text)
    end
end

local function CollectGroupMembers()
    local members = {}
    if type(GetRaidRosterInfo) ~= "function" then
        return members
    end
    if type(IsInRaid) == "function" and IsInRaid() and type(GetNumGroupMembers) == "function" then
        for i = 1, (GetNumGroupMembers() or 0) do
            local name, _, _, _, _, classFile, _, _, _, role = GetRaidRosterInfo(i)
            if name then
                members[#members + 1] = { name = name, class = classFile or "?", role = role }
            end
        end
    else
        local units = { "player", "party1", "party2", "party3", "party4" }
        for _, unit in ipairs(units) do
            local name = UnitName(unit)
            if name then
                local _, classFile = UnitClass(unit)
                local role
                if type(UnitGroupRolesAssigned) == "function" then
                    role = UnitGroupRolesAssigned(unit)
                end
                members[#members + 1] = { name = name, class = classFile or "?", role = role }
            end
        end
    end
    return members
end

-- 按职业 + 职责分配；混合职业没有职责信息时按输出处理
local function BuildBuffPlan()
    local members = CollectGroupMembers()
    if #members == 0 then
        return nil, "没有队伍或团队成员"
    end
    local byClass = {}
    local tanks, healers, dps = {}, {}, {}
    for _, m in ipairs(members) do
        byClass[m.class] = byClass[m.class] or {}
        table.insert(byClass[m.class], m)
        if m.role == "TANK" then
            tanks[#tanks + 1] = m
        elseif m.role == "HEALER" then
            healers[#healers + 1] = m
        else
            dps[#dps + 1] = m
        end
    end

    local plan = {}
    local function add(text)
        plan[#plan + 1] = text
    end

    -- 骑士优先级：王者最优先 → 有蓝职业回蓝（智慧）→ 无蓝职业力量 → 多余的给庇护
    local manaClasses = {
        MAGE = true, PRIEST = true, WARLOCK = true, DRUID = true,
        SHAMAN = true, PALADIN = true, HUNTER = true,
    }
    local hasMana, hasNoMana = false, false
    for _, m in ipairs(members) do
        if manaClasses[m.class] then
            hasMana = true
        else
            hasNoMana = true
        end
    end

    local pals = byClass["PALADIN"] or {}
    local palIndex = 1
    if #pals >= palIndex then
        add("圣骑士 " .. pals[palIndex].name .. "：王者祝福 → 全团（最优先）")
        palIndex = palIndex + 1
    end
    if hasMana and #pals >= palIndex then
        add("圣骑士 " .. pals[palIndex].name .. "：智慧祝福 → 有蓝职业（法 / 牧 / 术 / 德 / 萨 / 猎 / 骑）")
        palIndex = palIndex + 1
    end
    if hasNoMana and #pals >= palIndex then
        add("圣骑士 " .. pals[palIndex].name .. "：力量祝福 → 无蓝职业（战士 / 盗贼）")
        palIndex = palIndex + 1
    end
    if #pals >= palIndex then
        add("圣骑士 " .. pals[palIndex].name .. "：庇护祝福 → 坦克")
    end

    local priests = byClass["PRIEST"] or {}
    if #priests >= 1 then add("牧师 " .. priests[1].name .. "：真言术：韧 → 全团") end

    local druids = byClass["DRUID"] or {}
    if #druids >= 1 then add("德鲁伊 " .. druids[1].name .. "：野性印记 → 全团") end
    if #druids >= 2 then add("德鲁伊 " .. druids[2].name .. "：荆棘术 → 坦克") end

    local mages = byClass["MAGE"] or {}
    if #mages >= 1 then add("法师 " .. mages[1].name .. "：奥术智慧 → 治疗 / 法系") end

    local locks = byClass["WARLOCK"] or {}
    if #locks >= 1 then add("术士 " .. locks[1].name .. "：血契（小鬼）→ 本小队") end

    local wars = byClass["WARRIOR"] or {}
    if #wars >= 1 then add("战士 " .. wars[1].name .. "：战斗怒吼 → 近战") end

    local shams = byClass["SHAMAN"] or {}
    if #shams >= 1 then
        add("萨满 " .. shams[1].name .. "：风之优雅图腾 → 近战；法力之泉图腾 → 治疗 / 法系")
    end

    local hunters = byClass["HUNTER"] or {}
    if #hunters >= 1 then add("猎人 " .. hunters[1].name .. "：强击光环（射击天赋）→ 全团") end

    if #plan == 0 then
        return nil, "队伍里没有可分配 BUFF 的职业"
    end
    local header = string.format("队伍 %d 人 · 坦克 %d / 治疗 %d / 输出 %d",
        #members, #tanks, #healers, #dps)
    return plan, header
end

local function RefreshBuffPreview()
    if not menu or not menu.buffText then return end
    local plan, header = BuildBuffPlan()
    if not plan then
        menu.buffText:SetText("|cffff8080" .. tostring(header) .. "|r")
        return
    end
    local lines = { "|cff0cd29f" .. header .. "|r", "" }
    for _, line in ipairs(plan) do
        lines[#lines + 1] = line
    end
    menu.buffText:SetText(table.concat(lines, "\n"))
end

local function AnnounceBuffPlan()
    local plan, header = BuildBuffPlan()
    if not plan then
        Print(header)
        return
    end
    local chunks, cur = {}, ""
    local function pushChunk(line)
        if #cur + #line + 1 > 220 then
            if #cur > 0 then chunks[#chunks + 1] = cur end
            cur = line
        else
            cur = (#cur > 0) and (cur .. "\n" .. line) or line
        end
    end

    local inRaid = type(IsInRaid) == "function" and IsInRaid()
    local inParty = type(IsInGroup) == "function" and IsInGroup()
    local grouped = (inRaid or inParty) and not (DB and DB.announceLocal)

    local title = "【球门通报】BUFF 分配（" .. header .. "）"
    if not grouped then
        title = title .. " [测试]"
    end
    pushChunk(title)
    for _, line in ipairs(plan) do pushChunk(line) end
    if #cur > 0 then chunks[#chunks + 1] = cur end

    if not grouped then
        -- 不在团队/小队：本地显示，并明确标成“通报测试”
        for _, chunk in ipairs(chunks) do
            for line in tostring(chunk):gmatch("[^\n]+") do
                Print((line:gsub("^【球门通报】", "")))
            end
        end
        Print("当前不在团队/小队，以上为通报测试。")
        return
    end

    for i, chunk in ipairs(chunks) do
        if i == 1 then
            SendGroupMessage(chunk)
        elseif type(C_Timer) == "table" and C_Timer.After then
            C_Timer.After(0.4 * (i - 1), function() SendGroupMessage(chunk) end)
        end
    end
    Print("已通报 BUFF 分配。")
end

-- 角色好友判断
local function IsCharacterFriend(name)
    if type(name) ~= "string" or name == "" then return false end
    if not (C_FriendList and C_FriendList.GetFriendInfo) then return false end
    local base = name:match("^([^%-]+)") or name
    local ok, info = pcall(C_FriendList.GetFriendInfo, name)
    if ok and info then return true end
    ok, info = pcall(C_FriendList.GetFriendInfo, base)
    return ok and info ~= nil
end

local lastAutoInvited = {}

-- 公会 / 好友密语含关键字 → 自动邀请组队
local function MaybeAutoInviteByWhisper(msg, sender)
    if not (DB and DB.autoInviteWhisper) then return end
    if type(msg) ~= "string" or msg == "" or type(sender) ~= "string" or sender == "" then return end
    if type(issecretvalue) == "function" and (issecretvalue(msg) or issecretvalue(sender)) then return end
    local kw = tostring(DB.inviteKeyword or "123")
    if kw == "" or not msg:find(kw, 1, true) then return end
    local me = UnitName("player")
    if type(issecretvalue) == "function" and issecretvalue(me) then me = nil end
    if me and sender == me then return end
    if not (IsGuildMember(sender) or IsBattleNetFriend(sender) or IsCharacterFriend(sender)) then return end
    local now = GetTime()
    if lastAutoInvited[sender] and (now - lastAutoInvited[sender]) < 10 then return end
    lastAutoInvited[sender] = now
    if C_PartyInfo and type(C_PartyInfo.InviteUnit) == "function" then
        pcall(C_PartyInfo.InviteUnit, sender)
    elseif type(InviteUnit) == "function" then
        pcall(InviteUnit, sender)
    end
    if DB.announce then
        Print(string.format("已自动邀请 %s（密语含 "%s"）。", sender, kw))
    end
end

-- 玩家头像右键菜单里加一项：开启 / 关闭插件
local unitMenuHooked = false
local function InstallUnitMenuHook()
    if unitMenuHooked then return end
    if type(hooksecurefunc) ~= "function" or type(UnitPopup_ShowMenu) ~= "function" then return end
    unitMenuHooked = true
    hooksecurefunc("UnitPopup_ShowMenu", function(dropdownMenu, which, unit)
        if unit ~= "player" then return end
        if type(UIDropDownMenu_CreateInfo) ~= "function" then return end
        local info = UIDropDownMenu_CreateInfo()
        local on = DB and DB.enabled
        info.text = on and "球门插件：已开启（点击关闭）" or "球门插件：已关闭（点击开启）"
        info.notCheckable = true
        info.func = function()
            SetEnabled(not (DB and DB.enabled))
        end
        local level = UIDROPDOWNMENU_MENU_LEVEL or 1
        UIDropDownMenu_AddButton(info, level)
    end)
end

---------------------------------------------------------------------------
-- 职业辅助：猎人 · 强击光环缺失提醒
---------------------------------------------------------------------------

local TRUESHOT_SPELLS = { 19506, 20905, 20906 }

-- 猎人追踪：按目标生物类型给对应的追踪技能（配合「强化追踪」天赋）
-- 收在一个表里，避免占太多顶层 local（主 chunk 上限 200 个）
local Tracking = {
    improved = nil,   -- nil = 还没扫描过天赋
    list = {
        -- 本服实际类型串以取证为准：人形生物会返回「人型生物」（型号的型），
        -- 所以每种都带同义词 + 英文兜底，避免漏匹配
        { key = "beast",     words = { "野兽", "Beast" },                 name = "追踪野兽",     id = 1494 },
        { key = "dragon",    words = { "龙类", "龙族", "龙", "Dragon" },  name = "追踪龙类",     id = 19879 },
        { key = "demon",     words = { "恶魔", "Demon" },                 name = "追踪恶魔",     id = 19878 },
        { key = "elemental", words = { "元素", "Elemental" },             name = "追踪元素生物", id = 19880 },
        { key = "giant",     words = { "巨人", "Giant" },                 name = "追踪巨人",     id = 19882 },
        { key = "undead",    words = { "亡灵", "不死", "Undead" },        name = "追踪亡灵",     id = 19884 },
        { key = "humanoid",  words = { "人形", "人型", "Humanoid" },      name = "追踪人型生物", id = 19883 },   -- 本服实际名（型）
    },
}

local function IterateAuras(filter, callback)
    -- 这个客户端上光环读取不稳定：多种 API × 多种过滤器都试一遍，
    -- 只有「匹配到」才提前返回；某一种读到数据但没匹配，必须继续换下一种（否则会漏）
    local filters = { filter, "HELPFUL", "HELPFUL|PLAYER", "HELPFUL|RAID", "HELPFUL|CANCELABLE", "PLAYER" }
    local seen = {}
    for idx = 1, #filters + 1 do
        local f = filters[idx]                    -- 最后一项是 nil：不带过滤器再扫一遍
        local fkey = f or "__nil__"
        if not seen[fkey] then
            seen[fkey] = true

            -- C_UnitAuras
            if C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function" then
                for i = 1, 60 do
                    local ok, data = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, f)
                    if not ok or type(data) ~= "table" then break end
                    -- 字段读取也包一层：战斗里可能拿到受保护的值，直接索引会报错
                    local name, sid
                    pcall(function()
                        name = data.name
                        sid = data.spellId or data.spellID
                    end)
                    if callback(name, sid) then return true end
                end
            end

            -- UnitAura
            if type(UnitAura) == "function" then
                for i = 1, 60 do
                    local ok, name, _, _, _, _, _, _, _, _, spellId = pcall(UnitAura, "player", i, f)
                    if not ok or not name then break end
                    if callback(name, spellId) then return true end
                end
            end

            -- UnitBuff 老接口
            if type(UnitBuff) == "function" then
                for i = 1, 60 do
                    local ok, name, _, _, _, _, _, _, _, _, spellId = pcall(UnitBuff, "player", i)
                    if not ok or not name then break end
                    if callback(name, spellId) then return true end
                end
            end
        end
    end
    return false
end

local function IterateHelpfulAuras(callback)
    return IterateAuras("HELPFUL", callback)
end

local function HelpfulAuraCount()
    local n = 0
    IterateHelpfulAuras(function()
        n = n + 1
        return false
    end)
    return n
end

local function PlayerHasAura(ids, expectedName)
    local idSet = {}
    for _, id in ipairs(ids) do idSet[id] = true end

    -- 名字归一化：去空格、全角冒号→半角、去掉「等级 N」
    local function norm(s)
        s = tostring(s or "")
        s = s:gsub("%s+", "")
        s = s:gsub("：", ":")
        s = s:gsub("等级%d+", "")
        return s
    end
    local want = expectedName and norm(expectedName) or nil
    if want == "" then want = nil end

    local function match(name, spellId)
        local sid = tonumber(spellId)
        if sid and idSet[sid] then return true end
        if want and type(name) == "string" then
            local n = norm(name)
            if n ~= "" and (n == want or n:find(want, 1, true) or want:find(n, 1, true)) then
                return true
            end
        end
        return false
    end

    -- ① 露露同款：C_UnitAuras.GetAuraDataBySpellName —— 战斗中依然可用
    if expectedName and C_UnitAuras and type(C_UnitAuras.GetAuraDataBySpellName) == "function" then
        local ok, aura = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", expectedName, "HELPFUL")
        if ok and aura ~= nil then return true end
    end

    -- ② 名字型 API 兜底：战斗中全量扫描有时读不到，但按名字查通常可用
    if expectedName then
        if type(UnitBuff) == "function" then
            local ok, n = pcall(UnitBuff, "player", expectedName)
            if ok and n then return true end
        end
        if AuraUtil and type(AuraUtil.FindAuraByName) == "function" then
            local ok, aura = pcall(AuraUtil.FindAuraByName, expectedName, "player", "HELPFUL")
            if ok and aura then return true end
        end
        -- 英文名兜底（个别客户端返回英文）
        local en = ({ ["心灵之火"] = "Inner Fire", ["真言术：韧"] = "Power Word: Fortitude" })[expectedName]
        if en and type(UnitBuff) == "function" then
            local ok, n = pcall(UnitBuff, "player", en)
            if ok and n then return true end
        end
    end

    -- ③ 全量扫描（多 API × 多过滤器）
    if IterateAuras("HELPFUL", match) then return true end
    if AuraUtil and type(AuraUtil.FindAuraBySpellID) == "function" then
        for _, id in ipairs(ids) do
            local ok, aura = pcall(AuraUtil.FindAuraBySpellID, id, "player", "HELPFUL")
            if ok and aura then return true end
        end
    end
    return false
end

-- 机密值（secret）保护：战斗中 UnitXXX 的返回值可能是 secret，直接做字符串操作会报错
local Safe = {}

function Safe.Value(v)
    if type(issecretvalue) == "function" then
        local ok, secret = pcall(issecretvalue, v)
        if ok and secret then return nil end
    end
    return v
end

function Safe.String(v)
    v = Safe.Value(v)
    if type(v) == "string" then return v end
    return nil
end

function Safe.Number(v)
    v = Safe.Value(v)
    if type(v) == "number" then return v end
    return nil
end

function Safe.Bool(v)
    v = Safe.Value(v)
    if type(v) == "boolean" then return v end
    return nil
end

-- 调返回布尔的 UnitXXX 接口；出错/机密值返回 nil
function Safe.Check(fnName, ...)
    local fn = _G[fnName]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return Safe.Bool(v)
end

function Safe.GUID(unit)
    if type(UnitGUID) ~= "function" then return nil end
    local ok, g = pcall(UnitGUID, unit)
    if not ok then return nil end
    return Safe.String(g)
end

-- 调 UnitXXX("target") 这类接口，出错/机密值一律当 nil
function Safe.Unit(fnName, unit)
    local fn = _G[fnName]
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, unit)
    if not ok then return nil end
    return Safe.String(v)
end

local function KnowsSpellByName(name)
    if type(GetNumSpellTabs) ~= "function" or type(GetSpellTabInfo) ~= "function"
        or type(GetSpellBookItemName) ~= "function" then
        return false
    end
    local bookType = BOOKTYPE_SPELL or "spell"
    local okTabs, tabs = pcall(GetNumSpellTabs)
    if not okTabs or not tabs then return false end
    for tab = 1, tabs do
        local okTab, _, _, offset, numSpells = pcall(GetSpellTabInfo, tab)
        if okTab then
            for i = (offset or 0) + 1, (offset or 0) + (numSpells or 0) do
                local ok, n = pcall(GetSpellBookItemName, i, bookType)
                if ok and n == name then return true end
            end
        end
    end
    return false
end

local function KnowsTrueshot()
    for _, id in ipairs(TRUESHOT_SPELLS) do
        if type(IsSpellKnown) == "function" and IsSpellKnown(id) then return true end
        if type(IsPlayerSpell) == "function" and IsPlayerSpell(id) then return true end
    end
    return KnowsSpellByName("强击光环")
end

local function PlayerHasAuraName(target)
    for i = 1, 40 do
        local ok, name = pcall(UnitAura, "player", i, "HELPFUL")
        if not ok or not name then break end
        if name == target then return true end
    end
    return false
end

-- 陆行鸟踢击 → 自动开关 CyberMW 插件
local CyberMW = { addon = "CyberMW", talent = "陆行鸟踢击", ids = { 1317257 } }

-- 是否点出了「陆行鸟踢击」（spellID 1317257）：ID → 技能书 → 天赋树 → 光环，逐级尝试
function CyberMW.Known()
    local notes = {}
    -- ① 按天赋 SpellID 查（本服「陆行鸟踢击」= 1317257）
    for _, id in ipairs(CyberMW.ids or {}) do
        local a, b = false, false
        if type(IsSpellKnown) == "function" then
            local ok, v = pcall(IsSpellKnown, id)
            a = (ok and v) and true or false
        end
        if type(IsPlayerSpell) == "function" then
            local ok, v = pcall(IsPlayerSpell, id)
            b = (ok and v) and true or false
        end
        notes[#notes + 1] = string.format("ID%d(Known=%s,PlayerSpell=%s)", id, tostring(a), tostring(b))
        if a or b then
            CyberMW.debug = table.concat(notes, " ")
            return true
        end
    end
    -- ② 技能书按名字
    if type(KnowsSpellByName) == "function" then
        local ok, has = pcall(KnowsSpellByName, CyberMW.talent)
        notes[#notes + 1] = "技能书=" .. tostring(ok and has)
        if ok and has then
            CyberMW.debug = table.concat(notes, " ")
            return true
        end
    end
    if type(GetTalentInfo) == "function" then
        local tabs = 0
        if type(GetNumTalentTabs) == "function" then
            local ok, v = pcall(GetNumTalentTabs)
            tabs = (ok and tonumber(v)) or 0
        end
        if tabs <= 0 then tabs = 3 end
        for tab = 1, tabs do
            local count = 0
            if type(GetNumTalents) == "function" then
                local ok, v = pcall(GetNumTalents, tab)
                count = (ok and tonumber(v)) or 0
            end
            if count <= 0 then count = 30 end
            for i = 1, count do
                local ok, name, _, _, _, rank = pcall(GetTalentInfo, tab, i)
                if ok and type(name) == "string" and name:find(CyberMW.talent, 1, true)
                    and (tonumber(rank) or 0) > 0 then
                    return true
                end
            end
        end
    end
    local aura = PlayerHasAuraName(CyberMW.talent)
    notes[#notes + 1] = "光环=" .. tostring(aura)
    CyberMW.debug = table.concat(notes, " ")
    return aura
end

-- 插件当前是启用还是禁用（读不到返回 nil）
-- CyberMW 自己的开关 = 小地图按钮 CyberMWMinimapButton 的右键
-- （Options.lua：OnClick 里 mouseButton == "RightButton" 就 ns.SetEnabled(not enabled)）
function CyberMW.ToggleButton()
    return _G and _G.CyberMWMinimapButton or nil
end

-- 当前开关状态：优先读它自己存档里的 enabled 字段（只读，不写）
function CyberMW.GetSwitch()
    local db = _G.CyberMWDB
    if type(db) == "table" and type(db.enabled) == "boolean" then
        return db.enabled
    end
    return nil
end

-- 用它的右键开关切换；toggle 后校验状态
function CyberMW.SetSwitch(enable)
    local btn = CyberMW.ToggleButton()
    if not btn or type(btn.GetScript) ~= "function" then return false end
    local fn = btn:GetScript("OnClick")
    if type(fn) ~= "function" then return false end
    local current = CyberMW.GetSwitch()
    if current == nil then return false end
    if current == (enable and true or false) then return true end
    local ok = pcall(fn, btn, "RightButton")
    if not ok then return false end
    return CyberMW.GetSwitch() == (enable and true or false)
end

-- 按天赋状态同步（初始化事件 / 天赋变更时调用）
function CyberMW.Sync(quiet)
    if not (DB and DB.cyberMWAuto) then return end
    if not CyberMW.ToggleButton() then
        if not quiet then Print("没找到 CyberMW 的开关按钮（CyberMWMinimapButton），插件可能没加载。") end
        return
    end
    local current = CyberMW.GetSwitch()
    if current == nil then
        if not quiet then Print("读不到 CyberMW 的开关状态（CyberMWDB.enabled）。") end
        return
    end
    local known = CyberMW.Known()
    if known == current then return end
    local ok = CyberMW.SetSwitch(known)
    if not quiet then
        Print(string.format("陆行鸟踢击：%s → 已%s猛禽舞插件 CyberMW%s",
            known and "已点出" or "未点出", known and "开启" or "关闭",
            ok and "" or "（切换失败，请手动右键小地图按钮）"))
    end
end

-- 独来独往：无限服新增被动天赋，spellID 415370（被动天赋不在技能书里，按 ID 查）
local LONE_WOLF_SPELLS = { 415370 }

local function HasLoneWolf()
    for _, id in ipairs(LONE_WOLF_SPELLS) do
        if type(IsSpellKnown) == "function" then
            local ok, known = pcall(IsSpellKnown, id)
            if ok and known then return true end
        end
        if type(IsPlayerSpell) == "function" then
            local ok, known = pcall(IsPlayerSpell, id)
            if ok and known then return true end
        end
    end
    local ok, res = pcall(function()
        return KnowsSpellByName("独来独往") or PlayerHasAuraName("独来独往")
    end)
    return (ok and res) and true or false
end

-- 强化追踪的被动 spellID（本服天赋树改过位置，但 ID 不变：24293）
-- 天赋可能不在 GetTalentInfo 列表里（被动天赋），所以先按 ID 查，再按名字扫，最后看光环
local IMPROVED_TRACKING_IDS = { 24293 }
-- 读取本服真实天赋（C_Traits）：遍历当前配置的所有节点，找目标 spellID
function Tracking.ScanTraits(targetSpellID)
    local SI, T, CT = C_ClassTalents, C_Traits, C_ClassTalents
    if not (SI and T) then return false end
    if type(SI.GetActiveConfigID) ~= "function" then return false end
    if type(T.GetConfigInfo) ~= "function" or type(T.GetTreeNodes) ~= "function"
        or type(T.GetNodeInfo) ~= "function" or type(T.GetEntryInfo) ~= "function"
        or type(T.GetDefinitionInfo) ~= "function" then
        return false
    end
    local okC, configID = pcall(SI.GetActiveConfigID)
    if not okC or not configID then return false end
    local okI, configInfo = pcall(T.GetConfigInfo, configID)
    if not okI or type(configInfo) ~= "table" or type(configInfo.treeIDs) ~= "table" then return false end

    local want = tonumber(targetSpellID)
    for _, treeID in ipairs(configInfo.treeIDs) do
        local okN, nodeIDs = pcall(T.GetTreeNodes, treeID)
        if okN and type(nodeIDs) == "table" then
            for _, nodeID in ipairs(nodeIDs) do
                local okNode, node = pcall(T.GetNodeInfo, configID, nodeID)
                if okNode and type(node) == "table" then
                    local entry = node.activeEntry
                    local rank = (type(entry) == "table" and tonumber(entry.rank)) or 0
                    if rank > 0 and entry.entryID then
                        local okE, entryInfo = pcall(T.GetEntryInfo, configID, entry.entryID)
                        if okE and type(entryInfo) == "table" and entryInfo.definitionID then
                            local okD, def = pcall(T.GetDefinitionInfo, entryInfo.definitionID)
                            if okD and type(def) == "table" then
                                local sp = tonumber(def.overriddenSpellID or def.spellID)
                                if sp and want and sp == want then return true end
                            end
                        end
                    end
                end
            end
        end
    end
    return false
end

-- 战斗中（光环/天赋都是机密数据）不能查询，只能沿用上次结果
function Tracking.SecretNow()
    if type(ShouldAurasBeSecret) == "function" then
        local ok, secret = pcall(ShouldAurasBeSecret)
        if ok and secret then return true end
    end
    if InCombatLockdown and InCombatLockdown() then return true end
    return false
end

function Tracking.Improved()
    -- ① 战斗中不查天赋：内存缓存 → 存档缓存 → 当作没点
    if Tracking.SecretNow() then
        if Tracking.improved ~= nil then return Tracking.improved end
        if DB and DB.trackTalentKnown ~= nil then
            return DB.trackTalentKnown and true or false
        end
        return false
    end

    -- ② 脱战：缓存有效就直接用
    if Tracking.improved ~= nil and not Tracking.improvedDirty then
        return Tracking.improved
    end
    Tracking.improved = nil   -- 让旧链路重新扫描（否则它会直接返回缓存）

    local found = false
    local notes = {}
    -- ① 真实天赋（C_Traits）——没点就是 false
    local okT, has = pcall(Tracking.ScanTraits, IMPROVED_TRACKING_IDS[1])
    notes[#notes + 1] = "C_Traits=" .. tostring(okT and has or false)
    if okT and has then found = true end
    -- ② 旧链路兜底（IsSpellKnown / 技能书 / 光环）
    if not found then
        local okL, legacy = pcall(Tracking.ImprovedLegacy)
        notes[#notes + 1] = "legacy=" .. tostring(okL and legacy or false)
        if okL and legacy then found = true end
    end
    Tracking.improved = found
    Tracking.improvedDirty = false
    Tracking.debug = table.concat(notes, " ")
    if DB then DB.trackTalentKnown = found end
    return found
end

function Tracking.ImprovedLegacy()
    if Tracking.improved ~= nil then return Tracking.improved end
    local found = false
    local notes = {}

    -- ① 按被动 spellID 查（本服天赋树位置改过，但 ID 稳定）
    for _, id in ipairs(IMPROVED_TRACKING_IDS) do
        local knownA, knownB = false, false
        if type(IsSpellKnown) == "function" then
            local ok, v = pcall(IsSpellKnown, id)
            knownA = (ok and v) and true or false
        end
        if type(IsPlayerSpell) == "function" then
            local ok, v = pcall(IsPlayerSpell, id)
            knownB = (ok and v) and true or false
        end
        if knownA or knownB then found = true end
        notes[#notes + 1] = string.format("ID%d(Known=%s,PlayerSpell=%s)", id, tostring(knownA), tostring(knownB))
    end

    -- ② 被动光环
    if not found and PlayerHasAuraName("强化追踪") then
        found = true
        notes[#notes + 1] = "光环命中"
    end

    -- ③ 天赋树扫描：名字含「追踪」；API 不可用时按 3 页 × 30 个兜底扫
    if not found and type(GetTalentInfo) == "function" then
        local tabs = 0
        if type(GetNumTalentTabs) == "function" then
            local okTabs, v = pcall(GetNumTalentTabs)
            tabs = (okTabs and tonumber(v)) or 0
        end
        if tabs <= 0 then tabs = 3 end
        local hits = {}
        for tab = 1, tabs do
            local count = 0
            if type(GetNumTalents) == "function" then
                local okN, v = pcall(GetNumTalents, tab)
                count = (okN and tonumber(v)) or 0
            end
            if count <= 0 then count = 30 end
            for i = 1, count do
                local ok, name, _, _, _, rank = pcall(GetTalentInfo, tab, i)
                if ok and type(name) == "string" and name:find("追踪", 1, true) then
                    hits[#hits + 1] = string.format("%s(%s)", name, tostring(rank))
                    if (tonumber(rank) or 0) > 0 then found = true end
                end
            end
        end
        notes[#notes + 1] = "天赋扫描:" .. (#hits > 0 and table.concat(hits, "|") or "无")
    end

    -- ④ 技能书按名字查（有些客户端会把被动天赋列进技能书）
    if not found and type(KnowsSpellByName) == "function" then
        local ok, has = pcall(KnowsSpellByName, "强化追踪")
        if ok and has then
            found = true
            notes[#notes + 1] = "技能书命中"
        else
            notes[#notes + 1] = "技能书无"
        end
    end

    -- ⑤ 查不到就当作“没有点”：宁可少提醒，也不要误提醒（之前这里默认成 true，导致没点也提醒）
    if not found then
        notes[#notes + 1] = "未检测到→按未点出处理"
    end

    Tracking.debug = table.concat(notes, " ")
    Tracking.improved = found
    return found
end

-- 当前是否已经在追踪这个技能（小地图追踪列表为主，光环兜底）
-- 目标类型缓存：战斗中 UnitCreatureType 变成 secret，读不到时用最近一次可读的值
Tracking.typeCache = {}

function Tracking.RememberType(ctype)
    if type(ctype) ~= "string" or ctype == "" then return end
    Tracking.typeLast = ctype
    local g = Safe.GUID("target")
    if g then
        -- 带时间戳：同一 GUID 的类型也会过期（副本刷怪、长时间战斗）
        Tracking.typeCache[g] = { t = ctype, at = GetTime() }
    end
end

function Tracking.CachedType()
    local g = Safe.GUID("target")
    -- 目标身份读不到（战斗中 GUID 可能是机密值）就返回 nil：
    -- 宁可这次不提示，也不要拿「上一个目标的类型」去误导
    if not g then return nil end
    local e = Tracking.typeCache[g]
    if type(e) == "table" then
        if (GetTime() - (e.at or 0)) < 120 then return e.t end
        Tracking.typeCache[g] = nil
        return nil
    end
    if type(e) == "string" then return e end   -- 兼容旧格式缓存
    return nil
end

-- 本服会把「人形」写成「人型」：名字比较前统一归一化，避免改名导致永不匹配
function Tracking.NameEq(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    if a == b then return true end
    local na = a:gsub("型", "形")
    local nb = b:gsub("型", "形")
    return na == nb or na:find(nb, 1, true) ~= nil or nb:find(na, 1, true) ~= nil
end

function Tracking.IsActive(name, spellID)
    if not name and not spellID then return false end
    -- ① 小地图追踪列表：不是光环数据，战斗中通常也能读
    if C_Minimap and type(C_Minimap.GetNumTrackingTypes) == "function" then
        local ok, num = pcall(C_Minimap.GetNumTrackingTypes)
        if ok and type(num) == "number" and num > 0 then
            local activeName
            for i = 1, num do
                local okI, info = pcall(C_Minimap.GetTrackingInfo, i)
                if okI and type(info) == "table" then
                    local tname = Safe.String(info.name)
                    if Safe.Bool(info.active) and tname and tname ~= "" then
                        activeName = tname
                        break
                    end
                end
            end
            if activeName then
                Tracking.activeName = activeName   -- 顺手缓存：战斗中列表/光环都读不到时兜底
                return name and Tracking.NameEq(activeName, name) or false
            end
        end
    end
    -- ② 列表里没读到激活项：脱战时用多过滤器光环扫描确认
    --    按 spellID 优先（本服改过技能名也不怕），名字归一化兜底
    if not Tracking.SecretNow() then
        local found = false
        local wantID = tonumber(spellID)
        IterateHelpfulAuras(function(auraName, auraID)
            if wantID and tonumber(auraID) == wantID then found = true return true end
            if name and auraName and Tracking.NameEq(tostring(auraName), name) then
                found = true return true
            end
            return false
        end)
        if found then
            Tracking.activeName = name
            return true
        end
        return false
    end
    -- ③ 战斗中且列表不可用：用最近一次缓存的激活追踪名（追踪不依赖怪物光环，可以放心提示）
    local cur = Tracking.activeName
    return cur ~= nil and name ~= nil and Tracking.NameEq(cur, name)
end

-- 生物类型 → 追踪技能
function Tracking.ForType(ctype)
    if type(ctype) ~= "string" or ctype == "" then return nil end
    for _, info in ipairs(Tracking.list) do
        for _, w in ipairs(info.words) do
            if ctype:find(w, 1, true) then return info end
        end
    end
    return nil
end

-- 猎人守护：战斗时按天赋选野兽/雄鹰，非战斗用猎豹
local ASPECTS = {
    beast   = { ids = { 13161 }, name = "野兽守护" },
    hawk    = { ids = { 13165, 14318, 14319, 14320, 14321, 14322, 25296 }, name = "雄鹰守护" },
    cheetah = { ids = { 5118 }, name = "猎豹守护" },
}

local function SpellIconByID(id)
    if C_Spell and type(C_Spell.GetSpellTexture) == "function" then
        local ok, tex = pcall(C_Spell.GetSpellTexture, id)
        if ok and tex then return tex end
    end
    if type(GetSpellTexture) == "function" then
        local tex = GetSpellTexture(id)
        if tex then return tex end
    end
    if type(GetSpellInfo) == "function" then
        local _, _, tex = GetSpellInfo(id)
        if tex then return tex end
    end
    return "Interface\\Icons\\Ability_Hunter_RunningShot"
end

-- 身上只要有任意守护（名字里含“守护”的光环）就视为已开启守护
local function HasAnyAspect()
    local found = false
    IterateHelpfulAuras(function(name)
        if name and name:find("守护", 1, true) then
            found = true
            return true
        end
        return false
    end)
    return found
end

-- 从高到低找已学的最高等级法术
local function HighestKnownSpell(ids)
    for i = #ids, 1, -1 do
        local id = ids[i]
        if type(IsSpellKnown) == "function" and IsSpellKnown(id) then return id end
        if type(IsPlayerSpell) == "function" and IsPlayerSpell(id) then return id end
    end
    -- 没学过就返回 nil：以前这里回退到 ids[#ids]（雄鹰守护 = 7 级），
    -- 会让没学/等级更低的角色也显示“7 级雄鹰守护”
    return nil
end

-- 裂伤打击：无限服新增被动天赋，spellID 1310533（被动天赋不进技能书，必须按 ID 查）
local LACERATION_SPELLS = { 1310533 }

local function KnowsLaceration()
    for _, id in ipairs(LACERATION_SPELLS) do
        if type(IsSpellKnown) == "function" then
            local ok, known = pcall(IsSpellKnown, id)
            if ok and known then return true end
        end
        if type(IsPlayerSpell) == "function" then
            local ok, known = pcall(IsPlayerSpell, id)
            if ok and known then return true end
        end
    end
    local ok, res = pcall(KnowsSpellByName, "裂伤打击")
    return (ok and res) and true or false
end

local function TrueshotIcon()
    if C_Spell and type(C_Spell.GetSpellTexture) == "function" then
        local ok, tex = pcall(C_Spell.GetSpellTexture, TRUESHOT_SPELLS[1])
        if ok and tex then return tex end
    end
    if type(GetSpellTexture) == "function" then
        local tex = GetSpellTexture(TRUESHOT_SPELLS[1])
        if tex then return tex end
    end
    if type(GetSpellInfo) == "function" then
        local _, _, tex = GetSpellInfo(TRUESHOT_SPELLS[1])
        if tex then return tex end
    end
    return "Interface\\Icons\\Ability_Hunter_TrueshotAura"
end

-- 所有职业提醒共用一个可拖动容器；文字只在鼠标悬停时显示
local alertsFrame
local alertButtons = {}

local function SaveAlertsPos()
    if not alertsFrame then return end
    local point, _, _, x, y = alertsFrame:GetPoint()
    DB.alertsPos = { point = point or "CENTER", x = x or 0, y = y or 0 }
end

local function CreateAlertsFrame()
    local f = CreateFrame("Frame", "AutoDeclineInviteAlerts", UIParent)
    f:SetSize(34, 34)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    local pos = DB and DB.alertsPos
    if pos then
        f:SetPoint(pos.point or "CENTER", UIParent, pos.point or "CENTER", pos.x or 0, pos.y or 0)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", -180, 0)
    end
    alertsFrame = f
    return f
end

local function SpellNameByID(id)
    if C_Spell and type(C_Spell.GetSpellName) == "function" then
        local ok, name = pcall(C_Spell.GetSpellName, id)
        if ok and name then return name end
    end
    if type(GetSpellInfo) == "function" then
        local name = GetSpellInfo(id)
        if name then return name end
    end
    return nil
end

local ALERT_SIZE = 44

-- 按名字扫描法术书，返回玩家学到的最高等级法术 ID（找不到返回 nil）
local function HighestRankByName(name)
    if not name then return nil end
    local bestID, bestRank = nil, -1
    local function Consider(id)
        if type(id) ~= "number" then return end
        local spellName = SpellNameByID(id)
        if spellName ~= name then return end
        local rank = 0
        if type(GetSpellSubtext) == "function" then
            local ok, sub = pcall(GetSpellSubtext, id)
            if ok and type(sub) == "string" then
                rank = tonumber(sub:match("(%d+)")) or 0
            end
        end
        if rank > bestRank or (rank == bestRank and (not bestID or id > bestID)) then
            bestRank, bestID = rank, id
        end
    end
    if type(C_SpellBook) == "table"
        and type(C_SpellBook.GetNumSpellBookSkillLines) == "function"
        and type(C_SpellBook.GetSpellBookSkillLineInfo) == "function"
        and type(C_SpellBook.GetSpellBookItemInfo) == "function" then
        pcall(function()
            local bank = 0
            if Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player then
                bank = Enum.SpellBookSpellBank.Player
            end
            for line = 1, C_SpellBook.GetNumSpellBookSkillLines() or 0 do
                local lineInfo = C_SpellBook.GetSpellBookSkillLineInfo(line)
                if lineInfo then
                    local offset = lineInfo.itemIndexOffset or 0
                    for i = 1, lineInfo.numSpellBookItems or 0 do
                        local okItem, item = pcall(C_SpellBook.GetSpellBookItemInfo, offset + i, bank)
                        if okItem and type(item) == "table" then
                            Consider(item.spellID or item.id)
                        end
                    end
                end
            end
        end)
    end

    -- 老客户端兜底：GetNumSpellTabs / GetSpellTabInfo / GetSpellBookItemName
    if not bestID and type(GetNumSpellTabs) == "function" and type(GetSpellTabInfo) == "function"
        and type(GetSpellBookItemName) == "function" then
        local bookType = (type(BOOKTYPE_SPELL) == "string" and BOOKTYPE_SPELL) or "spell"
        pcall(function()
            local tabs = GetNumSpellTabs() or 0
            for tab = 1, tabs do
                local _, _, _, offset, numSpells = GetSpellTabInfo(tab)
                for i = (offset or 0) + 1, (offset or 0) + (numSpells or 0) do
                    local n = GetSpellBookItemName(i, bookType)
                    if n == name then
                        local id
                        if type(GetSpellBookItemInfo) == "function" then
                            local _, sid = GetSpellBookItemInfo(i, bookType)
                            if type(sid) == "number" then id = sid end
                        end
                        if id then
                            local rank = 0
                            if type(GetSpellSubtext) == "function" then
                                local ok, sub = pcall(GetSpellSubtext, id)
                                if ok and type(sub) == "string" then
                                    rank = tonumber(sub:match("(%d+)")) or 0
                                end
                            end
                            if rank > bestRank or (rank == bestRank and (not bestID or id > bestID)) then
                                bestRank, bestID = rank, id
                            end
                        end
                    end
                end
            end
        end)
    end
    return bestID
end

local function CreateAlertButton(opts)
    -- 普通容器：移动 holder 会让子按钮跟着动，但 holder 本身不受保护，
    -- 战斗中也能 SetPoint —— 这样紧凑排位在战斗中照样能做，提醒位置永远统一
    local holder = CreateFrame("Frame", nil, alertsFrame)
    holder:SetSize(ALERT_SIZE, ALERT_SIZE)
    local okCreate, b = pcall(CreateFrame, "Button", nil, holder, "SecureActionButtonTemplate")
    local templateOK = (okCreate and b) and true or false
    if not okCreate or not b then
        b = CreateFrame("Button", nil, holder)
    end
    b.holder = holder
    b.parkable = opts.parkable and true or false   -- 可收起：就绪时脱战移出屏幕
    b.mouseOn = true                               -- 鼠标响应状态缓存（默认开）
    b.templateOK = templateOK
    b:SetSize(ALERT_SIZE, ALERT_SIZE)
    local function AnchorToHolder()
        b:ClearAllPoints()
        b:SetPoint("CENTER", holder, "CENTER")
    end
    if InCombatLockdown and InCombatLockdown() then
        b.pendingAnchor = AnchorToHolder   -- 战斗中创建：脱战后补锚（holder 排位不受影响）
    else
        pcall(AnchorToHolder)
    end
    b:RegisterForClicks("LeftButtonDown", "LeftButtonUp")
    b:RegisterForDrag("RightButton")   -- 只有按住 Alt 才真正拖动（见 OnDragStart）

    -- 安全按钮：真正由客户端施放，绕开 CastSpellByName 被限制的问题
    -- 照 EllesmereUI 的写法：带 1 后缀的属性只对左键生效；spell1 现在统一给「法术名」（宏写法，忽略等级）
    local secure = false
    -- 施放目标：castID 优先（无等级的技能，例如召唤宠物 883），否则用法术名（宏写法，客户端选最高级）
    local castTarget = opts.castID or opts.spellName or opts.spellID
    local function ApplyCastAttributes()
        if not b.SetAttribute then return false end
        -- 两种写法都写：有的客户端只认 type/spell，有的认 type1/spell1（EllesmereUI 风格）
        b:SetAttribute("type", "spell")
        b:SetAttribute("spell", castTarget)
        b:SetAttribute("type1", "spell")
        b:SetAttribute("spell1", castTarget)
        b:SetAttribute("unit1", "player")
        b:SetAttribute("item1", nil)
        b:SetAttribute("macrotext1", nil)
        return true
    end
    if castTarget and b.SetAttribute then
        if InCombatLockdown and InCombatLockdown() then
            b.pendingCastAttrs = ApplyCastAttributes
        else
            secure = pcall(ApplyCastAttributes) and true or false
        end
    end

    -- 不要底框：只显示技能图标本身
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints(b)
    icon:SetTexture(opts.icon)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b.icon = icon

    b:SetScript("OnEnter", function(self)
        if self.visibleNow == false then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        -- tooltip：能解析出「你实际学到的最高等级」时用完整法术说明（会显示正确等级），
        -- 施放仍然只按法术名（宏写法），两者互不影响
        if opts.spellID and type(GameTooltip.SetSpellByID) == "function" then
            GameTooltip:SetSpellByID(opts.spellID)
        elseif opts.spellName then
            GameTooltip:SetText(opts.spellName, 1, 1, 1)
        else
            GameTooltip:SetText(opts.tip or "提醒", 1, 1, 1)
        end
        GameTooltip:AddLine(opts.hint or "左键施放 · Alt+右键拖动", 0.55, 0.85, 0.75)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
    end)

    if not secure then
        b:SetScript("OnClick", function(self)
            if opts.onClick then
                local ok, err = pcall(opts.onClick)
                if not ok then Print("点击执行失败：" .. tostring(err)) end
                return
            end
            -- 非安全按钮：手动兜底施放（这三个接口任一可用就能放出来）
            local id = opts.castID or opts.spellID
            local name = opts.spellName
            if id and type(CastSpellByID) == "function" then
                local ok = pcall(CastSpellByID, id)
                if ok then return end
            end
            if name and type(CastSpellByName) == "function" then
                local ok = pcall(CastSpellByName, name)
                if ok then return end
            end
            if name and type(RunMacroText) == "function" then
                pcall(RunMacroText, "/cast " .. name)
            end
        end)
    end

    -- Alt + 右键才拖动，避免右键误触把提醒框拖走
    b:SetScript("OnDragStart", function(self)
        if self.visibleNow == false then return end
        if IsAltKeyDown and not IsAltKeyDown() then return end
        if alertsFrame and not InCombatLockdown() then alertsFrame:StartMoving() end
    end)
    b:SetScript("OnDragStop", function()
        if alertsFrame then
            alertsFrame:StopMovingOrSizing()
            SaveAlertsPos()
        end
    end)

    -- 左键点了就乐观地认为已处理：立刻暗下去（0.5s 内的真实扫描会纠正回来）；
    -- 追踪按钮额外记激活名（战斗中光环读不到，靠它判断已切换）
    b:SetScript("OnMouseUp", function(self, btn)
        if btn ~= "LeftButton" then return end
        self.alertActive = false
        if opts.trackName then Tracking.activeName = opts.trackName end
    end)

    b.isSecure = secure
    return b
end

local function CastTrueshot()
    if type(CastSpellByName) == "function" then
        local ok, err = pcall(CastSpellByName, "强击光环")
        if ok then return true end
        Print("施放强击光环失败：" .. tostring(err))
        return false
    end
    -- 不再用 CastSpellByID(固定 ID)：那会把等级写死；宏写法 /cast 强击光环 就是最高级
    Print("当前客户端不支持 CastSpellByName，无法自动施放。")
    return false
end

-- 召唤宠物：这个客户端没有 CallPet，所以按钮本身挂了「召唤宠物」法术名（安全按钮直接施放），
-- 这里只作为非安全按钮/命令时的兜底
local summonWarned = false
local function SummonPet()
    if type(CallPet) == "function" then
        local ok, err = pcall(CallPet)
        if ok then return true end
        Print("召唤宠物失败：" .. tostring(err))
        return false
    end
    local name = SpellNameByID(883) or "召唤宠物"
    if type(CastSpellByName) == "function" then
        local ok = pcall(CastSpellByName, name)
        if ok then return true end
    end
    if not summonWarned then
        summonWarned = true
        Print("这个客户端没有 CallPet，请直接点「召唤宠物」按钮施放（已按法术名挂到按钮上）。")
    end
    return false
end

-- 控制提醒按钮的“可见”：只改图标 alpha + 屏蔽层，不碰安全按钮的 Show/Hide
local AlertDiag = { casts = {}, lastError = nil }   -- 诊断：施法记录 / 自动更新错误

-- 自动写进存档（AutoDeclineInviteDB.alertDbg.log），作者可直接读 SavedVariables 文件
function AlertDiag.Record(tag, text)
    if not DB then return end
    local d = DB.alertDbg
    if type(d) ~= "table" then
        d = {}
        DB.alertDbg = d
    end
    local log = d.log
    if type(log) ~= "table" then
        log = {}
        d.log = log
    end
    log[#log + 1] = string.format("%s [%s] %s", tostring(date and date("%H:%M:%S") or ""), tostring(tag), tostring(text))
    while #log > 240 do table.remove(log, 1) end
    d.version = ADDON_VERSION
    d.count = (d.count or 0) + 1
end

function AlertDiag.Snapshot()
    if not DB then return end
    local names = {}
    pcall(function()
        IterateAuras("HELPFUL", function(name, id)
            if name then names[#names + 1] = tostring(name) .. "#" .. tostring(id) end
            if #names >= 12 then return true end
            return false
        end)
    end)
    local shown = {}
    for k, b in pairs(alertButtons or {}) do
        if b.visibleNow then shown[#shown + 1] = tostring(k) end
    end
    table.sort(shown)
    local listParts = {}
    for _, k in ipairs(alertLastList or {}) do listParts[#listParts + 1] = tostring(k) end
    AlertDiag.Record("STATE", string.format(
        "ver=%s combat=%s list=[%s] shown=[%s] innerfire=%s fortitude=%s auras=[%s] err=%s",
        tostring(ADDON_VERSION),
        tostring(InCombatLockdown and InCombatLockdown()),
        table.concat(listParts, ","), table.concat(shown, ","),
        tostring(PlayerHasAura({ 588, 7128, 10951, 10952, 25431 }, "心灵之火")),
        tostring(PlayerHasAura({ 1243, 1244, 1245, 2791, 10937, 10938 }, "真言术：韧")),
        table.concat(names, ","),
        tostring(AlertDiag.lastError)))
end

local function SetAlertState(b, highlight)
    if not b then return end
    b.visibleNow = highlight and true or false
    -- 只改贴图透明度：贴图永远不受保护，战斗中随便改。
    -- 亮 = 需要注意；隐形 = 已就绪（用户明确要求：有 BUFF 就不要再看到图标）。
    -- 光环类的「隐形且不可点」靠 LayoutAlerts 脱战时把它移出屏幕实现；
    -- 追踪/宠物战斗中要用，位置冻移动不了，只能隐形（点它=重复施放，无害）。
    if b.icon then b.icon:SetAlpha(highlight and 1 or 0) end
end

local alertOrder = {}          -- 当前职业要显示的图标顺序（登录时确定，战斗中不变）
local alertLastList = {}        -- 需要提醒（高亮）的图标 key
local ALERT_PER_ROW = 6

-- 固定格位：一次摆好后永远不动。
-- 取证已确认：本客户端战斗中连「移动安全按钮的父框」都会被 ACTION_BLOCKED 拦，
-- 所以位置必须定型，只靠贴图透明度表达状态（露露式：亮=要注意，暗=已就绪）。
local function ApplyAlertGrid()
    if not alertsFrame then return end
    for i, key in ipairs(alertOrder) do
        local b = alertButtons[key]
        -- 已收起的（b.parked）别动：否则 SPELLS_CHANGED 等事件会把它摆回格位，
        -- 而 parked 标记还是 true，收起逻辑不再移走 → 隐形图标钉在原地还能点
        if b and b.holder and not b.parked then
            local col = (i - 1) % ALERT_PER_ROW
            local row = math.floor((i - 1) / ALERT_PER_ROW)
            b.holder:ClearAllPoints()
            b.holder:SetPoint("TOPLEFT", alertsFrame, "TOPLEFT",
                col * (ALERT_SIZE + 4), -row * (ALERT_SIZE + 4))
        end
    end
end

local function EnsureAlertButtons()
    if not alertsFrame then CreateAlertsFrame() end
    local _, cls = UnitClass("player")

    local function add(key, spec)
        if alertButtons[key] then return end
        alertButtons[key] = CreateAlertButton(spec)
        alertOrder[#alertOrder + 1] = key
    end

    if cls == "HUNTER" then
        for _, key in ipairs({ "beast", "hawk", "cheetah" }) do
            local info = ASPECTS[key]
            if info then
                local bestID = HighestRankByName(info.name) or HighestKnownSpell(info.ids)
                add("aspect_" .. key, {
                    icon = SpellIconByID(bestID or info.ids[1]),
                    spellName = info.name,
                    spellID = bestID,
                    castID = bestID,
                    tip = info.name,
                    hint = "左键切换守护 · Alt+右键拖动",
                    parkable = true,
                })
            end
        end
        local tsID = HighestRankByName("强击光环") or HighestKnownSpell(TRUESHOT_SPELLS)
        add("trueshot", {
            parkable = true,
            icon = TrueshotIcon(),
            spellName = "强击光环",
            spellID = tsID,
            castID = tsID,
            tip = "强击光环",
            hint = "左键施放 · Alt+右键拖动",
            onClick = CastTrueshot,
        })
        add("pet", {
            icon = "Interface\\Icons\\Ability_Hunter_BeastCall",
            castID = 883,
            spellID = 883,
            tip = "召唤宠物",
            hint = "左键召唤 · Alt+右键拖动",
            onClick = SummonPet,
        })
        for _, info in ipairs(Tracking.list) do
            add("track_" .. info.key, {
                icon = SpellIconByID(info.id),
                spellName = info.name,
                castID = info.id,
                tip = info.name,
                hint = "左键切换追踪 · Alt+右键拖动",
                trackName = info.name,
            })
        end
    elseif cls == "PRIEST" then
        local ifID = HighestRankByName("心灵之火") or HighestKnownSpell({ 588, 7128, 10951, 10952, 25431 })
        add("priest_innerfire", {
            parkable = true,
            -- 图标写死：这个客户端按 ID 取贴图会取到别的（红色爪痕），直接用经典图标
            icon = "Interface\\Icons\\Spell_Holy_InnerFire",
            spellName = "心灵之火",
            castID = ifID,
            tip = "心灵之火",
            hint = "左键施放 · Alt+右键拖动",
        })
        local ftID = HighestRankByName("真言术：韧") or HighestRankByName("真言术:韧")
            or HighestKnownSpell({ 1243, 1244, 1245, 2791, 10937, 10938 })
        add("priest_fortitude", {
            parkable = true,
            icon = "Interface\\Icons\\Spell_Holy_WordFortitude",
            spellName = "真言术：韧",
            castID = ftID,
            tip = "真言术：韧",
            hint = "左键施放 · Alt+右键拖动",
        })
        local dsID = HighestRankByName("神圣之灵")
            or HighestKnownSpell({ 14752, 14818, 14819, 27841, 25312 })
        add("priest_divinespirit", {
            parkable = true,
            icon = "Interface\\Icons\\Spell_Holy_DivineSpirit",
            spellName = "神圣之灵",
            castID = dsID,
            tip = "神圣之灵",
            hint = "左键施放 · Alt+右键拖动",
        })
    end

    -- 固定格位一次定型；战斗中创建（战斗中 /reload）则挂起，脱战补摆
    if InCombatLockdown and InCombatLockdown() then
        if alertsFrame then alertsFrame.gridPending = true end
    else
        pcall(ApplyAlertGrid)
    end
    for _, key in ipairs(alertOrder) do
        if alertButtons[key] then SetAlertState(alertButtons[key], false) end
    end
    if alertsFrame then
        local count = math.max(#alertOrder, 1)
        local cols = math.min(count, ALERT_PER_ROW)
        local rows = math.ceil(count / ALERT_PER_ROW)
        alertsFrame:SetSize(cols * (ALERT_SIZE + 4), rows * (ALERT_SIZE + 4))
    end
end

-- 现场取证：提醒变化时记录（写进 SavedVariables，作者直接读文件）
local function LogAlertChange(list)
    local root = _G.AutoDeclineInviteDB
    if type(root) ~= "table" then return end
    if type(root.alertLog) ~= "table" then root.alertLog = {} end
    local auras = {}
    IterateHelpfulAuras(function(name, spellId)
        if #auras < 25 then
            auras[#auras + 1] = string.format("%s(%s)", tostring(name), tostring(spellId))
        end
        return false
    end)
    local entry = string.format("%s %s | list=%s | buffs=%s | target=%s/%s | combat=%s",
        tostring(date and date("%m-%d %H:%M:%S") or "?"),
        tostring(GetRealZoneText and GetRealZoneText() or "?"),
        table.concat(list, ","),
        table.concat(auras, "|"),
        tostring(Safe.Unit("UnitName", "target") or "-"),
        tostring(Safe.Unit("UnitCreatureType", "target") or "-"),
        tostring((type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player")) or "?"))
    table.insert(root.alertLog, 1, entry)
    while #root.alertLog > 30 do table.remove(root.alertLog) end
end

-- 高亮 = 需要注意；其余变暗。只改贴图 alpha（战斗中安全）

-- 渲染提醒。本客户端战斗中位置/显隐/鼠标全冻结 → 位置一次定型，状态只改贴图 alpha。
-- highlight = 本轮「需要亮」的 key；evaluated = 本轮真正评估过的 key
-- （战斗中光环类跳过评估 → 不在 evaluated 里 → 保持上次状态，画面不闪）。
local function LayoutAlerts(highlight, evaluated)
    highlight = highlight or {}
    for key, b in pairs(alertButtons) do
        if not evaluated or evaluated[key] then
            b.alertActive = highlight[key] and true or false
        end
        -- 战斗中光环是机密数据，核不实：光环类图标一律不显示，
        -- 否则「进战缺、战中补」会整场挂着假提示（BOSS 战尤其明显）。
        -- 追踪/宠物能实时核实（小地图列表 / UnitExists），战斗中照常显示。
        local show = b.alertActive
        if b.parkable and InCombatLockdown and InCombatLockdown() then show = false end
        SetAlertState(b, show)
    end

    -- 脱战时：可收起（光环类）且已就绪 → 移出屏幕，真正消失（不可见也不可点）；
    -- 战斗中一律不碰位置（本客户端会 ACTION_BLOCKED），光环类战斗里本来就冻结评估。
    if not (InCombatLockdown and InCombatLockdown()) then
        for key, b in pairs(alertButtons) do
            -- 所有图标统一：不需要提醒时连鼠标响应一起关掉（脱战允许），
            -- 需要时再打开——保证「看不见的图标」绝对点不到
            if b.EnableMouse then
                local wantMouse = b.alertActive and true or false
                if b.mouseOn ~= wantMouse then
                    b.mouseOn = wantMouse
                    pcall(b.EnableMouse, b, wantMouse)
                end
            end
            if b.parkable and b.holder then
                local park = not b.alertActive
                if b.parked ~= park then
                    b.parked = park
                    local idx = 0
                    for n, k in ipairs(alertOrder) do
                        if k == key then idx = n break end
                    end
                    b.holder:ClearAllPoints()
                    if park then
                        b.holder:SetPoint("TOPLEFT", alertsFrame, "TOPLEFT", -10000, 10000)
                    else
                        local col = (idx - 1) % ALERT_PER_ROW
                        local row = math.floor((idx - 1) / ALERT_PER_ROW)
                        b.holder:SetPoint("TOPLEFT", alertsFrame, "TOPLEFT",
                            col * (ALERT_SIZE + 4), -row * (ALERT_SIZE + 4))
                    end
                    -- 取证：真实屏幕坐标，作者直接读存档就能确认按钮在哪
                    pcall(AlertDiag.Record, "PARK", string.format(
                        "%s park=%s holderLeft=%s holderTop=%s btnLeft=%s btnTop=%s mouse=%s",
                        tostring(key), tostring(park),
                        tostring(b.holder.GetLeft and b.holder:GetLeft()),
                        tostring(b.holder.GetTop and b.holder:GetTop()),
                        tostring(b.GetLeft and b:GetLeft()),
                        tostring(b.GetTop and b:GetTop()),
                        tostring(b.IsMouseEnabled and b:IsMouseEnabled())))
                end
            end
        end
    end

    local keys = {}
    for key, b in pairs(alertButtons) do
        if b.alertActive then keys[#keys + 1] = key end
    end
    table.sort(keys)
    alertLastList = keys

    local sig = table.concat(keys, ",") .. "|" .. tostring(InCombatLockdown and InCombatLockdown())
    if DB and DB.alertDbgSig ~= sig then
        DB.alertDbgSig = sig
        local root = _G.AutoDeclineInviteDB
        local keyStr = table.concat(keys, ",")
        if #keys > 0 and type(root) == "table" and root.alertLogLast ~= keyStr then
            root.alertLogLast = keyStr
            pcall(LogAlertChange, keys)
        end
        pcall(AlertDiag.Snapshot)
    end
end


-- 计算出「哪些图标要高亮」，交给 LayoutAlerts 渲染
-- 这个客户端在战斗中会把光环变成「机密数据」（ShouldAurasBeSecret），读出来全是空，
-- 这时不做判断，保持进战前的显示，避免“明明有 BUFF 却提醒没有”。
local function AurasUnreadable()
    if type(ShouldAurasBeSecret) == "function" then
        local ok, secret = pcall(ShouldAurasBeSecret)
        if ok and secret then return true end
    end
    return (InCombatLockdown and InCombatLockdown()) and true or false
end

-- 死亡 / 灵魂状态：所有职业都不做 BUFF 提示
local function PlayerIsDead()
    if type(UnitIsDeadOrGhost) == "function" then
        local ok, dead = pcall(UnitIsDeadOrGhost, "player")
        if ok and dead then return true end
    end
    if type(UnitIsGhost) == "function" then
        local ok, ghost = pcall(UnitIsGhost, "player")
        if ok and ghost then return true end
    end
    if type(UnitIsDead) == "function" then
        local ok, dead = pcall(UnitIsDead, "player")
        if ok and dead then return true end
    end
    return false
end

local function UpdateHunterAlerts()
    local _, cls = UnitClass("player")
    -- 死亡状态：直接清空提醒（任何职业都不提示）
    if PlayerIsDead() then
        local all = {}
        for _, key in ipairs(alertOrder) do all[key] = true end
        pcall(LayoutAlerts, {}, all)
        return
    end
    -- 登录时还没建好按钮（或职业还没读到）就补建一次，只在脱战
    if #alertOrder == 0 and not (InCombatLockdown and InCombatLockdown()) then
        pcall(EnsureAlertButtons)
    end

    -- 战斗中光环是「机密数据」，凡是靠光环判断的提醒都跳过（隐藏）；
    -- 目标种族（追踪）、宠物是否存在 这些不靠光环，战斗中照常判断。
    local aurasSecret = AurasUnreadable()
    local highlight = {}
    local evaluated = {}   -- 本轮评估过的 key；没评估的保持上次状态

    if cls == "HUNTER" then
        if not aurasSecret then
            -- 守护：只在「缺该开的那一个」时提示，且只提示一个图标
            -- 有裂伤打击 → 野兽守护；否则 → 雄鹰守护
            if DB and DB.aspectAlert then
                local wantKey = "hawk"
                local okLac, lac = pcall(KnowsLaceration)
                if okLac and lac then wantKey = "beast" end
                local wanted = ASPECTS[wantKey]
                if wanted then
                    local hasWanted = PlayerHasAura(wanted.ids, wanted.name)
                    if not hasWanted then
                        highlight["aspect_" .. wantKey] = true
                    end
                end
            end
            evaluated.aspect_beast, evaluated.aspect_hawk, evaluated.aspect_cheetah = true, true, true

            -- 强击光环：学了且身上没有 → 高亮
            local hasTS = PlayerHasAura(TRUESHOT_SPELLS, "强击光环")
            local okKnows, knowsTS = pcall(KnowsTrueshot)
            knowsTS = (okKnows and knowsTS) and true or false
            if knowsTS and not hasTS then
                highlight.trueshot = true
            end
            evaluated.trueshot = true
        end

        -- 宠物：靠 UnitExists，不需要光环
        if DB and DB.petAlert then
            local hasPet = (Safe.Check("UnitExists", "pet") == true)
            local loneWolf = HasLoneWolf()
            if not hasPet and not loneWolf then
                highlight.pet = true
            end
            evaluated.pet = true
        end

        -- 追踪：靠目标种族（+ 小地图追踪状态），战斗中照常提示
        if DB and DB.trackAlert and Tracking.Improved() then
            for _, tinfo in ipairs(Tracking.list) do evaluated["track_" .. tinfo.key] = true end
            local attackable = Safe.Check("UnitCanAttack", "player", "target")
            local dead = Safe.Check("UnitIsDead", "target")
            local tapped = Safe.Check("UnitIsTapDenied", "target")
            if attackable ~= false and dead ~= true and tapped ~= true then
                local isPlayerTarget = false
                do
                    local okP, vP = pcall(UnitIsPlayer, "target")
                    local val = okP and Safe.Bool(vP) or nil
                    isPlayerTarget = (val == true)
                end
                -- 优先读实时类型；读不到才用「当前目标 GUID」的缓存
                local ctype = Safe.Unit("UnitCreatureType", "target")
                local ctypeSrc = "live"
                if ctype then
                    Tracking.RememberType(ctype)
                else
                    ctype = Tracking.CachedType()
                    ctypeSrc = "cache"
                end
                local info
                if isPlayerTarget then
                    info = Tracking.ForType("人型生物")
                end
                info = info or Tracking.ForType(ctype)
                local trackActive = info and Tracking.IsActive(info.name, info.id) or false
                -- 取证：目标类型/匹配结果变化时写一条进存档（不用用户输命令，作者直接读）
                do
                    local dgk = tostring(ctype) .. "|" .. tostring(info and info.key) .. "|"
                        .. tostring(trackActive) .. "|" .. ctypeSrc
                    if Tracking.lastDiagKey ~= dgk then
                        Tracking.lastDiagKey = dgk
                        pcall(AlertDiag.Record, "TRACK", string.format(
                            "ctype=%s src=%s match=%s active=%s improved=%s combat=%s tgt=%s guid=%s",
                            tostring(ctype), ctypeSrc, tostring(info and info.key or "nil"),
                            tostring(trackActive), tostring(Tracking.improved),
                            tostring(InCombatLockdown and InCombatLockdown()),
                            tostring(Safe.Unit("UnitName", "target") or "?"),
                            tostring(Safe.GUID("target") or "?")
                                .. " icon=" .. tostring(info and (SpellIconByID(info.id) or "?") or "-")))
                    end
                end
                if info and not trackActive then
                    highlight["track_" .. info.key] = true
                end
            end
        end

    elseif cls == "PRIEST" then
        if not aurasSecret then
            local IF_IDS = { 588, 7128, 10951, 10952, 25431 }
            local FT_IDS = { 1243, 1244, 1245, 2791, 10937, 10938 }
            local hasInnerFire = PlayerHasAura(IF_IDS, "心灵之火")
                or PlayerHasAura(IF_IDS, "Inner Fire")
            if DB and DB.priestBuffAlert and not hasInnerFire then
                highlight.priest_innerfire = true
            end
            local hasFortitude = PlayerHasAura(FT_IDS, "真言术：韧")
                or PlayerHasAura(FT_IDS, "真言术:韧")
                or PlayerHasAura(FT_IDS, "Power Word: Fortitude")
            if DB and DB.priestBuffAlert and not hasFortitude then
                highlight.priest_fortitude = true
            end
            local DS_IDS = { 14752, 14818, 14819, 27841, 25312 }
            local hasDivineSpirit = PlayerHasAura(DS_IDS, "神圣之灵")
                or PlayerHasAura(DS_IDS, "Divine Spirit")
            if DB and DB.priestBuffAlert and not hasDivineSpirit then
                highlight.priest_divinespirit = true
            end
            evaluated.priest_innerfire, evaluated.priest_fortitude, evaluated.priest_divinespirit =
                true, true, true
        end
    end

    LayoutAlerts(highlight, evaluated)
end

-- 兜底轮询：某些客户端 UNIT_AURA / PET_UI_UPDATE 不可靠，1 秒复核一次

---------------------------------------------------------------------------
-- 猛禽舞监测：目标距离条 + 近战平砍进度条（只读数，不动镜头）
-- 距离区间：≤5 码黄（可近战） / 5~8 码红（空隙，两种都打不到） / ≥8 码蓝（可远程）
---------------------------------------------------------------------------
local RaptorDance = {
    MAX = 10,        -- 距离条量程（码）
    NEAR = 5,        -- 近战区上限
    MID = 8,         -- 远程区下限
    lastSwing = 0,   -- 上次平砍时间
    landAt = 0,      -- 上次平砍落地时间（用于「后退」提示）
}

-- 地图坐标换算：每 0.01 归一化坐标是多少码（按地图缓存）
function RaptorDance.MapScale(mapID)
    local key = tostring(mapID)
    local cache = DB and DB.raptorMapScale
    if type(cache) ~= "table" then
        cache = {}
        if DB then DB.raptorMapScale = cache end
    end
    local c = cache[key]
    if c then return c[1], c[2] end
    if not (C_Map and type(C_Map.GetWorldPosFromMapPos) == "function"
        and type(CreateVector2D) == "function") then return nil end
    local function world(x, y)
        local ok, _, p = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(x, y))
        if not ok or type(p) ~= "table" or not p.GetXY then return nil end
        local wx, wy = p:GetXY()
        if not wx or not wy then return nil end
        return wx, wy
    end
    local ax, ay = world(0.50, 0.50)
    local bx, by = world(0.55, 0.50)
    local cx, cy = world(0.50, 0.55)
    if not (ax and bx and cx and ay and by and cy) then return nil end
    local sx = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / 0.05
    local sy = math.sqrt((cx - ax) ^ 2 + (cy - ay) ^ 2) / 0.05
    if sx <= 0 or sy <= 0 then return nil end
    cache[key] = { sx, sy }
    return sx, sy
end

-- 兜底距离：玩家与目标的当前地图坐标差换算成码
function RaptorDance.MapDistance()
    local mapID
    if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
        local okM, id = pcall(C_Map.GetBestMapForUnit, "player")
        if okM then mapID = id end
    end
    local function pos(unit)
        -- C_Map.GetPlayerMapPosition(mapID, unit)
        if mapID and C_Map and type(C_Map.GetPlayerMapPosition) == "function" then
            local ok, a, b = pcall(C_Map.GetPlayerMapPosition, mapID, unit)
            if ok then
                local x, y
                if type(a) == "table" and a.GetXY then
                    x, y = a:GetXY()
                elseif type(a) == "number" then
                    x, y = a, b
                end
                if x and y and not (x == 0 and y == 0) then return x, y end
            end
        end
        -- 老接口 GetPlayerMapPosition(unit)
        if type(GetPlayerMapPosition) == "function" then
            local ok, a, b = pcall(GetPlayerMapPosition, unit)
            if ok then
                local x, y
                if type(a) == "table" and a.GetXY then
                    x, y = a:GetXY()
                elseif type(a) == "number" then
                    x, y = a, b
                end
                if x and y and not (x == 0 and y == 0) then return x, y end
            end
        end
        -- UnitPosition(unit)（新接口，返回 x, y, z, mapID）
        if type(UnitPosition) == "function" then
            local ok, x, y = pcall(UnitPosition, unit)
            if ok and tonumber(x) and tonumber(y) and not (x == 0 and y == 0) then
                return tonumber(x), tonumber(y)
            end
        end
        return nil
    end
    if not mapID then return nil end
    local px, py = pos("player")
    local tx, ty = pos("target")
    if not (px and tx) then return nil end
    local sx, sy = RaptorDance.MapScale(mapID)
    if not (sx and sy) then return nil end
    local dx = (tx - px) * sx
    local dy = (ty - py) * sy
    return math.sqrt(dx * dx + dy * dy)
end

function RaptorDance.RawUDS(unit)
    if type(UnitDistanceSquared) ~= "function" then return nil end
    -- 关键：这个接口返回 (平方距离, checked)，只有 checked 为真时数值才可信
    local ok, sq, checked = pcall(UnitDistanceSquared, unit)
    if not ok then return nil end
    if type(issecretvalue) == "function" and (issecretvalue(sq) or issecretvalue(checked)) then
        return nil
    end
    if checked ~= true and checked ~= 1 then return nil end
    sq = tonumber(sq)
    if not sq or sq ~= sq or sq < 0 or sq == math.huge then return nil end
    return sq
end

-- 物品射程测距（CyberMW 同款）：IsItemInRange 对 5/10/40 码物品逐个测
RaptorDance.ITEM_5 = { 8149, 15826, 16308, 17117 }
RaptorDance.ITEM_10 = { 9606, 9618, 9619, 9620 }
RaptorDance.ITEM_40 = { 4945, 8348 }

function RaptorDance.ItemInRange(ids)
    if not (C_Item and type(C_Item.IsItemInRange) == "function") then return nil end
    local answered = false
    for _, id in ipairs(ids) do
        local ok, v = pcall(C_Item.IsItemInRange, id, "target")
        if ok and not (type(issecretvalue) == "function" and issecretvalue(v)) then
            if v == true or v == 1 then return true end
            if v == false or v == 0 then answered = true end
        end
    end
    if answered then return false end
    return nil
end

-- 返回当前距离区间 lo, hi（码）；拿不到返回 nil
function RaptorDance.Bracket()
    -- 原生挥砍距离检查（最可靠）：目标在近战挥砍范围内
    if C_SwingTimer and type(C_SwingTimer.IsTargetWithinSwingRange) == "function"
        and Enum and Enum.PlayerSwingType then
        local ok, v = pcall(C_SwingTimer.IsTargetWithinSwingRange, Enum.PlayerSwingType.MainHand)
        if ok and v ~= nil and not (type(issecretvalue) == "function" and issecretvalue(v)) then
            if v == true then return 0, 5 end
        end
    end
    local within5 = RaptorDance.ItemInRange(RaptorDance.ITEM_5)
    if within5 == true then return 0, 5 end
    if within5 == false then
        local within10 = RaptorDance.ItemInRange(RaptorDance.ITEM_10)
        if within10 == true then
            local within8
            if type(CheckInteractDistance) == "function" then
                local ok, v = pcall(CheckInteractDistance, "target", 3)
                if ok and not (type(issecretvalue) == "function" and issecretvalue(v)) then
                    within8 = (v == true or v == 1)
                end
            end
            if within8 == true then return 5, 8 end
            return 8, 10
        end
        if within10 == false then
            local within40 = RaptorDance.ItemInRange(RaptorDance.ITEM_40)
            if within40 == true then return 10, 40 end
            if within40 == false then return 40, 40 end
        end
    end
    return nil
end

-- 无距离数值时的兜底：用技能射程判定当前在哪个区
-- 近战技能 5 码 → 能打=黄区；远程技能（最小 8 码）→ 能打=蓝区；都打不到=红区
function RaptorDance.RangeZone()
    if type(IsSpellInRange) ~= "function" then return nil end
    local melee, ranged
    for _, n in ipairs({ "猛禽一击", "Raptor Strike" }) do
        local ok, r = pcall(IsSpellInRange, n, "target")
        if ok and tonumber(r) then melee = (tonumber(r) == 1) break end
    end
    for _, n in ipairs({ "自动射击", "Auto Shot", "猎人印记", "Hunter's Mark" }) do
        local ok, r = pcall(IsSpellInRange, n, "target")
        if ok and tonumber(r) then ranged = (tonumber(r) == 1) break end
    end
    if melee then return "near" end
    if ranged then return "far" end
    if melee == false then return "mid" end
    return nil
end

-- 距离查询比较贵（要试多个接口），0.1 秒最多查一次；渲染每帧用缓存值
function RaptorDance.CachedDistance()
    local now = GetTime()
    if RaptorDance.distCacheAt and (now - RaptorDance.distCacheAt) < 0.03 then
        return RaptorDance.distCache
    end
    RaptorDance.distCacheAt = now
    RaptorDance.distCache = RaptorDance.Distance()
    return RaptorDance.distCache
end

function RaptorDance.CachedBracket()
    local now = GetTime()
    if RaptorDance.brCacheAt and (now - RaptorDance.brCacheAt) < 0.03 then
        return RaptorDance.brLo, RaptorDance.brHi
    end
    RaptorDance.brCacheAt = now
    local lo, hi = RaptorDance.Bracket()
    local plo, phi = RaptorDance.brLo, RaptorDance.brHi
    -- 去抖：接口这次没答复（nil），或区间跳得离谱（位置没变却从近战跳到 10 码外），
    -- 就先沿用上一次的区间，避免数字/游标乱跳
    if not lo or not hi then
        if plo and phi then return plo, phi end
        return nil
    end
    if plo and phi then
        local jump = math.abs(lo - plo) + math.abs(hi - phi)
        if jump > 6 and (now - (RaptorDance.brGoodAt or 0)) < 0.4 then
            return plo, phi
        end
    end
    RaptorDance.brLo, RaptorDance.brHi = lo, hi
    RaptorDance.brGoodAt = now
    return lo, hi
end

-- 真实距离：玩家与目标各自的 UnitPosition 世界坐标差（DBM 就是这么算的，单位=码）
function RaptorDance.WorldDistance()
    if type(UnitPosition) ~= "function" then return nil end
    local okP, px, py, _, pMap = pcall(UnitPosition, "player")
    if not okP or type(px) ~= "number" or type(py) ~= "number" then return nil end
    if type(issecretvalue) == "function" and (issecretvalue(px) or issecretvalue(py)) then return nil end
    if px == 0 and py == 0 then return nil end
    local okT, tx, ty, _, tMap = pcall(UnitPosition, "target")
    if not okT or type(tx) ~= "number" or type(ty) ~= "number" then return nil end
    if type(issecretvalue) == "function" and (issecretvalue(tx) or issecretvalue(ty)) then return nil end
    if tx == 0 and ty == 0 then return nil end
    if pMap and tMap and pMap ~= tMap then return nil end
    local dx, dy = tx - px, ty - py
    return math.sqrt(dx * dx + dy * dy)
end

function RaptorDance.Distance()
    -- ① UnitDistanceSquared（有的客户端一直返回 0，只有明显有效才采用）
    local sq = RaptorDance.RawUDS("target")
    if sq then return math.sqrt(sq) end
    -- ② 世界坐标差（真实距离，精确到小数）
    local world = RaptorDance.WorldDistance()
    if world then return world end
    -- ③ 地图坐标换算
    return RaptorDance.MapDistance()
end

-- 玩家是否在移动 + 移动速度（CyberMW 同款：IsPlayerMoving / GetUnitSpeed）
function RaptorDance.IsSecret(v)
    return type(issecretvalue) == "function" and issecretvalue(v)
end

function RaptorDance.MoveInfo()
    local moving, speed = false, 0
    if type(IsPlayerMoving) == "function" then
        local ok, v = pcall(IsPlayerMoving)
        if ok and not RaptorDance.IsSecret(v) and type(v) == "boolean" then moving = v end
    end
    if type(GetUnitSpeed) == "function" then
        local ok, v = pcall(GetUnitSpeed, "player")
        -- 关键：本服 GetUnitSpeed 返回机密数字，必须先拦掉再比较，否则每帧报错
        if ok and not RaptorDance.IsSecret(v) and type(v) == "number"
            and v == v and v > 0 and v < math.huge then
            speed = v
            moving = true
        end
    end
    return moving, speed
end

-- ── 以下完全照 CyberMW DistanceDisplay.lua 的定位算法 ──
-- 玩家坐标（这接口对玩家有效；对 NPC 无效，所以只用玩家）
function RaptorDance.ReadPlayerPos()
    if type(UnitPosition) ~= "function" then return nil end
    local ok, x, y = pcall(UnitPosition, "player")
    if not ok or type(x) ~= "number" or type(y) ~= "number" then return nil end
    if type(issecretvalue) == "function" and (issecretvalue(x) or issecretvalue(y)) then return nil end
    if x == 0 and y == 0 then return nil end
    return x, y
end

function RaptorDance.ResetFit()
    RaptorDance.tx, RaptorDance.ty, RaptorDance.fixes = nil, nil, nil
end

-- 最小二乘拟合目标坐标（CyberMW 的 FitTarget）
function RaptorDance.FitTarget()
    local fixes = RaptorDance.fixes
    local tx, ty = RaptorDance.tx, RaptorDance.ty
    if not tx or not ty or not fixes or #fixes < 2 then return end
    for _ = 1, 6 do
        local a, b, c, gx, gy = 0.1, 0, 0.1, 0, 0
        for _, f in ipairs(fixes) do
            local dx, dy = tx - f.x, ty - f.y
            local len = math.sqrt(dx * dx + dy * dy)
            if len > 0.001 then
                local ux, uy = dx / len, dy / len
                local err = len - f.d
                a, b, c = a + ux * ux, b + ux * uy, c + uy * uy
                gx, gy = gx + ux * err, gy + uy * err
            end
        end
        local det = a * c - b * b
        if det < 0.000001 then break end
        tx = tx - (c * gx - b * gy) / det
        ty = ty - (a * gy - b * gx) / det
    end
    RaptorDance.tx, RaptorDance.ty = tx, ty
end

-- 记录一次「跨过边界」时的位置修正（CyberMW 的 AddPositionFix）
function RaptorDance.AddFix(x, y, distance, dir, vx, vy)
    if not x or not y or not distance then return end
    RaptorDance.fixes = RaptorDance.fixes or {}
    RaptorDance.fixes[#RaptorDance.fixes + 1] = { x = x, y = y, d = distance }
    while #RaptorDance.fixes > 6 do table.remove(RaptorDance.fixes, 1) end
    if not RaptorDance.tx and vx and vy then
        local sp = math.sqrt(vx * vx + vy * vy)
        if sp > 0.5 then
            local sign = (dir or 1) > 0 and -1 or 1
            RaptorDance.tx = x + sign * vx / sp * distance
            RaptorDance.ty = y + sign * vy / sp * distance
        end
    end
    RaptorDance.FitTarget()
end

-- 完全照 CyberMW 的 UpdateDistanceDisplay(DistanceDisplay.lua)
function RaptorDance.Estimate(now, lo, hi)
    local dt = RaptorDance.estAt and (now - RaptorDance.estAt) or 0
    if dt < 0 or dt > 0.25 then dt = 0 end
    RaptorDance.estAt = now

    local moving, speed = RaptorDance.MoveInfo()

    -- 目标换人：清掉拟合结果
    local guid = Safe.GUID("target")
    if guid ~= RaptorDance.fitGUID then
        RaptorDance.fitGUID = guid
        RaptorDance.est = nil
        RaptorDance.dir = nil
        RaptorDance.ResetFit()
    end

    -- 玩家坐标与速度（CyberMW 的 ReadPlayerPosition）
    local x, y = RaptorDance.ReadPlayerPos()
    local vx, vy
    if x and RaptorDance.px and dt > 0 then
        vx, vy = (x - RaptorDance.px) / dt, (y - RaptorDance.py) / dt
    end
    RaptorDance.px, RaptorDance.py = x, y
    if not x then RaptorDance.ResetFit() end

    local est = RaptorDance.est
    local changed = RaptorDance.lastLo ~= lo or RaptorDance.lastHi ~= hi
    local crossedAt, crossingDir
    if changed and RaptorDance.lastLo and RaptorDance.lastHi then
        if lo >= RaptorDance.lastHi - 0.05 then
            crossedAt, crossingDir = lo, 1
        elseif hi <= RaptorDance.lastLo + 0.05 then
            crossedAt, crossingDir = hi, -1
        end
    end

    -- 只在「刚开始移动」时根据当前所在边界翻转方向（CyberMW 原逻辑）
    if moving and not RaptorDance.wasMoving and est then
        if RaptorDance.dir == -1 and est <= lo + 0.15 then RaptorDance.dir = 1 end
        if RaptorDance.dir == 1 and est >= hi - 0.15 then RaptorDance.dir = -1 end
    end
    RaptorDance.wasMoving = moving

    if not est then
        est = (lo + hi) / 2
    elseif changed then
        if RaptorDance.lastHi and lo >= RaptorDance.lastHi - 0.05 then
            est, RaptorDance.dir = lo, 1
        elseif RaptorDance.lastLo and hi <= RaptorDance.lastLo + 0.05 then
            est, RaptorDance.dir = hi, -1
        else
            est = math.max(lo, math.min(hi, est))
        end
    elseif moving and dt > 0 then
        local rate = tonumber(speed) or 7
        if rate > 0 and RaptorDance.dir then
            est = est + RaptorDance.dir * rate * dt
        end
    end

    -- 跨过边界：记录位置修正
    if x and y and crossedAt and crossingDir and vx and vy then
        if RaptorDance.tx
            and math.abs(math.sqrt((RaptorDance.tx - x) ^ 2 + (RaptorDance.ty - y) ^ 2) - crossedAt) > 1 then
            RaptorDance.ResetFit()
        end
        RaptorDance.AddFix(x, y, crossedAt, crossingDir, vx, vy)
    end

    -- 拟合出目标坐标后，直接用两点距离
    if x and y and RaptorDance.tx and RaptorDance.ty then
        est = math.sqrt((RaptorDance.tx - x) ^ 2 + (RaptorDance.ty - y) ^ 2)
    end

    RaptorDance.lastLo, RaptorDance.lastHi = lo, hi
    est = math.max(lo, math.min(hi, est))
    RaptorDance.est = est
    return est
end

-- 区块内的浮动位置：以该颜色区块的中间为基准，做轻微上下浮动
function RaptorDance.ZoneMarkY(zone, H, now)
    local hNear = H * 0.30
    local hMid = H * 0.40
    local hFar = H - hNear - hMid
    local center, half
    if zone == "near" then
        center, half = hNear * 0.5, hNear * 0.5
    elseif zone == "mid" then
        center, half = hNear + hMid * 0.5, hMid * 0.5
    elseif zone == "far" then
        center, half = hNear + hMid + hFar * 0.5, hFar * 0.5
    else
        return nil
    end
    -- 只在中部 35% 范围内浮动，不会贴到区块边界
    local amp = half * 0.35
    local t = now or GetTime()
    return center + math.sin(t * 1.6) * amp
end

-- 距离在条上的纵向位置：三个区间按「黄 30% / 红 40% / 蓝 30%」固定占比显示
function RaptorDance.ZoneY(d, H)
    local hNear = H * 0.30
    local hMid = H * 0.40
    local hFar = H - hNear - hMid
    local NEAR, MID = RaptorDance.NEAR, RaptorDance.MID
    if d <= NEAR then
        return (d / NEAR) * hNear
    elseif d <= MID then
        return hNear + ((d - NEAR) / (MID - NEAR)) * hMid
    end
    local t = math.min(1, (d - MID) / (RaptorDance.MAX - MID))
    return hNear + hMid + t * hFar
end

-- 前置条件：点出了「陆行鸟踢击」天赋（复用 CyberMW.Known 的检测，结果缓存）
function RaptorDance.TalentOK()
    if RaptorDance.talentKnown ~= nil then return RaptorDance.talentKnown end
    local ok, known = pcall(CyberMW.Known)
    RaptorDance.talentKnown = (ok and known) and true or false
    return RaptorDance.talentKnown
end

function RaptorDance.TargetOK()
    if not (DB and DB.raptor) then return false end
    local _, cls = UnitClass("player")
    if cls ~= "HUNTER" then return false end
    -- 前置：必须点出陆行鸟踢击
    if not RaptorDance.TalentOK() then return false end
    -- 前置：只在战斗中显示
    if Safe.Check("UnitAffectingCombat", "player") ~= true then return false end
    -- 只有明确证明无效才隐藏；值读不出来（secret/nil）时按「有目标」处理
    if Safe.Check("UnitExists", "target") == false then return false end
    if Safe.Check("UnitCanAttack", "player", "target") == false then return false end
    if Safe.Check("UnitIsDead", "target") == true then return false end
    return true
end

-- 平砍落地（CLEU 里调用）
-- 原生挥砍事件：PLAYER_SWING(swingDuration, swingType)
-- 只认主手（Enum.PlayerSwingType.MainHand），远程抽射不参与近战平砍条
function RaptorDance.OnSwing(dur, swingType)
    if RaptorDance.IsSecret(dur) then return end
    dur = tonumber(dur)
    if not dur or dur ~= dur or dur <= 0.1 or dur == math.huge then return end
    if RaptorDance.IsSecret(swingType) then return end
    if Enum and Enum.PlayerSwingType and Enum.PlayerSwingType.MainHand ~= nil
        and swingType ~= nil and swingType ~= Enum.PlayerSwingType.MainHand then
        return
    end
    local now = GetTime()
    RaptorDance.lastSwing = now
    RaptorDance.swingDur = dur
    RaptorDance.swingLandAt = now + dur   -- 挥完的时刻，用于「后退」提示
    RaptorDance.landAt = now + dur
end

function RaptorDance.Ensure()
    if RaptorDance.frame then return RaptorDance.frame end
    local H = 200
    -- 用 Button 而不是 Frame：RegisterForDrag / 拖动是 Button 原生支持的方法
    local f = CreateFrame("Button", "AutoDeclineInviteRaptor", UIParent)
    f:SetSize(64, H + 34)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    pcall(f.EnableMouse, f, true)        -- 只用于拖动（Alt+右键），不拦其他点击
    pcall(f.RegisterForDrag, f, "RightButton")
    local saved = DB and DB.raptorPos
    if type(saved) == "table" then
        f:SetPoint(saved.point or "CENTER", UIParent, saved.point or "CENTER",
            saved.x or 0, saved.y or 0)
    elseif alertsFrame then
        f:SetPoint("BOTTOMRIGHT", alertsFrame, "BOTTOMLEFT", -14, 0)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", -260, 0)
    end
    -- Alt + 右键拖动（右键不按 Alt 不会动，避免误触），松开后记住位置
    f:SetScript("OnDragStart", function(self)
        if IsAltKeyDown and not IsAltKeyDown() then return end
        if InCombatLockdown and InCombatLockdown() then return end
        self:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, _, x, y = self:GetPoint()
        if DB then
            DB.raptorPos = { point = point or "CENTER", x = x or 0, y = y or 0 }
        end
    end)

    -- 距离条底
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(18, H)
    bg:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -4)
    bg:SetColorTexture(0.05, 0.05, 0.06, 0.9)
    f.barBg = bg

    -- 三个区间（从上往下：黄 0~5 / 红 5~8 / 蓝 8~20）
    -- 四边各留 1px 边框，色块画在 (1,1) 到 (17,H-1) 之内，边框才会粗细一致
    local INNER = H - 2
    local function zoneTop(topOff, height, r, g, b)
        local t = f:CreateTexture(nil, "ARTWORK")
        t:SetColorTexture(r, g, b, 0.9)
        t:SetPoint("TOPLEFT", bg, "TOPLEFT", 1, -(1 + topOff))
        t:SetSize(16, height)
        return t
    end
    -- 红区占 40%，黄/蓝各 30%（按内部可用高度算）
    local hNear = INNER * 0.30
    local hMid = INNER * 0.40
    local hFar = INNER - hNear - hMid
    f.zoneNear = zoneTop(0, hNear, 0.95, 0.80, 0.20)                -- 黄：近战（顶部）
    f.zoneMid = zoneTop(hNear, hMid, 0.90, 0.28, 0.28)             -- 红：5~8 码
    f.zoneFar = zoneTop(hNear + hMid, hFar, 0.30, 0.60, 1.00)      -- 蓝：远程（底部）

    -- 游标
    local marker = f:CreateTexture(nil, "OVERLAY")
    marker:SetColorTexture(1, 1, 1, 1)
    marker:SetSize(22, 2)
    f.marker = marker

    -- 平砍进度条（在距离条右边，留 10px 间距）
    -- 边框：外框 10px 宽、25% 透明；背景：内缩 1px、15% 透明
    local swingBorder = f:CreateTexture(nil, "BACKGROUND", nil, 0)
    swingBorder:SetSize(5, H)
    swingBorder:SetPoint("TOPLEFT", bg, "TOPRIGHT", 10, 0)
    swingBorder:SetColorTexture(0.05, 0.05, 0.06, 0.25)
    local swingBg = f:CreateTexture(nil, "BACKGROUND", nil, 1)
    swingBg:SetSize(3, H - 2)
    swingBg:SetPoint("TOPLEFT", swingBorder, "TOPLEFT", 1, -1)
    swingBg:SetColorTexture(0.05, 0.05, 0.06, 0.15)
    local swingFill = f:CreateTexture(nil, "ARTWORK")
    swingFill:SetColorTexture(0.35, 0.85, 0.45, 0.95)
    swingFill:SetPoint("BOTTOMLEFT", swingBg, "BOTTOMLEFT", 0, 0)
    swingFill:SetSize(3, 0)
    f.swingBorder, f.swingBg, f.swingFill = swingBorder, swingBg, swingFill

    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    hint:SetPoint("TOP", f, "BOTTOM", 0, -2)
    hint:SetText("")
    f.hintText = hint

    -- 每帧都跑：游标平滑需要连续的帧；贵查询在 Update 内部自己限流
    f.acc = 0
    f:SetScript("OnUpdate", function(self, elapsed)
        self.acc = self.acc + elapsed
        RaptorDance.elapsed = elapsed
        local ok, err = pcall(RaptorDance.Update)
        if not ok then
            err = tostring(err)
            if RaptorDance.lastErr ~= err then
                RaptorDance.lastErr = err
                pcall(AlertDiag.Record, "RAPTOR", "err=" .. err)
            end
        end
    end)

    -- 关键：CreateFrame 出来的框体默认是隐藏的，而 OnUpdate 只在可见时执行。
    -- 所以这里先 Show 出来（内容用 alpha 控制显隐），否则更新循环永远不跑。
    f:Show()
    f:SetAlpha(0)

    RaptorDance.frame = f
    return f
end

function RaptorDance.Update()
    local f = RaptorDance.frame
    if not f then
        if RaptorDance.lastNote ~= "noframe" then
            RaptorDance.lastNote = "noframe"
            pcall(AlertDiag.Record, "RAPTOR", "frame=nil（未创建）")
        end
        return
    end
    if not RaptorDance.TargetOK() then
        if f:GetAlpha() ~= 0 then f:SetAlpha(0) end
        local why = "noTarget"
        local _, cls = UnitClass("player")
        local e = Safe.Check("UnitExists", "target")
        local a = Safe.Check("UnitCanAttack", "player", "target")
        local d = Safe.Check("UnitIsDead", "target")
        if cls ~= "HUNTER" then why = "notHunter"
        elseif not (DB and DB.raptor) then why = "settingOff"
        elseif not RaptorDance.TalentOK() then why = "noTalent"
        elseif Safe.Check("UnitAffectingCombat", "player") ~= true then why = "notInCombat"
        elseif e == false then why = "noTarget"
        elseif a == false then why = "notAttackable"
        elseif d == true then why = "deadTarget" end
        if RaptorDance.lastNote ~= why then
            RaptorDance.lastNote = why
            pcall(AlertDiag.Record, "RAPTOR", string.format(
                "hidden why=%s exists=%s attack=%s dead=%s", why,
                tostring(e), tostring(a), tostring(d)))
        end
        return
    end
    if RaptorDance.lastNote ~= "shown" then
        RaptorDance.lastNote = "shown"
        pcall(AlertDiag.Record, "RAPTOR", string.format(
            "shown dist=%s world=%s udsChecked=%s map=%s cid3=%s bracket=%s/%s",
            tostring(RaptorDance.Distance()),
            tostring(RaptorDance.WorldDistance()),
            tostring(type(UnitDistanceSquared) == "function" and select(3, pcall(UnitDistanceSquared, "target")) or "noAPI"),
            tostring(RaptorDance.MapDistance()),
            tostring(type(CheckInteractDistance) == "function" and select(2, pcall(CheckInteractDistance, "target", 3)) or "noAPI"),
            tostring(select(1, RaptorDance.Bracket())),
            tostring(select(2, RaptorDance.Bracket()))))
    end
    if f:GetAlpha() ~= 1 then f:SetAlpha(1) end

    local H = 200
    local now = GetTime()

    -- 距离游标：先算出目标位置，再做平滑（数值本身可能是整码跳动，但视觉要连续）
    local dist = RaptorDance.CachedDistance()
    local zone = nil
    local targetY = nil
    if dist then
        -- 游标按 0.1 码为单位移动
        zone = (dist <= RaptorDance.NEAR) and "near"
            or ((dist <= RaptorDance.MID) and "mid" or "far")
        targetY = RaptorDance.ZoneMarkY(zone, H, now)

    else
        -- 拿不到数值距离：先用物品/互动测距拿区间（CyberMW 同款）
        local lo, hi = RaptorDance.CachedBracket()
        if lo and hi then
            -- 连续估测值（移动时按速度推进，0.1 码步进）
            local est = RaptorDance.Estimate(now, lo, hi) or ((lo + hi) / 2)
            est = math.floor(est * 10 + 0.5) / 10
            zone = (est <= RaptorDance.NEAR) and "near" or ((est <= RaptorDance.MID) and "mid" or "far")
            targetY = RaptorDance.ZoneMarkY(zone, H, now)
        else
            -- 最后兜底：技能射程分区，游标摆区中间
            zone = RaptorDance.RangeZone()
            targetY = RaptorDance.ZoneMarkY(zone, H, now)
        end
    end

    -- 游标像素缓动（完全照 CyberMW：current += (target-current) * min(1, elapsed*18)）
    if targetY then
        local cur = RaptorDance.markY
        if cur == nil then cur = targetY end
        local dtE = RaptorDance.elapsed or 0.016
        cur = cur + (targetY - cur) * math.min(1, dtE * 18)
        if math.abs(targetY - cur) < 0.05 then cur = targetY end
        RaptorDance.markY = cur
        f.marker:ClearAllPoints()
        f.marker:SetPoint("TOPLEFT", f.barBg, "TOPLEFT", -2, -cur)
    else
        RaptorDance.markAt = now
    end

    -- 运行快照：每 2 秒一条，看条到底画没画出来、数值对不对
    if not RaptorDance.snapAt or (now - RaptorDance.snapAt) > 2 then
        RaptorDance.snapAt = now
        pcall(AlertDiag.Record, "RAPTOR", string.format(
            "snap alpha=%s text=%s markY=%s fill=%s dur=%s bracket=%s/%s pos=%s,%s spd=%s moving=%s est=%s",
            tostring(f:GetAlpha()),
            tostring(RaptorDance.markY),
            tostring(f.swingFill and f.swingFill:GetHeight()),
            tostring(RaptorDance.swingDur),
            tostring(RaptorDance.lastLo), tostring(RaptorDance.lastHi),
            tostring(RaptorDance.px), tostring(RaptorDance.py),
            tostring((select(2, RaptorDance.MoveInfo()))),
            tostring((select(1, RaptorDance.MoveInfo()))),
            tostring(RaptorDance.est)))
    end

    -- 取证：第一次拿到目标时把各接口的原始值记下来（作者读存档定位）
    if not RaptorDance.diagDone then
        RaptorDance.diagDone = true
        pcall(AlertDiag.Record, "RAPTOR", string.format(
            "diag dist=%s zone=%s uds=%s map=%s cid2=%s cid3=%s melee=%s ranged=%s",
            tostring(dist), tostring(zone),
            tostring(type(UnitDistanceSquared) == "function" and select(3, pcall(UnitDistanceSquared, "target")) or "noAPI"),
            tostring(RaptorDance.MapDistance()),
            tostring(type(CheckInteractDistance) == "function" and select(2, pcall(CheckInteractDistance, "target", 2)) or "noAPI"),
            tostring(type(CheckInteractDistance) == "function" and select(2, pcall(CheckInteractDistance, "target", 3)) or "noAPI"),
            tostring(type(IsSpellInRange) == "function" and select(2, pcall(IsSpellInRange, "猛禽一击", "target")) or "noAPI"),
            tostring(type(IsSpellInRange) == "function" and select(2, pcall(IsSpellInRange, "自动射击", "target")) or "noAPI")))
    end

    -- 平砍进度：来自原生 PLAYER_SWING（本服没有 SWING_DAMAGE，只能用这个）
    local dur = tonumber(RaptorDance.swingDur)
    local start = tonumber(RaptorDance.lastSwing) or 0
    local since = start > 0 and (now - start) or 999
    if dur and dur > 0.1 and since >= 0 and since <= dur then
        local p = since / dur
        f.swingFill:SetSize(3, math.max(0, p * (H - 2)))
    else
        -- 没有正在进行的挥砍：留空
        f.swingFill:SetSize(3, 0)
    end

    -- 平砍刚挥完且在近战范围 → 提示后退（猛禽舞：砍完就退出去打远程）
    local landedAt = RaptorDance.swingLandAt or 0
    if dist and dist <= RaptorDance.NEAR and landedAt > 0 and (now - landedAt) < 1.2 then
        f.hintText:SetText("后退！")
        f.hintText:SetTextColor(1, 0.85, 0.2)
    else
        f.hintText:SetText("")
    end
end

local hunterTicker = CreateFrame("Frame", nil, UIParent)
local hunterAcc = 0
hunterTicker:SetScript("OnUpdate", function(self, elapsed)
    hunterAcc = hunterAcc + elapsed
    if hunterAcc >= 0.5 then
        hunterAcc = 0
        if DB and DB.bossLootAnnounce and (GetTime() - (InstanceLoot.lastPoll or 0)) > 2 then
            InstanceLoot.lastPoll = GetTime()
            pcall(InstanceLoot.History)
        end
        if DB and (DB.trueshotAlert or DB.petAlert or DB.aspectAlert or DB.trackAlert
            or DB.priestBuffAlert or (alertLastList and #alertLastList > 0)) then
            local ok, err = pcall(UpdateHunterAlerts)
            AlertDiag.lastError = (not ok) and tostring(err) or nil
        end
    end
end)

---------------------------------------------------------------------------
-- 猎人：自动补充弹药 / 箭头
---------------------------------------------------------------------------

local AMMO_CLASS_PROJECTILE = 6
local AMMO_STACK_UNIT = 200

local function IsAmmoItem(itemID, name)
    if not itemID then return false end
    if ItemInstant(itemID) == AMMO_CLASS_PROJECTILE then return true end
    if name and (name:find("箭") or name:find("弹")) then return true end
    return false
end

local ammoPicker

local function BuildAmmoPicker()
    if ammoPicker then return ammoPicker end
    local ok, f = pcall(CreateFrame, "Frame", "AutoDeclineInviteAmmoPicker", UIParent, "BackdropTemplate")
    if not ok or not f then
        f = CreateFrame("Frame", "AutoDeclineInviteAmmoPicker", UIParent)
    end
    f:SetSize(300, 280)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetFrameLevel(50)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)

    -- 用和设置窗口同一个 PaintPanel，保证不透明
    PaintPanel(f)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
    title:SetText("选择弹药")
    title:SetTextColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3])

    local close = CreateFrame("Button", nil, f)
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -8)
    local cl = close:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    cl:SetAllPoints(close)
    cl:SetText("×")
    close:SetScript("OnClick", function() f:Hide() end)

    f.rows = {}
    ammoPicker = f
    return f
end

-- 客户端内的弹药 / 箭头清单（不依赖商人是否打开）
local AMMO_LIST = {
    -- 箭头
    { id = 2512,  name = "劣质箭",   icon = "Interface\\Icons\\INV_Ammo_Arrow_02" },
    { id = 2515,  name = "锋利的箭", icon = "Interface\\Icons\\INV_Ammo_Arrow_02" },
    { id = 3030,  name = "锐锋箭",   icon = "Interface\\Icons\\INV_Ammo_Arrow_02" },
    { id = 11285, name = "锯齿箭",   icon = "Interface\\Icons\\INV_Weapon_ShortBlade_25" },
    -- 子弹
    { id = 2516,  name = "轻弹丸",   icon = "Interface\\Icons\\INV_Ammo_Bullet_02" },
    { id = 2519,  name = "重弹丸",   icon = "Interface\\Icons\\INV_Ammo_Bullet_02" },
    { id = 3033,  name = "实心子弹", icon = "Interface\\Icons\\INV_Ammo_Bullet_02" },
    { id = 11284, name = "精准弹丸", icon = "Interface\\Icons\\INV_Ammo_Bullet_01" },
}

local function ShowAmmoPicker()
    local f = BuildAmmoPicker()

    local list, seen = {}, {}
    for _, e in ipairs(AMMO_LIST) do
        seen[e.id] = true
        list[#list + 1] = { id = e.id, name = e.name, icon = e.icon }
    end
    -- 商人在开时，把没收录的弹药也补进来
    if MerchantFrame and MerchantFrame:IsShown() then
        for i = 1, MerchantNumItems() do
            local id = MerchantItemID(i)
            local link = MerchantItemLink(i)
            local name = link and link:match("%[(.-)%]")
            if id and not seen[id] and IsAmmoItem(id, name) then
                seen[id] = true
                list[#list + 1] = { id = id, name = name or tostring(id) }
            end
        end
    end

    local menuFrame = _G.AutoDeclineInviteMenu
    f:ClearAllPoints()
    if menuFrame and menuFrame:IsShown() then
        f:SetPoint("LEFT", menuFrame, "RIGHT", 10, 0)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    end

    for _, row in ipairs(f.rows) do row:Hide() end
    for idx, info in ipairs(list) do
        local row = f.rows[idx]
        if not row then
            row = CreateFrame("Button", nil, f)
            row:SetSize(276, 24)
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(20, 20)
            row.icon:SetPoint("LEFT", row, "LEFT", 2, 0)
            row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.text:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
            row.bg = row:CreateTexture(nil, "BACKGROUND")
            row.bg:SetAllPoints(row)
            row.bg:SetTexture("Interface\\Buttons\\WHITE8X8")
            row.bg:SetVertexColor(1, 1, 1, 0.06)
            row:SetScript("OnEnter", function(self)
                self.bg:SetVertexColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3], 0.22)
            end)
            row:SetScript("OnLeave", function(self)
                self.bg:SetVertexColor(1, 1, 1, 0.06)
            end)
            f.rows[idx] = row
        end
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -36 - (idx - 1) * 26)

        local name = GetItemInfoSafe(info.id)
        row.text:SetText((name and name ~= "") and name or info.name)

        local icon = info.icon
        -- GetItemInfo 第 10 个返回值才是图标（第 11 个是卖价）
        local _, _, _, _, _, _, _, _, _, texture = GetItemInfoSafe(info.id)
        if type(texture) == "string" and texture ~= "" then
            icon = texture
        end
        row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")

        row:SetScript("OnClick", function()
            DB.ammoItemID = info.id
            DB.ammoName = info.name
            Print(string.format("已选择弹药：%s（ID %d）。", tostring(info.name), info.id))
            if menu and menu.UpdateAmmoDisplay then pcall(menu.UpdateAmmoDisplay) end
            f:Hide()
        end)
        row:Show()
    end
    f:Show()
end

local function ItemCountSafe(itemID)
    if not itemID then return 0 end
    if C_Item and type(C_Item.GetItemCount) == "function" then
        local ok, n = pcall(C_Item.GetItemCount, itemID, false)
        if ok and n and n > 0 then return n end
    end
    if type(GetItemCount) == "function" then
        local n = GetItemCount(itemID, false)
        if n and n > 0 then return n end
    end
    return 0
end

local function CountAmmoInBags(itemID, itemName)
    local total = 0
    local maxBag = (type(NUM_BAG_SLOTS) == "number" and NUM_BAG_SLOTS) or 4
    for bag = 0, maxBag do
        local slots = (GetContainerNumSlots and GetContainerNumSlots(bag)) or 0
        for slot = 1, slots do
            local link = GetContainerItemLink and GetContainerItemLink(bag, slot)
            if link then
                local id = tonumber(link:match("item:(%d+)"))
                local name = link:match("%[(.-)%]")
                if (itemID and id == itemID) or (itemName and name == itemName) then
                    local _, count = GetContainerItemInfo(bag, slot)
                    total = total + (tonumber(count) or 1)
                end
            end
        end
    end
    if total == 0 then total = ItemCountSafe(itemID) end
    return total
end

-- 商人接口：优先 C_MerchantFrame，退回全局函数
local function MerchantNumItems()
    if C_MerchantFrame and type(C_MerchantFrame.GetNumItems) == "function" then
        local ok, n = pcall(C_MerchantFrame.GetNumItems)
        if ok and n then return n end
    end
    if type(GetMerchantNumItems) == "function" then
        return GetMerchantNumItems() or 0
    end
    return 0
end

local function MerchantItemLink(i)
    if C_MerchantFrame and type(C_MerchantFrame.GetItemLink) == "function" then
        local ok, link = pcall(C_MerchantFrame.GetItemLink, i)
        if ok and link then return link end
    end
    if type(GetMerchantItemLink) == "function" then
        return GetMerchantItemLink(i)
    end
end

local function MerchantItemID(i)
    if type(GetMerchantItemID) == "function" then
        local id = GetMerchantItemID(i)
        if id then return id end
    end
    local link = MerchantItemLink(i)
    return link and tonumber(link:match("item:(%d+)"))
end

local function MerchantStackSize(i, itemID)
    -- 1) C_MerchantFrame 的表格
    if C_MerchantFrame and type(C_MerchantFrame.GetItemInfo) == "function" then
        local ok, info = pcall(C_MerchantFrame.GetItemInfo, i)
        if ok and type(info) == "table" then
            local n = info.stackCount or info.numInStack or info.quantity or info.stackSize
            if tonumber(n) and tonumber(n) > 0 then return tonumber(n) end
        end
    end
    -- 2) 全局接口
    if type(GetMerchantItemInfo) == "function" then
        local ok, _, _, _, n = pcall(GetMerchantItemInfo, i)
        if ok and tonumber(n) and tonumber(n) > 0 then return tonumber(n) end
    end
    -- 3) 物品最大堆叠
    if itemID then
        local _, _, _, _, _, _, _, maxStack = GetItemInfoSafe(itemID)
        if tonumber(maxStack) and tonumber(maxStack) > 1 then return tonumber(maxStack) end
    end
    return 1
end

local function FindAmmoMerchantSlot(itemID, itemName)
    for i = 1, MerchantNumItems() do
        local id = MerchantItemID(i)
        local link = MerchantItemLink(i)
        local name = link and link:match("%[(.-)%]")
        if (itemID and id == itemID) or (itemName and name == itemName) then
            return i, MerchantStackSize(i, id)
        end
    end
    return nil, nil
end

local function AmmoTarget()
    local stacks = math.max(0, math.floor(tonumber(DB and DB.ammoStacks) or 0))
    return stacks * AMMO_STACK_UNIT, stacks
end

local function AutoRestockAmmo()
    if not (DB and DB.ammoAuto and DB.ammoItemID) then return end
    -- 只有猎人角色才自动补弹药
    local _, class = UnitClass("player")
    if class ~= "HUNTER" then return end
    local target = AmmoTarget()
    if target <= 0 then return end   -- 组数为 0 表示不自动补货
    local okCount, have = pcall(CountAmmoInBags, DB.ammoItemID, DB.ammoName)
    if not okCount then have = 0 end
    if have >= target then
        Print(string.format("弹药已充足：%d / %d，不补货。", have, target))
        return
    end
    local slot, stack = FindAmmoMerchantSlot(DB.ammoItemID, DB.ammoName)
    if not slot then
        Print(string.format("当前商人不出售 %s，本次不自动补充。", tostring(DB.ammoName or DB.ammoItemID)))
        return
    end
    local stackN = math.max(1, tonumber(stack) or 1)
    local itemID, itemName = DB.ammoItemID, DB.ammoName
    local bought = 0
    local steps = 0

    -- 按“已买数量”记账，避免背包计数滞后导致重复购买（多买）
    local function Step()
        steps = steps + 1
        if steps > 80 then
            Print("自动补充弹药：达到最大尝试次数，已停止。")
            return
        end
        local okN, now = pcall(CountAmmoInBags, itemID, itemName)
        now = okN and now or 0
        local projected = math.max(now, have + bought)
        if projected >= target then
            Print(string.format("自动补充弹药完成：%d / %d。", projected, target))
            if menu and menu.UpdateAmmoDisplay then pcall(menu.UpdateAmmoDisplay) end
            return
        end
        local need = target - projected
        local qty = math.min(stackN, need)
        if qty < 1 then qty = 1 end
        local okBuy, err = pcall(BuyMerchantItem, slot, qty)
        if not okBuy then
            Print("自动补充弹药失败：" .. tostring(err))
            return
        end
        bought = bought + qty
        if menu and menu.UpdateAmmoDisplay then pcall(menu.UpdateAmmoDisplay) end
        if C_Timer and type(C_Timer.After) == "function" then
            C_Timer.After(0.5, Step)
        end
    end
    Print(string.format("开始补充弹药：%d → %d。", have, target))
    Step()
end

-- 圣骑士施法材料
local PALA_REAGENTS = {
    { id = 21177, name = "王者印记", key = "palaKingsCount" },
    { id = 17033, name = "神圣符印", key = "palaDivinityCount" },
}

local function RestockReagent(itemID, itemName, target)
    target = math.max(0, math.floor(tonumber(target) or 0))
    if target <= 0 then return end
    local have = CountAmmoInBags(itemID, itemName)
    if have >= target then return end
    local slot = FindAmmoMerchantSlot(itemID, itemName)
    if not slot then
        Print(string.format("当前商人不出售 %s，无法补充。", tostring(itemName)))
        return
    end
    local qty = target - have
    local ok, err = pcall(BuyMerchantItem, slot, qty)
    if ok then
        Print(string.format("%s 补充：%d → %d。", tostring(itemName), have, target))
    else
        Print(string.format("%s 补充失败：%s", tostring(itemName), tostring(err)))
    end
end

local MAGE_REAGENTS = {
    { id = 17031, name = "传送符文", key = "mageTeleportCount" },
    { id = 17032, name = "传送门符文", key = "magePortalCount" },
    { id = 17020, name = "魔粉", key = "magePowderCount" },
}

local function RestockMageReagents()
    if not (DB and DB.mageAuto) then return end
    local _, class = UnitClass("player")
    if class ~= "MAGE" then return end
    for _, r in ipairs(MAGE_REAGENTS) do
        pcall(RestockReagent, r.id, r.name, DB[r.key])
    end
end

local function RestockPaladinReagents()
    if not (DB and DB.palaAuto) then return end
    local _, class = UnitClass("player")
    if class ~= "PALADIN" then return end
    for _, r in ipairs(PALA_REAGENTS) do
        local target = DB[r.key]
        pcall(RestockReagent, r.id, r.name, target)
    end
end

---------------------------------------------------------------------------
-- 声望经验条
---------------------------------------------------------------------------

local function FromFactionData(d)
    if type(d) ~= "table" or not d.name then return nil end
    return d.name, d.reaction, d.currentReactionThreshold, d.nextReactionThreshold, d.currentStanding
end

GetWatchedFaction = function()
    -- 这个客户端没有全局 GetWatchedFactionInfo，必须判空后再调用
    if type(GetWatchedFactionInfo) == "function" then
        local ok, name, reaction, min, max, value = pcall(GetWatchedFactionInfo)
        if ok and name then return name, reaction, min, max, value end
    end
    local name, reaction, min, max, value

    if C_Reputation then
        if type(C_Reputation.GetWatchedFactionData) == "function" then
            local ok, d = pcall(C_Reputation.GetWatchedFactionData)
            if ok and type(d) == "table" and d.name then
                return FromFactionData(d)
            end
        end
        -- 扫描所有阵营，找 isWatched 的那一个
        if type(C_Reputation.GetNumFactions) == "function"
            and type(C_Reputation.GetFactionDataByIndex) == "function" then
            local okN, n = pcall(C_Reputation.GetNumFactions)
            if okN and tonumber(n) then
                for i = 1, tonumber(n) do
                    local okD, d = pcall(C_Reputation.GetFactionDataByIndex, i)
                    if okD and type(d) == "table" and d.isWatched and not d.isHeader then
                        return FromFactionData(d)
                    end
                end
            end
        end
    end

    -- 旧接口兜底：GetNumFactions / GetFactionInfo 的第 4 个返回值是“是否追踪”
    if type(GetNumFactions) == "function" and type(GetFactionInfo) == "function" then
        local okN, n = pcall(GetNumFactions)
        if okN and tonumber(n) then
            for i = 1, tonumber(n) do
                local okF, fname, freaction, fmin, fmax, fvalue, _, _, isHeader, _, _, isWatched = pcall(GetFactionInfo, i)
                if okF and fname and isWatched and not isHeader then
                    return fname, freaction, fmin, fmax, fvalue
                end
            end
        end
    end
    return nil
end

RepStandingLabel = function(reaction)
    local label = _G and _G["FACTION_STANDING_LABEL" .. tostring(reaction or 0)]
    if type(label) == "string" then return label end
    local map = { " hated", " hostile", " unfriendly", "neutral", "friendly", "honored", "revered", "exalted" }
    return map[reaction] or "未知"
end

local function CreateRepBar()
    if repBar then return repBar end
    local f = CreateFrame("Button", "AutoDeclineInviteRepBar", UIParent)
    f:SetSize(260, 12)
    -- 图层放到最低（世界之上、所有 UI 之下）
    f:SetFrameStrata("BACKGROUND")
    f:SetFrameLevel(0)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForClicks("RightButtonUp")

    -- 先给一个临时位置（屏幕下方中间）；真正的“默认位置”由 UpdateRepBar 计算后写进存档。
    -- 这里不套缓存坐标：缓存坐标和按钮锚点可能不一致（会导致加载时先出现在旧位置再跳过去）
    f:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 120)
    f:SetWidth(400)

    -- 描边宽度 = 1 个物理像素。
    -- 写死 1 个 UI 单位时（UI 缩放 0.711 → 只有 0.71 物理像素），这条线会跨在两个像素行上，
    -- 上下各染一半，看起来就是“2 像素的粗边”，而且上下不对称（谁先落在像素边界谁显粗）。
    -- 用 1/GetEffectiveScale() 换算成整数像素后只占 1 行；再把 alpha 降到 0.55，避免纯黑显得压。
    local uiScale = (f.GetEffectiveScale and f:GetEffectiveScale()) or 1
    if uiScale <= 0 then uiScale = 1 end
    local px = 1 / uiScale

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(f)
    bg:SetTexture("Interface\\Buttons\\WHITE8X8")
    bg:SetVertexColor(0.05, 0.06, 0.08, 0.30)   -- 背景 30% 透明

    repBarFill = f:CreateTexture(nil, "ARTWORK")
    repBarFill:SetPoint("TOPLEFT", f, "TOPLEFT", px, -px)
    repBarFill:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", px, px)
    repBarFill:SetWidth(1)
    repBarFill:SetTexture("Interface\\Buttons\\WHITE8X8")
    repBarFill:SetVertexColor(0.6, 0.6, 0.6, 1)

    local function Edge()
        local t = f:CreateTexture(nil, "BORDER")
        t:SetTexture("Interface\\Buttons\\WHITE8X8")
        t:SetVertexColor(0, 0, 0, 0.60)   -- 半透明黑：1 物理像素也不会显粗
        return t
    end
    local eT = Edge() eT:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0) eT:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0) eT:SetHeight(px)
    local eB = Edge() eB:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0) eB:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0) eB:SetHeight(px)
    local eL = Edge() eL:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0) eL:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0) eL:SetWidth(px)
    local eR = Edge() eR:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0) eR:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0) eR:SetWidth(px)

    repBarText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    repBarText:SetPoint("CENTER", f, "CENTER", 0, 0)
    repBarText:SetTextColor(1, 1, 1)

    f:SetScript("OnClick", function(self, button)
        if button ~= "RightButton" then return end

        local opened = false
        local tokens = { "Reputation", "ReputationFrame", "TokenFrame" }
        for _, token in ipairs(tokens) do
            if type(ToggleCharacter) == "function" then
                pcall(ToggleCharacter, token)
                if ReputationFrame and ReputationFrame:IsShown() then
                    opened = true
                    break
                end
            end
        end

        if not opened and ReputationFrame then
            if ReputationFrame:IsShown() then
                if type(HideUIPanel) == "function" then pcall(HideUIPanel, ReputationFrame) end
            elseif type(ShowUIPanel) == "function" then
                pcall(ShowUIPanel, ReputationFrame)
            else
                pcall(ReputationFrame.Show, ReputationFrame)
            end
            opened = ReputationFrame:IsShown()
        end

        if not opened then
            Print(string.format("打不开声望面板（ReputationFrame=%s, ToggleCharacter=%s）",
                tostring(ReputationFrame ~= nil), tostring(type(ToggleCharacter) == "function")))
        end
    end)

    f:SetScript("OnEnter", function(self)
        local name, reaction, min, max, value = GetWatchedFaction()
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        if name then
            GameTooltip:AddLine(tostring(name), 1, 1, 1)
            GameTooltip:AddLine("状态：" .. RepStandingLabel(reaction), 0.8, 0.9, 1)
            GameTooltip:AddLine(string.format("进度：%d / %d", value - min, max - min), 0.8, 0.9, 1)
            if max > value then
                GameTooltip:AddLine(string.format("距离下一级还需 %d", max - value), 0.7, 0.8, 0.9)
            end
        else
            GameTooltip:AddLine("没有正在追踪的声望", 0.8, 0.8, 0.8)
        end
        GameTooltip:AddLine("右键打开声望面板", 0.5, 0.8, 0.7)
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    repBar = f
    return f
end

-- 从缓存恢复锚点：① 上次的左右按钮名还在 → 直接贴按钮；② 否则用绝对坐标兜底
-- 第三条动作条的实际长度与最左按钮（按屏幕坐标计算，避免容器宽度为 0）
local boundsCache = { t = 0, left = nil, right = nil }

local function ActionBar3Bounds()
    local now = GetTime()
    if boundsCache.left and boundsCache.right and (now - boundsCache.t) < 3 then
        return boundsCache.left, boundsCache.right
    end
    local bar = _G and _G["EABBar_Bar3"]
    local minL, maxR, leftBtn, rightBtn, count = nil, nil, nil, nil, 0

    local function consider(b)
        if not (b and b.GetLeft and b.GetRight) then return end
        local l, r = b:GetLeft(), b:GetRight()
        if l and r and r > l and (r - l) > 10 then
            count = count + 1
            if not minL or l < minL then minL = l; leftBtn = b end
            if not maxR or r > maxR then maxR = r; rightBtn = b end
        end
    end

    local function underBar(f)
        local p = f
        for _ = 1, 8 do
            if not p then return false end
            if p == bar then return true end
            p = p.GetParent and p:GetParent() or nil
        end
        return false
    end

    -- 只用“属于第三条动作条”的按钮，避免把别的动作条也算进来
    if bar then
        for i = 1, 96 do
            local b = _G and _G["EABButton" .. i]
            if b and underBar(b) then consider(b) end
        end
    end

    -- 不够 8 个再退一步用暴雪按钮
    if count < 8 then
        count, minL, maxR, leftBtn, rightBtn = 0, nil, nil, nil, nil
        for i = 1, 12 do consider(_G and _G["MultiBarBottomRightButton" .. i]) end
    end

    if leftBtn and rightBtn then
        _G._ADI_RepDebug = string.format("L=%.0f R=%.0f 跨度=%.0f 个数=%d 左=%s 右=%s",
            minL or 0, maxR or 0, (maxR or 0) - (minL or 0), count,
            tostring(leftBtn.GetName and leftBtn:GetName() or "?"),
            tostring(rightBtn.GetName and rightBtn:GetName() or "?"))
        boundsCache.t, boundsCache.left, boundsCache.right = now, leftBtn, rightBtn
        return leftBtn, rightBtn
    end
    _G._ADI_RepDebug = "未找到动作条按钮"
    return nil, nil
end

local lastRepUpdate = 0
local repRetryCount = 0
local function UpdateRepBar(force)
    if not force then
        local now = GetTime()
        if now - lastRepUpdate < 0.3 then return end
        lastRepUpdate = now
    end
    if not (DB and DB.repBar) then
        if repBar then repBar:Hide() end
        return
    end
    CreateRepBar()

    -- 定位优先级：① 缓存里的动作条按钮 → ② 扫描动作条 → ③ 缓存坐标兜底（并重试锁定）
    if repBar then
        local fixed = DB and DB.repBarFixed
        local locked, rightBtn = false, nil

        -- ① 缓存里有左右按钮名 → 直接贴按钮，登录瞬间就正确，不用扫描
        if type(fixed) == "table" and fixed.left and fixed.right and _G then
            local lf, rf = _G[fixed.left], _G[fixed.right]
            if lf and rf and lf.GetTopLeft and rf.GetTopRight then
                repBar:ClearAllPoints()
                repBar:SetPoint("BOTTOMLEFT", lf, "TOPLEFT", 0, 1)
                repBar:SetPoint("BOTTOMRIGHT", rf, "TOPRIGHT", 0, 1)
                repBar.anchorFrame = lf
                locked = true
            end
        end

        -- ② 缓存失效 → 扫描第三条动作条
        if not locked then
            local leftBtn, rightBtnScan = ActionBar3Bounds()
            if leftBtn and rightBtnScan then
                repBar:ClearAllPoints()
                -- 左右两点分别锚到最左/最右按钮：长度自动等于动作条跨度，无需换算
                repBar:SetPoint("BOTTOMLEFT", leftBtn, "TOPLEFT", 0, 1)
                repBar:SetPoint("BOTTOMRIGHT", rightBtnScan, "TOPRIGHT", 0, 1)
                repBar.anchorFrame = leftBtn
                rightBtn = rightBtnScan
                locked = true
            end
        end

        if locked then
            repRetryCount = 0
            repBar.adiWaitAnchor = false
            -- 记录锚点按钮名 + 绝对位置/长度，下次登录零扫描恢复
            if DB then
                local fixedData = DB.repBarFixed or {}
                -- 锁上之后再补一次保存（登录早期 UIParent 坐标可能还没就绪）
                if not (fixedData.x and fixedData.y and fixedData.w) and type(C_Timer) == "table"
                    and type(C_Timer.After) == "function" then
                    C_Timer.After(2, function()
                        if DB and DB.repBar then pcall(UpdateRepBar, true) end
                    end)
                end
                if repBar.anchorFrame and repBar.anchorFrame.GetName then
                    fixedData.left = repBar.anchorFrame:GetName() or fixedData.left
                end
                if rightBtn and rightBtn.GetName then
                    fixedData.right = rightBtn:GetName() or fixedData.right
                end
                -- 有按钮锚点就别再留旧的绝对坐标（否则诊断里会看到对不上的旧值）
                fixedData.x, fixedData.y, fixedData.w = nil, nil, nil
                -- 只有在“刚扫描到动作条按钮”时才记录绝对坐标，避免把旧宽度/旧位置写进缓存
                if rightBtn then
                    local sc = (UIParent and UIParent:GetEffectiveScale()) or 1
                    if not repBar:IsShown() then repBar:Show() end
                    local l, b, r = repBar:GetLeft(), repBar:GetBottom(), repBar:GetRight()
                    local ul, ub = UIParent:GetLeft() or 0, UIParent:GetBottom() or 0
                    if l and b and r and sc > 0 then
                        fixedData.x = (l - ul) / sc
                        fixedData.y = (b - ub) / sc
                        fixedData.w = (r - l) / sc
                    end
                end
                DB.repBarFixed = fixedData
            end
        else
            -- ③ 动作条还没加载好：保持当前位置（CreateRepBar 已经按缓存摆过），继续重试；
            --    绝不跳头像框 —— 缓存里的位置就是“默认位置”，只是还没法锚到按钮
            -- 还没锚到动作条：先隐藏（避免“先出现在旧位置再跳”），重试到锚上再显示
            repBar.adiWaitAnchor = true
            if repRetryCount > 40 then
                local hasCoords = type(fixed) == "table" and fixed.x and fixed.y and fixed.w
                if hasCoords then
                    repBar:ClearAllPoints()
                    repBar:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", fixed.x, fixed.y)
                    repBar:SetWidth(fixed.w)
                end
                repBar:Show()
            else
                repBar:Hide()
            end
            repRetryCount = repRetryCount + 1
            if repRetryCount <= 40 and type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                C_Timer.After(0.5, function()
                    if DB and DB.repBar then pcall(UpdateRepBar, true) end
                end)
            end
        end
    end

    local name, reaction, min, max, value = GetWatchedFaction()
    -- 没锚到动作条时保持隐藏；登录后前 3 秒也隐藏（等动作条自己定位完），避免看到“跳动”
    local holding = DB and DB.repBarHoldUntil and GetTime() < DB.repBarHoldUntil
    if repBar.adiWaitAnchor or holding then repBar:Hide() else repBar:Show() end
    if not name then
        -- 没有追踪声望时也显示一条，提示去声望面板选择追踪
        repBarFill:SetWidth(1)
        repBarFill:SetVertexColor(0.35, 0.35, 0.4, 1)
        repBarText:SetText("未追踪声望（右键打开声望面板勾选“追踪”）")
        return
    end
    local span = math.max(1, max - min)
    local elapsed = math.max(0, math.min(span, value - min))
    local width = repBar:GetWidth() - 2
    repBarFill:SetWidth(math.max(1, width * elapsed / span))
    local c = FACTION_BAR_COLORS and FACTION_BAR_COLORS[reaction]
    if c then
        repBarFill:SetVertexColor(c.r, c.g, c.b, 1)
    else
        repBarFill:SetVertexColor(0.6, 0.6, 0.6, 1)
    end
    repBarText:SetText(string.format("%s · %s  %d / %d", tostring(name),
        RepStandingLabel(reaction), elapsed, span))
end

local GatherAlert = (function()
    -- 注意：WoW 的主 chunk 最多只能有 200 个 local，整个模块包在这个函数里，
    --      对外只留 GatherAlert 一个 local；以后加功能请往这个函数里面加。
    ---------------------------------------------------------------------------
    -- 采集提醒：靠近采矿 / 采药刷新点时，在任务追踪框上方闪红字「发现采集点！」
    --   这台客户端的小地图 tooltip 读不到采集点文字（实测 196/196 个格子都没有文本行），
    --   所以不用「扫小地图 tooltip」那套，改成「内置刷新点 + 世界距离」判定：
    --   · GatherNodes.lua 内置本服真实刷新点（GatherMate2_Data/forever 分支，
    --     草药 46 张图 10663 点、矿石 42 张图 5661 点）
    --   · 只认采矿 / 采药两类节点；从拾取位置「学习」的逻辑已停用（避免把尸体掉落也当节点）
    --   · 与最近刷新点的距离 ≤ 小地图半径时提示；战斗中不扫描也不显示
    ---------------------------------------------------------------------------
    local ALERT_TEXT = "发现采集点！"
    local ALERT_RANGE = 50       -- 触发距离（码）：进入这个范围才提示
    local ALERT_FONT_SIZE = 40   -- 提醒字号
    local ALERT_ANCHOR_Y = -8   -- 提醒相对任务追踪框顶部的位置，负数=更靠下
    local TICK = 0.25          -- 每 0.25 秒算一次
    local FALLBACK_RANGE = 40  -- 拿不到小地图半径时的兜底半径（码）

    -- 草药 / 矿石名字：用来判断「刚采到的是不是采集物」（边采边学）
    local NODE_WORDS = { "草药", "矿脉", "矿石", "矿点", "矿物" }
    local NODE_NAMES = {
        -- 草药（经典旧世）
        "宁神花", "银叶草", "地根草", "魔皇草", "石南草", "跌打草", "荆棘藻",
        "皇血草", "野钢花", "墓地苔", "活根草", "枯叶草", "金棘草", "卡德加的胡须",
        "冬刺草", "火焰花", "紫莲花", "阿尔萨斯之泪", "太阳草", "盲目草", "幽灵菇",
        "格罗姆之血", "黄金参", "山鼠草", "瘟疫花", "梦叶草", "冰盖草", "黑莲花",
        -- 草药（TBC / WLK）
        "魔草", "梦露花", "泰罗果", "虚空花", "邪雾草", "法力蓟", "烈焰菇", "远古苔",
        "金苜蓿", "虎耳草", "塔兰德拉的玫瑰", "冰棘草", "巫妖花", "枯荨麻",
        -- 矿石
        "铜矿", "锡矿", "铁矿", "银矿", "金矿", "秘银矿", "真银矿", "黑铁矿",
        "瑟银矿", "魔铁矿", "精金矿", "氪金矿", "钴矿", "萨隆邪铁矿", "泰坦矿",
        -- 英文兜底
        "Peacebloom", "Silverleaf", "Earthroot", "Mageroyal", "Briarthorn",
        "Stranglekelp", "Bruiseweed", "Kingsblood", "Wild Steelbloom", "Grave Moss",
        "Liferoot", "Fadeleaf", "Goldthorn", "Wintersbite", "Firebloom", "Sungrass",
        "Blindweed", "Gromsblood", "Golden Sansam", "Mountain Silversage",
        "Plaguebloom", "Dreamfoil", "Icecap", "Black Lotus",
        "Copper Vein", "Tin Vein", "Iron Deposit", "Mithril Deposit",
        "Truesilver Deposit", "Dark Iron Deposit", "Thorium Vein",
        "Fel Iron Deposit", "Adamantite Deposit", "Khorium Vein",
        "Cobalt Deposit", "Saronite Deposit", "Titanium Vein",
    }

    local function IsGatherName(text)
        if type(text) ~= "string" or text == "" then return false end
        for i = 1, #NODE_WORDS do
            if text:find(NODE_WORDS[i], 1, true) then return true end
        end
        for i = 1, #NODE_NAMES do
            if text:find(NODE_NAMES[i], 1, true) then return true end
        end
        return false
    end

    ------------------------------------------------------------------
    -- 节点数据：内置表 + 自己学的点
    ------------------------------------------------------------------
    local builtinCache = { herb = {}, mine = {} }
    local verifiedCache = {}

    ------------------------------------------------------------------
    -- 地图坐标
    ------------------------------------------------------------------
    local function CurrentMapID()
        if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
            local ok, id = pcall(C_Map.GetBestMapForUnit, "player")
            if ok and id then return id end
        end
        return nil
    end

    local function PlayerPos(mapID)
        if not mapID then return nil end
        if not (C_Map and type(C_Map.GetPlayerMapPosition) == "function") then return nil end
        local ok, a, b = pcall(C_Map.GetPlayerMapPosition, mapID, "player")
        if not ok then return nil end
        local x, y
        if type(a) == "table" and a.GetXY then
            x, y = a:GetXY()
        elseif type(a) == "number" then
            x, y = a, b
        end
        if not x or not y then return nil end
        if x == 0 and y == 0 then return nil end
        return x, y
    end

    -- 整张图（0~1 归一化坐标）大约是多少码，用来把半径换算成归一化距离
    local function YardsPerUnit(mapID)
        local cache = DB and DB.mapScale
        if type(cache) ~= "table" then
            cache = {}
            if DB then DB.mapScale = cache end
        end
        local cached = cache[mapID]
        if cached then return cached end
        local scale, source = 3000, "fallback"
        if C_Map and type(C_Map.GetWorldPosFromMapPos) == "function" and type(CreateVector2D) == "function" then
            local function world(x, y)
                local ok, _, pos = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(x, y))
                if not ok or type(pos) ~= "table" or not pos.GetXY then return nil end
                local wx, wy = pos:GetXY()
                if not wx or not wy then return nil end
                return wx, wy
            end
            local ax, ay = world(0.4, 0.5)
            local bx, by = world(0.6, 0.5)
            local cx, cy = world(0.5, 0.4)
            local dx, dy = world(0.5, 0.6)
            local hd = (ax and bx) and math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2) / 0.2 or nil
            local vd = (cx and dx) and math.sqrt((dx - cx) ^ 2 + (dy - cy) ^ 2) / 0.2 or nil
            local d
            if hd and vd and hd > 0 and vd > 0 then
                d = (hd + vd) / 2
            elseif hd and hd > 0 then
                d = hd
            elseif vd and vd > 0 then
                d = vd
            end
            -- 合理性校验：整张图 500 ~ 12000 码都算正常
            if d and d > 500 and d < 12000 then
                scale, source = d, "world"
            end
        end
        if DB then DB.mapScale = cache; cache[mapID] = scale end
        scaleSource[mapID] = source
        return scale
    end

    local function ViewRadius()
        if C_Minimap and type(C_Minimap.GetViewRadius) == "function" then
            local ok, r = pcall(C_Minimap.GetViewRadius)
            r = ok and tonumber(r)
            if r and r > 0 then return r end
        end
        return FALLBACK_RANGE
    end

    ------------------------------------------------------------------
    -- 采集追踪 / BUFF：寻找草药、寻找矿物
    ------------------------------------------------------------------
    local HERB_TRACKING, MINE_TRACKING = 2383, 2580

    local function HasSpellAura(spellID)
        if C_UnitAuras and type(C_UnitAuras.GetPlayerAuraBySpellID) == "function" then
            local ok, aura = pcall(C_UnitAuras.GetPlayerAuraBySpellID, spellID)
            if ok and aura then return true end
        end
        if AuraUtil and type(AuraUtil.FindAuraBySpellID) == "function" then
            local ok, _, _, _, _, _, _, _, _, _, auraSpellID =
                pcall(AuraUtil.FindAuraBySpellID, spellID, "player", "HELPFUL")
            if ok and auraSpellID then return true end
        end
        if type(UnitAura) == "function" then
            for i = 1, 40 do
                local name, _, _, _, _, _, _, _, _, id = UnitAura("player", i, "HELPFUL")
                if not name then break end
                if id == spellID then return true end
            end
        end
        return false
    end

    local trackCache = { at = 0, herb = false, mine = false }
    local function TrackingActive()
        local now = GetTime()
        if now - trackCache.at < 1 then
            return trackCache.herb, trackCache.mine
        end
        local herb, mine = false, false
        if C_Minimap and type(C_Minimap.GetNumTrackingTypes) == "function"
            and type(C_Minimap.GetTrackingInfo) == "function" then
            local ok, num = pcall(C_Minimap.GetNumTrackingTypes)
            num = (ok and tonumber(num)) or 0
            for i = 1, num do
                local okInfo, info = pcall(C_Minimap.GetTrackingInfo, i)
                if okInfo and type(info) == "table" and info.active then
                    local spellID = tonumber(info.spellID)
                    local name = tostring(info.name or "")
                    local texture = tostring(info.texture or "")
                    if spellID == HERB_TRACKING or name:find("草药", 1, true) or texture:find("Herbs", 1, true) then
                        herb = true
                    end
                    if spellID == MINE_TRACKING or name:find("矿物", 1, true) or texture:find("Minerals", 1, true) then
                        mine = true
                    end
                end
            end
        end
        -- 兜底：有的客户端把追踪显示成 BUFF
        if not herb and HasSpellAura(HERB_TRACKING) then herb = true end
        if not mine and HasSpellAura(MINE_TRACKING) then mine = true end
        trackCache.at, trackCache.herb, trackCache.mine = now, herb, mine
        return herb, mine
    end

    ------------------------------------------------------------------
    -- 专业
    ------------------------------------------------------------------
    local function KnowsSpellID(spellID)
        if C_Spell and type(C_Spell.IsSpellKnown) == "function" then
            local ok, known = pcall(C_Spell.IsSpellKnown, spellID)
            if ok and known then return true end
        end
        if type(IsSpellKnown) == "function" then
            local ok, known = pcall(IsSpellKnown, spellID)
            if ok and known then return true end
        end
        return false
    end

    local profCache = { at = 0, herb = false, mine = false }
    local function HasProfession()
        local now = GetTime()
        if now - profCache.at < 5 then
            return profCache.herb, profCache.mine
        end
        local herb, mine = false, false
        if type(GetProfessions) == "function" and type(GetProfessionInfo) == "function" then
            local okProf, p1, p2, p3, p4, p5, p6 = pcall(GetProfessions)
            if okProf then
                for i = 1, 6 do
                    local index = select(i, p1, p2, p3, p4, p5, p6)
                    if index then
                        local okInfo, _, _, _, _, _, _, skillLine = pcall(GetProfessionInfo, index)
                        if okInfo and skillLine then
                            if skillLine == 182 then herb = true end
                            if skillLine == 186 then mine = true end
                        end
                    end
                end
            end
        end
        if not herb and KnowsSpellID(2366) then herb = true end
        if not mine and KnowsSpellID(2575) then mine = true end
        profCache.at, profCache.herb, profCache.mine = now, herb, mine
        return herb, mine
    end

    ------------------------------------------------------------------
    -- 提醒框
    ------------------------------------------------------------------
    local alertFrame
    local testUntil = 0
    local nearest          -- 诊断：最近节点距离（码）
    local closeMap, closeX, closeY, closeSince -- 空点检测：在一个点上待了多久还没采到
    local suppressed = {}  -- 刚采掉的点：{map=, x=, y=, until_=}，站在原地不重复提醒

    local function SuppressPoint(mapID, x, y, seconds)
        suppressed[#suppressed + 1] = { map = mapID, x = x, y = y, until_ = GetTime() + (seconds or 90) }
    end

    local function IsSuppressed(mapID, x, y)
        local now = GetTime()
        for i = #suppressed, 1, -1 do
            local s = suppressed[i]
            if now > s.until_ then
                table.remove(suppressed, i)
            elseif s.map == mapID and math.abs(s.x - x) < 0.006 and math.abs(s.y - y) < 0.006 then
                return true
            end
        end
        return false
    end

    local function CreateAlert()
        if alertFrame then return alertFrame end
        local f = CreateFrame("Frame", "AutoDeclineInviteGatherAlert", UIParent)
        f:SetSize(700, 90)
        f:SetFrameStrata("HIGH")
        f:SetClampedToScreen(true)
        f:EnableMouse(false)
        f:Hide()

        local text = f:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
        text:SetPoint("BOTTOM", f, "BOTTOM", 0, 0)
        text:SetText(ALERT_TEXT)
        text:SetTextColor(1, 0.08, 0.08)
        text:SetShadowColor(0, 0, 0, 1)
        text:SetShadowOffset(2, -2)
        -- 字号固定 40
        local font, _, flags = text:GetFont()
        if font then
            text:SetFont(font, ALERT_FONT_SIZE, flags)
        end
        f.text = text

        local blink = 0
        f:SetScript("OnUpdate", function(_, elapsed)
            blink = blink + (elapsed or 0)
            local wave = 0.5 + 0.5 * math.sin(blink * 8)
            text:SetAlpha(0.30 + 0.70 * wave)
        end)

        alertFrame = f
        return f
    end

    local function AnchorAlert(f)
        f:ClearAllPoints()
        local tracker = _G.ObjectiveTrackerFrame
        if tracker and tracker:IsShown() and tracker:GetTop() then
            f:SetPoint("BOTTOM", tracker, "TOP", 0, ALERT_ANCHOR_Y)
            return
        end
        -- 没开任务追踪时退到屏幕中上
        f:SetPoint("TOP", UIParent, "TOP", 0, -178)
    end

    local function HideAlert()
        if GetTime() < testUntil then return end
        if alertFrame then alertFrame:Hide() end
    end

    local function ShowAlert()
        CreateAlert()
        AnchorAlert(alertFrame)
        if not alertFrame:IsShown() then alertFrame:Show() end
    end

    ------------------------------------------------------------------
    -- 判定：靠近刷新点就提示
    ------------------------------------------------------------------
    local function Tick()
        if not (DB and DB.gatherAlert) then return end
        if type(InCombatLockdown) == "function" and InCombatLockdown() then
            HideAlert()
            return
        end
        if type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player") then
            HideAlert()
            return
        end
        local herbProf, mineProf = HasProfession()
        if not (herbProf or mineProf) then
            HideAlert()
            return
        end
        -- 只有开着对应的采集追踪（寻找草药 / 寻找矿物）才提醒
        local herbTrack, mineTrack = TrackingActive()
        local scanHerb = herbProf and herbTrack
        local scanMine = mineProf and mineTrack
        if not (scanHerb or scanMine) then
            HideAlert()
            return
        end
        local mapID = CurrentMapID()
        local x, y = PlayerPos(mapID)
        if not x then
            HideAlert()
            return
        end

        local radius = ALERT_RANGE
        local scale = YardsPerUnit(mapID)
        local limit = radius / scale
        local limit2 = limit * limit

        local best2, bestX, bestY            -- 最近的点（用于红字提醒）
        local function Scan(pts)
            for i = 1, #pts, 2 do
                local nx, ny = pts[i], pts[i + 1]
                if not IsSuppressed(mapID, nx, ny) then
                    local dx = nx - x
                    local dy = ny - y
                    local d2 = dx * dx + dy * dy
                    if d2 <= limit2 and (not best2 or d2 < best2) then
                        best2, bestX, bestY = d2, nx, ny
                    end
                end
            end
        end
        if scanHerb then Scan(BuiltinPoints("herb", mapID)) end
        if scanMine then Scan(BuiltinPoints("mine", mapID)) end

        nearest = best2 and math.sqrt(best2) * scale or nil
        if best2 then ShowAlert() else HideAlert() end

        -- 空点检测：在同一个刷新点 12 码内待满 8 秒还没采到 → 认为当前没刷出来，抑制 5 分钟
        if best2 and nearest and nearest < 12 then
            if closeMap == mapID and closeX
                and math.abs(closeX - bestX) < 0.002 and math.abs(closeY - bestY) < 0.002 then
                if GetTime() - (closeSince or 0) > 8 then
                    SuppressPoint(mapID, bestX, bestY, 300)
                    HideAlert()
                    closeMap, closeX, closeY, closeSince = nil, nil, nil, nil
                end
            else
                closeMap, closeX, closeY, closeSince = mapID, bestX, bestY, GetTime()
            end
        else
            closeMap, closeX, closeY, closeSince = nil, nil, nil, nil
        end


    end

    local ticker
    local function UpdateTicker()
        if DB and DB.gatherAlert then
            if not ticker and C_Timer and C_Timer.NewTicker then
                ticker = C_Timer.NewTicker(TICK, Tick)
            end
        elseif ticker then
            ticker:Cancel()
            ticker = nil
            HideAlert()
        end
    end

    ------------------------------------------------------------------
    -- 边采边学：采到草药 / 矿石时把当前位置记下来
    ------------------------------------------------------------------
    -- 玩家附近（yards 内）有没有内置的采矿 / 采药刷新点
    local function NearBuiltinNode(yards)
        local mapID = CurrentMapID()
        local x, y = PlayerPos(mapID)
        if not x then return false end
        local scale = YardsPerUnit(mapID) or 3000
        local limit = (yards or 25) / scale
        local limit2 = limit * limit
        local hit = false
        local function Check(pts)
            for i = 1, #pts, 2 do
                local dx = pts[i] - x
                local dy = pts[i + 1] - y
                if dx * dx + dy * dy <= limit2 then
                    hit = true
                    return
                end
            end
        end
        Check(BuiltinPoints("herb", mapID))
        if not hit then Check(BuiltinPoints("mine", mapID)) end
        return hit
    end

    local function LearnHere()
        if not (DB and DB.gatherAlert) then return end
        local mapID = CurrentMapID()
        local x, y = PlayerPos(mapID)
        if not (mapID and x) then return end
        -- 这个点刚被采掉：提醒立刻消失，并短暂抑制它（等刷新），避免站在原地反复提醒
        SuppressPoint(mapID, x, y)
        HideAlert()

        -- 不再记录“历史采过点”：只用内置刷新点 + 空点自动抑制
    end

    local events = CreateFrame("Frame")
    events:RegisterEvent("PLAYER_LOGIN")
    events:RegisterEvent("PLAYER_ENTERING_WORLD")
    events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    events:RegisterEvent("SPELLS_CHANGED")
    events:RegisterEvent("PLAYER_REGEN_DISABLED")
    events:RegisterEvent("PLAYER_REGEN_ENABLED")
    events:RegisterEvent("MINIMAP_UPDATE_TRACKING")
    events:RegisterEvent("CHAT_MSG_LOOT")
    events:SetScript("OnEvent", function(_, event, arg1)
        if event == "PLAYER_REGEN_DISABLED" then
            HideAlert()
            return
        end
        if event == "SPELLS_CHANGED" then
            profCache.at = 0
        elseif event == "MINIMAP_UPDATE_TRACKING" then
            trackCache.at = 0
        elseif event == "CHAT_MSG_LOOT" then
            local text = Safe.String(arg1)
            local name = text
                and (text:match("|Hitem:[^|]*|h%[(.-)%]|h") or text:match("%[(.-)%]"))
            -- 只有「拾取的是草药/矿石」并且「脚下确实有采矿/采药刷新点」才算采掉了节点
            if name and IsGatherName(name) and NearBuiltinNode(25) then LearnHere() end
        end
        pcall(UpdateTicker)
    end)

    ------------------------------------------------------------------
    -- 对外接口
    ------------------------------------------------------------------
    local function SetGatherEnabled(on)
        on = on and true or false
        if DB then DB.gatherAlert = on end
        UpdateTicker()
        if not on then
            HideAlert()
            Print("采集提醒已关闭。")
            return
        end
        local herb, mine = HasProfession()
        if not (herb or mine) then
            Print("采集提醒已开启；但当前角色没有采药 / 采矿技能，不会触发。")
            return
        end
        local herbTrack, mineTrack = TrackingActive()
        if not ((herb and herbTrack) or (mine and mineTrack)) then
            Print("采集提醒已开启；但需要先开「寻找草药 / 寻找矿物」追踪才会提示（小地图追踪菜单里切换）。")
            return
        end
        Print("采集提醒已开启：开着采集追踪、进入提示距离的草药 / 矿点时会在任务追踪框上方提示。")
    end

    ------------------------------------------------------------------
    -- 标记最近的采集点：用暴雪原生路径点（世界光柱 + 箭头 + 距离）
    ------------------------------------------------------------------
    local function RunProbe()
        local out = {}
        local function add(fmt, ...)
            local line = string.format(fmt, ...)
            out[#out + 1] = line
            Print("|cff888888[探针]|r " .. line)
        end

        add("== 采集点实时检测探针 v%s ==", ADDON_VERSION)

        -- 1) Minimap 子框架 + 贴图
        if Minimap then
            local kids = {}
            local ok, list = pcall(function() return { Minimap:GetChildren() } end)
            if ok and type(list) == "table" then
                for i = 1, #list do
                    local f = list[i]
                    local name = (f.GetName and f:GetName()) or f:GetObjectType()
                    kids[#kids + 1] = tostring(name)
                end
            end
            add("Minimap 子框架 %d 个：%s", #kids, table.concat(kids, ", "))

            local texs = {}
            if ok and type(list) == "table" then
                for i = 1, #list do
                    local f = list[i]
                    local okR, regions = pcall(function() return { f:GetRegions() } end)
                    if okR and type(regions) == "table" then
                        for j = 1, #regions do
                            local r = regions[j]
                            if r and r.GetObjectType and r:GetObjectType() == "Texture" then
                                local tex = (r.GetTexture and r:GetTexture()) or "?"
                                local w, h = 0, 0
                                if r.GetSize then w, h = r:GetSize() end
                                if #texs < 40 then
                                    texs[#texs + 1] = string.format("%s|%sx%s|%s", tostring(tex),
                                        tostring(math.floor(tonumber(w) or 0)), tostring(math.floor(tonumber(h) or 0)),
                                        tostring(r.IsShown and r:IsShown() or "?"))
                                end
                            end
                        end
                    end
                end
            end
            add("Minimap 子框架贴图 %d 个：%s", #texs, table.concat(texs, " ; "))
        end

        -- 2) 全局里和追踪/点相关的名字
        local names = {}
        for k, v in pairs(_G) do
            if type(k) == "string" and (k:find("Track") or k:find("Blip") or k:find("Dot")) then
                names[#names + 1] = k .. ":" .. type(v)
            end
        end
        table.sort(names)
        while #names > 60 do table.remove(names) end
        add("全局 Track/Blip/Dot 相关 %d 个：%s", #names, table.concat(names, " "))

        -- 3) vignettes（稀有/宝藏/可能的资源）
        if C_VignetteInfo and type(C_VignetteInfo.GetVignettes) == "function" then
            local okV, list = pcall(C_VignetteInfo.GetVignettes)
            if okV and type(list) == "table" then
                local items = {}
                for i = 1, math.min(#list, 10) do
                    local okI, info = pcall(C_VignetteInfo.GetVignetteInfo, list[i])
                    if okI and type(info) == "table" then
                        items[#items + 1] = string.format("%s(类型=%s)", tostring(info.name), tostring(info.vignetteType))
                    end
                end
                add("vignettes %d 个：%s", #list, table.concat(items, ", "))
            else
                add("vignettes 读不到")
            end
        else
            add("没有 C_VignetteInfo")
        end

        -- 4) AreaPOI（世界地图兴趣点）
        local mapID = CurrentMapID()
        if C_AreaPoiInfo and type(C_AreaPoiInfo.GetAreaPOIForMap) == "function" and mapID then
            local okA, list = pcall(C_AreaPoiInfo.GetAreaPOIForMap, mapID)
            if okA and type(list) == "table" then
                add("AreaPOI %d 个", #list)
            else
                add("AreaPOI 读不到")
            end
        else
            add("没有 C_AreaPoiInfo")
        end

        -- 5) 当前地图 / 玩家位置 / 已验证点数量
        add("地图ID=%s", tostring(mapID))

        if type(_G.AutoDeclineInviteDB) == "table" then
            _G.AutoDeclineInviteDB.lastProbe = table.concat(out, "\n")
            Print("探针结果已写入存档 lastProbe（/reload 后可读）")
        end
    end

    local function RunDiagnostics()
        local herb, mine = HasProfession()
        local herbTrack, mineTrack = TrackingActive()
        local mapID = CurrentMapID()
        local x, y = PlayerPos(mapID)
        local hb = mapID and (#BuiltinPoints("herb", mapID) / 2) or 0
        local mn = mapID and (#BuiltinPoints("mine", mapID) / 2) or 0
        Print(string.format("采集提醒：开关=%s 扫描=%s 最近节点=%s 提醒框=%s 抑制中=%d 距离=%d码 字号=%d",
            tostring(DB and DB.gatherAlert), tostring(ticker ~= nil),
            nearest and string.format("%.1f 码", nearest) or "无",
            tostring(alertFrame and alertFrame:IsShown()), #suppressed, ALERT_RANGE, ALERT_FONT_SIZE))
        Print(string.format("专业：采药=%s 采矿=%s | 追踪：寻找草药=%s 寻找矿物=%s",
            tostring(herb), tostring(mine), tostring(herbTrack), tostring(mineTrack)))
        Print(string.format("地图ID=%s 位置=%s,%s | 提示距离=%.0f 码 | 整图≈%.0f 码(%s) | 本图：内置候选 草药=%d 矿石=%d",
            tostring(mapID),
            x and string.format("%.2f", x * 100) or "?",
            y and string.format("%.2f", y * 100) or "?",
            ALERT_RANGE,
            mapID and YardsPerUnit(mapID) or 0,
            tostring(mapID and scaleSource[mapID] or "?"),
            hb, mn))
        if type(_G.AutoDeclineInviteGatherNodes) ~= "table" then
            Print("警告：GatherNodes.lua 没有加载（内置节点表缺失）。")
        end
        if not ((herb and herbTrack) or (mine and mineTrack)) then
            Print("当前不满足提醒条件：需要对应专业 + 对应采集追踪。")
        end
    end

    return {
        SetEnabled = SetGatherEnabled,
        Hide = HideAlert,
        Diagnose = RunDiagnostics,
        Probe = RunProbe,
        Test = function()
            CreateAlert()
            AnchorAlert(alertFrame)
            testUntil = GetTime() + 5
            alertFrame:Show()
            Print("已强制显示“发现采集点！”约 5 秒，用来检查位置和颜色。")
        end,
    }
end)()

BuildMenu = function()
    local ok, f = pcall(CreateFrame, "Frame", "AutoDeclineInviteMenu", UIParent, "BackdropTemplate")
    if not ok or not f then
        f = CreateFrame("Frame", "AutoDeclineInviteMenu", UIParent)
    end
    f:SetSize(630, 620)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    f:SetFrameStrata("FULLSCREEN_DIALOG")
    f:SetFrameLevel(60)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    PaintPanel(f)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -14)
    title:SetText("球门插件")
    title:SetTextColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3])

    local ver = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ver:SetPoint("LEFT", title, "RIGHT", 8, 0)
    ver:SetText("v" .. ADDON_VERSION)
    ver:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])

    local close = MakeButton(f, "×", 26, 26)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -10)
    close:SetScript("OnClick", function() f:Hide() end)

    local tab1 = MakeButton(f, "常规", 144, 26)
    tab1:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -48)
    local tab2 = MakeButton(f, "消息通报", 144, 26)
    tab2:SetPoint("LEFT", tab1, "RIGHT", 6, 0)
    local tab3 = MakeButton(f, "BUFF分配", 144, 26)
    tab3:SetPoint("LEFT", tab2, "RIGHT", 6, 0)
    local tab4 = MakeButton(f, "职业辅助", 144, 26)
    tab4:SetPoint("LEFT", tab3, "RIGHT", 6, 0)

    local function AddTabBar(btn)
        local bar = btn:CreateTexture(nil, "OVERLAY")
        bar:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, -2)
        bar:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, -2)
        bar:SetHeight(2)
        bar:SetColorTexture(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3], 1)
        bar:Hide()
        btn.bar = bar
    end
    AddTabBar(tab1)
    AddTabBar(tab2)
    AddTabBar(tab3)
    AddTabBar(tab4)

    -- 每个标签页各自一个滚动容器：细滚动条（EllesmereUI 风格），内容超出才显示
    -- 可视高度 = 面板高度 - 顶部 86 - 底部 12（容器一直拉到面板底部）
    local pageH = math.max(300, (f:GetHeight() or 620) - 86 - 12)
    local function NewScrollPage(initialHeight)
        local sf = CreateFrame("ScrollFrame", nil, f)
        sf:SetSize(594, pageH)
        sf:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -86)
        local page = CreateFrame("Frame", nil, sf)
        page:SetSize(594, initialHeight or pageH)
        sf:SetScrollChild(page)

        local track = CreateFrame("Frame", nil, sf)
        track:SetWidth(4)
        track:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -2, -4)
        track:SetPoint("BOTTOMRIGHT", sf, "BOTTOMRIGHT", -2, 4)
        local trackTex = track:CreateTexture(nil, "BACKGROUND")
        trackTex:SetAllPoints()
        trackTex:SetColorTexture(1, 1, 1, 0.02)
        track:Hide()

        local thumb = CreateFrame("Button", nil, track)
        thumb:SetWidth(4)
        local thumbTex = thumb:CreateTexture(nil, "ARTWORK")
        thumbTex:SetAllPoints()
        thumbTex:SetColorTexture(1, 1, 1, 0.27)
        thumb:RegisterForDrag("LeftButton")
        thumb:SetScript("OnDragStart", function(self) self.dragging = true end)
        thumb:SetScript("OnDragStop", function(self) self.dragging = false end)

        local function MaxScroll()
            return math.max(0, (page:GetHeight() or 0) - (sf:GetHeight() or 0))
        end
        local function SetScroll(v)
            local maxv = MaxScroll()
            if v < 0 then v = 0 end
            if v > maxv then v = maxv end
            sf:SetVerticalScroll(v)
        end
        local function UpdateThumb()
            local maxv = MaxScroll()
            if maxv <= 0 then track:Hide(); return end
            track:Show()
            local trackH = track:GetHeight() or 0
            local visH = sf:GetHeight() or 1
            local thumbH = math.max(30, trackH * (visH / (visH + maxv)))
            thumb:SetHeight(thumbH)
            local cur = sf:GetVerticalScroll() or 0
            thumb:ClearAllPoints()
            thumb:SetPoint("TOP", track, "TOP", 0, -(cur / maxv * (trackH - thumbH)))
        end

        local target = 0
        local smooth = CreateFrame("Frame", nil, sf)
        smooth:Hide()
        smooth:SetScript("OnUpdate", function(_, elapsed)
            local cur = sf:GetVerticalScroll() or 0
            local diff = target - cur
            if math.abs(diff) < 0.3 then
                smooth:Hide()
                SetScroll(target)
                UpdateThumb()
                return
            end
            SetScroll(cur + diff * math.min(1, 12 * elapsed))
            UpdateThumb()
        end)

        sf:EnableMouseWheel(true)
        sf:SetScript("OnMouseWheel", function(_, delta)
            target = (sf:GetVerticalScroll() or 0) - (delta or 0) * 45
            local maxv = MaxScroll()
            if target < 0 then target = 0 end
            if target > maxv then target = maxv end
            smooth:Show()
        end)

        thumb:SetScript("OnUpdate", function(self)
            if not self.dragging then return end
            local _, cursorY = GetCursorPosition()
            local scale = track:GetEffectiveScale() or 1
            if scale <= 0 then return end
            local top = track:GetTop() or 0
            local trackH = track:GetHeight() or 1
            local thumbH = thumb:GetHeight() or 30
            local span = math.max(1, trackH - thumbH)
            local rel = (top - cursorY / scale) - thumbH / 2
            if rel < 0 then rel = 0 end
            if rel > span then rel = span end
            SetScroll(rel / span * MaxScroll())
            UpdateThumb()
        end)

        page.UpdateScroll = UpdateThumb
        return sf, page
    end

    local scroll1, content1 = NewScrollPage(pageH)
    local scroll2, content2 = NewScrollPage(340)
    local scroll3, content3 = NewScrollPage(300)
    local scroll4, content4 = NewScrollPage(pageH)

    local function PaintTab(btn, active)
        btn.bar:SetShown(active)
        btn.label:SetTextColor(active and UI_ACCENT[1] or UI_TEXT[1],
            active and UI_ACCENT[2] or UI_TEXT[2],
            active and UI_ACCENT[3] or UI_TEXT[3])
    end

    local function ShowTab(index)
        scroll1:SetShown(index == 1)
        scroll2:SetShown(index == 2)
        scroll3:SetShown(index == 3)
        scroll4:SetShown(index == 4)
        PaintTab(tab1, index == 1)
        PaintTab(tab2, index == 2)
        PaintTab(tab3, index == 3)
        PaintTab(tab4, index == 4)
        if index == 1 and content1.UpdateScroll then content1.UpdateScroll() end
        if index == 2 and content2.UpdateScroll then content2.UpdateScroll() end
        if index == 3 then
            RefreshBuffPreview()
            if content3.UpdateScroll then content3.UpdateScroll() end
        end
        if index == 4 then
            pcall(UpdateHunterAlerts)
            if content4.UpdateScroll then content4.UpdateScroll() end
        end
    end
    tab1:SetScript("OnClick", function() ShowTab(1) end)
    tab2:SetScript("OnClick", function() ShowTab(2) end)
    tab3:SetScript("OnClick", function() ShowTab(3) end)
    tab4:SetScript("OnClick", function() ShowTab(4) end)
    f.ShowTab = ShowTab

    ---------------------------------------------------------------- 常规
    -- 三块分类：游戏常规 / 组队社交 / 额外功能
    -- 用 y 游标从上往下一行行排，后续加选项只要继续调用 Row / InputRow
    local y = -4

    local sectionCount = 0
    local function SectionTitle(text)
        -- 每个分区上方留白，阅读更松（第一块不用留）
        if sectionCount > 0 then y = y - 20 end
        sectionCount = sectionCount + 1
        local title = content1:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        title:SetPoint("TOPLEFT", content1, "TOPLEFT", 0, y)
        title:SetText(text)
        title:SetTextColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3])
        local line = content1:CreateTexture(nil, "ARTWORK")
        line:SetPoint("TOPLEFT", content1, "TOPLEFT", 0, y - 20)
        line:SetSize(566, 1)
        line:SetColorTexture(UI_EDGE[1], UI_EDGE[2], UI_EDGE[3], 1)
        y = y - 34
    end

    local function Row(text, onClick)
        local cb = MakeCheck(content1, text, y, onClick)
        y = y - 30
        return cb
    end

    local function InputRow(labelText, width, value, maxLetters, numeric, onCommit, noteText, indent)
        local label = content1:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        label:SetPoint("TOPLEFT", content1, "TOPLEFT", indent or 11, y - 4)
        label:SetText(labelText)
        label:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

        local box = CreateFrame("EditBox", nil, content1, "InputBoxTemplate")
        box:SetSize(width, 20)
        box:SetPoint("LEFT", label, "RIGHT", 6, 0)
        box:SetAutoFocus(false)
        box:SetMaxLetters(maxLetters)
        if numeric then box:SetNumeric(true) end
        box:SetText(value)
        box:SetScript("OnEnterPressed", function(self)
            onCommit(self)
            self:ClearFocus()
        end)
        box:SetScript("OnEditFocusLost", function(self)
            onCommit(self)
        end)
        if noteText then
            local note = content1:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
            note:SetPoint("LEFT", box, "RIGHT", 8, 0)
            note:SetText(noteText)
            note:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])
        end
        y = y - 32
        return box
    end

    ------------------------------------------------------------------ 一、游戏常规
    SectionTitle("游戏常规")

    local scaleBox = InputRow("伤害数字大小：", 80,
        (type(GetCVar) == "function" and GetCVar("WorldTextScale_v2")) or "1.8",
        4, false,
        function(self)
            local v = tonumber(self:GetText()) or 1
            v = math.floor(v * 10 + 0.5) / 10
            if v < 0.1 then v = 0.1 end
            if v > 3 then v = 3 end
            SetCVar("WorldTextScale_v2", v)
            DB.textScaleSaved = v   -- 写进自己的缓存，登录 5 秒后会自动重新应用
            self:SetText(string.format("%.1f", v))
        end,
        "0.1 ~ 3，一位小数")
    f.scaleBox = scaleBox

    local npBox = InputRow("姓名板距离：", 60,
        tostring((type(GetCVar) == "function" and GetCVar("nameplateMaxDistance")) or 41),
        3, true,
        function(self)
            local v = math.floor(tonumber(self:GetText()) or 41)
            if v < 10 then v = 10 end
            if v > 41 then v = 41 end   -- 客户端上限 41 码
            if type(SetCVar) == "function" then
                SetCVar("nameplateMaxDistance", v)
                pcall(SetCVar, "nameplateMaxDistance_v2", v)
            end
            if DB then DB.npDistance = v end   -- 记住，下次登录按这个值初始化
            self:SetText(tostring(v))
        end,
        "码（10 ~ 41，客户端上限）")
    f.npBox = npBox

    ------------------------------------------------------------------ 二、组队社交
    SectionTitle("组队社交")

    local enableCheck = Row("自动拒绝所有组队邀请", function(self)
        SetEnabled(self:GetChecked() and true or false)
    end)
    f.enableCheck = enableCheck

    local announceCheck = Row("拒绝时在聊天框提示", function(self)
        DB.announce = self:GetChecked() and true or false
    end)
    f.announceCheck = announceCheck

    local friendCheck = Row("战网好友 / 公会成员邀请自动进组", function(self)
        DB.autoAcceptFriends = self:GetChecked() and true or false
    end)
    f.friendCheck = friendCheck

    local inviteCheck = Row("公会 / 好友密语自动邀请组队", function(self)
        DB.autoInviteWhisper = self:GetChecked() and true or false
    end)
    f.inviteCheck = inviteCheck

    local kwBox = InputRow("密语内容：", 130, DB.inviteKeyword or "123", 40, false,
        function(self)
            DB.inviteKeyword = self:GetText()
        end,
        nil, 40)
    f.kwBox = kwBox

    local countText = content1:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    countText:SetPoint("TOPLEFT", content1, "TOPLEFT", 34, y - 2)
    countText:SetText("已自动拒绝：0 次")
    countText:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])
    f.countText = countText
    y = y - 26

    local logBtn = MakeButton(content1, "组队拒绝明细", 240, 28)
    logBtn:SetPoint("TOPLEFT", content1, "TOPLEFT", 0, y)
    logBtn:SetScript("OnClick", function() OpenLogFrame() end)

    local resetBtn = MakeButton(content1, "重置计数（同时清空明细）", 240, 28)
    resetBtn:SetPoint("LEFT", logBtn, "RIGHT", 10, 0)
    resetBtn:SetScript("OnClick", function()
        ResetAll()
        Print("计数与拒绝明细已重置。")
    end)
    y = y - 34

    ------------------------------------------------------------------ 三、额外功能
    SectionTitle("额外功能")

    local gatherCheck = Row("采集提醒", function(self)
        GatherAlert.SetEnabled(self:GetChecked())
    end)
    f.gatherCheck = gatherCheck


    local repCheck = Row("开启声望经验条（右键打开声望面板）", function(self)
        DB.repBar = self:GetChecked() and true or false
        if DB.repBar then
            local ok, err = pcall(function()
                CreateRepBar()
                if repBar then repBar:Show() end
                UpdateRepBar()
            end)
            if not ok then Print("声望条显示失败：" .. tostring(err)) end
        else
            if repBar then repBar:Hide() end
        end
    end)
    f.repCheck = repCheck

    -- 按实际内容调整内容区高度，避免以后加选项又顶出面板
    content1:SetHeight(math.max(pageH, -y + 16))
    if content1.UpdateScroll then content1.UpdateScroll() end

    ------------------------------------------------------------ 消息通报
    local debugLocalCheck = MakeCheck(content2, "所有通报只在本地显示（不发公会）", -4, function(self)
        DB.announceLocal = self:GetChecked() and true or false
        if DB.announceLocal then
            Print("调试模式：所有通报只在本地显示，不会发到公会频道。")
        end
    end)
    f.debugLocalCheck = debugLocalCheck

    local levelCheck = MakeCheck(content2, "升级通报", -36, function(self)
        DB.levelAnnounce = self:GetChecked() and true or false
        if DB.levelAnnounce then
            Print("升级通报已开启：每次升级会向公会频道发送通报。")
        end
    end)
    f.levelCheck = levelCheck

    local testLevelBtn = MakeButton(content2, "发送一条测试通报", 190, 26)
    testLevelBtn:SetPoint("TOPLEFT", content2, "TOPLEFT", 0, -72)
    testLevelBtn:SetScript("OnClick", function() TestLevelAnnounce() end)

    local bossCheck = MakeCheck(content2, "副本蓝装通报（5人本/团本 · 任何人拾取 · 图纸除外）", -112, function(self)
        DB.bossLootAnnounce = self:GetChecked() and true or false
    end)
    f.bossCheck = bossCheck

    ------------------------------------------------------------ BUFF 分配
    local buffNote = content3:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    buffNote:SetPoint("TOPLEFT", content3, "TOPLEFT", 11, -2)
    buffNote:SetWidth(580)
    buffNote:SetJustifyH("LEFT")
    buffNote:SetText("按职业 + 职责分配（暂不读取天赋）；骑士优先：王者 → 有蓝职业回蓝 → 无蓝职业力量。")
    buffNote:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])

    local buffText = content3:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    buffText:SetPoint("TOPLEFT", content3, "TOPLEFT", 11, -42)
    buffText:SetWidth(580)
    buffText:SetHeight(200)
    buffText:SetJustifyH("LEFT")
    buffText:SetJustifyV("TOP")
    buffText:SetText("")
    f.buffText = buffText

    local refreshBtn = MakeButton(content3, "刷新分配", 130, 26)
    refreshBtn:SetPoint("TOPLEFT", content3, "TOPLEFT", 0, -262)
    refreshBtn:SetScript("OnClick", function() RefreshBuffPreview() end)

    local buffSendBtn = MakeButton(content3, "通报 BUFF 分配", 220, 26)
    buffSendBtn:SetPoint("TOPLEFT", content3, "TOPLEFT", 140, -262)
    buffSendBtn:SetScript("OnClick", function() AnnounceBuffPlan() end)

    ------------------------------------------------------------ 职业辅助
    local classOrder = {
        { "HUNTER", "猎人" }, { "WARRIOR", "战士" }, { "MAGE", "法师" },
        { "PRIEST", "牧师" }, { "ROGUE", "潜行者" }, { "DRUID", "德鲁伊" },
        { "PALADIN", "圣骑士" }, { "SHAMAN", "萨满祭司" }, { "WARLOCK", "术士" },
    }
    -- 当前角色的职业排到最上面（插件初始化构建界面时执行）
    do
        local _, myClass = UnitClass("player")
        if myClass then
            for i, info in ipairs(classOrder) do
                if info[1] == myClass then
                    table.remove(classOrder, i)
                    table.insert(classOrder, 1, info)
                    break
                end
            end
        end
    end
    local cy = -2
    local tsCheck
    -- 模块化：只构建「本职业」的设置，其他职业的控件与功能一律不加载
    local _, myClassId = UnitClass("player")
    local ownClassInfo
    for _, v in ipairs(classOrder) do
        if v[1] == myClassId then
            ownClassInfo = v
            break
        end
    end
    classOrder = ownClassInfo and { ownClassInfo } or {}
    if #classOrder == 0 then
        local hint = content4:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
        hint:SetPoint("TOPLEFT", content4, "TOPLEFT", 10, cy)
        hint:SetText("本职业没有可用的职业辅助设置。")
        hint:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])
        cy = cy - 30
    end

    for _, info in ipairs(classOrder) do
        local classFile, cn = info[1], info[2]
        local lbl = content4:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        lbl:SetPoint("TOPLEFT", content4, "TOPLEFT", 10, cy)
        lbl:SetText(cn)
        local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
        if c then
            lbl:SetTextColor(c.r, c.g, c.b)
        else
            lbl:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])
        end
        local line = content4:CreateTexture(nil, "ARTWORK")
        line:SetColorTexture(UI_EDGE[1], UI_EDGE[2], UI_EDGE[3], 1)
        line:SetPoint("TOPLEFT", content4, "TOPLEFT", 10, cy - 16)
        line:SetSize(570, 1)

        if classFile == "HUNTER" then
            tsCheck = MakeCheck(content4, "强击光环缺失提醒", cy - 20, function(self)
                DB.trueshotAlert = self:GetChecked() and true or false
                pcall(UpdateHunterAlerts)
            end)
            f.tsCheck = tsCheck
            local petCheck = MakeCheck(content4, "宠物缺失提醒", cy - 50, function(self)
                DB.petAlert = self:GetChecked() and true or false
                pcall(UpdateHunterAlerts)
            end)
            f.petCheck = petCheck

            local aspectCheck = MakeCheck(content4, "守护提醒", cy - 80, function(self)
                DB.aspectAlert = self:GetChecked() and true or false
                pcall(UpdateHunterAlerts)
            end)
            f.aspectCheck = aspectCheck

            local trackCheck = MakeCheck(content4, "追踪提示（强化追踪：按目标种族提示）", cy - 110, function(self)
                DB.trackAlert = self:GetChecked() and true or false
                pcall(UpdateHunterAlerts)
            end)
            f.trackCheck = trackCheck

            local raptorCheck = MakeCheck(content4, "开启猛禽舞监测", cy - 140, function(self)
                DB.raptor = self:GetChecked() and true or false
                if DB.raptor then
                    pcall(RaptorDance.Ensure)
                elseif RaptorDance.frame then
                    RaptorDance.frame:Hide()
                end
            end)
            f.raptorCheck = raptorCheck
            raptorCheck:SetChecked(DB.raptor and true or false)
            local ammoCheck = MakeCheck(content4, "自动补充弹药（打开商人时）", cy - 170, function(self)
                DB.ammoAuto = self:GetChecked() and true or false
            end)
            f.ammoCheck = ammoCheck

            local pickBtn = MakeButton(content4, "选择弹药", 110, 24)
            pickBtn:SetPoint("TOPLEFT", content4, "TOPLEFT", 34, cy - 200)
            pickBtn:SetScript("OnClick", ShowAmmoPicker)

            local qtyLabel = content4:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            qtyLabel:SetPoint("LEFT", pickBtn, "RIGHT", 12, 0)
            qtyLabel:SetText("组数")
            qtyLabel:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

            local ammoBox = CreateFrame("EditBox", nil, content4, "InputBoxTemplate")
            ammoBox:SetSize(70, 20)
            ammoBox:SetPoint("LEFT", qtyLabel, "RIGHT", 8, 0)
            ammoBox:SetAutoFocus(false)
            ammoBox:SetMaxLetters(6)
            ammoBox:SetText(tostring(DB.ammoStacks or 0))
            ammoBox:SetScript("OnEnterPressed", function(self)
                DB.ammoStacks = math.min(999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.ammoStacks))
                self:ClearFocus()
                if menu and menu.UpdateAmmoDisplay then pcall(menu.UpdateAmmoDisplay) end
            end)
            ammoBox:SetScript("OnEditFocusLost", function(self)
                DB.ammoStacks = math.min(999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.ammoStacks))
            end)
            f.ammoBox = ammoBox

            local ammoIcon = content4:CreateTexture(nil, "ARTWORK")
            ammoIcon:SetSize(16, 16)
            ammoIcon:SetPoint("TOPLEFT", content4, "TOPLEFT", 34, cy - 230)

            local ammoText = content4:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            ammoText:SetPoint("LEFT", ammoIcon, "RIGHT", 6, 0)
            ammoText:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])
            f.ammoIcon = ammoIcon
            f.ammoText = ammoText

            local function UpdateAmmoDisplay()
                if not DB.ammoItemID then
                    ammoIcon:SetTexture(nil)
                    ammoText:SetText("未选择弹药")
                    return
                end
                local name, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, icon =
                    GetItemInfoSafe(DB.ammoItemID)
                ammoIcon:SetTexture(icon or 134400)
                local have = CountAmmoInBags(DB.ammoItemID, DB.ammoName)
                local target, stacks = AmmoTarget()
                ammoText:SetText(string.format("已选：%s（当前 %d / 目标 %d · %d 组）",
                    tostring(name or ("ID " .. DB.ammoItemID)), have, target, stacks))
            end
            f.UpdateAmmoDisplay = UpdateAmmoDisplay
            UpdateAmmoDisplay()

            cy = cy - 254
        elseif classFile == "MAGE" then
            local mageCheck = MakeCheck(content4, "自动购买传送符文 / 传送门符文 / 魔粉（打开商人时）", cy - 20, function(self)
                DB.mageAuto = self:GetChecked() and true or false
            end)
            f.mageCheck = mageCheck

            local labels = {
                { text = "传送符文", key = "mageTeleportCount", field = "mageTeleBox" },
                { text = "传送门符文", key = "magePortalCount", field = "magePortalBox" },
                { text = "魔粉", key = "magePowderCount", field = "magePowderBox" },
            }
            local anchor = nil
            for i, info in ipairs(labels) do
                local lbl = content4:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
                if i == 1 then
                    lbl:SetPoint("TOPLEFT", content4, "TOPLEFT", 34, cy - 52)
                else
                    lbl:SetPoint("LEFT", anchor, "RIGHT", 18, 0)
                end
                lbl:SetText(info.text)
                lbl:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

                local box = CreateFrame("EditBox", nil, content4, "InputBoxTemplate")
                box:SetSize(52, 20)
                box:SetPoint("LEFT", lbl, "RIGHT", 6, 0)
                box:SetAutoFocus(false)
                box:SetNumeric(true)
                box:SetMaxLetters(4)
                box:SetText(tostring(DB[info.key] or 0))
                local function Commit(self)
                    DB[info.key] = math.min(9999, math.max(0, tonumber(self:GetText()) or 0))
                    self:SetText(tostring(DB[info.key]))
                end
                box:SetScript("OnEnterPressed", function(self)
                    Commit(self)
                    self:ClearFocus()
                end)
                box:SetScript("OnEditFocusLost", function(self)
                    Commit(self)
                end)
                f[info.field] = box
                anchor = box
            end

            cy = cy - 86
        elseif classFile == "PRIEST" then
            local buffCheck = MakeCheck(content4, "自身BUFF提醒", cy - 20, function(self)
                DB.priestBuffAlert = self:GetChecked() and true or false
                pcall(UpdateHunterAlerts)
            end)
            f.priestBuffCheck = buffCheck

            local buffHint = content4:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
            buffHint:SetPoint("TOPLEFT", content4, "TOPLEFT", 34, cy - 48)
            buffHint:SetText("心灵之火 / 真言术：韧 / 神圣之灵（缺失时显示图标）")
            buffHint:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])

            cy = cy - 76
        elseif classFile == "PALADIN" then
            local palaCheck = MakeCheck(content4, "自动购买王者印记 / 神圣符印（打开商人时）", cy - 20, function(self)
                DB.palaAuto = self:GetChecked() and true or false
            end)
            f.palaCheck = palaCheck

            local kingsLabel = content4:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            kingsLabel:SetPoint("TOPLEFT", content4, "TOPLEFT", 34, cy - 52)
            kingsLabel:SetText("王者印记")
            kingsLabel:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

            local kingsBox = CreateFrame("EditBox", nil, content4, "InputBoxTemplate")
            kingsBox:SetSize(60, 20)
            kingsBox:SetPoint("LEFT", kingsLabel, "RIGHT", 6, 0)
            kingsBox:SetAutoFocus(false)
            kingsBox:SetNumeric(true)
            kingsBox:SetMaxLetters(4)
            kingsBox:SetText(tostring(DB.palaKingsCount or 0))
            kingsBox:SetScript("OnEnterPressed", function(self)
                DB.palaKingsCount = math.min(9999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.palaKingsCount))
                self:ClearFocus()
            end)
            kingsBox:SetScript("OnEditFocusLost", function(self)
                DB.palaKingsCount = math.min(9999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.palaKingsCount))
            end)
            f.palaKingsBox = kingsBox

            local divLabel = content4:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
            divLabel:SetPoint("LEFT", kingsBox, "RIGHT", 20, 0)
            divLabel:SetText("神圣符印")
            divLabel:SetTextColor(UI_TEXT[1], UI_TEXT[2], UI_TEXT[3])

            local divBox = CreateFrame("EditBox", nil, content4, "InputBoxTemplate")
            divBox:SetSize(60, 20)
            divBox:SetPoint("LEFT", divLabel, "RIGHT", 6, 0)
            divBox:SetAutoFocus(false)
            divBox:SetNumeric(true)
            divBox:SetMaxLetters(4)
            divBox:SetText(tostring(DB.palaDivinityCount or 0))
            divBox:SetScript("OnEnterPressed", function(self)
                DB.palaDivinityCount = math.min(9999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.palaDivinityCount))
                self:ClearFocus()
            end)
            divBox:SetScript("OnEditFocusLost", function(self)
                DB.palaDivinityCount = math.min(9999, math.max(0, tonumber(self:GetText()) or 0))
                self:SetText(tostring(DB.palaDivinityCount))
            end)
            f.palaDivBox = divBox

            cy = cy - 86
        else
            cy = cy - 18
        end
    end

    -- 按实际内容高度设置滚动区域（内容少时不低于可视高度）
    content2:SetHeight(340)
    content3:SetHeight(300)
    content4:SetHeight(math.max(pageH, -cy + 40))
    if content2.UpdateScroll then content2.UpdateScroll() end
    if content3.UpdateScroll then content3.UpdateScroll() end
    if content4.UpdateScroll then content4.UpdateScroll() end

    tinsert(UISpecialFrames, "AutoDeclineInviteMenu")

    ShowTab(1)

    menu = f
    pcall(RefreshMenu)
end

---------------------------------------------------------------------------
-- 拒绝明细窗口
---------------------------------------------------------------------------

local function BuildLogFrame()
    local ok, f = pcall(CreateFrame, "Frame", "AutoDeclineInviteLogFrame", UIParent, "BackdropTemplate")
    if not ok or not f then
        f = CreateFrame("Frame", "AutoDeclineInviteLogFrame", UIParent)
    end
    f:SetSize(760, 400)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    PaintPanel(f)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -14)
    title:SetText("组队拒绝明细")
    title:SetTextColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3])

    local close = MakeButton(f, "×", 26, 26)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -10)
    close:SetScript("OnClick", function() f:Hide() end)

    local headers = { "时间", "角色姓名", "地图" }
    for i, text in ipairs(headers) do
        local h = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        h:SetPoint("TOPLEFT", f, "TOPLEFT", LOG_COLUMNS[i], -50)
        h:SetText(text)
        h:SetTextColor(UI_ACCENT[1], UI_ACCENT[2], UI_ACCENT[3])
    end

    local line = f:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(UI_EDGE[1], UI_EDGE[2], UI_EDGE[3], 1)
    line:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -68)
    line:SetSize(728, 1)

    local rows = {}
    for i = 1, LOG_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(728, 20)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -72 - (i - 1) * 20)

        row.time = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.time:SetPoint("LEFT", row, "LEFT", 4, 0)
        row.time:SetWidth(100)
        row.time:SetJustifyH("LEFT")

        row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.name:SetPoint("LEFT", row, "LEFT", 128, 0)
        row.name:SetWidth(310)
        row.name:SetJustifyH("LEFT")

        row.zone = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.zone:SetPoint("LEFT", row, "LEFT", 452, 0)
        row.zone:SetWidth(280)
        row.zone:SetJustifyH("LEFT")

        rows[i] = row
    end

    local empty = f:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    empty:SetPoint("TOP", f, "TOP", 0, -110)
    empty:SetText("还没有拒绝记录")

    local prev = MakeButton(f, "上一页", 64, 20)
    prev:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 18, 16)
    prev:SetScript("OnClick", function()
        if logPage > 1 then
            logPage = logPage - 1
            RefreshLog()
        end
    end)

    local nextBtn = MakeButton(f, "下一页", 64, 20)
    nextBtn:SetPoint("LEFT", prev, "RIGHT", 6, 0)
    nextBtn:SetScript("OnClick", function()
        local pages = math.max(1, math.ceil(#(DB.log or {}) / LOG_ROWS))
        if logPage < pages then
            logPage = logPage + 1
            RefreshLog()
        end
    end)

    local pageText = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    pageText:SetPoint("LEFT", nextBtn, "RIGHT", 10, 0)
    pageText:SetText("")
    pageText:SetTextColor(UI_MUTED[1], UI_MUTED[2], UI_MUTED[3])

    local clear = MakeButton(f, "清空", 76, 20)
    clear:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -18, 16)
    clear:SetScript("OnClick", function()
        ResetAll()
        Print("计数与拒绝明细已重置。")
    end)

    f.rows = rows
    f.empty = empty
    f.prev = prev
    f.next = nextBtn
    f.pageText = pageText

    tinsert(UISpecialFrames, "AutoDeclineInviteLogFrame")

    logFrame = f
    return f
end

RefreshLog = function()
    if not logFrame then return end
    logPage = logPage or 1
    local log = DB.log or {}
    local total = #log
    local pages = math.max(1, math.ceil(total / LOG_ROWS))
    if logPage > pages then logPage = pages end
    if logPage < 1 then logPage = 1 end

    local offset = (logPage - 1) * LOG_ROWS
    for i = 1, LOG_ROWS do
        local row = logFrame.rows[i]
        local entry = log[offset + i]
        if entry then
            row.time:SetText(date("%m-%d %H:%M:%S", entry.t or 0))
            row.name:SetText(tostring(entry.name or "?"))
            row.zone:SetText(entry.zone or "?")
            row:Show()
        else
            row:Hide()
        end
    end

    logFrame.empty:SetShown(total == 0)
    logFrame.pageText:SetText(string.format("第 %d / %d 页 · 共 %d 条", logPage, pages, total))
    logFrame.prev:SetEnabled(logPage > 1)
    logFrame.next:SetEnabled(logPage < pages)
end

OpenLogFrame = function()
    if not logFrame then
        BuildLogFrame()
    end
    -- 打开明细时把设置窗口关掉，避免两个窗口叠在一起
    if menu and menu:IsShown() then
        menu:Hide()
    end
    logPage = 1
    RefreshLog()
    logFrame:Show()
end

---------------------------------------------------------------------------
-- 小地图图标
---------------------------------------------------------------------------

local function CreateMinimapButton()
    if minimapButton then return end

    local button = CreateFrame("Button", "AutoDeclineInviteMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    if button.SetFixedFrameStrata then button:SetFixedFrameStrata(true) end
    button:SetFrameLevel(8)
    if button.SetFixedFrameLevel then button:SetFixedFrameLevel(true) end
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")

    -- 金圈用系统自带的那层（MiniMap-TrackingBorder），不自己画
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
    button.ring = border

    -- 黑底圆盘 + 透明底图形
    local background = button:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetVertexColor(0, 0, 0, 1)
    background:SetSize(20, 20)
    background:SetPoint("CENTER", button, "CENTER", ICON_OFFSET_X, ICON_OFFSET_Y)

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(ICON_TEXTURE)
    icon:SetSize(17, 17)
    icon:SetPoint("CENTER", button, "CENTER", ICON_OFFSET_X, ICON_OFFSET_Y)
    icon:SetTexCoord(0, 1, 0, 1)
    button.icon = icon

    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local function Place(angle)
        local rad = math.rad(angle)
        -- 取整，避免贴在半个像素上导致图标被重采样发虚
        local x = math.floor(math.cos(rad) * BUTTON_RADIUS + 0.5)
        local y = math.floor(math.sin(rad) * BUTTON_RADIUS + 0.5)
        button:ClearAllPoints()
        button:SetPoint("CENTER", Minimap, "CENTER", x, y)
    end
    Place(DB.angle or DEFAULTS.angle)
    button.Place = Place

    button:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function(self)
            local minimapX, minimapY = Minimap:GetCenter()
            local scale = Minimap:GetEffectiveScale()
            local cursorX, cursorY = GetCursorPosition()
            cursorX, cursorY = cursorX / scale, cursorY / scale
            local angle = math.deg(math.atan2(cursorY - minimapY, cursorX - minimapX))
            DB.angle = angle
            Place(angle)
        end)
    end)

    button:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)

    button:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            ToggleMenu()
        else
            SetEnabled(not DB.enabled)
        end
    end)

    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("球门插件", 1, 1, 1)
        if DB.enabled then
            GameTooltip:AddLine("状态：|cff00ff00已开启|r")
        else
            GameTooltip:AddLine("状态：|cffff5555已关闭|r")
        end
        GameTooltip:AddLine("左键：开启 / 关闭", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("右键：打开设置菜单", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("左键拖动：移动图标", 0.8, 0.8, 0.8)
        GameTooltip:AddLine(string.format("已拒绝：%d 次", DB.declined or 0), 0.6, 0.8, 1)
        GameTooltip:Show()
    end)

    button:SetScript("OnLeave", function()
        GameTooltip:Hide()
    end)

    minimapButton = button
end

---------------------------------------------------------------------------
-- 事件
---------------------------------------------------------------------------

local probeBlocked   -- 探针：最近一次被拦截的接口（ADDON_ACTION_BLOCKED/FORBIDDEN）
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PARTY_INVITE_REQUEST")
eventFrame:RegisterEvent("GUILD_ROSTER_UPDATE")
eventFrame:RegisterEvent("PLAYER_LEVEL_UP")
eventFrame:RegisterEvent("TIME_PLAYED_MSG")
eventFrame:RegisterEvent("PLAYER_LOGOUT")
eventFrame:RegisterEvent("CHAT_MSG_LOOT")
eventFrame:RegisterEvent("ADDON_ACTION_BLOCKED")
eventFrame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
eventFrame:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
eventFrame:RegisterEvent("UNIT_SPELLCAST_FAILED")
eventFrame:RegisterEvent("UNIT_SPELLCAST_INTERRUPTED")
for _, ev in ipairs({ "LOOT_HISTORY_UPDATE", "LOOT_HISTORY_UPDATE_ITEM", "LOOT_HISTORY_UPDATE_DROP" }) do
    pcall(eventFrame.RegisterEvent, eventFrame, ev)
end
eventFrame:RegisterEvent("CHAT_MSG_WHISPER")
eventFrame:RegisterEvent("PLAYER_DEAD")
eventFrame:RegisterEvent("PLAYER_XP_UPDATE")
eventFrame:RegisterEvent("UPDATE_FACTION")
eventFrame:RegisterEvent("UNIT_AURA")
eventFrame:RegisterEvent("PET_UI_UPDATE")
eventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
eventFrame:RegisterEvent("MINIMAP_UPDATE_TRACKING")
-- 击杀统计探针：这个客户端可能没有 CLEU，先登记一批候选事件，计次用 /adi kills 看
for _, ev in ipairs({ "COMBAT_LOG_EVENT", "UNIT_DIED", "CHAT_MSG_COMBAT_HOSTILE_DEATH",
    "CHAT_MSG_COMBAT_XP_GAIN", "CHAT_MSG_COMBAT_MISC_INFO", "PLAYER_XP_UPDATE" }) do
    pcall(eventFrame.RegisterEvent, eventFrame, ev)
end
eventFrame:RegisterEvent("ADDON_ACTION_BLOCKED")
eventFrame:RegisterEvent("ADDON_ACTION_FORBIDDEN")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:RegisterEvent("PLAYER_ENTER_COMBAT")
eventFrame:RegisterEvent("PLAYER_SWING")
eventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
eventFrame:RegisterEvent("PLAYER_TALENT_UPDATE")
eventFrame:RegisterEvent("SPELLS_CHANGED")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
eventFrame:RegisterEvent("MERCHANT_SHOW")
eventFrame:RegisterEvent("MERCHANT_CLOSED")
eventFrame:RegisterEvent("MAIL_SHOW")
eventFrame:RegisterEvent("MAIL_CLOSED")
eventFrame:RegisterEvent("AUCTION_HOUSE_SHOW")
eventFrame:RegisterEvent("AUCTION_HOUSE_CLOSED")
eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
eventFrame:RegisterEvent("RAID_ROSTER_UPDATE")
eventFrame:RegisterEvent("PLAYER_ROLES_ASSIGNED")
eventFrame:SetScript("OnEvent", function(self, event, arg1, arg2)
    -- 探针：记录候选事件触发次数与最后一条参数
    if event == "COMBAT_LOG_EVENT" or event == "UNIT_DIED" or event == "CHAT_MSG_COMBAT_HOSTILE_DEATH"
        or event == "CHAT_MSG_COMBAT_XP_GAIN" or event == "CHAT_MSG_COMBAT_MISC_INFO"
        or event == "PLAYER_XP_UPDATE" then
        if DB then
            local dbg = DB.eventDbg
            if type(dbg) ~= "table" then dbg = {}; DB.eventDbg = dbg end
            dbg[event] = (dbg[event] or 0) + 1
            dbg.last = string.format("%s %s arg1=%s", tostring(event),
                tostring(date and date("%H:%M:%S") or ""), tostring(arg1))

            -- 本客户端没有 CLEU，击杀只能靠 UNIT_DIED（实测每只怪都会触发）
            if event == "UNIT_DIED" and DB.levelAnnounce and not AtMaxLevel() then
                local unit = Safe.String(arg1)
                local guid
                -- UNIT_DIED 的 arg1 直接就是 GUID（Creature-... / 0x...），不是单位名
                local isGuid = type(unit) == "string" and (unit:sub(1, 2) == "0x"
                    or unit:find("Creature-", 1, true) == 1 or unit:find("Player-", 1, true) == 1
                    or unit:find("Vehicle-", 1, true) == 1 or unit:find("Pet-", 1, true) == 1)
                if isGuid then
                    guid = unit
                elseif type(unit) == "string" and type(UnitGUID) == "function" then
                    local okG, g = pcall(UnitGUID, unit)
                    if okG and g then guid = g end
                end
                local targetGUID = Safe.GUID("target")
                local focusGUID = Safe.GUID("focus")
                local inCombat = (type(UnitAffectingCombat) == "function") and UnitAffectingCombat("player") or false
                -- 刚才打过/选过的目标：怪死时目标可能已经被清空，用最近一次目标 GUID 兜底
                local recent = DB.lastTarget
                local recentHit = false
                if guid and type(recent) == "table" and recent.guid == guid
                    and (GetTime() - (recent.t or 0)) <= 30 then
                    recentHit = true
                end
                local isTarget = (guid ~= nil) and ((guid == targetGUID) or (guid == focusGUID) or recentHit)
                    or (type(unit) == "string" and (unit == "target" or unit == "focus"))

                dbg.lastDied = string.format("arg1=%s guid=%s target=%s combat=%s",
                    tostring(unit), tostring(guid), tostring(targetGUID), tostring(inCombat))
                if guid then dbg.diedGuid = (dbg.diedGuid or 0) + 1 end
                if isTarget then dbg.diedTarget = (dbg.diedTarget or 0) + 1 end
                if inCombat then dbg.diedCombat = (dbg.diedCombat or 0) + 1 end

                -- 判定为“我打死的”：正在打的目标/焦点，或者至少在战斗中
                local mine = isTarget or inCombat
                local isMob = (guid == nil) or IsMobUnit(guid, nil)
                if mine and isMob then
                    if guid then
                        CountKill(guid, nil)
                    else
                        local st = EnsureCharState()
                        st.kills = (st.kills or 0) + 1
                    end
                    dbg.diedCounted = (dbg.diedCounted or 0) + 1
                end
            end
        end
    end
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        probeBlocked = event .. "：" .. tostring(arg1) .. " / " .. tostring(arg2)
        -- 只记录我们自己被拦的调用，写进存档方便定位
        if tostring(arg1) == "AutoDeclineInvite" then
            local stack = ""
            if type(debugstack) == "function" then
                local okS, s = pcall(debugstack, 2, 4, 20)
                if okS and type(s) == "string" then stack = s:gsub("\n", " | ") end
            end
            pcall(AlertDiag.Record, "BLOCKED",
                tostring(event) .. " func=" .. tostring(arg2) .. " stack=" .. stack)
        end
        return
    end
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then return end
        EnsureDB()
        -- /reload 与登录都会走到这里：清空“已通报物品”记录
        announcedItems = {}
        -- 先建小地图按钮，再建设置窗口：万一界面代码出错也不会把图标一起弄没
        pcall(CreateMinimapButton)
        local okMenu, errMenu = pcall(BuildMenu)
        if not okMenu then
            menuBuildError = tostring(errMenu)
            Print("设置窗口创建失败：" .. tostring(errMenu))
        end
        SetEnabled(DB.enabled, true)
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        announcedItems = {}
        EnsureCharState()
        if DB and DB.repBar and UpdateRepBar then pcall(UpdateRepBar, true) end
        if C_Timer and C_Timer.After then
            C_Timer.After(1.0, function() if UpdateRepBar then pcall(UpdateRepBar, true) end end)
        end
        charState.sessionStart = time()
        -- 用服务器的 /played 校准：总时长 + 当前等级已用时长
        if type(RequestTimePlayed) == "function" then
            playSeedPending = true
            pcall(RequestTimePlayed)
        end
        InstallPopupHook()
        InstallUnitMenuHook()
        pcall(EnsureAlertButtons)
        if DB and DB.raptor then
            local okR, errR = pcall(RaptorDance.Ensure)
            if not okR then
                AlertDiag.lastError = tostring(errR)
                pcall(AlertDiag.Record, "RAPTOR", "ensure err=" .. tostring(errR))
            end
        end

        -- 初始化设置（用户指定）：
        -- ① 隐藏屏幕上的 Lua 错误提示框（错误本身照常进 BugSack，只是不再刷屏），
        --    并挂 OnShow 保持隐藏——否则别的插件一报错它又冒出来
        pcall(function()
            if UIErrorsFrame then
                UIErrorsFrame:Hide()
                if not UIErrorsFrame.adiHidden and type(UIErrorsFrame.HookScript) == "function" then
                    UIErrorsFrame.adiHidden = true
                    UIErrorsFrame:HookScript("OnShow", function(f) f:Hide() end)
                end
            end
        end)
        -- ② 姓名板：显示敌方 + 最远 41 码（菜单里改过就用菜单的值）
        pcall(SetCVar, "nameplateShowEnemies", "1")
        local npDist = tonumber(DB and DB.npDistance) or 41
        if npDist < 10 then npDist = 10 end
        if npDist > 41 then npDist = 41 end
        pcall(SetCVar, "nameplateMaxDistance", tostring(npDist))
        pcall(SetCVar, "nameplateMaxDistance_v2", tostring(npDist))
        if InGuild() and type(GuildRoster) == "function" then
            pcall(GuildRoster)
        end
        if not DB._welcomed then
            DB._welcomed = true
            Print(string.format("已加载 v%s（自动拒绝：%s）。右键小地图图标可打开设置。",
                ADDON_VERSION, DB.enabled and "|cff00ff00开启|r" or "|cffff5555关闭|r"))
        end
    elseif event == "PLAYER_LOGOUT" then
        if charState and charState.sessionStart then
            local now = time()
            charState.total = (charState.total or 0) + math.max(0, now - charState.sessionStart)
            charState.sessionStart = now
        end
    elseif event == "GUILD_ROSTER_UPDATE" then
        RefreshGuildRoster()
    elseif event == "PLAYER_LEVEL_UP" then
        if DB and DB.levelAnnounce then
            local st = EnsureCharState()
            local level = tonumber(arg1) or UnitLevel("player") or 0
            local elapsed = LevelElapsedNow()
            local kills, doubleXP = st.kills or 0, st.doubleXP or 0
            local deaths = st.deaths or 0
            local now = time()
            st.total = (st.total or 0) + math.max(0, now - (st.sessionStart or now))
            st.sessionStart = now
            st.levelStart = st.total
            st.level = level
            st.kills = 0
            st.doubleXP = 0
            st.deaths = 0
            ResetKillTracking()
            SendLevelAnnounce(level, elapsed, kills, doubleXP, deaths)
        end
    elseif event == "TIME_PLAYED_MSG" then
        if playSeedPending and charState then
            playSeedPending = false
            local total = tonumber(arg1) or 0
            local levelTime = tonumber(arg2) or 0
            charState.total = total
            charState.levelStart = math.max(0, total - levelTime)
            charState.sessionStart = time()
            charState.level = UnitLevel("player") or charState.level
        end
    elseif event == "CHAT_MSG_LOOT" then
        local lootMsg, lootWho = Safe.String(arg1), Safe.String(arg2)
        lastLootEvent = string.format("arg1=%s | arg2=%s",
            lootMsg or "(secret)", tostring(lootWho or "?"))
        if DB and DB.bossLootAnnounce then
            -- 先按“副本内任何人拾取蓝装”处理；不是蓝装/不在副本再走旧逻辑（自己拾取）
            local handled = false
            local okH = pcall(function() handled = HandleInstanceRareLoot(lootMsg, lootWho) end)
            if not okH or not handled then
                HandleLootMessage(lootMsg, lootWho)
            end
        end
    elseif event == "MERCHANT_SHOW" then
        vendorOpen = true
        pcall(AutoRestockAmmo)
        pcall(RestockPaladinReagents)
        pcall(RestockMageReagents)
    elseif event == "MERCHANT_CLOSED" then
        vendorOpen = false
        suppressUntil = GetTime() + 2
    elseif event == "MAIL_SHOW" then
        mailOpen = true
    elseif event == "MAIL_CLOSED" then
        mailOpen = false
        suppressUntil = GetTime() + 2
    elseif event == "AUCTION_HOUSE_SHOW" then
        ahOpen = true
    elseif event == "AUCTION_HOUSE_CLOSED" then
        ahOpen = false
        suppressUntil = GetTime() + 2

    elseif event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_FAILED"
        or event == "UNIT_SPELLCAST_INTERRUPTED" then
        local unit = Safe.String(arg1)
        local a2 = Safe.String(arg2)
        local a3 = Safe.Number(arg3)
        if type(unit) == "string" and unit:sub(1, 6) == "player" then
            local spellName, spellID
            if type(a2) == "string" and a2 ~= "" and not a2:find("%-") then
                spellName = a2
            end
            spellID = tonumber(a3)
            if not spellName and spellID then spellName = SpellNameByID(spellID) end
            local tag = tostring(event):gsub("UNIT_SPELLCAST_", "")
            AlertDiag.casts[#AlertDiag.casts + 1] = string.format("%s：%s%s", tag,
                tostring(spellName or "?"), spellID and (" #" .. spellID) or "")
            while #AlertDiag.casts > 8 do table.remove(AlertDiag.casts, 1) end
            -- 不再写存档：施法事件太密集，会把 [RAPTOR] 取证挤出环形缓冲
        end
    elseif event == "LOOT_HISTORY_UPDATE" or event == "LOOT_HISTORY_UPDATE_ITEM"
        or event == "LOOT_HISTORY_UPDATE_DROP" then
        pcall(InstanceLoot.History)
    elseif event == "GROUP_ROSTER_UPDATE" or event == "RAID_ROSTER_UPDATE"
        or event == "PLAYER_ROLES_ASSIGNED" then
        if menu and menu:IsShown() and menu.buffText and menu.buffText:IsVisible() then
            RefreshBuffPreview()
        end
    elseif event == "PLAYER_DEAD" then
        pcall(UpdateHunterAlerts)   -- 死亡立刻清空所有提醒
        if DB and DB.levelAnnounce then
            local st = EnsureCharState()
            st.deaths = (st.deaths or 0) + 1
        end
    elseif event == "UNIT_AURA" then
        if arg1 == "player" and DB and (DB.trueshotAlert or DB.priestBuffAlert
            or DB.aspectAlert or DB.trackAlert or DB.petAlert) then
            local okU, errU = pcall(UpdateHunterAlerts)
            if not okU then
                AlertDiag.lastError = tostring(errU)
                pcall(AlertDiag.Record, "ERR", tostring(errU))
            end
        end
    elseif event == "PLAYER_SWING" then
        RaptorDance.swingCount = (RaptorDance.swingCount or 0) + 1
        if RaptorDance.swingCount <= 5 then
            pcall(AlertDiag.Record, "RAPTOR", string.format(
                "swing #%d dur=%s type=%s", RaptorDance.swingCount,
                tostring(arg1), tostring(arg2)))
        end
        if DB and DB.raptor then pcall(RaptorDance.OnSwing, arg1, arg2) end
    elseif event == "PLAYER_ENTER_COMBAT" then
        RaptorDance.attackStart = GetTime()
        RaptorDance.cycleStart = GetTime()
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- 进战立刻重算：光环型提醒会隐藏，追踪/宠物型继续显示
        pcall(UpdateHunterAlerts)
    elseif event == "PLAYER_REGEN_ENABLED" then
        for _, b in pairs(alertButtons) do
            if b.pendingCastAttrs then
                local fn = b.pendingCastAttrs
                b.pendingCastAttrs = nil
                pcall(fn)
            end
            if b.pendingAnchor then
                local fn = b.pendingAnchor
                b.pendingAnchor = nil
                pcall(fn)
            end
        end
        if alertsFrame and alertsFrame.gridPending then
            alertsFrame.gridPending = nil
            pcall(ApplyAlertGrid)
        end
        -- 脱战瞬间不要套用战斗里缓存的旧列表，直接按当前状态重算，避免闪一下
            if alertsFrame then pcall(alertsFrame.SetAlpha, alertsFrame, 1) end
        pcall(UpdateHunterAlerts)
    elseif event == "PET_UI_UPDATE" then
        pcall(UpdateHunterAlerts)
    elseif event == "PLAYER_TARGET_CHANGED" or event == "MINIMAP_UPDATE_TRACKING" then
        -- 记住最近一次选中的目标（击杀统计用：怪死瞬间 target 常已被清空）
        if event == "PLAYER_TARGET_CHANGED" and DB and UnitExists("target")
            and type(UnitGUID) == "function" then
            local okG, g = pcall(UnitGUID, "target")
            g = okG and Safe.String(g) or nil
            if g then DB.lastTarget = { guid = g, t = GetTime() } end
        end
        pcall(UpdateHunterAlerts)
    elseif event == "PLAYER_TALENT_UPDATE" or event == "SPELLS_CHANGED" then
        Tracking.improvedDirty = true   -- 脱战后再重算；战斗中沿用旧值
        RaptorDance.talentKnown = nil   -- 猛禽舞前置天赋也要重查
        pcall(UpdateHunterAlerts)
    elseif event == "PLAYER_ENTERING_WORLD" then
        if type(GuildRoster) == "function" and InGuild() then
            pcall(GuildRoster)
        end
        -- 登录 5 秒后再把「伤害数字大小」写一次：有的插件会在加载时把它重置成 1.8
        if DB and DB.textScaleSaved and type(SetCVar) == "function"
            and type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            C_Timer.After(5, function()
                if DB and DB.textScaleSaved then
                    pcall(SetCVar, "WorldTextScale_v2", string.format("%.1f", DB.textScaleSaved))
                end
            end)
        end
        -- 初始化：动作条这时通常已就绪，算一次位置写进存档（之后每次加载直接套用）
        if DB and DB.repBar then
            -- 登录后 3 秒内先不显示，等动作条把按钮摆好再出，避免看到跳动
            DB.repBarHoldUntil = GetTime() + 3
            pcall(UpdateRepBar, true)
            if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                C_Timer.After(3.1, function() if DB and DB.repBar then pcall(UpdateRepBar, true) end end)
            end
            if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
                C_Timer.After(1.5, function() if DB and DB.repBar then pcall(UpdateRepBar, true) end end)
                C_Timer.After(4, function() if DB and DB.repBar then pcall(UpdateRepBar, true) end end)
            end
        end
        -- 预创建全部提醒按钮（出战时再创建会被保护机制拦截）
        if not (InCombatLockdown and InCombatLockdown()) then
            pcall(EnsureAlertButtons)
        end
        pcall(UpdateHunterAlerts)
    elseif event == "UPDATE_FACTION" then
        UpdateRepBar()
    elseif event == "PLAYER_XP_UPDATE" then
        if DB and DB.levelAnnounce and type(GetXPExhaustion) == "function" then
            local st = EnsureCharState()
            local ex = GetXPExhaustion()
            if ex then
                local prev = st.lastExhaustion
                if prev and ex < prev then
                    st.doubleXP = (st.doubleXP or 0) + (prev - ex)
                end
                st.lastExhaustion = ex
            else
                st.lastExhaustion = nil
            end
        end
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        if type(CombatLogGetCurrentEventInfo) == "function" then
            local _, subevent, _, sourceGUID, _, sourceFlags, _, destGUID, _, destFlags = CombatLogGetCurrentEventInfo()
            subevent = Safe.String(subevent)
            sourceGUID = Safe.String(sourceGUID)
            destGUID = Safe.String(destGUID)
            sourceFlags = Safe.Number(sourceFlags)
            destFlags = Safe.Number(destFlags)
            -- 击杀统计：满级后不统计；只统计 NPC
            if DB and DB.levelAnnounce and not AtMaxLevel() then
                -- 调试计数（/adi kills 查看），只存字段，不增加顶层 local
                local dbg = DB.killDbg
                if type(dbg) ~= "table" then dbg = {}; DB.killDbg = dbg end
                dbg.total = (dbg.total or 0) + 1
                if subevent == "UNIT_DIED" then
                    dbg.died = (dbg.died or 0) + 1
                    if KillSeenConfirm(destGUID) then
                        CountKill(destGUID, destFlags)
                        dbg.counted = (dbg.counted or 0) + 1
                    end
                elseif subevent == "PARTY_KILL" then
                    dbg.partyKill = (dbg.partyKill or 0) + 1
                    CountKill(destGUID, destFlags)
                elseif subevent and subevent:find("DAMAGE", 1, true) then
                    dbg.dmg = (dbg.dmg or 0) + 1
                    if IsMobUnit(destGUID, destFlags) then
                        dbg.mobDmg = (dbg.mobDmg or 0) + 1
                        KillSeenTouch(destGUID, sourceFlags, destFlags)
                        KillCleanup()
                    end
                end
                dbg.last = string.format("%s %s src=%s(%s) dst=%s(%s) kills=%s",
                    tostring(subevent), tostring(date and date("%H:%M:%S") or ""),
                    tostring(sourceGUID), tostring(sourceFlags),
                    tostring(destGUID), tostring(destFlags),
                    tostring((EnsureCharState().kills) or 0))
            end
            if (subevent == "SPELL_AURA_APPLIED" or subevent == "SPELL_AURA_REMOVED"
                or subevent == "SPELL_AURA_APPLIED_DOSE" or subevent == "SPELL_AURA_REMOVED_DOSE")
                and destGUID and DB and (DB.trueshotAlert or DB.petAlert) then
                local myGUID = Safe.GUID("player")
                if myGUID and destGUID == myGUID then
                    pcall(UpdateHunterAlerts)
                end
            end
        end
    elseif event == "CHAT_MSG_WHISPER" then
        MaybeAutoInviteByWhisper(arg1, arg2)
    elseif event == "PARTY_INVITE_REQUEST" then
        local inviter = Safe.String(arg1)   -- 战斗中邀请人名字可能是 secret
        if DB and DB.debug then
            Print(string.format("收到组队邀请：%s（自动拒绝：%s）",
                tostring(inviter or "?"), DB.enabled and "开" or "关"))
        end
        if inviter and DB and DB.autoAcceptFriends then
            local isFriend = IsBattleNetFriend(inviter)
            local isGuild = (not isFriend) and IsGuildMember(inviter)
            if isFriend or isGuild then
                lastAutoAcceptAt = GetTime()
                if type(AcceptGroup) == "function" then
                    pcall(AcceptGroup)
                end
                if type(StaticPopup_Hide) == "function" then
                    pcall(StaticPopup_Hide, "PARTY_INVITE")
                end
                if DB.announce then
                    Print(string.format("已自动接受 %s 的组队邀请（%s）。",
                        tostring(inviter), isFriend and "战网好友" or "公会成员"))
                end
                return
            end
        end
        if DB and DB.enabled then
            DeclineInvite()
            DB.declined = (DB.declined or 0) + 1
            if inviter then AddLogEntry(inviter) end
            if DB.announce then
                Print(string.format("已自动拒绝 %s 的组队邀请（累计 %d 次）。",
                    inviter or "某人", DB.declined))
            end
            if menu and menu:IsShown() then
                RefreshMenu()
            end
        end
    end
end)

---------------------------------------------------------------------------
-- 聊天命令
---------------------------------------------------------------------------

local function FindFirstBagLink()
    local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
    local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
    if not (getSlots and getLink) then return nil end
    for bag = 0, 4 do
        for slot = 1, (getSlots(bag) or 0) do
            local l = getLink(bag, slot)
            if l then return l end
        end
    end
    return nil
end

local function BuildTestAnnounce()
    local link = FindFirstBagLink() or "|Hitem:2515:0:0:0:0:0:0|h[锋利的箭]|h"
    local coin = CoinText(1400)
    return string.format("【球门通报】各位道友，本座又得一件宝贝：%s（%s）", link, coin)
end

SLASH_AUTODECLINEINVITE1 = "/adi"
SLASH_AUTODECLINEINVITE2 = "/autodecline"
SlashCmdList["AUTODECLINEINVITE"] = function(msg)
    if not DB then EnsureDB() end
    local cleaned = string.lower((msg or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    if cleaned == "on" then
        SetEnabled(true)
    elseif cleaned == "off" then
        SetEnabled(false)
    elseif cleaned == "menu" then
        ToggleMenu()
    elseif cleaned == "cast" then
        Print("安全按钮只能由真实鼠标点击施放；请在提醒图标上左键点击。")
    elseif cleaned == "alerttest" then
        EnsureAlertButtons()
        LayoutAlerts({ trueshot = true, pet = true })
        Print(string.format("强制显示：容器=%s 宽=%d 图标1=%s 图标2=%s",
            tostring(alertsFrame:IsShown()), math.floor(alertsFrame:GetWidth() or 0),
            tostring(alertButtons.trueshot and alertButtons.trueshot:IsShown()),
            tostring(alertButtons.pet and alertButtons.pet:IsShown())))
    elseif cleaned == "gtest2" then
        local link
        local getSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
        local getLink = (C_Container and C_Container.GetContainerItemLink) or GetContainerItemLink
        if getSlots and getLink then
            for bag = 0, 4 do
                for slot = 1, (getSlots(bag) or 0) do
                    local l = getLink(bag, slot)
                    if l then link = l break end
                end
                if link then break end
            end
        end
        link = link or "|Hitem:2515:0:0:0:0:0:0|h[锋利的箭]|h"
        local ok, err = pcall(SendChatMessage, "【球门通报】带链接测试：" .. link .. " 结束", "GUILD")
        Print(string.format("带链接发送：ok=%s err=%s 链接=%s", tostring(ok), tostring(err), tostring(link)))
    elseif cleaned == "gtest3" then
        local text = BuildTestAnnounce()
        local ok, err = pcall(SendChatMessage, text, "GUILD")
        Print(string.format("完整格式立即发送：ok=%s err=%s", tostring(ok), tostring(err)))
    elseif cleaned == "gtest4" then
        local text = BuildTestAnnounce()
        if C_Timer and C_Timer.After then
            C_Timer.After(1.0, function()
                local ok, err = pcall(SendChatMessage, text, "GUILD")
                Print(string.format("完整格式延迟 1 秒发送：ok=%s err=%s", tostring(ok), tostring(err)))
            end)
            Print("已安排 1 秒后发送完整格式测试消息。")
        end
    elseif cleaned == "gtest" then
        local ok, err = pcall(SendChatMessage, "【球门通报】公会频道测试消息", "GUILD")
        Print(string.format("公会发送测试：ok=%s err=%s | GetGuildInfo=%s",
            tostring(ok), tostring(err),
            tostring((type(GetGuildInfo) == "function") and GetGuildInfo("player") or nil)))
    elseif cleaned == "rep" or cleaned == "repbar" or cleaned == "reputation" then
        local name, reaction, min, max, value = GetWatchedFaction()
        local anchorName = "无"
        if repBar and repBar.anchorFrame then
            anchorName = tostring(repBar.anchorFrame.GetName and repBar.anchorFrame:GetName() or "?")
        end
        Print(string.format("声望条：开关=%s 显示=%s 宽=%s 锚点=%s 追踪=%s 状态=%s 进度=%s/%s",
            tostring(DB and DB.repBar),
            tostring(repBar and repBar:IsShown()),
            tostring(repBar and math.floor(repBar:GetWidth() or 0)), anchorName,
            tostring(name), tostring(reaction),
            tostring(value and (value - (min or 0))), tostring(max and (max - (min or 0)))))
        if not DB.repBar then Print("提示：常规页的“开启声望经验条”没有勾选。") end
    elseif cleaned == "castprobe" then
        -- 查接口：事件里能不能直接施放技能（受保护动作 / 拦截事件）
        local function has(fn) return type(fn) == "function" end
        Print("接口存在性：" .. table.concat({
            "CastSpellByName=" .. tostring(has(CastSpellByName)),
            "CastSpellByID=" .. tostring(has(CastSpellByID)),
            "RunMacroText=" .. tostring(has(RunMacroText)),
            "UseAction=" .. tostring(has(UseAction)),
            "C_Spell.CastSpellByID=" .. tostring(C_Spell and has(C_Spell.CastSpellByID)),
            "C_Spell.CastSpellByName=" .. tostring(C_Spell and has(C_Spell.CastSpellByName)),
        }, "  "))

        local name = (ASPECTS and ASPECTS.hawk and ASPECTS.hawk.name) or "雄鹰守护"
        local ids = (ASPECTS and ASPECTS.hawk and ASPECTS.hawk.ids) or {}
        local function attempt(label, fn)
            probeBlocked = nil
            local was = PlayerHasAura(ids, name)
            local ok, err = pcall(fn)
            local blocked = probeBlocked
            probeBlocked = nil
            C_Timer.After(0.4, function()
                local now = PlayerHasAura(ids, name)
                local result
                if now and not was then
                    result = "成功放出（守护已切换）"
                elseif now and was then
                    result = "原本就是这个守护，看不出是否重放"
                else
                    result = "没有放出来"
                end
                local extra = ""
                if blocked then
                    extra = "；被拦截：" .. tostring(blocked)
                elseif not ok then
                    extra = "；调用报错：" .. tostring(err)
                end
                Print(string.format("%s → %s%s", label, result, extra))
            end)
        end

        Print("开始试放一次「" .. name .. "」，请在有敌对目标时别用；结果 0.4 秒后出。")
        if type(CastSpellByName) == "function" then
            attempt("CastSpellByName", function() return CastSpellByName(name) end)
        end
        C_Timer.After(0.6, function()
            if type(RunMacroText) == "function" then
                attempt("RunMacroText(/cast " .. name .. ")", function() return RunMacroText("/cast " .. name) end)
            end
        end)
        C_Timer.After(1.2, function()
            if C_Spell and type(C_Spell.CastSpellByID) == "function" then
                attempt("C_Spell.CastSpellByID", function() return C_Spell.CastSpellByID(ids[1] or 13165) end)
            end
        end)
        Print("结论看上面三条：能「成功放出」的接口，才可能在事件里自动施放；全都拦截的话只能点安全按钮。")
    elseif cleaned == "track" then
        local isHunter = select(2, UnitClass("player")) == "HUNTER"
        Print(string.format("追踪提示：开关=%s 猎人=%s 强化追踪=%s",
            tostring(DB and DB.trackAlert), tostring(isHunter), tostring(Tracking.Improved())))
        if UnitExists("target") then
            local ctype = Safe.Unit("UnitCreatureType", "target")
            local info = Tracking.ForType(ctype)
            Print(string.format("目标类型=%s → 追踪=%s 已在追踪=%s",
                tostring(ctype), info and info.name or "无",
                info and tostring(Tracking.IsActive(info.name)) or "-"))
        else
            Print("当前没有目标")
        end
    elseif cleaned == "rank" then
        local st = EnsureCharState()
        local rank, total = GuildClassRank(UnitLevel("player") or 0)
        Print(string.format("等级=%d 满级=%d 满级判定=%s | 本级击杀=%d 双倍=%d 死亡=%d",
            UnitLevel("player") or 0, MaxPlayerLevel(), tostring(AtMaxLevel()),
            st.kills or 0, st.doubleXP or 0, st.deaths or 0))
        if rank then
            Print(string.format("本职业排名：第 %d / %d（公会内同职业按等级）", rank, total))
        else
            Print("本职业排名：取不到（不在公会，或公会名单没加载）")
        end
        local statFn = (C_Statistics and C_Statistics.RequestStatistic) and "C_Statistics" or (type(GetStatistic) == "function" and "GetStatistic" or "无")
        Print("客户端击杀统计接口：" .. statFn)
    elseif cleaned == "btn" then
        local n = 0
        for k, b in pairs(alertButtons) do
            n = n + 1
            local t1 = (b.GetAttribute and tostring(b:GetAttribute("type1"))) or "-"
            local s0 = (b.GetAttribute and tostring(b:GetAttribute("spell"))) or "-"
            local s1 = (b.GetAttribute and tostring(b:GetAttribute("spell1"))) or "-"
            Print(string.format("%s：secure=%s 模板=%s spell=%s spell1=%s 显示=%s",
                tostring(k), tostring(b.isSecure), tostring(b.templateOK), s0, s1, tostring(b:IsShown())))
        end
        if n == 0 then Print("还没有创建任何提醒按钮。") end
    elseif cleaned == "guild" then
        local gname = (type(GetGuildInfo) == "function") and GetGuildInfo("player") or nil
        local members = (type(GetNumGuildMembers) == "function") and (GetNumGuildMembers() or 0) or 0
        Print(string.format("公会诊断：GetGuildInfo=%s InGuild=%s 成员数=%s 本地模式=%s",
            tostring(gname), tostring(InGuild()), tostring(members), tostring(DB and DB.announceLocal)))
    elseif cleaned == "castlog" then
        Print("最近施法：" .. (#AlertDiag.casts > 0 and table.concat(AlertDiag.casts, " | ") or "（还没记录到）"))
    elseif cleaned == "alertstate" then
        Print("提醒列表=" .. (#(alertLastList or {}) > 0 and table.concat(alertLastList, ",") or "（空）"))
        local parts = {}
        for k, b in pairs(alertButtons or {}) do
            if b:IsShown() then parts[#parts + 1] = "显示:" .. k end
        end
        Print("按钮状态：" .. (#parts > 0 and table.concat(parts, " ") or "全部隐藏"))
        Print(string.format("开关：牧师BUFF=%s 守护=%s 强击=%s 追踪=%s 宠物=%s",
            tostring(DB and DB.priestBuffAlert),
            tostring(DB and DB.aspectAlert), tostring(DB and DB.trueshotAlert),
            tostring(DB and DB.trackAlert), tostring(DB and DB.petAlert)))
        Print(string.format("检测：心灵之火=%s 韧=%s 自动更新错误=%s",
            tostring(PlayerHasAura({ 588, 7128, 10951, 10952, 25431 }, "心灵之火")),
            tostring(PlayerHasAura({ 1243, 1244, 1245, 2791, 10937, 10938 }, "真言术：韧")),
            tostring(AlertDiag.lastError)))
    elseif cleaned == "bufs" then
        local names = {}
        local function collect(name, id)
            if name then names[#names + 1] = tostring(name) .. "#" .. tostring(id) end
            return false
        end
        pcall(function() IterateHelpfulAuras(collect) end)
        pcall(function() IterateAuras(nil, collect) end)
        Print("自身光环（去重前）数量=" .. tostring(#names))
        local seen, uniq = {}, {}
        for _, s in ipairs(names) do
            if not seen[s] then
                seen[s] = true
                uniq[#uniq + 1] = s
            end
        end
        Print("光环：" .. (#uniq > 0 and table.concat(uniq, ", ") or "（读不到）"))
        Print(string.format("心灵之火=%s 真言术：韧=%s",
            tostring(PlayerHasAura({ 588, 7128, 10951, 10952, 25431 }, "心灵之火")),
            tostring(PlayerHasAura({ 1243, 1244, 1245, 2791, 10937, 10938 }, "真言术：韧"))))
    elseif cleaned == "loothist" then
        Print("C_LootHistory 类型：" .. tostring(type(C_LootHistory)))
        if type(C_LootHistory) == "table" then
            local names = {}
            for k, v in pairs(C_LootHistory) do
                if type(v) == "function" then names[#names + 1] = tostring(k) end
            end
            table.sort(names)
            Print("可用函数：" .. (#names > 0 and table.concat(names, ", ") or "无"))
            if type(C_LootHistory.GetNumItems) == "function" then
                local okN, n = pcall(C_LootHistory.GetNumItems)
                Print("条目数：" .. tostring(n) .. "（读取成功=" .. tostring(okN) .. "）")
                if type(C_LootHistory.GetItem) == "function" then
                    for i = 1, math.min(5, tonumber(n) or 0) do
                        local okI, item = pcall(C_LootHistory.GetItem, i)
                        if okI and type(item) == "table" then
                            Print(string.format("  %d）link=%s dest=%s/%s src=%s/%s id=%s", i,
                                tostring(item.itemLink), tostring(item.destName), tostring(item.destType),
                                tostring(item.sourceName), tostring(item.sourceType), tostring(item.itemID)))
                        else
                            Print("  " .. i .. "）读不到：" .. tostring(item))
                        end
                    end
                else
                    Print("没有 C_LootHistory.GetItem")
                end
            else
                Print("没有 C_LootHistory.GetNumItems")
            end
        end
    elseif cleaned == "loot" then
        Print("版本：" .. tostring(ADDON_VERSION))
        Print("上次战利品事件：" .. (lastLootEvent ~= "" and lastLootEvent or "（还没收到过 CHAT_MSG_LOOT）"))
        Print("上次判定结果：" .. (lastLootStatus ~= "" and lastLootStatus or "（无）")
            .. " | 开关=" .. tostring(DB and DB.itemAnnounce))
        for i = #lootHistory, 1, -1 do
            Print(string.format("记录 %d：%s", i, tostring(lootHistory[i])))
        end
    elseif cleaned == "ammo" then
        local slot, stack = FindAmmoMerchantSlot(DB and DB.ammoItemID, DB and DB.ammoName)
        Print(string.format("弹药诊断：ID=%s 名称=%s 背包=%d 目标=%s 商人槽位=%s 每堆=%s 开关=%s",
            tostring(DB and DB.ammoItemID), tostring(DB and DB.ammoName),
            CountAmmoInBags(DB and DB.ammoItemID, DB and DB.ammoName),
            tostring(DB and DB.ammoCount), tostring(slot), tostring(stack),
            tostring(DB and DB.ammoAuto)))
    elseif cleaned == "alerts" then
        local parts = {}
        if alertsFrame then
            parts[#parts + 1] = string.format("容器显示=%s 宽=%d 高=%d",
                tostring(alertsFrame:IsShown()),
                math.floor(alertsFrame:GetWidth() or 0),
                math.floor(alertsFrame:GetHeight() or 0))
        else
            parts[#parts + 1] = "容器=未创建"
        end
        for key, b in pairs(alertButtons) do
            parts[#parts + 1] = string.format("%s=%s", key, tostring(b:IsShown()))
        end
        parts[#parts + 1] = "列表=[" .. table.concat(alertLastList or {}, ",") .. "]"
        parts[#parts + 1] = "错误=" .. tostring(AlertDiag.lastError or "无")
        Print("提醒诊断：" .. table.concat(parts, "  "))
    elseif cleaned == "hidealerts" then
        LayoutAlerts({})
        Print("已强制隐藏提醒框。")
    elseif cleaned == "kills" then
        local st = EnsureCharState()
        local dbg = DB.killDbg or {}
        Print("插件版本=" .. tostring(ADDON_VERSION))
        Print(string.format("击杀统计：开关=%s 满级=%s(%s) 本级击杀=%d",
            tostring(DB.levelAnnounce), tostring(MaxPlayerLevel()), tostring(AtMaxLevel()), st.kills or 0))
        Print(string.format("日志事件=%s 伤害=%s 打怪伤害=%s 死亡=%s 队友击杀=%s 计入=%s",
            tostring(dbg.total), tostring(dbg.dmg), tostring(dbg.mobDmg),
            tostring(dbg.died), tostring(dbg.partyKill), tostring(dbg.counted)))
        Print("最近事件：" .. tostring(dbg.last or "无"))
        Print("CLEU接口：" .. tostring(type(CombatLogGetCurrentEventInfo) == "function" and "有" or "没有"))
        local ev = DB.eventDbg or {}
        local parts = {}
        for name, n in pairs(ev) do
            if type(n) == "number" then parts[#parts + 1] = name .. "=" .. n end
        end
        table.sort(parts)
        Print("候选事件触发：" .. (#parts > 0 and table.concat(parts, " ") or "一个都没触发"))
        Print("最后一条：" .. tostring(ev.last or "无"))
        local ed = DB.eventDbg or {}
        Print(string.format("UNIT_DIED：有GUID=%s 是目标/焦点=%s 战斗中=%s 计入=%s",
            tostring(ed.diedGuid), tostring(ed.diedTarget), tostring(ed.diedCombat), tostring(ed.diedCounted)))
        Print("最后一次死亡：" .. tostring(ed.lastDied or "无"))
    elseif cleaned == "cyber" then
        local btn = CyberMW.ToggleButton and CyberMW.ToggleButton() or nil
        Print(string.format("设置=%s 开关按钮=%s 当前开关=%s 检测=%s",
            tostring(DB and DB.cyberMWAuto), tostring(btn ~= nil),
            tostring(CyberMW.GetSwitch()), tostring(CyberMW.Known())))
        Print("检测详情：" .. tostring(CyberMW.debug or "无"))
    elseif cleaned == "reppos" then
        local fixed = DB and DB.repBarFixed
        if type(fixed) == "table" then
            Print(string.format("声望条缓存：left=%s right=%s x=%s y=%s w=%s",
                tostring(fixed.left), tostring(fixed.right),
                tostring(fixed.x and string.format("%.0f", fixed.x) or nil),
                tostring(fixed.y and string.format("%.0f", fixed.y) or nil),
                tostring(fixed.w and string.format("%.0f", fixed.w) or nil)))
        else
            Print("声望条缓存：没有（DB.repBarFixed 为空）")
        end
        Print(string.format("当前：显示=%s 锚点=%s 宽=%d 重试次数=%d 动作条按钮=%s",
            tostring(repBar and repBar:IsShown()),
            tostring(repBar and repBar.anchorFrame and repBar.anchorFrame.GetName and repBar.anchorFrame:GetName() or "无"),
            math.floor((repBar and repBar:GetWidth()) or 0),
            repRetryCount or 0,
            tostring((function()
                local l, r = ActionBar3Bounds()
                return (l and "找到" or "未找到") .. (r and "" or "")
            end)())))
    elseif cleaned == "why" then
        local isHunter = select(2, UnitClass("player")) == "HUNTER"
        local inCombat = (type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player"))
            or (type(InCombatLockdown) == "function" and InCombatLockdown())
        local hasTS = PlayerHasAura(TRUESHOT_SPELLS, "强击光环")
        local okKnows, knowsTS = pcall(KnowsTrueshot)
        local anyAspect = HasAnyAspect()
        local hasBeast = PlayerHasAura(ASPECTS.beast.ids, ASPECTS.beast.name)
        local hasHawk = PlayerHasAura(ASPECTS.hawk.ids, ASPECTS.hawk.name)
        local hasCheetah = PlayerHasAura(ASPECTS.cheetah.ids, ASPECTS.cheetah.name)
        local want = KnowsLaceration() and "beast" or "hawk"
        Print(string.format("why1 猎人=%s 战斗中=%s 可见BUFF=%d",
            tostring(isHunter), tostring(inCombat), HelpfulAuraCount()))
        Print(string.format("why2 强击光环：学会=%s 身上有=%s（开关=%s）",
            tostring(knowsTS), tostring(hasTS), tostring(DB and DB.trueshotAlert)))
        Print(string.format("why3 守护：任意=%s 雄鹰=%s 野兽=%s 猎豹=%s 想要=%s（开关=%s）",
            tostring(anyAspect), tostring(hasHawk), tostring(hasBeast), tostring(hasCheetah),
            want, tostring(DB and DB.aspectAlert)))
        Print(string.format("why4 宠物：存在=%s 独来独往=%s（开关=%s）",
            tostring(UnitExists("pet")), tostring(HasLoneWolf()), tostring(DB and DB.petAlert)))
        if UnitExists("target") then
            local ctype = Safe.Unit("UnitCreatureType", "target")
            local info = Tracking.ForType(ctype)
            Print(string.format("why5 追踪：开关=%s 天赋=%s 目标=%s 类型=%s 可攻击=%s 已死=%s 被占=%s → %s 已追踪=%s",
                tostring(DB and DB.trackAlert), tostring(Tracking.Improved()),
                tostring(Safe.Unit("UnitName", "target")), tostring(ctype),
                tostring(type(UnitCanAttack) == "function" and UnitCanAttack("player", "target")),
                tostring(type(UnitIsDead) == "function" and UnitIsDead("target")),
                tostring(type(UnitIsTapDenied) == "function" and UnitIsTapDenied("target")),
                info and info.name or "无",
                info and tostring(Tracking.IsActive(info.name)) or "-"))
        else
            Print(string.format("why5 追踪：没有目标（开关=%s 天赋=%s）",
                tostring(DB and DB.trackAlert), tostring(Tracking.Improved())))
        end
        Print("why6 当前提醒列表=[" .. table.concat(alertLastList or {}, ",") .. "]")
        Print("why7 强化追踪检测详情：" .. tostring(Tracking.debug or "未检测"))
        Print("why8 最终判定（已默认为已点出）=" .. tostring(Tracking.Improved()))
    elseif cleaned == "tsf" then
        local ok, err = pcall(UpdateHunterAlerts)
        Print(string.format("刷新%s；提醒框显示=%s，容器=%s",
            ok and "成功" or ("失败：" .. tostring(err)),
            tostring(alertsFrame and alertsFrame:IsShown()),
            tostring(alertsFrame ~= nil)))
    elseif cleaned == "ts" then
        local isHunter = select(2, UnitClass("player")) == "HUNTER"
        local knows = KnowsTrueshot()
        local has = PlayerHasAura(TRUESHOT_SPELLS, "强击光环")
        local inCombat = (type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player"))
            or (type(InCombatLockdown) == "function" and InCombatLockdown())
        local anyAspect = HasAnyAspect()
        local want = inCombat and (KnowsLaceration() and "beast" or "hawk") or "cheetah"
        local hasBeast = PlayerHasAura(ASPECTS.beast.ids, ASPECTS.beast.name)
        local hasHawk = PlayerHasAura(ASPECTS.hawk.ids, ASPECTS.hawk.name)
        local hasCheetah = PlayerHasAura(ASPECTS.cheetah.ids, ASPECTS.cheetah.name)
        Print(string.format("诊断：猎人=%s 天赋=%s 光环=%s 可见buff=%d 开关=%s 宠物=%s 独来独往=%s 宠物开关=%s",
            tostring(isHunter), tostring(knows), tostring(has),
            HelpfulAuraCount(), tostring(DB and DB.trueshotAlert),
            tostring(UnitExists("pet")), tostring(HasLoneWolf()),
            tostring(DB and DB.petAlert)))
        Print(string.format("守护：战斗中=%s 想要=%s 任意守护=%s 已有[野兽=%s 雄鹰=%s 猎豹=%s] 开关=%s 裂伤打击=%s",
            tostring(inCombat), tostring(want), tostring(anyAspect),
            tostring(hasBeast), tostring(hasHawk), tostring(hasCheetah),
            tostring(DB and DB.aspectAlert), tostring(KnowsLaceration())))
    elseif cleaned == "auras" then
        local list = {}
        IterateHelpfulAuras(function(name, spellId)
            list[#list + 1] = string.format("%s(%s)", tostring(name), tostring(spellId))
            return false
        end)
        Print("可见 BUFF " .. #list .. " 个：" .. table.concat(list, "，"))
    elseif cleaned == "gather" or cleaned == "gatherdiag" then
        GatherAlert.Diagnose()
    elseif cleaned == "gathertest" then
        GatherAlert.Test()
    elseif cleaned == "gprobe" then
        GatherAlert.Probe()
    elseif cleaned == "reset" then
        DB.declined = 0
        RefreshMenu()
        Print("计数已重置。")
    elseif cleaned == "" then
        SetEnabled(not DB.enabled)
    elseif cleaned == "help" then
        Print("命令：on / off / menu / reset / rep / ts / auras / loot / ammo / alerts / guild / gather / gathertest / gprobe / rank / castprobe / track / why / kills / reppos / cyber / loothist / help")
    else
        Print("未知命令：" .. tostring(cleaned))
        Print("可用命令：on / off / menu / reset / rep / ts / auras / loot / ammo / alerts / guild / gather / gathertest / gprobe / rank / castprobe / track / why / help")
    end
end