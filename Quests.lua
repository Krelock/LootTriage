-- LootTriage's quest items: bag items a quest asks for are never suggested for
-- deletion. They come from your quest log's objectives and, on Classic Era and WoW
-- Forever, from QuestItems.lua's list of what the original game's quests ask for.
--
-- Sections: Quest log, Quests given up, Quest list, Leftovers, Events.
local _, ns = ...

local ipairs, pairs, wipe = ipairs, pairs, wipe
local After = C_Timer.After
local band = bit and bit.band

local IS_RETAIL, events, loot = ns.IS_RETAIL, ns.events, ns.loot
local ORIGINAL_QUESTS = ns.IS_ERA or ns.IS_FOREVER -- later games replaced them
local CLASS_QUEST = ns.CLASS_QUEST

---------------------------------------------------------------------------
-- Quest log
---------------------------------------------------------------------------
-- An objective names its item but gives no item ID, so items match by name.

-- The list is the original game's quests: elsewhere it's the quest log only.
local questItems = ORIGINAL_QUESTS and ns.questItems or {}
local questRaces = ns.questRaces or {}
local questClasses = ns.questClasses or {}
local repeatableQuests = ns.repeatableQuests or {}
local QuestLog = C_QuestLog
local IsQuestDone = QuestLog and QuestLog.IsQuestFlaggedCompleted
local logNames, freshNames = {}, {} -- [item name] = quest title, or true
local logRead, checkQueued = false, false
local playerLevel -- from PLAYER_LEVEL_UP, when UnitLevel can still say the old level

-- "Murloc Eye: 2/3" or "2/3 Murloc Eye" -> "Murloc Eye"
local function ObjectiveItem(text)
    return text:match("^(.-):%s*%d+%s*/%s*%d+%s*$") or text:match("^%s*%d+%s*/%s*%d+%s+(.-)%s*$") or text
end

local function AddQuest(questID, title)
    for _, o in ipairs(QuestLog.GetQuestObjectives(questID) or {}) do
        if o.type == "item" and o.text then freshNames[ObjectiveItem(o.text)] = title or true end
    end
end

-- Classic Era's and Mists' quest log can leave out the quests under a collapsed
-- header, so the quests seen in it are remembered, and count while you're on them.
local MAX_LOG_ENTRIES = 100
local listed = {} -- [questID] = true: in the log this time
local function ReadOldQuestLog()
    local known = ns.charDB.quests
    wipe(listed)
    for i = 1, MAX_LOG_ENTRIES do
        local title, _, _, isHeader, _, _, _, questID = GetQuestLogTitle(i)
        if not title then break end
        if not isHeader and questID then
            listed[questID], known[questID] = true, title
            AddQuest(questID, title)
        end
    end
    for questID, title in pairs(known) do
        if not listed[questID] and QuestLog.IsOnQuest(questID) then AddQuest(questID, title) end
    end
end

-- Reads the log's item objectives; true if they changed.
local function ReadQuestLog()
    logRead = true
    wipe(freshNames)
    if QuestLog and QuestLog.GetNumQuestLogEntries then
        for i = 1, QuestLog.GetNumQuestLogEntries() do
            local info = QuestLog.GetInfo(i)
            if info and not info.isHeader and info.questID then AddQuest(info.questID, info.title) end
        end
    elseif QuestLog and GetQuestLogTitle then
        ReadOldQuestLog()
    end
    local changed = false
    for name in pairs(freshNames) do
        if not logNames[name] then changed = true break end
    end
    for name in pairs(logNames) do
        if not freshNames[name] then changed = true break end
    end
    logNames, freshNames = freshNames, logNames
    return changed
end

---------------------------------------------------------------------------
-- Quests given up
---------------------------------------------------------------------------
-- A quest is over once it's done or you abandoned it, until you take it again.
-- LootTriageCharDB.abandoned keeps the abandoned ones: [questID] = true.

local turnedIn -- the last quest handed in

local function IsQuestOver(questID)
    return IsQuestDone ~= nil and IsQuestDone(questID) or ns.charDB.abandoned[questID] == true
end

-- A quest handed in is removed from the log too, before or after QUEST_TURNED_IN.
local function OnQuestChanged(event, questID)
    local abandoned = ns.charDB.abandoned
    if event == "QUEST_REMOVED" then
        ns.charDB.quests[questID] = nil
        if questID == turnedIn then return end
        abandoned[questID] = true
    else
        turnedIn = event == "QUEST_TURNED_IN" and questID or nil
        abandoned[questID] = nil
    end
    ns.OnOptionsChanged()
end

---------------------------------------------------------------------------
-- Quest list
---------------------------------------------------------------------------
-- A quest not picked up yet keeps its items until it's done (a repeatable one
-- always, with its own setting), if your race, class and level fit.

-- Race and class masks: bit n-1 is ID n.
local function Bit(id) return id and id > 0 and 2 ^ (id - 1) or 0 end

local function CanDo(questID)
    local races, classes = questRaces[questID], questClasses[questID]
    if not band or not (races or classes) then return true end
    return (not races or band(races, Bit(select(3, UnitRace("player")))) ~= 0)
        and (not classes or band(classes, Bit(select(3, UnitClass("player")))) ~= 0)
end

-- Within Quest levels above yours, and not gray (Blizzard's quest colors) with
-- Skip low-level quests on.
local questMinLevels = ns.questMinLevels or {}
local questLevels = ns.questLevels or {}
local TrivialRange = UnitQuestTrivialLevelRange or GetQuestGreenRange
local function LevelFits(questID, level)
    local minLevel, questLevel = questMinLevels[questID], questLevels[questID]
    if minLevel and minLevel > level + ns.db.questLevelsAbove then return false end
    if ns.db.skipGrayQuests and questLevel and TrivialRange
            and level - questLevel > TrivialRange("player") then
        return false
    end
    return true
end

-- A quest's name in the game's language. Until the game has loaded the quest,
-- its ID, and the game is asked for it.
local function QuestTitle(questID)
    local Title = QuestLog and (QuestLog.GetTitleForQuestID or QuestLog.GetQuestInfo)
    local title = Title and Title(questID)
    if title then return title end
    if QuestLog and QuestLog.RequestLoadQuestByID then
        QuestLog.RequestLoadQuestByID(questID)
        events:RegisterEvent("QUEST_DATA_LOAD_RESULT")
    end
    return ("Quest %d"):format(questID)
end

-- Whether a quest keeps the item. With `found`, calls found(quest name or nil,
-- "log", "repeatable" or nil) for each quest that does.
local function NeededForQuest(itemID, name, found)
    if ns.db.keepQuestItems and name then
        if not logRead then ReadQuestLog() end
        local title = logNames[name]
        if title then
            if not found then return true end
            found(type(title) == "string" and title or nil, "log")
        end
    end
    local quests = questItems[itemID]
    if not quests then return false end
    local level = playerLevel or UnitLevel("player")
    for _, questID in ipairs(quests) do
        if CanDo(questID) then
            local repeatable = repeatableQuests[questID]
            local keep
            if repeatable then
                keep = ns.db.keepRepeatableQuestItems
            else
                keep = ns.db.keepUnstartedQuestItems and not IsQuestOver(questID)
                    and LevelFits(questID, level)
            end
            if keep then
                if not found then return true end
                found(QuestTitle(questID), repeatable and "repeatable" or nil)
            end
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Leftovers
---------------------------------------------------------------------------
-- A quest item is a leftover when it starts a quest you've done, or when every
-- quest you can do that asks for it is done (the list's, on Classic Era and WoW Forever).

local leftoverItems = ORIGINAL_QUESTS and ns.leftoverItems or {}

-- IsOver(questID) says whether one is over; a single quest is just its ID.
local function AllOver(quests, IsOver)
    if type(quests) == "number" then return CanDo(quests) and IsOver(quests) end
    local any = false
    for _, questID in ipairs(quests) do
        if CanDo(questID) then
            if not IsOver(questID) then return false end
            any = true
        end
    end
    return any
end

local function IsLeftover(itemID, quest)
    if not IsQuestDone then return false end
    if quest and quest.questID then return IsQuestDone(quest.questID) end
    local quests = leftoverItems[itemID]
    return quests ~= nil and AllOver(quests, IsQuestDone)
end

-- Items of the Quest class a vendor buys: the game doesn't mark them as quest
-- items. Some aren't in the lists: pages and map pieces you combine into what the
-- quest asks for, and items of WoW Forever's own quests.
local moreQuestItems = {
    [5768] = 1174, [5769] = 1099,                   -- Gnome and Goblin Race Ticket
    [9251] = 2882, [9252] = 2882, [9253] = 2882,    -- Cuergo's map fragments
    [10450] = 3381,                                 -- Undamaged Hippogryph Feather
    [221359] = 82084, [221360] = 82084, [221361] = 82084, -- A Lesson in Literacy
    [235256] = 86747,                               -- Severed Legashi Horn
    [249695] = 92067,                               -- Fel-Tainted Flesh
    [263439] = 93925,                               -- Deadwood Tribal Beads
    [273050] = { 96246, 97327 },                    -- Blackmaw Pouch
    [274041] = { 96376, 96377, 96379 },             -- Document Box
    [277153] = 96266,                               -- Intricate Filigree
    [281246] = 97291, [281300] = 97291,             -- Toxic Skullcap, Blisterweed
}
for page = 16645, 16656 do moreQuestItems[page] = 6504 end -- Shredder Operating Manual
questRaces[96376], questRaces[96377], questRaces[97291] = 178, 77, 178 -- Horde, Alliance, Horde

-- For an item of the Quest class: "kept", or "over" once its quests are. One
-- whose quests aren't known is always kept (on Mists, all of them). Nil for other items.
local function QuestClassItem(itemID, classID)
    if IS_RETAIL or classID ~= CLASS_QUEST or not ns.db.keepQuestClass then return end
    local quests = ORIGINAL_QUESTS and (questItems[itemID] or leftoverItems[itemID] or moreQuestItems[itemID])
    return quests and AllOver(quests, IsQuestOver) and "over" or "kept"
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function CheckQuestLog()
    checkQueued = false
    if ReadQuestLog() then ns.OnOptionsChanged() end
end

-- QUEST_LOG_UPDATE comes often: the log is read once a frame while the bags or
-- the loot window are open, and otherwise by the next scan.
local function OnQuestLogUpdate(event)
    -- A quest's name came: draw the tooltip that asked for it again.
    if event == "QUEST_DATA_LOAD_RESULT" then
        events:UnregisterEvent("QUEST_DATA_LOAD_RESULT")
        if GameTooltip:IsShown() and GameTooltip.RefreshData then GameTooltip:RefreshData() end
        return
    end
    if loot.open or ns.BagsOpen() then
        if not checkQueued then
            checkQueued = true
            After(0, CheckQuestLog)
        end
    else
        logRead = false
    end
end

local function OnLevelUp(level)
    playerLevel = level
    if ns.db.keepUnstartedQuestItems then ns.OnOptionsChanged() end
end

ns.QuestClassItem, ns.OnQuestChanged = QuestClassItem, OnQuestChanged
ns.NeededForQuest, ns.OnQuestLogUpdate, ns.OnLevelUp, ns.IsLeftover = NeededForQuest, OnQuestLogUpdate, OnLevelUp, IsLeftover
