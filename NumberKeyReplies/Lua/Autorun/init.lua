-- Number Key Replies: while a conversation shows reply options, the number keys pick one (1 the first, 0 the tenth),
-- and the hotbar does not react to those keys meanwhile. Client-side only; needs Lua For Barotrauma.
--
-- How a pick works: the reply button's own click handler runs, with its own UserData, through the game's relay in
-- GUIMessageBox (its two-text constructor sets OnEnterPressed to a C# closure that clicks Buttons[0]). Calling the
-- handler from Lua would hand the index over as a double, which the game reads as 0 (always the first reply).
--
-- Order inside one game tick (GameMain.Update): PlayerInput.Update reads the keys, Screen.Selected.Update runs the
-- hotbar (CharacterInventory.UpdateSlotInput), then CoroutineManager.Update fires LuaCs's think. So the hotbar patch
-- acts on what think published the tick before, and think picks only when that published state already allowed it,
-- so one press never both picks a reply and uses a hotbar item. A pick also blocks the hotbar for the rest of its own
-- tick, in case UpdateSlotInput runs after think.
--
-- The wait and the pop-up rule (S3): every set of replies waits REPLY_DELAY, never restarted; the hotbar works as usual
-- meanwhile. A conversation the player asked for (the interact key, InputType.Use, or an answer, hit within
-- INTERACT_WINDOW seconds before its box was first shown, or one the player already answered in in the same box) takes
-- the plain number row in Keys = Numbers. Any other conversation is a pop-up: its number row picks only while Alt is
-- held, so a player pressing hotbar keys never answers one by accident; the numpad picks as usual. A number shown
-- dimmed means its plain number-row key does not pick now.
--
-- Lua/Autorun (STANDARDS.md): runs only while the mod is enabled. Safe to re-run on cl_reloadlua: the hook and the
-- patch replace themselves by name, and the first conversation seen takes off the number labels an earlier load left.

local M = {}
M.Path = ...
-- LuaCs passes the mod's folder and a table describing the mod; its Package finds the mod's own settings.
local mod_info = select(2, ...)
M.Package = type(mod_info) == "table" and mod_info.Package or nil
M.VERSION = "0.1.0"
-- Seconds after a set of live replies first appears before the keys pick (S3), for every conversation.
M.REPLY_DELAY = 0.5
-- Seconds before a box is first shown in which an interact-key hit makes it asked for (covers multiplayer latency).
M.INTERACT_WINDOW = 2
-- Replies 1 to 10 have keys (0 is the tenth).
M.MAX_KEYS = 10
M.KEYS_SETTING = "Keys"
M.SHOW_SETTING = "ShowNumbers"
M.MODES = { Numbers = true, AltNumbers = true, Numpad = true, }
M.DEFAULT_MODE = "Numbers"
-- The conversation window's UserData (ConversationAction.cs), and its reply list's.
M.CONVERSATION_TAG = "ConversationAction"
M.LIST_TAG = "conversationlist"
-- The UserData of the number label added to a reply button.
M.LABEL_TAG = "NumberKeyReplies.label"
-- The label's width, relative to the button (the button is 0.9 of the list's width, centered: a 0.05 margin).
M.LABEL_WIDTH = 0.05
-- GUIMessageBox.Type (Default, InGame, Vote, Hint, Tutorial, Warning): InGame (the conversation's own type), Vote
-- and Hint boxes are in-game notifications (a vote sits in a corner and takes no focus); any other box stops the keys.
-- The enum is nested in the registered GUIMessageBox, so it reaches Lua as typed userdata, not a number: compare with
-- the values read from GUI.MessageBox.Type at setup.
local box_types = {}

-- Published by think for the hotbar patch, which only reads them: live replies past their delay with nothing
-- blocking the keys (armed), and whether the number row picks replies right now (row_keys: Numbers in a conversation
-- the player asked for, or Alt held in Numbers or AltNumbers).
M.armed = false
M.row_keys = false
M.enabled = false

function M.log(message)
    print("[Number Key Replies] " .. tostring(message))
end

local logged = {}

local function log_once(key, message)
    if logged[key] then return end
    logged[key] = true
    M.log(message)
end

-- S7: client only.
if not CLIENT then
    return M
end

-- Setup -------------------------------------------------------------------------------------------------------------

local disabled = false

local function turn_off(message)
    disabled = true
    M.enabled = false
    M.armed, M.row_keys = false, false
    log_once("off", message .. " Number Key Replies is off until the next load.")
end

local function find_setting(name, kinds)
    if ConfigService == nil or M.Package == nil then return nil end
    for _, kind in ipairs(kinds) do
        if kind then
            local ok, has, setting = pcall(function() return ConfigService.TryGetConfig(kind, M.Package, name) end)
            if ok and has == true and setting ~= nil then return setting end
        end
    end
    M.log("setting " .. name .. " not found; its default is used.")
    return nil
end

local keys_setting = find_setting(M.KEYS_SETTING, { SettingList ~= nil and SettingList.String or false,
    SettingBase ~= nil and SettingBase.String or false, })
local show_setting = find_setting(M.SHOW_SETTING, { SettingBase ~= nil and SettingBase.Boolean or false, })

-- Keys, read live: Numbers when missing, unreadable or another value.
local function keys_mode()
    if keys_setting == nil then return M.DEFAULT_MODE end
    local ok, value = pcall(function() return keys_setting.Value end)
    if ok and M.MODES[value] then return value end
    return M.DEFAULT_MODE
end

-- ShowNumbers: on when missing or unreadable.
local function is_showing_numbers()
    if show_setting == nil then return true end
    local ok, value = pcall(function() return show_setting.Value end)
    return not ok or value ~= false
end

local conversation_static, crew_static
local row_keys, pad_keys = {}, {}
-- InputType.Use: the interact key that starts a talk (Character.cs: onCustomInteract on IsKeyHit(InputType.Use);
-- ConversationAction.cs and CampaignMode.cs show it as the Talk key). Select is the primary mouse button, also Shoot.
local use_input = nil
local interact_readable = true

local function interact_unreadable(err)
    interact_readable = false
    log_once("interact", "could not read the interact key (" .. tostring(err) .. "); every conversation is a pop-up "
        .. "(Alt + number, or the numpad).")
end

do
    local ok, err = pcall(function() use_input = InputType.Use end)
    if not ok or use_input == nil then interact_unreadable(ok and "InputType.Use is nil" or err) end
end

local setup_ok, setup_err = pcall(function()
    conversation_static = LuaUserData.CreateStatic("Barotrauma.ConversationAction")
    for i = 1, 10 do
        local digit = tostring(i % 10)
        row_keys[i] = Keys["D" .. digit]
        pad_keys[i] = Keys["NumPad" .. digit]
    end
    box_types.in_game = GUI.MessageBox.Type.InGame
    box_types.vote = GUI.MessageBox.Type.Vote
    box_types.hint = GUI.MessageBox.Type.Hint
    if box_types.in_game == nil or box_types.vote == nil or box_types.hint == nil then
        error("GUI.MessageBox.Type is not readable")
    end
    -- The relay's Buttons has a private setter.
    LuaUserData.MakePropertyAccessible(LuaUserData.RegisterType("Barotrauma.GUIMessageBox"), "Buttons")
end)
if not setup_ok then
    turn_off("could not set up (" .. tostring(setup_err) .. ").")
end

do
    local ok = pcall(function() crew_static = LuaUserData.CreateStatic("Barotrauma.CrewManager") end)
    if not ok or crew_static == nil then
        M.log("CrewManager is not readable, so the command menu does not pause the keys.")
        crew_static = nil
    end
end

-- A dimmed number: GUIStyle.TextColorDim's own value (GUIStyle.cs: Color(153, 153, 153, 153)), a grey at lower alpha.
-- Whole numbers pick Color's int overload (a fraction would be truncated to 0 or 1).
local dim_color = nil
-- The labels' own text color, read from the first label this load makes.
local normal_color = nil

do
    local ok = pcall(function() dim_color = Color(153, 153, 153, 153) end)
    if not ok or dim_color == nil then
        M.log("Color is not readable, so the numbers are never dimmed.")
        dim_color = nil
    end
end

-- Collections ---------------------------------------------------------------------------------------------------------

-- Calls fn for each element of a C# collection: a List as a table copy (1-based), a registered list as userdata
-- (0-based, with Count), or any other IEnumerable, walked once by a bare for.
local function each(collection, fn)
    if collection == nil then return end
    if type(collection) == "table" then
        for _, value in ipairs(collection) do fn(value) end
        return
    end
    local ok, count = pcall(function() return collection.Count end)
    if ok and type(count) == "number" then
        for i = 0, count - 1 do fn(collection[i]) end
        return
    end
    for value in collection do fn(value) end
end

-- A C# List as a 1-based array and its length (a null entry leaves a hole in a table copy).
local function to_array(collection)
    if type(collection) == "table" then
        local n = 0
        for key in pairs(collection) do
            if type(key) == "number" and key > n then n = key end
        end
        return collection, n
    end
    local out, n = {}, 0
    each(collection, function(value)
        n = n + 1
        out[n] = value
    end)
    return out, n
end

-- The relay (S4) -----------------------------------------------------------------------------------------------------

local relay = nil

-- Makes the relay box once and closes it in the same frame: it leaves MessageBoxes and the canvas at once
-- (GUIMessageBox.Close, a Default box is not animated). Returns whether it is ready.
local function make_relay()
    if relay ~= nil then return true end
    local box
    local ok, err = pcall(function()
        box = GUI.MessageBox("", "")
        box.Close()
    end)
    if not ok then
        if box ~= nil then pcall(function() box.Close() end) end
        turn_off("could not make the reply relay (" .. tostring(err) .. ").")
        return false
    end
    local has_relay = pcall(function()
        if box.OnEnterPressed == nil then error("no OnEnterPressed") end
    end)
    if not has_relay then
        turn_off("could not make the reply relay (it has no OnEnterPressed).")
        return false
    end
    relay = box
    return true
end

-- Clicks the button through the relay: the game runs button.OnClicked(button, button.UserData) itself.
local function click(button)
    local ok, err = pcall(function()
        relay.Buttons = { button, }
        local run = relay.OnEnterPressed
        if type(run) == "function" then
            run()
        else
            run.Invoke()
        end
    end)
    pcall(function() relay.Buttons = {} end)
    if not ok then
        log_once("click", "a reply's click failed: " .. tostring(err))
        return false
    end
    pcall(function() SoundPlayer.PlayUISound(button.ClickSound) end)
    return true
end

-- Labels (S6) --------------------------------------------------------------------------------------------------------

local labels_failed = false

local function label_failed(err)
    labels_failed = true
    log_once("labels", "could not show the number keys on the replies: " .. tostring(err))
end

-- Draws a label dimmed or in its own color. OverrideTextColor sets every state's color: the button hands its own
-- state (hover, pressed) down to its children (GUIButton.Update), and TextColor alone is only the idle state's.
local function paint(label, dim)
    local color = dim and dim_color or normal_color
    if color ~= nil then label.OverrideTextColor(color) end
end

-- Shows the reply's key ("1", ..., "0") to the left of its text, dimmed when `dim`; once per button.
local function show_label(button, position, dim)
    if labels_failed then return end
    local rect = nil
    local ok, err = pcall(function()
        local existing = button.GetChildByUserData(M.LABEL_TAG)
        if existing ~= nil then
            existing.Visible = true
            paint(existing, dim)
            return
        end
        rect = GUI.RectTransform(Vector2(M.LABEL_WIDTH, 1), button.RectTransform, GUI.Anchor.CenterLeft,
            GUI.Pivot.CenterRight)
        local label = GUI.TextBlock(rect, tostring(position % 10), nil, nil, GUI.Alignment.Center)
        rect = nil
        label.UserData = M.LABEL_TAG
        label.CanBeFocused = false
        label.IgnoreLayoutGroups = true
        if normal_color == nil then normal_color = label.TextColor end
        if dim then paint(label, dim) end
    end)
    if not ok then
        -- A child rect with no component makes GetAllChildren yield null there, which ends a Lua for early: take it
        -- off the button.
        if rect ~= nil then pcall(function() rect.Parent = nil end) end
        label_failed(err)
    end
end

local function dim_label(button, dim)
    if labels_failed then return end
    local ok, err = pcall(function()
        local existing = button.GetChildByUserData(M.LABEL_TAG)
        if existing ~= nil then paint(existing, dim) end
    end)
    if not ok then label_failed(err) end
end

local cleared = false

-- Takes off the number labels an earlier load left in this list (cl_reloadlua), once per load, so no number shows
-- before its key works and every label in use was made by this load. Collected first: taking a child off while the
-- walk runs would change the collection under it.
local function clear_old_labels(content)
    cleared = true
    if labels_failed then return end
    local ok, err = pcall(function()
        local old = {}
        each(content.GetAllChildren(), function(child)
            if child ~= nil and child.UserData == M.LABEL_TAG then old[#old + 1] = child end
        end)
        for _, label in ipairs(old) do label.RectTransform.Parent = nil end
    end)
    if not ok then label_failed(err) end
end

local function hide_label(button)
    if labels_failed then return end
    local ok, err = pcall(function()
        local existing = button.GetChildByUserData(M.LABEL_TAG)
        if existing ~= nil then existing.Visible = false end
    end)
    if not ok then label_failed(err) end
end

-- Finding the conversation (S1) ------------------------------------------------------------------------------------

-- The conversation last seen: its box, reply list content, child count, live replies (sorted), their wait and labels.
local seen = nil

local function is_conversation(box)
    local data = box.UserData
    if data == M.CONVERSATION_TAG then return true end
    if data == nil or type(data) == "string" or type(data) == "number" then return false end
    local ok, first = pcall(function() return data.First end)
    return ok and first == M.CONVERSATION_TAG
end

-- A box's GUIMessageBox.Type, or nil for another component in MessageBoxes (such as the round summary).
local function box_type(box)
    local ok, kind = pcall(function() return box.MessageBoxType end)
    if ok then return kind end
    return nil
end

local function is_draw_on_top(box)
    local ok, on_top = pcall(function() return box.DrawOnTop end)
    return ok and on_top == true
end

-- The conversation box the game shows, and whether a box that is not an in-game notification is open too. The game
-- shows only the first InGame box of MessageBoxes that is not DrawOnTop (GUIMessageBox.AddActiveToGUIUpdateList), so
-- a conversation box queued behind another InGame box (a notification, or the last conversation box still sliding out
-- after Close) is not shown yet: nil then, as for a closed conversation box.
local function find_box()
    local boxes, n = to_array(GUI.MessageBox.MessageBoxes)
    local shown, covered = nil, false
    for i = 1, n do
        local box = boxes[i]
        if box ~= nil then
            local kind = box_type(box)
            if kind == box_types.in_game then
                if shown == nil and not is_draw_on_top(box) then shown = box end
            elseif kind ~= box_types.hint and kind ~= box_types.vote then
                covered = true
            end
        end
    end
    if shown == nil or not is_conversation(shown) or shown.Closed == true then return nil, false end
    return shown, covered
end

local function is_live(button)
    return button.CanBeFocused == true
end

-- The live reply buttons in the list's content: a number UserData (the option's index) and focusable (an answered
-- conversation's buttons stay with CanBeFocused false), sorted by index.
local function scan(content)
    local live = {}
    each(content.GetAllChildren(), function(child)
        if type(child.UserData) == "number" and is_live(child) then live[#live + 1] = child end
    end)
    table.sort(live, function(a, b) return a.UserData < b.UserData end)
    return live
end

local function same_buttons(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

local function still_live(live)
    for _, button in ipairs(live) do
        if not is_live(button) then return false end
    end
    return true
end

-- Whether the player answered one of these replies (by key or mouse): the click handler sets ExternalHighlight on the
-- clicked button, in single player and multiplayer (ConversationAction.cs AssignActionsToButtons).
local function is_answered(live)
    for _, button in ipairs(live) do
        if button.ExternalHighlight == true then return true end
    end
    return false
end

-- Shows or hides the number labels of replies 1 to MAX_KEYS.
local function set_labels(found, show)
    for position, button in ipairs(found.live) do
        if position > M.MAX_KEYS then break end
        if show then show_label(button, position, found.dim) else hide_label(button) end
    end
    found.labels_on = show
end

-- Dims or restores the numbers of a set; only when that changes.
local function dim_labels(found, dim)
    found.dim = dim
    for position, button in ipairs(found.live) do
        if position > M.MAX_KEYS then break end
        dim_label(button, dim)
    end
end

local function hide_labels(found)
    if found ~= nil and found.labels_on then set_labels(found, false) end
end

-- Keeps the labels of an armed set in step with ShowNumbers, read live.
local function sync_labels(found)
    local show = is_showing_numbers()
    if show ~= found.labels_on then set_labels(found, show) end
end

local last_interact = nil
-- When the player last answered a reply (by key, or by mouse as seen on the next tick).
local last_answer = nil

local function is_recent(at, now)
    return at ~= nil and now - at <= M.INTERACT_WINDOW
end

-- The live replies of `box`, read again only when the box, its list's child count or a cached reply's state changed.
-- A new set of replies starts its wait; it is asked for when the box was asked for (the interact key hit, or a reply
-- answered, within INTERACT_WINDOW before the box was first shown: a talk, or the same conversation going on in a new
-- box) or the player answered an earlier set in it.
local function live_replies(box, now)
    local content, count
    local old = seen
    if old ~= nil and old.box == box then
        content = old.content
        count = content.CountChildren
        if count == old.count and still_live(old.live) then return old end
    else
        content = box.FindChild(M.LIST_TAG, true).Content
        if not cleared then clear_old_labels(content) end
        count = content.CountChildren
    end
    local live = scan(content)
    local box_asked, box_answered
    if old ~= nil and old.box == box and same_buttons(old.live, live) then
        old.count = count
        return old
    end
    if old ~= nil and is_answered(old.live) then last_answer = now end
    if old ~= nil and old.box == box then
        box_asked = old.box_asked
        box_answered = old.box_answered or is_answered(old.live)
    else
        box_asked = is_recent(last_interact, now) or is_recent(last_answer, now)
        box_answered = false
    end
    hide_labels(old)
    seen = {
        box = box, content = content, count = count, live = live, wait_from = now, waited = false,
        asked = box_asked or box_answered, box_asked = box_asked, box_answered = box_answered,
        labels_armed = false, labels_on = false, dim = false,
    }
    return seen
end

-- Forgets the conversation (gone, closed or not shown), hiding its numbers; notes a reply answered by mouse since the
-- last tick.
local function forget(now)
    if seen == nil then return end
    if not still_live(seen.live) and is_answered(seen.live) then last_answer = now end
    hide_labels(seen)
    seen = nil
end

-- Keys (S2) ----------------------------------------------------------------------------------------------------------

local function is_input_blocked()
    if GUI.GUI.KeyboardDispatcher.Subscriber ~= nil then return true end
    if GUI.GUI.PauseMenuOpen == true or GUI.GUI.SettingsMenuOpen == true then return true end
    return crew_static ~= nil and crew_static.IsCommandInterfaceOpen == true
end

-- The reply (1-based) whose key was hit this tick, or nil. The number row counts only when it also picked replies on
-- the tick before (what the hotbar patch acted on), the numpad only when the replies were armed then.
local function pressed_reply(count, row_now, was_row, was_armed)
    for i = 1, math.min(count, M.MAX_KEYS) do
        if row_now and was_row and PlayerInput.KeyHit(row_keys[i]) then return i end
        if was_armed and PlayerInput.KeyHit(pad_keys[i]) then return i end
    end
    return nil
end

-- Whether the plain number row picks replies now (S3): in Numbers, for a conversation the player asked for; while Alt
-- is held, in Numbers (a pop-up) and AltNumbers; never in Numpad.
local function row_picks(mode, asked)
    if mode == "Numpad" then return false end
    if mode == "Numbers" and asked then return true end
    return PlayerInput.IsAltDown() == true
end

local function interact_hit()
    return PlayerInput.KeyHit(use_input)
end

-- Notes the tick of an interact-key hit; cheap, and never raises (an unreadable key is logged once, then not read).
local function read_interact(now)
    if not interact_readable then return end
    local ok, hit = pcall(interact_hit)
    if not ok then
        interact_unreadable(hit)
    elseif hit == true then
        last_interact = now
    end
end

local picked_at = nil

function M.reset()
    seen = nil
    picked_at = nil
    last_interact = nil
    last_answer = nil
    M.armed, M.row_keys = false, false
end

-- Whether the set's wait is over (S3).
local function is_waited(found, now)
    if found.waited then return true end
    if now - found.wait_from < M.REPLY_DELAY then return false end
    found.waited = true
    return true
end

local function update()
    local was_armed, was_row = M.armed, M.row_keys
    M.armed, M.row_keys = false, false
    local now = Timer.GetTime()
    if picked_at ~= nil and picked_at ~= now then picked_at = nil end
    if disabled then return end
    read_interact(now)
    -- Cheap exit: no conversation window open.
    if conversation_static.IsDialogOpen ~= true then
        forget(now)
        return
    end
    local box, covered = find_box()
    if box == nil then
        forget(now)
        return
    end
    local found = live_replies(box, now)
    if #found.live == 0 then return end
    if not make_relay() then return end
    if not is_waited(found, now) then return end
    -- Numbers show once the set is armed, and stay through a passing block (S6).
    if found.labels_armed then sync_labels(found) end
    if covered or is_input_blocked() then return end
    local mode = keys_mode()
    M.armed = true
    M.row_keys = row_picks(mode, found.asked)
    -- Dimmed while the plain number key does not pick (S6); repainted only when that changes.
    local dim = not M.row_keys
    if not found.labels_armed then
        found.labels_armed = true
        found.dim = dim
        sync_labels(found)
    elseif dim ~= found.dim then
        dim_labels(found, dim)
    end
    local n = pressed_reply(#found.live, M.row_keys, was_row, was_armed)
    if n == nil then return end
    -- The pick ends these replies: the hotbar is free again from the next tick, blocked for the rest of this one.
    picked_at = now
    M.armed, M.row_keys = false, false
    found.box_answered = true
    last_answer = now
    if click(found.live[n]) then set_labels(found, false) end
end

-- Hooks (S5, S7) ------------------------------------------------------------------------------------------------------

local function on_think()
    local ok, err = pcall(update)
    if not ok then
        M.armed, M.row_keys = false, false
        log_once("think", "conversation check error (the hotbar works as usual meanwhile): " .. tostring(err))
    end
end

-- Before CharacterInventory.UpdateSlotInput: the hotbar uses the same number keys, so it is skipped
-- (PreventExecution) while those keys pick replies, and for the rest of the tick in which a key picked one.
local function hotbar(ptable)
    if (M.armed and M.row_keys) or (picked_at ~= nil and Timer.GetTime() == picked_at) then
        ptable.PreventExecution = true
    end
end

local function on_hotbar(_, ptable)
    local ok, err = pcall(hotbar, ptable)
    if not ok then log_once("hotbar", "hotbar patch error: " .. tostring(err)) end
end

local function on_round_end()
    local ok, err = pcall(M.reset)
    if not ok then log_once("roundEnd", "round end error: " .. tostring(err)) end
end

if not disabled then
    local ok, err = pcall(function()
        Hook.Patch("NumberKeyReplies.hotbar", "Barotrauma.CharacterInventory", "UpdateSlotInput", on_hotbar,
            Hook.HookMethodType.Before)
    end)
    if not ok then
        turn_off("could not patch the hotbar (" .. tostring(err) .. ").")
    end
end

Hook.Add("think", "NumberKeyReplies.think", on_think)
Hook.Add("roundEnd", "NumberKeyReplies.roundEnd", on_round_end)

if not disabled then
    M.enabled = true
    M.log("loaded (v" .. M.VERSION .. ").")
end

return M
