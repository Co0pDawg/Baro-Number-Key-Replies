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
-- so one number-row press never both picks a reply and uses a hotbar item. Where the number row needs Alt, the patch
-- also checks that Alt is down at that moment, so a press in the tick Alt is let go goes to the hotbar. A pick also
-- blocks the hotbar for the rest of its own tick, in case UpdateSlotInput runs after think. The hotbar is skipped as a
-- whole, hotbar slots bound to numpad keys included. The exception is the numpad's other uses: a numpad key the game
-- binds to something else (voice chat, for example) does both, and so does one bound to a hotbar slot while the number
-- row does not pick.
--
-- The wait and the pop-up rule (S3): every set of replies waits REPLY_DELAY, never restarted; the hotbar works as usual
-- meanwhile. A conversation the player asked for takes the plain number row in Keys = Numbers: a talk (the interact
-- key, InputType.Use, hit while the controlled character has a focused character and input is not blocked) or an
-- answer, within INTERACT_WINDOW seconds before its box was first shown; or a set in a box the player already answered
-- in, until that box has had nothing to answer or continue for STALE_AFTER seconds (the game reuses an open box for
-- unrelated events). Any other conversation is a pop-up: its number row picks only while Alt is held, so a player
-- pressing hotbar keys never answers one by accident; the numpad picks as usual. A number shown dimmed means its
-- plain number-row key does not pick now.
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
-- Seconds before a box is first shown in which a talk or an answer makes it asked for (covers multiplayer latency).
M.INTERACT_WINDOW = 2
-- Seconds a box has no live reply and no Continue arrow before its next set is judged afresh.
M.STALE_AFTER = 30
-- Failing think ticks in a row that turn the mod off.
M.MAX_THINK_ERRORS = 10
-- Replies 1 to 10 have keys (0 is the tenth).
M.MAX_KEYS = 10
M.KEYS_SETTING = "Keys"
M.SHOW_SETTING = "ShowNumbers"
M.MODES = { Numbers = true, AltNumbers = true, Numpad = true, }
M.DEFAULT_MODE = "Numbers"
-- The conversation window's UserData (ConversationAction.cs), and its reply list's.
M.CONVERSATION_TAG = "ConversationAction"
M.LIST_TAG = "conversationlist"
-- The UserData of the arrow on a page without replies (ConversationAction.cs AssignActionsToButtons).
M.CONTINUE_TAG = "ContinueButton"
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
-- blocking the keys (armed), whether the number row picks replies right now (row_keys), and whether it needs Alt held
-- for that (row_alt: AltNumbers, or a pop-up in Numbers).
M.armed = false
M.row_keys = false
M.row_alt = false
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
-- Hides the shown numbers and forgets the conversation; defined with the conversation state below.
local release = nil

local function release_keys()
    M.armed, M.row_keys, M.row_alt = false, false, false
end

local function turn_off(message)
    disabled = true
    M.enabled = false
    release_keys()
    if release ~= nil then pcall(release) end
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

-- The last good value of each setting: a setting whose Value raises keeps it (the default if there was none).
local last_good = {}

-- A setting's value, read live: the default when missing or not valid; the last good value when it raises.
local function read_setting(setting, name, default, is_valid)
    if setting == nil then return default end
    local ok, value = pcall(function() return setting.Value end)
    if ok then
        if not is_valid(value) then return default end
        last_good[name] = value
        return value
    end
    log_once("setting " .. name, "could not read the setting " .. name .. " (" .. tostring(value) .. "); its last "
        .. "value is kept.")
    if last_good[name] == nil then return default end
    return last_good[name]
end

local function is_mode(value)
    return M.MODES[value] == true
end

local function is_boolean(value)
    return type(value) == "boolean"
end

-- Keys: Numbers when missing or another value.
local function keys_mode()
    return read_setting(keys_setting, M.KEYS_SETTING, M.DEFAULT_MODE, is_mode)
end

-- ShowNumbers: on when missing.
local function is_showing_numbers()
    return read_setting(show_setting, M.SHOW_SETTING, true, is_boolean)
end

local conversation_static, crew_static
local row_keys, pad_keys = {}, {}
-- InputType.Use: the interact key that starts a talk (Character.cs: onCustomInteract on IsKeyHit(InputType.Use) with a
-- FocusedCharacter; ConversationAction.cs and CampaignMode.cs show it as the Talk key).
local use_input = nil
local interact_readable = true

local function interact_unreadable(err)
    interact_readable = false
    log_once("interact", "could not read the interact key or its target (" .. tostring(err) .. "); every "
        .. "conversation is a pop-up (Alt + number, or the numpad).")
end

do
    local ok, err = pcall(function() use_input = InputType.Use end)
    if not ok or use_input == nil then interact_unreadable(ok and "InputType.Use is nil" or err) end
end

local setup_ok, setup_err = pcall(function()
    conversation_static = LuaUserData.CreateStatic("Barotrauma.ConversationAction")
    crew_static = LuaUserData.CreateStatic("Barotrauma.CrewManager")
    if crew_static == nil then error("CrewManager is not readable") end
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

-- A dimmed number: GUIStyle.TextColorDim's own value (GUIStyle.cs: Color(153, 153, 153, 153)), a grey at lower alpha.
-- Whole numbers pick Color's int overload (a fraction would be truncated to 0 or 1).
local dim_color = nil
-- The labels' own text color, read from the first label this load makes.
local normal_color = nil

do
    local ok = pcall(function() dim_color = Color(153, 153, 153, 153) end)
    if not ok or dim_color == nil then
        M.log("Color is not readable, so a number that would be dimmed is not shown.")
        dim_color = nil
    end
end

-- Collections ---------------------------------------------------------------------------------------------------------

-- A registered list's Count, or nil for a table copy or another collection.
local function list_count(collection)
    local ok, count = pcall(function() return collection.Count end)
    if ok and type(count) == "number" then return count end
    return nil
end

-- Calls fn for each element of a C# collection: a registered list as userdata (0-based, with Count), a List as a
-- table copy (1-based), or any other IEnumerable, walked once by a bare for.
local function each(collection, fn)
    if collection == nil then return end
    local count = list_count(collection)
    if count ~= nil then
        for i = 0, count - 1 do fn(collection[i]) end
        return
    end
    if type(collection) == "table" then
        for _, value in ipairs(collection) do fn(value) end
        return
    end
    for value in collection do fn(value) end
end

-- A C# List as a 1-based array and its length (a null entry leaves a hole in a table copy).
local function to_array(collection)
    if type(collection) == "table" and list_count(collection) == nil then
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

-- Makes the relay box once and closes it in the same frame: a Default box is not animated, so it leaves MessageBoxes
-- at once (GUIMessageBox.Close). Returns whether it is ready.
local function has_relay()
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
    local has_enter = pcall(function()
        if box.OnEnterPressed == nil then error("no OnEnterPressed") end
    end)
    if not has_enter then
        turn_off("could not make the reply relay (it has no OnEnterPressed).")
        return false
    end
    relay = box
    return true
end

-- Clicks the button through the relay: the game runs button.OnClicked(button, button.UserData) itself. Returns whether
-- the click ran without error, and the error.
local function has_clicked(button)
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
    if not ok then return false, err end
    pcall(function() SoundPlayer.PlayUISound(button.ClickSound) end)
    return true, nil
end

-- Labels (S6) --------------------------------------------------------------------------------------------------------

local labels_failed = false

local function label_failed(err)
    labels_failed = true
    log_once("labels", "could not show the number keys on the replies: " .. tostring(err))
end

-- Runs fn on the button's number label, if it has one. It runs also after a label failure, so hiding reaches every
-- label made.
local function with_label(button, fn)
    local ok, err = pcall(function()
        local label = button.GetChildByUserData(M.LABEL_TAG)
        if label ~= nil then fn(label) end
    end)
    if not ok then label_failed(err) end
end

-- Draws a label dimmed or in its own color. OverrideTextColor sets the idle, hover, selected and disabled colors, not
-- the pressed and hover-selected ones (GUITextBlock.cs), and the button hands its own state, Pressed too, down to its
-- children (GUIButton.Update): so those two are set as well.
local function paint(label, dim)
    local color = dim and dim_color or normal_color
    if color == nil then return end
    label.OverrideTextColor(color)
    label.PressedTextColor = color
    label.HoverSelectedTextColor = color
end

-- Shows the reply's key ("1", ..., "0") to the left of its text, dimmed when `dim`; made once per button.
local function show_label(button, position, dim)
    if labels_failed then return end
    local text = tostring(position % 10)
    local reused = false
    with_label(button, function(label)
        reused = true
        label.Text = text
        label.Visible = true
        paint(label, dim)
    end)
    if reused or labels_failed then return end
    local rect = nil
    local ok, err = pcall(function()
        rect = GUI.RectTransform(Vector2(M.LABEL_WIDTH, 1), button.RectTransform, GUI.Anchor.CenterLeft,
            GUI.Pivot.CenterRight)
        local label = GUI.TextBlock(rect, text, nil, nil, GUI.Alignment.Center)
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

local function hide_label(button)
    with_label(button, function(label) label.Visible = false end)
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
        if child ~= nil and type(child.UserData) == "number" and is_live(child) then live[#live + 1] = child end
    end)
    table.sort(live, function(a, b) return a.UserData < b.UserData end)
    return live
end

local function is_same_set(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

local function is_still_live(live)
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

-- Calls fn(button, position) for replies 1 to MAX_KEYS of a set.
local function for_keyed(found, fn)
    for position = 1, math.min(#found.live, M.MAX_KEYS) do fn(found.live[position], position) end
end

-- Shows, dims or hides the numbers of a set, only when that changes. Where the dim color is unreadable, a number that
-- would be dimmed is not shown.
local function set_labels(found, show, dim)
    if show == found.show and dim == found.dim then return end
    found.show, found.dim = show, dim
    local visible = show and not labels_failed and (not dim or dim_color ~= nil)
    for_keyed(found, function(button, position)
        if visible then show_label(button, position, dim) else hide_label(button) end
    end)
    -- A number that can no longer be repainted would lie later: after a failure none is shown.
    if visible and labels_failed then for_keyed(found, hide_label) end
end

local function hide_labels(found)
    if found ~= nil then set_labels(found, false, found.dim) end
end

local last_interact = nil
-- When the player last answered a reply (by key, or by mouse as seen on the next tick).
local last_answer = nil

local function is_recent(at, now)
    return at ~= nil and now - at <= M.INTERACT_WINDOW
end

-- Whether the box shows a Continue arrow that was not pressed yet. A pressed one stays in InnerFrame without its Frame,
-- which the game fades out and takes off (ConversationAction.cs AssignActionsToButtons). Not GetChild(i): MoonSharp
-- picks its generic overload and raises.
local function is_awaiting_continue(box)
    local found = false
    each(box.InnerFrame.Children, function(child)
        if child ~= nil and child.UserData == M.CONTINUE_TAG and child.Frame.Parent ~= nil then found = true end
    end)
    return found
end

-- Runs the idle clock of a box without live replies. Once it has run out the box stays stale: what comes next in it, a
-- page or replies, is judged afresh.
local function update_idle(found, now)
    if #found.live > 0 or found.is_stale then return end
    if now - found.dead_since >= M.STALE_AFTER then
        found.is_stale = true
    elseif is_awaiting_continue(found.box) then
        found.dead_since = now
    end
end

-- The live replies of `box`, read again only when the box, its list's child count or a cached reply's state changed.
-- A new set of replies starts its wait; it is asked for when the box was asked for (a talk, or a reply answered,
-- within INTERACT_WINDOW before the box was first shown: the same conversation going on in a new box) or the player
-- answered an earlier set in it. A box with nothing to answer or continue for STALE_AFTER seconds is judged afresh; a
-- page still waiting on its Continue arrow is being read, so its clock does not run.
local function live_replies(box, now)
    local content, count
    local old = seen
    local same_box = old ~= nil and old.box == box
    if same_box then
        content = old.content
        count = content.CountChildren
        update_idle(old, now)
        if count == old.count and is_still_live(old.live) then return old end
    else
        content = box.FindChild(M.LIST_TAG, true).Content
        if not cleared then clear_old_labels(content) end
        count = content.CountChildren
    end
    local live = scan(content)
    local is_stale = same_box and old.is_stale
    if same_box and not is_stale and is_same_set(old.live, live) then
        old.count = count
        return old
    end
    if old ~= nil and is_answered(old.live) then last_answer = now end
    local box_asked, box_answered
    if same_box and not is_stale then
        box_asked = old.box_asked
        box_answered = old.box_answered or is_answered(old.live)
    else
        box_asked = is_recent(last_interact, now) or is_recent(last_answer, now)
        box_answered = false
    end
    hide_labels(old)
    seen = {
        box = box, content = content, count = count, live = live, wait_from = now, dead_since = now, is_stale = false,
        asked = box_asked or box_answered, box_asked = box_asked, box_answered = box_answered,
        labels_armed = false, show = false, dim = false,
    }
    return seen
end

-- Forgets the conversation (gone, closed or not shown), hiding its numbers; notes a reply answered by mouse since the
-- last tick.
local function forget(now)
    if seen == nil then return end
    if not is_still_live(seen.live) and is_answered(seen.live) then last_answer = now end
    hide_labels(seen)
    seen = nil
end

release = function()
    local found = seen
    seen = nil
    hide_labels(found)
end

-- Keys (S2) ----------------------------------------------------------------------------------------------------------

-- The pause, settings, social, console, tab and campaign menus, paused mode and a slideshow
-- (GUI.InputBlockingMenuOpen), typing (the keyboard subscriber) and the command menu. Unreadable: blocked, said once.
local function is_input_blocked()
    if GUI.GUI.KeyboardDispatcher.Subscriber ~= nil then return true end
    local ok, open = pcall(function() return GUI.GUI.InputBlockingMenuOpen end)
    if not ok then
        log_once("blocking", "could not read InputBlockingMenuOpen (" .. tostring(open) .. "); the keys stay off.")
        return true
    end
    return open ~= false or crew_static.IsCommandInterfaceOpen ~= false
end

-- Whether the number row needs Alt held to pick (S3): in AltNumbers, and in Numbers for a pop-up.
local function is_alt_needed(mode, asked)
    return mode == "AltNumbers" or (mode == "Numbers" and not asked)
end

-- Whether the plain number row picks replies now: never in Numpad; with Alt held where Alt is needed.
local function is_row_picking(mode, alt_needed)
    if mode == "Numpad" then return false end
    return not alt_needed or PlayerInput.IsAltDown() == true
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

-- A talk: the interact key hit while the controlled character has a focused character (Character.cs: the Use on a
-- focused character runs its onCustomInteract). E on a door or a cabinet has no focused character.
local function is_talk_hit()
    if not PlayerInput.KeyHit(use_input) then return false end
    local controlled = Character.Controlled
    return controlled ~= nil and controlled.FocusedCharacter ~= nil
end

-- Notes the tick of a talk; cheap, and never raises (an unreadable key is logged once, then not read). A key typed into
-- a chat or the console, or hit in a menu, is no talk.
local function read_interact(now)
    if not interact_readable then return end
    local ok, hit = pcall(is_talk_hit)
    if not ok then
        interact_unreadable(hit)
    elseif hit == true and not is_input_blocked() then
        last_interact = now
    end
end

local picked_at = nil

function M.reset()
    seen = nil
    picked_at = nil
    last_interact = nil
    last_answer = nil
    release_keys()
end

-- Whether the set's wait is over (S3).
local function is_waited(found, now)
    return now - found.wait_from >= M.REPLY_DELAY
end

local function update()
    if disabled then return end
    local was_armed, was_row = M.armed, M.row_keys
    release_keys()
    local now = Timer.GetTime()
    if picked_at ~= nil and picked_at ~= now then picked_at = nil end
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
    if not has_relay() then return end
    if not is_waited(found, now) then return end
    -- Numbers show once the set is armed, and stay through a passing block, dimmed (S6).
    if covered or is_input_blocked() then
        if found.labels_armed then set_labels(found, is_showing_numbers(), true) end
        return
    end
    local mode = keys_mode()
    local alt_needed = is_alt_needed(mode, found.asked)
    M.armed = true
    M.row_keys = is_row_picking(mode, alt_needed)
    M.row_alt = alt_needed
    found.labels_armed = true
    set_labels(found, is_showing_numbers(), not M.row_keys)
    local n = pressed_reply(#found.live, M.row_keys, was_row, was_armed)
    if n == nil then return end
    -- The pick ends these replies: the hotbar is free again from the next tick, blocked for the rest of this one.
    release_keys()
    local ok, err = has_clicked(found.live[n])
    if not ok then
        turn_off("a reply's click failed (" .. tostring(err) .. ").")
        return
    end
    picked_at = now
    found.box_answered = true
    last_answer = now
    set_labels(found, false, found.dim)
end

-- Hooks (S5, S7) ------------------------------------------------------------------------------------------------------

local think_errors = 0

-- A failing tick releases the keys, hides the numbers and forgets the conversation; MAX_THINK_ERRORS in a row turn the
-- mod off, and it makes no engine call after that.
local function on_think()
    if disabled then return end
    local ok, err = pcall(update)
    if ok then
        think_errors = 0
        return
    end
    think_errors = think_errors + 1
    release_keys()
    pcall(release)
    log_once("think", "conversation check error (the hotbar works as usual meanwhile): " .. tostring(err))
    if think_errors >= M.MAX_THINK_ERRORS then
        turn_off("the conversation check failed " .. think_errors .. " ticks in a row (" .. tostring(err) .. ").")
    end
end

-- Before CharacterInventory.UpdateSlotInput: the hotbar uses the same number keys, so it is skipped
-- (PreventExecution) while those keys pick replies (where they need Alt, only while Alt is down now), and for the rest
-- of the tick in which a key picked one.
local function hotbar(ptable)
    if disabled then return end
    local is_row_taken = M.armed and M.row_keys and (not M.row_alt or PlayerInput.IsAltDown() == true)
    if is_row_taken or (picked_at ~= nil and Timer.GetTime() == picked_at) then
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

-- Also when off: an earlier load's callbacks are replaced.
do
    local ok, err = pcall(function()
        Hook.Add("think", "NumberKeyReplies.think", on_think)
        Hook.Add("roundEnd", "NumberKeyReplies.roundEnd", on_round_end)
    end)
    if not ok and not disabled then turn_off("could not add its hooks (" .. tostring(err) .. ").") end
end

if not disabled then
    M.enabled = true
    M.log("loaded (v" .. M.VERSION .. ").")
end

return M
