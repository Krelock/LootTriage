-- LootTriage: looting with full bags, a gold coin marks the loot worth making
-- room for, and your bags number what to delete for it, cheapest first.
--
-- Files, in load order (they share through the addon table `ns`):
--   QuestItems.lua  items the original game's quests ask for (generated)
--   LootTriage.lua  settings, the bag scan, loading and events
--   Quests.lua      items quests need
--   Bags.lua        highlights, kept items and marks in the bags, Baganator's junk
--   Sorting.lua     junk to a corner after Blizzard's sort
--   Loot.lua        coins on loot when bags are full
--   Tooltip.lua     LootTriage's tooltip lines
--   WhatsNew.lua    the patch notes dialog
--   Settings.lua    the settings pages and /lt
--
-- Sections: Settings, Shared, Scanning, Loading.
local ADDON_NAME, ns = ...

local C_Container = C_Container
local GetContainerItemInfo = C_Container.GetContainerItemInfo
local GetContainerNumSlots = C_Container.GetContainerNumSlots
local GetContainerNumFreeSlots = C_Container.GetContainerNumFreeSlots
local GetContainerItemQuestInfo = C_Container.GetContainerItemQuestInfo
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local ipairs, pairs, wipe = ipairs, pairs, wipe
local sort, floor = table.sort, math.floor

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

-- Show highlights (highlightMode).
local SHOW_OFF, SHOW_LOOTING, SHOW_NEARLY_FULL, SHOW_ALWAYS = 0, 1, 2, 3
local NEARLY_FULL_SLOTS = 4 -- free slots or fewer

-- Junk after sorting (sortCorner).
local SORT_OFF, SORT_BOTTOM_RIGHT, SORT_TOP_LEFT = 0, 1, 2

-- Mark items (markItems): none, items a quest keeps, every kept item.
local MARK_OFF, MARK_QUESTS, MARK_ALL = 0, 1, 2


-- The game, by its interface number: Classic Era 11509, WoW Forever 16001, Mists
-- of Pandaria Classic 50504, Retail 120100.
local INTERFACE = select(4, GetBuildInfo()) or 0
local IS_RETAIL = INTERFACE >= 100000
local IS_ERA = INTERFACE < 16000
local IS_FOREVER = not IS_ERA and INTERFACE < 20000
local IS_MISTS = not (IS_RETAIL or IS_ERA or IS_FOREVER)

local defaults = {
    highlightMode = SHOW_LOOTING, -- when bag items are highlighted
    count = 5,              -- items highlighted outside looting
    maxQuality = IS_RETAIL and 2 or 1, -- 0 grays only, 1 and whites, 2 and greens
    keepPotions = true,     -- never highlighted: potions, elixirs, flasks
    keepFood = true,        -- food and drink
    keepBandages = true,
    keepScrolls = true,
    keepConsumables = true, -- other consumables
    keepReagents = true,    -- crafting materials
    reagentsMyProfessions = false, -- only the materials your professions use
    keepSpellReagents = true, -- Rune of Teleportation, Light Feather...
    keepTools = true,       -- profession tools, fishing poles
    keepRecipes = true,
    keepUsableGear = false, -- weapons and armor your class can use
    keepBoEGear = false,    -- bind-on-equip gear not bound yet
    keepBags = true,        -- bags and quivers
    keepAmmo = true,        -- arrows and bullets
    keepWaylaidCrates = false, -- WoW Forever's Waylaid crates
    keepQuestItems = true,  -- items for quests in your log
    keepUnstartedQuestItems = false, -- items for quests not picked up yet
    keepRepeatableQuestItems = false,
    keepQuestClass = true,  -- quest items a vendor buys, until their quests are over
    leftoverQuestItems = false, -- quest items whose quests are all done can be suggested
    markItems = 0,          -- marks on kept bag items (MARK_*)
    skipGrayQuests = false,
    questLevelsAbove = 60,  -- quests up to this many levels above yours (60: all)
    sortCorner = SORT_BOTTOM_RIGHT, -- where junk goes after a bag sort
    closeGaps = false,      -- the other items close up after a sort
    lootAdvice = true,      -- coins on loot when bags are full
    tooltipLines = true,    -- LootTriage's lines in item tooltips
    trashButton = false,    -- the loot window's delete button
    doubleClickLoot = false, -- double-clicking loot deletes the bag item numbered for it
    auctionPrices = false,  -- the auction price when it's above the vendor's
    priceSource = "",       -- the price addon used (PRICE_SOURCES' key; the first installed)
    auctionMaxAge = 14,     -- days
    auctionCutPercent = 0,
    keep = {},              -- [itemID] = true: kept, never suggested
    keepClick = 3,          -- the click that keeps a bag item (KEEP_CLICKS, 0 off)
    settingsWindowFailed = false, -- the version whose settings window errored on opening
}

-- Clicks that keep a bag item.
local KEEP_CLICKS = {
    [1] = { name = "Ctrl+Left-click", ctrl = true, button = "LeftButton" },
    [2] = { name = "Ctrl+Right-click", ctrl = true, button = "RightButton" },
    [3] = { name = "Alt+Left-click", alt = true, button = "LeftButton" },
    [4] = { name = "Alt+Right-click", alt = true, button = "RightButton" },
}
local KEEP_CLICK_OFF = 0

-- Tools the game doesn't flag as tools.
local TOOL_ITEMS = {
    [4471] = true,  -- Flint and Tinder
    [2901] = true,  -- Mining Pick
    [5956] = true,  -- Blacksmith Hammer
    [7005] = true,  -- Skinning Knife
    [6219] = true,  -- Arclight Spanner
    [10498] = true, -- Gyromatic Micro-Adjustor
    [9149] = true,  -- Philosopher's Stone
    [6218] = true,  -- Runed Copper Rod
    [6339] = true,  -- Runed Silver Rod
    [11130] = true, -- Runed Golden Rod
    [11145] = true, -- Runed Truesilver Rod
    [16207] = true, -- Runed Arcanite Rod
}
if IS_MISTS then
    -- The later enchanting rods, Jeweler's Kit and Virtuoso Inking Set.
    for _, id in ipairs({ 22461, 22462, 22463, 44452, 52723, 20815, 39505 }) do TOOL_ITEMS[id] = true end
end

-- WoW Forever's Waylaid crates: a vendor pays nothing for them, so they count
-- as worth nothing, whatever their quality.
local WAYLAID_CRATES = {}
if IS_FOREVER then
    WAYLAID_CRATES[248549] = true -- Waylaid Crate, before its label is read
    for id = 248682, 248699 do WAYLAID_CRATES[id] = true end
    for id = 248702, 248713 do WAYLAID_CRATES[id] = true end
end

-- Item classes (Enum.ItemClass) and subclasses.
local CLASS_CONSUMABLE = 0
local CLASS_CONTAINER = 1
local CLASS_WEAPON = 2
local CLASS_GEM = 3
local CLASS_ARMOR = 4
local CLASS_REAGENT = 5
local CLASS_PROJECTILE = 6
local CLASS_TRADEGOODS = 7
local CLASS_RECIPE = 9
local CLASS_QUIVER = 11
local CLASS_QUEST = 12
local CLASS_MISC = 15
local CLASS_GLYPH = 16
local CLASS_PROFESSION = 19
local SUBCLASS_FISHING_POLE = 20
local SUBCLASS_MISC_REAGENT = 1 -- spell reagents
local BIND_ON_EQUIP = 2
local BIND_QUEST = 4

-- Classic Era files some items under another type than what they are: quest items,
-- spell reagents and materials. Here they count as what they are.
local eraClasses = {}
if IS_ERA then
    local function CountAs(class, subclass, items)
        local kind = { class = class, subclass = subclass }
        for _, id in ipairs(items) do eraClasses[id] = kind end
    end
    CountAs(CLASS_QUEST, 0, {
        732, 1274, 2798, 3164, 3340, 4582, 5117, 5134, 8483, 9327, 9443, 11018, 11040, 11404, 11407, 11885, 13890, 18945, 21939,
        2725, 2728, 2730, 2732, 2734, 2735, 2738, 2740, 2742, 2744, 2745, 2748, 2749, 2750, 2751, -- Green Hills of Stranglethorn
        16645, 16646, 16647, 16648, 16649, 16650, 16651, 16652, 16653, 16654, 16655, 16656, -- Shredder Operating Manual
        20518, 20526, 20527, 20528, 20531, 20532, 20533, 20535, 20540, 20542, 20543, 20544, -- Twilight's Hammer scrolls
        20541, 20545, 20552, 20676, 20677, 20678, 20679, -- Decoded Twilight Text
        221359, 221360, 221361, 221545, 221547, -- Season of Discovery
    })
    CountAs(CLASS_MISC, SUBCLASS_MISC_REAGENT, {
        2895, 2896, 2927, 2928, 2930, 5024, 5140, 5172, 5173, 5517, 5518, 5565, 5654, 8147, 8148, 8923, 8924, 16583,
        17019, 17020, 17021, 17024, 17026, 17027, 17028, 17029, 17031, 17032, 17033, 17034, 17035, 17036, 17037, 17038,
        17056, 17057, 17058, 21177,
    })
    CountAs(CLASS_TRADEGOODS, 0, { -- scales, clams and the like
        4589, 5523, 5524, 7286, 7287, 7392, 7973, 8154, 8165, 15408, 15412, 15414, 15415, 15416, 20381, 20498, 20500, 20501,
    })
    CountAs(CLASS_CONSUMABLE, 0, { 19296, 19297, 19298, 21713 }) -- Darkmoon prizes, Elune's Candle
end

local function ItemClass(itemID, classID, subclassID)
    local kind = eraClasses[itemID]
    if kind then return kind.class, kind.subclass end
    return classID, subclassID
end

-- Consumables' subclasses: the kind each is kept as, and its setting.
local CONSUMABLE_KINDS = {
    [1] = { "potion or elixir", "keepPotions" }, -- potions
    [2] = { "potion or elixir", "keepPotions" }, -- elixirs
    [3] = { "potion or elixir", "keepPotions" }, -- flasks
    [4] = { "scroll", "keepScrolls" },
    [5] = { "food or drink", "keepFood" },
    [7] = { "bandage", "keepBandages" },
}

-- Profession skill lines, and the trade goods subclasses each one uses.
local ALCHEMY, BLACKSMITHING, ENCHANTING, ENGINEERING = 171, 164, 333, 202
local LEATHERWORKING, TAILORING, MINING, COOKING, FIRST_AID = 165, 197, 186, 185, 129
local CRAFTING_SKILLS = { ALCHEMY, BLACKSMITHING, ENCHANTING, ENGINEERING, LEATHERWORKING, TAILORING, MINING, COOKING, FIRST_AID }
local MATERIAL_SKILLS = {
    [1] = { ENGINEERING },                          -- parts
    [2] = { ENGINEERING },                          -- explosives
    [3] = { ENGINEERING },                          -- devices
    [5] = { TAILORING, FIRST_AID },                 -- cloth
    [6] = { LEATHERWORKING },                       -- leather
    [7] = { BLACKSMITHING, ENGINEERING, MINING },   -- metal and stone
    [8] = { COOKING },                              -- meat
    [9] = { ALCHEMY },                              -- herbs
    [12] = { ENCHANTING },                          -- enchanting
}

-- What each class can wear and wield: armor and weapon subclasses. Rings,
-- necks, trinkets and the like (armor subclass 0) and miscellaneous weapons
-- (14) fit everyone. Other games' classes count as able to use anything.
local function Set(...)
    local t = {}
    for i = 1, select("#", ...) do t[select(i, ...)] = true end
    return t
end
local GEAR = {
    WARRIOR = { armor = Set(1, 2, 3, 4, 6), weapon = Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 13, 15, 16, 18) },
    PALADIN = { armor = Set(1, 2, 3, 4, 6, 7), weapon = Set(0, 1, 4, 5, 6, 7, 8) },
    HUNTER = { armor = Set(1, 2, 3), weapon = Set(0, 1, 2, 3, 6, 7, 8, 10, 13, 15, 16, 18) },
    ROGUE = { armor = Set(1, 2), weapon = Set(2, 3, 4, 7, 13, 15, 16, 18) },
    PRIEST = { armor = Set(1), weapon = Set(4, 10, 15, 19) },
    SHAMAN = { armor = Set(1, 2, 3, 6, 9), weapon = Set(0, 1, 4, 5, 10, 13, 15) },
    MAGE = { armor = Set(1), weapon = Set(7, 10, 15, 19) },
    WARLOCK = { armor = Set(1), weapon = Set(7, 10, 15, 19) },
    DRUID = { armor = Set(1, 2, 8), weapon = Set(4, 5, 10, 13, 15) },
}
if IS_MISTS then
    GEAR.ROGUE.weapon[0], GEAR.DRUID.weapon[6] = true, true -- axes, polearms
end

local LAST_BAG = NUM_BAG_SLOTS or 4
-- Classic Era and Mists list a reagent bag too, but have none, and their bank bags
-- start at its number.
local REAGENT_BAG = (IS_RETAIL or IS_FOREVER) and Enum.BagIndex and Enum.BagIndex.ReagentBag or nil
local LAST_ANY_BAG = (REAGENT_BAG and REAGENT_BAG > LAST_BAG) and REAGENT_BAG or LAST_BAG
local RequestLoadItemData = C_Item and C_Item.RequestLoadItemDataByID

---------------------------------------------------------------------------
-- Shared
---------------------------------------------------------------------------

local db -- LootTriageDB, once it's loaded
local events = CreateFrame("Frame")

-- The loot window, kept by Loot.lua. open: LOOT_OPENED to LOOT_CLOSED (the
-- window fades out after closing, so it can't tell). session: looting with full
-- bags, the bags showing each loot item's pair instead of the cheapest items.
local loot = { open = false, session = false }
-- [lootSlot] = the bag item to delete for that loot (see Loot.lua).
local lootPairs = {}

local candidates = {}  -- deletable bag items, the first to delete first
local entryPool = {}   -- spare candidate tables
local normalBags = {}
local pendingInfo = false

-- A bag slot as one number, so no strings are built.
local function SlotKey(bag, slot)
    return bag * 1000 + slot
end

local function Print(msg)
    print("|cff33ff99LootTriage|r: " .. msg)
end

local function MoneyText(copper)
    if copper <= 0 then return "no vendor value" end
    if GetMoneyString then return GetMoneyString(copper, true) end
    return copper .. "c"
end

local function ValueText(e)
    return MoneyText(e.value) .. (e.auction and " at auction" or "")
end

local function ItemIDFromLink(link)
    return link and tonumber(link:match("item:(%d+)"))
end

-- Your regular bags (family 0): room in a profession or reagent bag doesn't
-- help when they're full. The table is reused.
local function NormalBags()
    wipe(normalBags)
    for bag = 0, LAST_BAG do
        local _, family = GetContainerNumFreeSlots(bag)
        if (family or 0) == 0 and GetContainerNumSlots(bag) > 0 then
            normalBags[#normalBags + 1] = bag
        end
    end
    return normalBags
end

local function FreeSlots()
    local free = 0
    for bag = 0, LAST_BAG do
        local n, family = GetContainerNumFreeSlots(bag)
        if (family or 0) == 0 then free = free + (n or 0) end
    end
    return free
end

---------------------------------------------------------------------------
-- Scanning
---------------------------------------------------------------------------
-- Which bag items may be suggested for deletion, what each is worth, and in
-- what order.

-- A white or better item of a kind the settings keep: the kind, for the tooltip.
-- Your professions (skill line -> true), read again when your skills change.
local professions
local function ReadProfessions()
    local known = {}
    local Info = C_SkillInfo and C_SkillInfo.GetSkillLineInfoByID
    if Info then
        for _, skill in ipairs(CRAFTING_SKILLS) do
            if Info(skill) then known[skill] = true end -- nil for one you don't have
        end
    end
    return known
end

-- Whether a crafting material is one your professions use (by its kind: cloth
-- for tailoring and first aid, herbs for alchemy...). Materials of no one
-- profession count for any. Only on WoW Forever: Classic Era has one kind for all
-- materials, and later games have other professions.
local function UsedByYourProfessions(classID, subclassID)
    if not IS_FOREVER then return true end
    professions = professions or ReadProfessions()
    local skills = classID == CLASS_TRADEGOODS and MATERIAL_SKILLS[subclassID] or CRAFTING_SKILLS
    for _, skill in ipairs(skills) do
        if professions[skill] then return true end
    end
    return false
end

-- SKILL_LINES_CHANGED (skill-ups too): the highlights again if your professions changed.
local function OnSkillsChanged()
    if not professions then return end
    local known = ReadProfessions()
    for _, skill in ipairs(CRAFTING_SKILLS) do
        if (known[skill] or false) ~= (professions[skill] or false) then
            professions = known
            if db.keepReagents and db.reagentsMyProfessions then ns.OnOptionsChanged() end
            return
        end
    end
end

-- Gear your class can wear or wield, whatever its level. Retail: all of it.
local function CanUseGear(classID, subclassID)
    if IS_RETAIL then return true end
    local gear = GEAR[select(2, UnitClass("player"))]
    if not gear then return true end
    if classID == CLASS_ARMOR then return subclassID == 0 or gear.armor[subclassID] == true end
    return subclassID == 14 or gear.weapon[subclassID] == true
end

local function IsProtected(itemID, classID, subclassID, isCraftingReagent, bindType, isBound)
    -- Labeled crates count as crafting reagents to the game.
    if WAYLAID_CRATES[itemID] then return db.keepWaylaidCrates and "Waylaid crate" or nil end
    if db.keepReagents and (isCraftingReagent or classID == CLASS_REAGENT or classID == CLASS_TRADEGOODS)
            and (not db.reagentsMyProfessions or UsedByYourProfessions(classID, subclassID)) then
        return "crafting material"
    end
    if IS_MISTS then
        if db.keepReagents and classID == CLASS_GEM then return "crafting material" end
        if db.keepConsumables and classID == CLASS_GLYPH then return "consumable" end
    end
    if db.keepSpellReagents and classID == CLASS_MISC and subclassID == SUBCLASS_MISC_REAGENT then return "spell reagent" end
    if db.keepTools and (TOOL_ITEMS[itemID] or classID == CLASS_PROFESSION
            or (classID == CLASS_WEAPON and subclassID == SUBCLASS_FISHING_POLE)) then
        return "profession tool"
    end
    if classID == CLASS_CONSUMABLE then
        local kind = CONSUMABLE_KINDS[subclassID]
        if kind then
            if db[kind[2]] then return kind[1] end
        elseif db.keepConsumables then
            return "consumable"
        end
    end
    if db.keepRecipes and classID == CLASS_RECIPE then return "recipe" end
    if classID == CLASS_WEAPON or classID == CLASS_ARMOR then
        if db.keepBoEGear and bindType == BIND_ON_EQUIP and not isBound then return "bind-on-equip gear" end
        if db.keepUsableGear and CanUseGear(classID, subclassID) then return "gear you can use" end
    end
    if db.keepBags and (classID == CLASS_CONTAINER or classID == CLASS_QUIVER) then return "bag or quiver" end
    if db.keepAmmo and classID == CLASS_PROJECTILE then return "ammo" end
    return nil
end

-- Item info not loaded yet: ask for it, and look again when it arrives.
local function WaitForItemInfo(itemID)
    if RequestLoadItemData then RequestLoadItemData(itemID) end
    if not pendingInfo then
        pendingInfo = true
        events:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    end
end

-- Retail: one item comes at many item levels, and its own link has its price.
local function ExactSellPrice(link, sellPrice)
    if IS_RETAIL and link then
        return select(11, GetItemInfo(link)) or sellPrice
    end
    return sellPrice
end

-- Auction prices from other addons' APIs, in the order the first installed one
-- is picked. Ask(api, link) returns the price of one in copper and its age in
-- days; a price without an age isn't used. Their calls can error, hence the
-- pcall. Answers are kept until the auction house closes, the only place
-- prices change.
local function Number(ok, result)
    if ok and type(result) == "number" then return result end
end

local function Days(seconds)
    return seconds and floor(seconds / 86400)
end

local PRICE_SOURCES = {
    -- Auctionator.API.v1 (Auctionator 340): the last lowest price seen.
    { key = "Auctionator", name = "Auctionator",
      Find = function()
          local api = type(Auctionator) == "table" and type(Auctionator.API) == "table" and Auctionator.API.v1
          return type(api) == "table" and api
      end,
      Ask = function(api, link)
          local price = Number(pcall(api.GetAuctionPriceByItemLink, ADDON_NAME, link))
          return price, price and Number(pcall(api.GetAuctionAgeByItemLink, ADDON_NAME, link))
      end },
    -- TSM_API: AuctionDB's market value, which TSM's desktop app keeps up to
    -- date. It has no age per item, so Price age doesn't apply.
    { key = "TSM", name = "TradeSkillMaster",
      Find = function()
          local api = TSM_API
          return type(api) == "table" and type(api.ToItemString) == "function"
              and type(api.GetCustomPriceValue) == "function" and api
      end,
      Ask = function(api, link)
          local ok, itemString = pcall(api.ToItemString, link)
          if not ok or type(itemString) ~= "string" then return end
          return Number(pcall(api.GetCustomPriceValue, "DBMarket", itemString)), 0
      end },
    -- AuctionMaster.API: the lowest buyout in its latest scan, age in seconds.
    { key = "AuctionMaster", name = "AuctionMaster",
      Find = function()
          local api = type(AuctionMaster) == "table" and AuctionMaster.API
          return type(api) == "table" and type(api.GetLowestPrice) == "function"
              and type(api.GetDataAge) == "function" and api
      end,
      Ask = function(api, link)
          local price = Number(pcall(api.GetLowestPrice, link))
          return price, price and Days(Number(pcall(api.GetDataAge, link)))
      end },
    -- BlackthornesTS_API (version 1): age in seconds, only for its own scans,
    -- so prices it takes from elsewhere don't count.
    { key = "Blackthornes", name = "Blackthornes Tradeskills",
      Find = function()
          local api = BlackthornesTS_API
          return type(api) == "table" and type(api.GetPrice) == "function"
              and type(api.GetPriceAge) == "function" and api
      end,
      Ask = function(api, link)
          local price = Number(pcall(api.GetPrice, link))
          return price, price and Days(Number(pcall(api.GetPriceAge, link)))
      end },
}

local priceAddon
local priceAPIs = {}    -- [key] = the API of each price addon found
local priceAsk = {}     -- [key] = its Ask
local cacheSource       -- the price source the cache is for
local auctionCache = {} -- [link] = copper, false: no price
local auctionAges = {}  -- [link] = days, false: not known

-- The auction price for one, less the cut; nil without a recent one.
local function AuctionPrice(link)
    local source = db.priceSource
    if source ~= cacheSource then
        wipe(auctionCache)
        cacheSource = source
    end
    local price = auctionCache[link]
    if price == nil then
        local age
        price, age = priceAsk[source](priceAPIs[source], link)
        price = price or false
        auctionAges[link] = price and age or false
        auctionCache[link] = price
    end
    local age = auctionAges[link]
    if not price or not age or age > db.auctionMaxAge then return end
    local cut = db.auctionCutPercent
    if cut > 0 then price = floor(price * (100 - cut) / 100) end
    return price
end

-- One of an item: the vendor's price, or the auction price when higher (then
-- true too). vendorOnly: soulbound or gray items, always at the vendor's price.
local function ItemWorth(link, sellPrice, vendorOnly)
    sellPrice = sellPrice or 0
    if db.auctionPrices and priceAddon and link and not vendorOnly then
        local price = AuctionPrice(link)
        if price and price > sellPrice then return price, true end
    end
    return sellPrice, false
end

-- Whether a bag slot's gear is in an equipment set. Mists can't say so for a slot:
-- the slots are read from the sets, once a scan.
local setSlots, setsRead = {}, false

local function ReadSetSlots()
    setsRead = true
    wipe(setSlots)
    local Unpack = EquipmentManager_UnpackLocation
    if not (IS_MISTS and C_EquipmentSet and Unpack) then return end
    for _, setID in ipairs(C_EquipmentSet.GetEquipmentSetIDs()) do
        for _, location in pairs(C_EquipmentSet.GetItemLocations(setID) or {}) do
            local _, _, bags, slot, bag = Unpack(location) -- (a bank bag's number is never one you carry)
            if bags then setSlots[SlotKey(bag, slot)] = true end
        end
    end
end

local function InEquipmentSet(bag, slot)
    local Ask = C_Container.GetContainerItemEquipmentSetInfo
    if Ask then return Ask(bag, slot) end
    if not setsRead then ReadSetSlots() end
    return setSlots[SlotKey(bag, slot)] == true
end

-- Why a bag item is kept: a reason for its tooltip, or true when its own
-- tooltip line says why (kept by a click, a quest) or there's nothing to say.
-- Nil when it can be suggested, then its vendor price, class, and "leftover" or
-- "over" for a quest item you don't need anymore.
local function KeptReason(bag, slot, info)
    local itemID, quality = info.itemID, info.quality
    local crate = WAYLAID_CRATES[itemID]
    if not itemID or not quality or (quality > db.maxQuality and not crate) or db.keep[itemID] then return true end

    local quest = GetContainerItemQuestInfo(bag, slot)
    local leftover = db.leftoverQuestItems and ns.IsLeftover(itemID, quest)
    if not leftover and quest and (quest.isQuestItem or quest.questID) then return true end

    local name, _, _, _, _, _, _, _, _, _, sellPrice, classID, subclassID, bindType, _, _, isCraftingReagent =
        GetItemInfo(itemID)
    if sellPrice == nil then
        WaitForItemInfo(itemID)
        return true
    end
    classID, subclassID = ItemClass(itemID, classID, subclassID)
    if leftover then return nil, sellPrice, classID, "leftover" end
    -- Classic Era's bags don't show quest items, so there the item itself is asked too.
    if IS_ERA and bindType == BIND_QUEST then return true end
    if ns.NeededForQuest(itemID, name) then return true end
    local questItem
    if quality > 0 then
        -- Whites and up without a vendor price are special (hearthstone, keys).
        if (info.hasNoValue or sellPrice == 0) and not crate then return "can't be sold" end
        questItem = ns.QuestClassItem(itemID, classID)
        if questItem == "kept" then return "quest item" end
        local kind = IsProtected(itemID, classID, subclassID, isCraftingReagent, bindType, info.isBound)
        if kind then return kind end
    end
    if crate then return nil, 0, classID end
    if classID == CLASS_WEAPON or classID == CLASS_ARMOR then
        if InEquipmentSet(bag, slot) then return "in an equipment set" end
    end
    return nil, sellPrice, classID, questItem
end

-- For the tooltip: why a bag item is kept, or "leftover" or "over" for a quest
-- item you don't need anymore.
local function KeepReason(bag, slot)
    local info = GetContainerItemInfo(bag, slot)
    if not info then return end
    local reason, _, _, leftover = KeptReason(bag, slot, info)
    if type(reason) == "string" then return reason end
    if reason == nil then return leftover end
end

-- A bag slot's item as a candidate { bag, slot, itemID, quality, value, count,
-- link, auction }, or nil when it's kept.
local function EvaluateSlot(bag, slot)
    local info = GetContainerItemInfo(bag, slot)
    if not info then return end
    local kept, sellPrice, classID = KeptReason(bag, slot, info)
    if kept then return end
    local itemID, quality = info.itemID, info.quality
    -- On Retail gear's price is its item level's.
    if classID == CLASS_WEAPON or classID == CLASS_ARMOR then
        sellPrice = ExactSellPrice(info.hyperlink, sellPrice)
    end

    local n = #entryPool
    local e = entryPool[n]
    if e then entryPool[n] = nil else e = {} end
    local count = info.stackCount or 1
    local worth, auction = ItemWorth(info.hyperlink, sellPrice, info.isBound or quality == 0 or WAYLAID_CRATES[itemID])
    e.bag, e.slot, e.itemID, e.quality = bag, slot, itemID, quality
    e.value, e.count, e.link, e.auction = worth * count, count, info.hyperlink, auction
    return e
end

-- The cheapest stack first, then the lower quality. Item and stack size come
-- before the place, so the order holds while items move. Identical stacks go by
-- their place on screen from the sort corner, worked out once a scan, if needed.
local visualIndex = {}   -- [slotKey] = 1 for the corner slot, 2 next... (Sorting.lua)
local visualReady = false

local function ComparePriority(a, b)
    if a.value ~= b.value then return a.value < b.value end
    if a.quality ~= b.quality then return a.quality < b.quality end
    if a.itemID ~= b.itemID then return a.itemID < b.itemID end
    if a.count ~= b.count then return a.count < b.count end
    if not visualReady then
        visualReady = true
        ns.UpdateVisualIndex()
    end
    local va, vb = visualIndex[SlotKey(a.bag, a.slot)], visualIndex[SlotKey(b.bag, b.slot)]
    if va and vb then return va < vb end
    -- Top left runs against the bag numbers: items on screen first, or the
    -- order would contradict itself.
    if db.sortCorner == SORT_TOP_LEFT and (va or vb) then return va ~= nil end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- Fills `candidates` again. Its tables are reused, so ApplyHighlights has to
-- follow: the highlights point at them.
local function ScanBags()
    for i = #candidates, 1, -1 do
        entryPool[#entryPool + 1] = candidates[i]
        candidates[i] = nil
    end
    setsRead = false
    local bags = NormalBags()
    for i = 1, #bags + 1 do
        -- The reagent bag's slot too: its items go by the same settings.
        local bag = bags[i] or (REAGENT_BAG and REAGENT_BAG > LAST_BAG and REAGENT_BAG)
        if bag then
            for slot = 1, GetContainerNumSlots(bag) do
                local e = EvaluateSlot(bag, slot)
                if e then candidates[#candidates + 1] = e end
            end
        end
    end
    visualReady = false
    sort(candidates, ComparePriority)
end

-- For the other files.
ns.IS_ERA, ns.IS_FOREVER, ns.IS_MISTS, ns.ItemClass, ns.CLASS_QUEST = IS_ERA, IS_FOREVER, IS_MISTS, ItemClass, CLASS_QUEST
ns.IS_RETAIL, ns.defaults, ns.KEEP_CLICKS, ns.KEEP_CLICK_OFF = IS_RETAIL, defaults, KEEP_CLICKS, KEEP_CLICK_OFF
ns.SHOW_OFF, ns.SHOW_LOOTING, ns.SHOW_NEARLY_FULL, ns.SHOW_ALWAYS = SHOW_OFF, SHOW_LOOTING, SHOW_NEARLY_FULL, SHOW_ALWAYS
ns.MARK_OFF, ns.MARK_QUESTS, ns.MARK_ALL, ns.IsProtected = MARK_OFF, MARK_QUESTS, MARK_ALL, IsProtected
ns.NEARLY_FULL_SLOTS, ns.SORT_OFF, ns.SORT_BOTTOM_RIGHT, ns.SORT_TOP_LEFT = NEARLY_FULL_SLOTS, SORT_OFF, SORT_BOTTOM_RIGHT, SORT_TOP_LEFT
ns.LAST_BAG, ns.REAGENT_BAG, ns.LAST_ANY_BAG = LAST_BAG, REAGENT_BAG, LAST_ANY_BAG
ns.events, ns.loot, ns.lootPairs, ns.candidates, ns.visualIndex = events, loot, lootPairs, candidates, visualIndex
ns.SlotKey, ns.Print, ns.ValueText, ns.ItemIDFromLink = SlotKey, Print, ValueText, ItemIDFromLink
ns.NormalBags, ns.FreeSlots, ns.WaitForItemInfo = NormalBags, FreeSlots, WaitForItemInfo
ns.ExactSellPrice, ns.ItemWorth, ns.ScanBags, ns.KeepReason = ExactSellPrice, ItemWorth, ScanBags, KeepReason

---------------------------------------------------------------------------
-- Loading
---------------------------------------------------------------------------

local function OnAddonLoaded()
    -- Price addons installed (the .toc's OptionalDeps loads them first); the
    -- first one is the default price source.
    ns.priceSources = {}
    for _, source in ipairs(PRICE_SOURCES) do
        local api = source.Find()
        if api then
            priceAPIs[source.key], priceAsk[source.key] = api, source.Ask
            ns.priceSources[#ns.priceSources + 1] = source
            if not priceAddon then
                priceAddon = true
                defaults.priceSource = source.key
            end
        end
    end

    LootTriageDB = LootTriageDB or {}
    -- Sorting used to be an on/off checkbox (sortAfter): off stays off.
    if LootTriageDB.sortAfter == false and LootTriageDB.sortCorner == nil then
        LootTriageDB.sortCorner = SORT_OFF
    end
    -- Items for quests used to cover quests not picked up yet too.
    if LootTriageDB.keepUnstartedQuestItems == nil and LootTriageDB.keepQuestItems ~= nil then
        LootTriageDB.keepUnstartedQuestItems = LootTriageDB.keepQuestItems
    end
    -- Consumables and Weapons and armor used to be one checkbox each: their
    -- parts start as it was.
    for _, key in ipairs({ "keepPotions", "keepFood", "keepBandages", "keepScrolls" }) do
        if LootTriageDB[key] == nil and LootTriageDB.keepConsumables ~= nil then
            LootTriageDB[key] = LootTriageDB.keepConsumables
        end
    end
    if LootTriageDB.keepEquipment ~= nil and LootTriageDB.keepUsableGear == nil then
        LootTriageDB.keepUsableGear = LootTriageDB.keepEquipment
        LootTriageDB.keepBoEGear = LootTriageDB.keepEquipment
    end
    -- Mark quest items used to be an on/off checkbox (questMark).
    if LootTriageDB.questMark and LootTriageDB.markItems == nil then
        LootTriageDB.markItems = MARK_QUESTS
    end
    -- Settings that are gone are dropped, new ones filled in.
    for k in pairs(LootTriageDB) do
        if defaults[k] == nil then LootTriageDB[k] = nil end
    end
    for k, v in pairs(defaults) do
        if LootTriageDB[k] == nil then
            LootTriageDB[k] = type(v) == "table" and {} or v
        end
    end
    db = LootTriageDB
    ns.db = db
    LootTriageCharDB = LootTriageCharDB or {}
    LootTriageCharDB.abandoned = LootTriageCharDB.abandoned or {}
    LootTriageCharDB.quests = LootTriageCharDB.quests or {}
    ns.charDB = LootTriageCharDB

    -- A saved price source that isn't installed now goes back to the first one.
    if not priceAPIs[db.priceSource] then db.priceSource = defaults.priceSource end
    if priceAddon then
        ns.priceAddon = true
        events:RegisterEvent("AUCTION_HOUSE_CLOSED")
    end

    ns.CollectContainerFrames()
    ns.HookContainerFrames()
    ns.HookBaganator()
    ns.HookLootRows()
    if Settings and Settings.RegisterVerticalLayoutCategory then
        local ok, err = pcall(ns.RegisterSettings)
        if not ok then
            Print("couldn't create the settings panel: " .. tostring(err))
        end
    end

    events:UnregisterEvent("ADDON_LOADED")
    events:RegisterEvent("BAG_UPDATE_DELAYED")
    events:RegisterEvent("LOOT_OPENED")
    events:RegisterEvent("LOOT_SLOT_CLEARED")
    events:RegisterEvent("LOOT_SLOT_CHANGED")
    events:RegisterEvent("LOOT_CLOSED")
    events:RegisterEvent("QUEST_LOG_UPDATE")
    if not IS_RETAIL then
        events:RegisterEvent("QUEST_ACCEPTED")
        events:RegisterEvent("QUEST_REMOVED")
        events:RegisterEvent("QUEST_TURNED_IN")
    end
    events:RegisterEvent("PLAYER_LEVEL_UP")
    events:RegisterEvent("SKILL_LINES_CHANGED")
end

events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event == "BAG_UPDATE" or event == "ITEM_LOCK_CHANGED" then
        ns.NoteBagChange()
    elseif event == "BAG_UPDATE_DELAYED" then
        ns.NoteBagsChanged()
        if ns.BagsOpen() then ns.QueueRebuild() end
        if loot.open then ns.QueueRefreshLoot() end
    elseif event == "LOOT_OPENED" then
        ns.HookLootRows()
        ns.OnLootOpened()
    elseif event == "LOOT_SLOT_CHANGED" then
        ns.QueueRefreshLoot()
    elseif event == "LOOT_SLOT_CLEARED" then
        ns.OnLootSlotCleared(arg1)
    elseif event == "LOOT_CLOSED" then
        ns.OnLootClosed()
    elseif event == "QUEST_LOG_UPDATE" or event == "QUEST_DATA_LOAD_RESULT" then
        ns.OnQuestLogUpdate(event)
    elseif event == "QUEST_ACCEPTED" or event == "QUEST_REMOVED" or event == "QUEST_TURNED_IN" then
        -- Classic Era and Mists give an accepted quest's place in the log first.
        ns.OnQuestChanged(event, event == "QUEST_ACCEPTED" and arg2 or arg1)
    elseif event == "AUCTION_HOUSE_CLOSED" then
        -- The price addon may have new prices.
        wipe(auctionCache)
        if db.auctionPrices and ns.BagsOpen() then ns.QueueRebuild() end
    elseif event == "SKILL_LINES_CHANGED" then
        OnSkillsChanged()
    elseif event == "PLAYER_LEVEL_UP" then
        ns.OnLevelUp(arg1)
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        pendingInfo = false
        events:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
        ns.OnOptionsChanged()
    elseif event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        -- After an update, a /reload only loads the files the old .toc listed:
        -- stay off until the game is restarted.
        if not (ns.NeededForQuest and ns.QueueRebuild and ns.UpdateVisualIndex and ns.OnLootOpened
                and ns.AddTooltipLine and ns.ShowWhatsNew and ns.RegisterSettings) then
            events:UnregisterAllEvents()
            return
        end
        OnAddonLoaded()
    end
end)
