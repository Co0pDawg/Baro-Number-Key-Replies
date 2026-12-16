-- Offline tests for Number Key Replies. Run from the repo root on reference Lua and on MoonSharp (what LuaCs uses):
--   lua tests/run_tests.lua
--   pwsh -NoProfile -File tools/run_moonsharp.ps1
-- It loads the real NumberKeyReplies/Lua/Autorun/init.lua against stub game globals and prints one FAIL line per
-- failed check, a summary, and exits 1 when anything failed.
--
-- The stubs copy ConversationAction.cs (CreateDialog, AssignActionsToButtons, DisableButtons): a first dialog, a
-- continued one in the same box (answered buttons above live ones) and the multiplayer form (UserData a Pair). They
-- also copy how values reach Lua in game: a C# List is a fresh table copy, an IEnumerable is walked once by a bare for
-- (a null in it ends the walk), enums are typed values, a missing member is an error, a private setter refuses until
-- made accessible, and a number passed from Lua to a C# delegate arrives as a double, which `userdata as int?` reads
-- as 0. What they cannot show (the relay box in the running game, the order of the patch and think) is covered by
-- TESTING.md's first steps.

local script_dir = (arg and arg[0] or ""):match("^(.*)[/\\][^/\\]*$") or "."
local MOD_DIR = script_dir .. "/../NumberKeyReplies"
local MOD_FILE = MOD_DIR .. "/Lua/Autorun/init.lua"

-- Assertions -----------------------------------------------------------------------------------------------------

local passed, failed = 0, 0
local real_print = print

local function check(name, condition, detail)
    if condition then
        passed = passed + 1
    else
        failed = failed + 1
        real_print("FAIL " .. name .. (detail and (": " .. detail) or ""))
    end
end

local function eq(name, got, want)
    check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
end

local function test(name, body)
    local ok, err = pcall(body)
    check(name .. " (ran without error)", ok, tostring(err))
end

-- Engine stubs ---------------------------------------------------------------------------------------------------

local world
local NIL = {} -- a member whose value is null
-- A child RectTransform with no GUIComponent: GetAllChildren yields null there, which ends a Lua for.
local HOLE = {}

-- A game object as Lua sees it: reading or writing a member it does not have is an error, not nil. `getters` are
-- computed members, `private` members have a private setter (an error until made accessible).
local function object(type_name, fields, getters, private)
    local values = {}
    for key, value in pairs(fields) do values[key] = value end
    getters = getters or {}
    private = private or {}
    local obj = {}
    setmetatable(obj, {
        __index = function(_, key)
            if getters[key] then return getters[key]() end
            local value = values[key]
            if value == nil then error("cannot access field " .. tostring(key) .. " of " .. type_name, 2) end
            if value == NIL then return nil end
            return value
        end,
        __newindex = function(_, key, value)
            if values[key] == nil then error("cannot access field " .. tostring(key) .. " of " .. type_name, 2) end
            if private[key] and not world.accessible[type_name .. "." .. key] then
                error("property " .. key .. " of " .. type_name .. " has no public setter", 2)
            end
            if value == nil then value = NIL end
            if type(private[key]) == "function" then value = private[key](value) end
            values[key] = value
        end,
    })
    return obj, values
end

-- A C# method on obj: callable as obj.M(...) or obj:M(...), as MoonSharp allows.
local function method(obj, fn)
    return function(first, ...)
        if first == obj then return fn(...) end
        return fn(first, ...)
    end
end

-- A C# List as Lua reads it: a fresh table copy; or, with the userdata_lists option, a registered list: userdata
-- with Count and 0-based indexes.
local function clr_list(values)
    local copy = {}
    for i, value in ipairs(values) do copy[i] = value end
    if world.opts.userdata_lists then
        return setmetatable({}, {
            __index = function(_, key)
                if key == "Count" then return #copy end
                if type(key) ~= "number" or key < 0 or key >= #copy then
                    error("index out of range: " .. tostring(key))
                end
                return copy[key + 1]
            end,
        })
    end
    return copy
end

-- An IEnumerable (a LINQ result): walked once by a bare for; walking it again is an error.
local function clr_enumerable(values)
    local i, done = 0, false
    return function()
        if done then error("collection already walked", 2) end
        i = i + 1
        local value = values[i]
        if value == nil then done = true end
        if value == HOLE then return nil end
        return value
    end
end

-- A delegate as Lua reads it: calling it, or its Invoke, from Lua hands Lua numbers over as doubles.
local function lua_delegate(button)
    local delegate = { Invoke = function(...)
        local args = { ... }
        if args[1] ~= button then table.remove(args, 1) end
        return world.handlers[button](args[1], args[2], false)
    end, }
    setmetatable(delegate, { __call = function(_, b, data) return world.handlers[button](b, data, false) end, })
    return delegate
end

-- GUI components ---------------------------------------------------------------------------------------------------

-- An enum value of a registered type (or nested in one) as Lua reads it: typed userdata, equal only to the same enum
-- value, never to a number. (Only enums of unregistered types reach Lua as numbers.)
local function enum_value(type_name, name, number)
    return setmetatable({}, {
        __tostring = function() return type_name .. "." .. name end,
        __index = function(_, key)
            if key == "_name" then return name end
            if key == "_number" then return number end
            error("cannot access field " .. tostring(key) .. " of " .. type_name)
        end,
    })
end

local MESSAGE_BOX_TYPE = {}
for number, name in ipairs({ "Default", "InGame", "Vote", "Hint", "Tutorial", "Warning", }) do
    MESSAGE_BOX_TYPE[name] = enum_value("Barotrauma.GUIMessageBox+Type", name, number - 1)
end
local MESSAGE_BOX_TYPE_STATIC = object("Barotrauma.GUIMessageBox+Type", MESSAGE_BOX_TYPE)

local new_component

-- A RectTransform; setting its Parent to nil takes it, and its component, off the parent.
local function rect_transform(parent_rect)
    local rect = object("Barotrauma.RectTransform", { Parent = parent_rect or NIL, GUIComponent = NIL, })
    local mt = getmetatable(rect)
    local old_newindex = mt.__newindex
    mt.__newindex = function(t, key, value)
        old_newindex(t, key, value)
        if key == "Parent" and value == nil then world.detach(rect) end
    end
    return rect
end

local function add_child(parent, child)
    local kids = world.kids[parent]
    kids[#kids + 1] = child
    world.parents[child] = parent
end

local function descendants(component, out)
    for _, kid in ipairs(world.kids[component]) do
        out[#out + 1] = kid
        descendants(kid, out)
    end
    return out
end

-- GUIComponent.GetAllChildren: every descendant's component, null for a child rect with none.
local function all_children(component, out)
    for _, kid in ipairs(world.kids[component]) do
        out[#out + 1] = kid
        all_children(kid, out)
    end
    for _ in ipairs(world.loose[component] or {}) do out[#out + 1] = HOLE end
    return out
end

local function owner_of(rect)
    for comp in pairs(world.kids) do
        if comp.RectTransform == rect then return comp end
    end
    return nil
end

local function find_child(component, data, recursive)
    for _, kid in ipairs(world.kids[component]) do
        if kid.UserData == data then return kid end
    end
    if recursive then
        for _, kid in ipairs(world.kids[component]) do
            local found = find_child(kid, data, true)
            if found ~= nil then return found end
        end
    end
    return nil
end

-- A GUIComponent with the members the mod may read; `extra` adds a subclass's members.
new_component = function(type_name, parent, extra, getters, private)
    local fields = {
        UserData = NIL, CanBeFocused = true, Visible = true, IgnoreLayoutGroups = false, Selected = false,
        ExternalHighlight = false,
        RectTransform = rect_transform(parent and parent.RectTransform),
    }
    for key, value in pairs(extra or {}) do fields[key] = value end
    local all_getters = {}
    for key, fn in pairs(getters or {}) do all_getters[key] = fn end
    local comp, values
    all_getters.CountChildren = function() return #world.kids[comp] end
    all_getters.Parent = function() return world.parents[comp] end
    all_getters.Children = function()
        local kids = {}
        for i, kid in ipairs(world.kids[comp]) do kids[i] = kid end
        return clr_enumerable(kids)
    end
    comp, values = object(type_name, fields, all_getters, private)
    world.kids[comp] = {}
    values.FindChild = method(comp, function(data, recursive) return find_child(comp, data, recursive) end)
    values.GetChildByUserData = method(comp, function(data) return find_child(comp, data, false) end)
    -- MoonSharp picks the generic GetChild<T>() for GetChild(index) and raises (probed on the real DLL).
    values.GetChild = method(comp, function() error("GetChild: type argument violates the constraint") end)
    values.GetAllChildren = method(comp, function()
        world.scans = world.scans + 1
        if world.opts.userdata_lists then return clr_list(all_children(comp, {})) end
        return clr_enumerable(all_children(comp, {}))
    end)
    if parent ~= nil then add_child(parent, comp) end
    return comp, values
end

local function remove_box(box)
    for i, b in ipairs(world.boxes) do
        if b == box then
            table.remove(world.boxes, i)
            return
        end
    end
end

local function is_open(box)
    for _, b in ipairs(world.boxes) do
        if b == box then return true end
    end
    return false
end

-- A GUIMessageBox. InGame (the conversation) closes animated: it stays in MessageBoxes until finish_closing.
local function new_message_box(kind, data)
    local box, values = new_component("Barotrauma.GUIMessageBox", nil,
        { MessageBoxType = kind, Closed = false, DrawOnTop = false, OnEnterPressed = NIL, Buttons = NIL,
            UserData = data or NIL, InnerFrame = NIL, },
        nil, { Buttons = true, })
    values.Close = method(box, function()
        values.Closed = true
        if kind == MESSAGE_BOX_TYPE.InGame then
            world.closing[box] = true
        else
            remove_box(box)
        end
    end)
    world.boxes[#world.boxes + 1] = box
    return box, values
end

local function finish_closing()
    for box in pairs(world.closing) do remove_box(box) end
    world.closing = {}
end

local function new_pair(first, second)
    return object("Barotrauma.Pair`2", { First = first, Second = second, })
end

-- A reply button (CreateConversation): text block child, focusable, green text.
local function new_button(parent)
    local button, values = new_component("Barotrauma.GUIButton", parent, { ClickSound = 0, OnClicked = NIL, })
    new_component("Barotrauma.GUITextBlock", button)
    return button, values
end

-- ConversationAction.DisableButtons.
local function disable_buttons(buttons, selected)
    for _, button in ipairs(buttons) do
        if button.CanBeFocused then
            button.CanBeFocused = false
            if button == selected then button.Selected = true end
        end
    end
end

local function all_buttons(content)
    local out = {}
    for _, child in ipairs(descendants(content, {})) do
        if world.is_button[child] then out[#out + 1] = child end
    end
    return out
end

-- ConversationAction.CreateDialog. opts: options (texts), closing (0-based indexes), action_id (the multiplayer form:
-- the box's UserData is a Pair and a click sends the answer), no_close (disableCloseButton), new_sprite (an event
-- sprite the open box lacks: CreateDialog closes the open box, which slides out, and opens a new one after it).
local function create_dialog(opts)
    local options = opts.options or {}
    local box = world.last_box
    local list
    if opts.new_sprite and box ~= nil and not box.Closed and is_open(box) then box.Close() end
    if box ~= nil and not box.Closed and is_open(box) then
        if opts.action_id ~= nil and type(box.UserData) == "table" then
            box.UserData = new_pair("ConversationAction", opts.action_id)
        end
        list = box.FindChild("conversationlist", true)
        disable_buttons(all_buttons(list.Content), nil)
    else
        local data = opts.action_id ~= nil and new_pair("ConversationAction", opts.action_id) or "ConversationAction"
        box = new_message_box(MESSAGE_BOX_TYPE.InGame, data)
        world.last_box = box
        local inner = new_component("Barotrauma.GUIFrame", box)
        box.InnerFrame = inner
        local list_values
        list, list_values = new_component("Barotrauma.GUIListBox", inner, { Content = NIL, })
        list_values.Content = new_component("Barotrauma.GUIFrame", list)
        list.UserData = "conversationlist"
    end
    local content = list.Content
    -- CreateConversation: a layout group per step, a chat head, the text block and one button per option.
    local step = new_component("Barotrauma.GUILayoutGroup", content)
    new_component("Barotrauma.GUICustomComponent", step)
    local text_content = new_component("Barotrauma.GUILayoutGroup", step)
    local text = new_component("Barotrauma.GUITextBlock", text_content)
    text.UserData = "text"
    local buttons = {}
    for i = 1, #options do
        local button, values = new_button(text_content)
        world.is_button[button] = true
        buttons[i] = button
        values.OnClicked = lua_delegate(button)
    end
    -- AssignActionsToButtons.
    local closing = {}
    for _, index in ipairs(opts.closing or {}) do closing[index] = true end
    if #options == 0 and not opts.no_close then
        local continue = new_component("Barotrauma.GUIButton", world.kids[box][1], { Frame = NIL, })
        continue.UserData = "ContinueButton"
        continue.Frame = new_component("Barotrauma.GUIFrame", continue)
    end
    for i, button in ipairs(buttons) do
        button.UserData = i - 1
        world.handlers[button] = function(btn, userdata, from_clr)
            -- `userdata as int?`: only a CLR Int32 reads as itself; a Lua number arrives as a double, read as 0.
            local option = (from_clr and type(userdata) == "number") and userdata or 0
            world.clicked[#world.clicked + 1] = btn
            if opts.action_id == nil then
                world.selected[#world.selected + 1] = option
                disable_buttons(buttons, btn)
                btn.ExternalHighlight = true
            else
                -- SendResponse; the clicked button is no longer focusable, so DisableButtons does not select it.
                world.sent[#world.sent + 1] = { id = opts.action_id, option = option, }
                btn.CanBeFocused = false
                btn.ExternalHighlight = true
                disable_buttons(buttons, btn)
            end
            if closing[i - 1] then box.Close() end
            return true
        end
    end
    return box, buttons
end

-- The Continue arrow pressed in a conversation that goes on: the game fades its Frame out and takes it off the button,
-- and the button itself stays in InnerFrame.
local function press_continue(box)
    for child in box.InnerFrame.Children do
        if child.UserData == "ContinueButton" and child.Frame.Parent ~= nil then
            child.Frame.RectTransform.Parent = nil
        end
    end
end

-- Global stubs -----------------------------------------------------------------------------------------------------

local KEY_NAMES = {}
for d = 0, 9 do
    KEY_NAMES[#KEY_NAMES + 1] = "D" .. d
    KEY_NAMES[#KEY_NAMES + 1] = "NumPad" .. d
end

local PACKAGE = object("Barotrauma.ContentPackage", { Name = "Number Key Replies", })

local function reset_stubs(opts)
    opts = opts or {}
    world = {
        clock = 1000, hits = {}, alt = false, subscriber = nil, pause = false, settings_menu = false,
        command = false, boxes = {}, closing = {}, hooks = {}, patches = {}, printed = {}, accessible = {},
        handlers = {}, kids = {}, parents = {}, is_button = {}, selected = {}, sent = {},
        clicked = {}, relays = {}, sounds = 0, scans = 0, hotbar_runs = 0, hotbar_uses = 0, labels_made = 0,
        loose = {}, paints = 0,
        settings = { Keys = opts.keys_mode or "Numbers", ShowNumbers = opts.show_numbers ~= false, },
        dialog_error = false, opts = opts, engine_calls = 0, click_runs = 0, click_error = false,
        blocking_menu = false, blocking_error = false, focused = nil, setting_error = {},
    }
    -- Takes a rect off its parent: a component-less rect leaves its owner's loose list, a component its parent's kids.
    world.detach = function(rect)
        for _, list in pairs(world.loose) do
            for i, r in ipairs(list) do
                if r == rect then table.remove(list, i) end
            end
        end
        local comp = owner_of(rect)
        local parent = comp and world.parents[comp]
        if parent ~= nil then
            for i, kid in ipairs(world.kids[parent]) do
                if kid == comp then table.remove(world.kids[parent], i) end
            end
            world.parents[comp] = nil
        end
    end
    CLIENT = opts.client ~= false
    SERVER = not CLIENT

    Hook = {
        HookMethodType = { Before = 1, After = 2, },
        Add = function(event, name, fn)
            if opts.hook_fails == event then error("hook failed") end
            world.hooks[event] = world.hooks[event] or {}
            world.hooks[event][name] = fn
        end,
        Patch = function(id, class, method_name, fn, kind)
            if opts.patch_fails then error("patch failed") end
            world.patches[id] = { class = class, method = method_name, fn = fn, kind = kind, }
        end,
    }
    Timer = { GetTime = function()
        world.engine_calls = world.engine_calls + 1
        return world.clock
    end, }

    local statics = {
        ["Barotrauma.ConversationAction"] = object("Barotrauma.ConversationAction", {}, {
            IsDialogOpen = function()
                world.engine_calls = world.engine_calls + 1
                if world.dialog_error then error("IsDialogOpen failed") end
                for _, box in ipairs(world.boxes) do
                    local data = box.UserData
                    if data == "ConversationAction" then return true end
                    if type(data) == "table" and data.First == "ConversationAction" then return true end
                end
                return false
            end,
        }),
    }
    if not opts.no_crew then
        statics["Barotrauma.CrewManager"] = object("Barotrauma.CrewManager", {}, {
            IsCommandInterfaceOpen = function() return world.command end,
        })
    end
    LuaUserData = {
        CreateStatic = function(name)
            local static = statics[name]
            if static == nil then error("no type " .. name) end
            return static
        end,
        RegisterType = function(name) return { Type = name, } end,
        MakePropertyAccessible = function(descriptor, property)
            if opts.unlock_fails then error("cannot unlock") end
            if descriptor.Type ~= "Barotrauma.GUIMessageBox" or property ~= "Buttons" then
                error("no property " .. tostring(property))
            end
            world.accessible[descriptor.Type .. "." .. property] = true
        end,
    }

    -- Keys and InputType values are typed userdata, so KeyHit picks its Keys or InputType overload.
    local keys, key_names = {}, {}
    for number, name in ipairs(KEY_NAMES) do
        keys[name] = enum_value("Microsoft.Xna.Framework.Input.Keys", name, number)
        key_names[keys[name]] = name
    end
    Keys = object("Microsoft.Xna.Framework.Input.Keys", keys)
    -- InputType: the interact key (Use, E by default) and Select (the primary mouse button).
    local inputs = { Use = enum_value("Barotrauma.InputType", "Use", 1),
        Select = enum_value("Barotrauma.InputType", "Select", 2), }
    for name, value in pairs(inputs) do key_names[value] = name end
    InputType = object("Barotrauma.InputType", opts.no_input_type and { Select = inputs.Select, } or inputs)
    PlayerInput = object("Barotrauma.PlayerInput", {
        KeyHit = function(key)
            local name = key_names[key]
            if name == nil then error("KeyHit: no overload takes " .. tostring(key)) end
            if name == "Use" and opts.interact_fails then error("cannot read InputType.Use") end
            return world.hits[name] == true
        end,
        IsAltDown = function() return world.alt end,
    })
    SoundPlayer = object("Barotrauma.SoundPlayer", {
        PlayUISound = function(sound)
            if sound == nil then error("no sound") end
            world.sounds = world.sounds + 1
        end,
    })
    -- Character.Controlled and its FocusedCharacter (the character under the cursor that E would talk to).
    Character = not opts.no_character and object("Barotrauma.Character", {}, {
        Controlled = function()
            return object("Barotrauma.Character", {}, { FocusedCharacter = function() return world.focused end, })
        end,
    }) or nil
    Vector2 = function(x, y) return object("Microsoft.Xna.Framework.Vector2", { X = x, Y = y, }) end
    -- Color(r, g, b, a): whole numbers pick the int overload; a fraction would be truncated (probed on MoonSharp).
    Color = function(r, g, b, a)
        for _, v in ipairs({ r, g, b, a, }) do
            if type(v) ~= "number" or v % 1 ~= 0 then error("Color: a fraction picks the int overload") end
        end
        return object("Microsoft.Xna.Framework.Color", { R = r, G = g, B = b, A = a, })
    end
    world.normal_color = Color(228, 217, 167, 255)
    if opts.no_color then Color = nil end

    local message_box = {}
    setmetatable(message_box, {
        -- new GUIMessageBox(header, text): a Default box with one OK button, whose OnEnterPressed is a C# closure
        -- that clicks Buttons[0] with its own UserData (GUIMessageBox.cs:136-144).
        __call = function(_, header, text)
            if opts.relay_fails then error("cannot make a message box") end
            if type(header) ~= "string" or type(text) ~= "string" then error("bad message box texts") end
            local buttons = {}
            local box, values = new_message_box(MESSAGE_BOX_TYPE.Default, nil)
            values.Buttons = buttons
            local ok_button = new_button(box)
            buttons[1] = ok_button
            world.handlers[ok_button] = function()
                box.Close()
                return true
            end
            local function enter()
                local current = values.Buttons
                local first = current[1]
                if first == nil then error("ArgumentOutOfRangeException: Buttons[0]") end
                world.click_runs = world.click_runs + 1
                if world.click_error then error("NullReferenceException in the click handler") end
                return world.handlers[first](first, first.UserData, true)
            end
            if opts.no_enter then
                values.OnEnterPressed = NIL
            elseif opts.enter_as_delegate then
                values.OnEnterPressed = { Invoke = function() return enter() end, }
            else
                values.OnEnterPressed = enter
            end
            -- Assigning a Lua table converts it to a new C# List.
            local mt = getmetatable(box)
            local old_newindex = mt.__newindex
            mt.__newindex = function(t, key, value)
                old_newindex(t, key, value)
                if key == "Buttons" then
                    local copy = {}
                    for i, button in ipairs(value) do copy[i] = button end
                    values.Buttons = copy
                end
            end
            local old_index = mt.__index
            mt.__index = function(t, key)
                if key == "Buttons" then return clr_list(values.Buttons) end
                return old_index(t, key)
            end
            world.relays[#world.relays + 1] = box
            return box
        end,
        __index = function(_, key)
            if key == "MessageBoxes" then return clr_list(world.boxes) end
            if key == "Type" then
                if opts.no_box_type then error("cannot access field Type of GUIMessageBox") end
                return MESSAGE_BOX_TYPE_STATIC
            end
            error("cannot access field " .. tostring(key) .. " of GUIMessageBox")
        end,
    })

    local rect_static = {}
    setmetatable(rect_static, {
        __call = function(_, size, parent, anchor, pivot)
            local rect = rect_transform(parent)
            rawset(rect, "_size", size)
            rawset(rect, "_anchor", anchor)
            rawset(rect, "_pivot", pivot)
            -- A child of its parent at once, with no component until a GUIComponent is made on it.
            local owner = owner_of(parent)
            if owner ~= nil then
                world.loose[owner] = world.loose[owner] or {}
                table.insert(world.loose[owner], rect)
            end
            return rect
        end,
    })
    local text_static = {}
    setmetatable(text_static, {
        __call = function(_, rect, text, _, _, alignment)
            if opts.label_fails or (opts.label_fails_after and world.labels_made >= opts.label_fails_after) then
                error("cannot make a text block")
            end
            local parent = rect.Parent
            local owner
            for comp in pairs(world.kids) do
                if comp.RectTransform == parent then owner = comp end
            end
            if owner == nil then error("text block with no parent") end
            for i, r in ipairs(world.loose[owner] or {}) do
                if r == rect then table.remove(world.loose[owner], i) end
            end
            local normal = world.normal_color
            local block, values = new_component("Barotrauma.GUITextBlock", owner,
                { Text = text, TextColor = normal, HoverTextColor = normal, PressedTextColor = normal,
                    HoverSelectedTextColor = normal, })
            values.RectTransform = rect
            -- GUITextBlock.OverrideTextColor: idle, hover, selected and disabled; not pressed or hover-selected.
            values.OverrideTextColor = method(block, function(color)
                values.TextColor = color
                values.HoverTextColor = color
                world.paints = world.paints + 1
            end)
            rawset(block, "_rect", rect)
            rawset(block, "_alignment", alignment)
            world.labels_made = world.labels_made + 1
            return block
        end,
    })
    local gui_static = object("Barotrauma.GUI", {
        KeyboardDispatcher = object("EventInput.KeyboardDispatcher", {}, {
            Subscriber = function() return world.subscriber end,
        }),
    }, {
        -- GUI.InputBlockingMenuOpen: pause, settings, social overlay, console, tab menu, paused mode, campaign
        -- interface, slideshow.
        InputBlockingMenuOpen = function()
            if world.blocking_error then error("cannot read InputBlockingMenuOpen") end
            return world.pause or world.settings_menu or world.blocking_menu
        end,
    })
    GUI = {
        GUI = gui_static,
        MessageBox = message_box,
        RectTransform = rect_static,
        TextBlock = text_static,
        Anchor = { CenterLeft = 3, },
        Pivot = { CenterRight = 5, },
        Alignment = { Center = 0, },
    }

    SettingBase = { Boolean = "bool", String = "string", }
    SettingList = { String = "liststring", }
    local wanted_kind = { Keys = "liststring", ShowNumbers = "bool", }
    ConfigService = not opts.no_config and {
        TryGetConfig = function(kind, package, name)
            if package ~= PACKAGE then return false, nil end
            if opts.no_settings or wanted_kind[name] ~= kind then return false, nil end
            return true, object("SettingEntry", {}, { Value = function()
                if world.setting_error[name] then error("cannot read " .. name) end
                return world.settings[name]
            end, })
        end,
    } or nil
end

-- Test helpers -----------------------------------------------------------------------------------------------------

local function load_mod()
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    local chunk = assert(loadfile(MOD_FILE))
    local ok, mod = pcall(chunk, MOD_DIR, { Package = PACKAGE, })
    print = real_print
    if not ok then error(mod, 0) end
    return mod
end

local function printed_count(text)
    local n = 0
    for _, line in ipairs(world.printed) do
        if string.find(line, text, 1, true) then n = n + 1 end
    end
    return n
end

local function fire_think()
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    for _, fn in pairs(world.hooks.think or {}) do fn() end
    print = real_print
end

local function fire(event)
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    for _, fn in pairs(world.hooks[event] or {}) do fn() end
    print = real_print
end

-- CharacterInventory.UpdateSlotInput behind the patch: true when a hotbar item was used (the patch let it run and a
-- number-row key was hit).
local function run_hotbar()
    local patch = world.patches["NumberKeyReplies.hotbar"]
    local ptable = object("ParameterTable", { PreventExecution = false, })
    if patch ~= nil then
        print = function(line) world.printed[#world.printed + 1] = tostring(line) end
        patch.fn(object("Barotrauma.CharacterInventory", {}), ptable)
        print = real_print
    end
    if ptable.PreventExecution then return false end
    world.hotbar_runs = world.hotbar_runs + 1
    for d = 0, 9 do
        if world.hits["D" .. d] then
            world.hotbar_uses = world.hotbar_uses + 1
            return true
        end
    end
    return false
end

-- One game tick: the keys hit this tick, then the hotbar and think in the game's order (or think first).
local function tick(keys, think_first)
    world.clock = world.clock + 1 / 60
    world.hits = {}
    for _, key in ipairs(keys or {}) do world.hits[key] = true end
    local used
    if think_first then
        fire_think()
        used = run_hotbar()
    else
        used = run_hotbar()
        fire_think()
    end
    world.hits = {}
    return used
end

local function idle(seconds)
    for _ = 1, math.floor(seconds * 60 + 0.5) do tick() end
end

-- The player talks to someone: the interact key on a focused character, then the conversation opens (a talk the
-- player asked for).
local function talk(opts)
    world.focused = {}
    tick({ "Use", })
    world.focused = nil
    return create_dialog(opts)
end

-- The mouse clicks a reply: the game runs its handler with its own CLR UserData.
local function mouse_click(button)
    return world.handlers[button](button, button.UserData, true)
end

local function options(n)
    local out = {}
    for i = 1, n do out[i] = "Option " .. i end
    return out
end

local function label_of(button)
    return find_child(button, "NumberKeyReplies.label", false)
end

local function is_dim(button)
    local label = label_of(button)
    return label ~= nil and label.TextColor.A < 255
end

local function count_labels(button)
    local n = 0
    for _, kid in ipairs(world.kids[button]) do
        if kid.UserData == "NumberKeyReplies.label" then n = n + 1 end
    end
    return n
end

-- Tests ------------------------------------------------------------------------------------------------------------

test("a client load adds the think and round end hooks and the hotbar patch", function()
    reset_stubs()
    local mod = load_mod()
    check("think hook", world.hooks.think ~= nil and world.hooks.think["NumberKeyReplies.think"] ~= nil)
    check("roundEnd hook", world.hooks.roundEnd ~= nil and world.hooks.roundEnd["NumberKeyReplies.roundEnd"] ~= nil)
    local patch = world.patches["NumberKeyReplies.hotbar"]
    check("patch added", patch ~= nil)
    eq("patched class", patch and patch.class, "Barotrauma.CharacterInventory")
    eq("patched method", patch and patch.method, "UpdateSlotInput")
    eq("patch runs before", patch and patch.kind, Hook.HookMethodType.Before)
    eq("loaded line", printed_count("[Number Key Replies] loaded (v" .. mod.VERSION .. ")."), 1)
    check("on", mod.enabled == true)
    check("Buttons made settable", world.accessible["Barotrauma.GUIMessageBox.Buttons"] == true)
    eq("no relay before a conversation", #world.relays, 0)
end)

test("a server load adds nothing", function()
    reset_stubs({ client = false, })
    load_mod()
    eq("no hooks", next(world.hooks), nil)
    eq("no patches", next(world.patches), nil)
end)

test("the second reply's key picks the second reply, with its own index (single player)", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    local used = tick({ "D2", })
    eq("one pick", #world.selected, 1)
    eq("option index 1 reaches the handler", world.selected[1], 1)
    eq("the second button was clicked", world.clicked[1], buttons[2])
    check("the hotbar did not use slot 2", not used)
    eq("one relay", #world.relays, 1)
    check("relay closed", world.relays[1].Closed == true)
    check("relay not in MessageBoxes", not is_open(world.relays[1]))
    eq("relay Buttons emptied", #world.relays[1].Buttons, 0)
    eq("click sound", world.sounds, 1)
    check("answered buttons are not focusable", buttons[1].CanBeFocused == false and buttons[2].CanBeFocused == false)
    eq("hotbar works on the next tick", tick({ "D3", }), true)
    eq("still one pick", #world.selected, 1)
end)

test("the multiplayer form (UserData a Pair) sends the picked index", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), action_id = 7, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("one answer sent", #world.sent, 1)
    eq("action id", world.sent[1] and world.sent[1].id, 7)
    eq("option 1 sent", world.sent[1] and world.sent[1].option, 1)
    eq("no single-player pick", #world.selected, 0)
end)

test("the numpad picks in Numbers mode, and 0 picks the tenth reply", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(10), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "NumPad0", })
    eq("tenth reply", world.selected[1], 9)
    eq("tenth button", world.clicked[1], buttons[10])
end)

test("a key on the number row picks 0 (tenth reply)", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(10), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D0", })
    eq("tenth reply", world.selected[1], 9)
end)

test("a new reply waits REPLY_DELAY: the keys do not pick and the hotbar works meanwhile", function()
    reset_stubs()
    local mod = load_mod()
    eq("delay", mod.REPLY_DELAY, 0.5)
    talk({ options = options(3), })
    tick()
    idle(0.3)
    eq("hotbar used during the delay", tick({ "D1", }), true)
    eq("no pick during the delay", #world.selected, 0)
    check("not armed during the delay", mod.armed == false)
    idle(0.3)
    eq("hotbar blocked after the delay", tick({ "D1", }), false)
    eq("pick after the delay", world.selected[1], 0)
end)

test("while replies are armed, any number-row key skips the hotbar (Numbers)", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("key 5 with two replies: hotbar skipped", tick({ "D5", }), false)
    eq("key 5 picks nothing", #world.selected, 0)
    eq("NumPad5 picks nothing", (function() tick({ "NumPad5", }) return #world.selected end)(), 0)
end)

test("the hotbar is skipped for the rest of the tick in which a key picked (think runs first)", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick(nil, true)
    idle(mod.REPLY_DELAY + 0.1)
    eq("pick tick: hotbar after think is skipped", tick({ "D1", }, true), false)
    eq("picked", world.selected[1], 0)
    eq("next tick: hotbar works", tick({ "D2", }, true), true)
    eq("one pick only", #world.selected, 1)
end)

test("the tick the replies arm, a key goes to the hotbar, not to both (patch first)", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    -- Run until the tick whose think arms the replies; press on exactly that tick.
    local used
    for _ = 1, 120 do
        local before = mod.armed
        used = tick({ "D1", })
        if not before and mod.armed then break end
        if #world.selected > 0 then break end
    end
    check("hotbar used on the arming tick", used == true)
    eq("not also picked", #world.selected, 0)
end)

test("NumPad1 on the arming tick does not pick", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    local armed_now = false
    for _ = 1, 120 do
        tick({ "NumPad1", })
        if mod.armed then
            armed_now = true
            break
        end
    end
    check("armed", armed_now)
    eq("no pick on the arming tick", #world.selected, 0)
    tick({ "NumPad1", })
    eq("picks on the next tick", world.selected[1], 0)
end)

test("a continued conversation: answered buttons above live ones are skipped", function()
    reset_stubs()
    local mod = load_mod()
    local box, first = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    eq("first step answered", world.clicked[1], first[1])
    local box2, second = create_dialog({ options = options(3), })
    eq("same box", box2, box)
    tick()
    eq("new replies wait again", tick({ "D2", }), true)
    eq("no pick during the new delay", #world.clicked, 1)
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("the new second reply", world.clicked[2], second[2])
    eq("index 1", world.selected[2], 1)
end)

test("a continued multiplayer conversation updates the Pair and still picks the new replies", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), action_id = 3, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    local _, second = create_dialog({ options = options(2), action_id = 4, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    eq("two answers", #world.sent, 2)
    eq("second answer id", world.sent[2] and world.sent[2].id, 4)
    eq("second answer option", world.sent[2] and world.sent[2].option, 0)
    eq("new first button", world.clicked[2], second[1])
end)

test("an answered conversation with no new replies: nothing happens and the hotbar works", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    idle(1)
    eq("hotbar works", tick({ "D2", }), true)
    eq("one pick", #world.selected, 1)
    check("not armed", mod.armed == false)
end)

test("a closing reply: the box closes and the hotbar works", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), closing = { 1, }, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
    for i, button in ipairs(buttons) do
        check("number hidden right after the pick " .. i, label_of(button) ~= nil and label_of(button).Visible == false)
    end
    eq("hotbar works while it closes", tick({ "D1", }), true)
    finish_closing()
    eq("hotbar works after it closed", tick({ "D1", }), true)
    eq("one pick", #world.selected, 1)
end)

test("a closing reply clicked with the mouse: the numbers go on the next tick", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), closing = { 0, }, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("numbers shown", label_of(buttons[1]) ~= nil and label_of(buttons[1]).Visible == true)
    mouse_click(buttons[1])
    tick()
    for i, button in ipairs(buttons) do
        check("number hidden " .. i, label_of(button).Visible == false)
    end
end)

test("a conversation with only a continue button: the keys do nothing", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = {}, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("hotbar works", tick({ "D1", }), true)
    eq("nothing clicked", #world.clicked, 0)
    eq("no relay made", #world.relays, 0)
end)

test("AltNumbers: the number row picks only with Alt held, the numpad always, the hotbar otherwise", function()
    reset_stubs({ keys_mode = "AltNumbers", })
    local mod = load_mod()
    talk({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("no Alt: hotbar used", tick({ "D1", }), true)
    eq("no Alt: no pick", #world.selected, 0)
    world.alt = true
    tick()
    eq("Alt held: hotbar skipped", tick({ "D2", }), false)
    eq("Alt held: second reply", world.selected[1], 1)
    world.alt = false
    local _, more = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "NumPad2", })
    eq("numpad without Alt", world.clicked[2], more[2])
end)

test("Numpad: the number row stays with the hotbar", function()
    reset_stubs({ keys_mode = "Numpad", })
    local mod = load_mod()
    talk({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("number row: hotbar used", tick({ "D1", }), true)
    eq("number row: no pick", #world.selected, 0)
    world.alt = true
    eq("even with Alt", tick({ "D1", }), true)
    tick({ "NumPad3", })
    eq("numpad picks", world.selected[1], 2)
end)

test("the Keys setting is read live, and an unknown value means Numbers", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    world.settings.Keys = "Numpad"
    tick()
    eq("switched to Numpad: hotbar used", tick({ "D1", }), true)
    world.settings.Keys = "Bogus"
    tick()
    eq("unknown: Numbers", tick({ "D1", }), false)
    eq("picked", world.selected[1], 0)
end)

test("missing settings: Numbers and numbers shown", function()
    reset_stubs({ no_settings = true, })
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("label shown", label_of(buttons[1]) ~= nil)
    eq("hotbar skipped", tick({ "D1", }), false)
    eq("picked", world.selected[1], 0)
    eq("console says so", printed_count("setting Keys not found"), 1)
end)

local BLOCKERS = {
    { "typing", function() world.subscriber = {} end, },
    { "the command menu", function() world.command = true end, },
    { "the pause menu", function() world.pause = true end, },
    { "the settings menu", function() world.settings_menu = true end, },
    { "the console, the tab menu or another input-blocking menu", function() world.blocking_menu = true end, },
    { "a message box over the conversation", function() new_message_box(MESSAGE_BOX_TYPE.Default, nil) end, },
    { "a message box opened before the conversation", function()
        local box = new_message_box(MESSAGE_BOX_TYPE.Warning, nil)
        table.remove(world.boxes)
        table.insert(world.boxes, 1, box)
    end, },
    { "a round summary over the conversation", function()
        local summary = new_component("Barotrauma.GUIFrame", nil)
        world.boxes[#world.boxes + 1] = summary
    end, },
}

for _, blocker in ipairs(BLOCKERS) do
    test("keys do nothing and the hotbar works while " .. blocker[1], function()
        reset_stubs()
        local mod = load_mod()
        talk({ options = options(2), })
        tick()
        idle(mod.REPLY_DELAY + 0.1)
        blocker[2]()
        tick()
        eq("hotbar used", tick({ "D1", }), true)
        eq("numpad does nothing", (function() tick({ "NumPad1", }) return #world.selected end)(), 0)
        eq("no pick", #world.selected, 0)
        eq("no error logged", printed_count("error"), 0)
    end)
end

test("in-game notifications, votes and hints over the conversation do not stop the keys", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    new_message_box(MESSAGE_BOX_TYPE.InGame, nil)
    new_message_box(MESSAGE_BOX_TYPE.Vote, nil)
    new_message_box(MESSAGE_BOX_TYPE.Hint, nil)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("hotbar skipped", tick({ "D2", }), false)
    eq("picked", world.selected[1], 1)
end)

test("a conversation queued behind an in-game notification is not shown: no pick until it is", function()
    reset_stubs()
    local mod = load_mod()
    local notice = new_message_box(MESSAGE_BOX_TYPE.InGame, nil)
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 1)
    eq("hotbar used while queued", tick({ "D2", }), true)
    eq("no pick while queued", #world.selected, 0)
    check("no label while queued", label_of(buttons[1]) == nil)
    notice.Close()
    finish_closing()
    tick()
    eq("a full delay once shown", tick({ "D2", }), true)
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("picked once shown", world.selected[1], 1)
end)

test("a new conversation box opened while the last one slides out waits until it is shown", function()
    reset_stubs()
    local mod = load_mod()
    local old = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    local box, buttons = create_dialog({ options = options(3), new_sprite = true, })
    check("a new box", box ~= old)
    check("the old box is still in MessageBoxes", is_open(old))
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("hotbar used while the old box slides out", tick({ "D3", }), true)
    eq("no pick", #world.selected, 0)
    finish_closing()
    tick()
    eq("a full delay once shown", tick({ "D3", }), true)
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D3", })
    eq("picked the new third reply", world.clicked[1], buttons[3])
end)

test("each live reply shows its key, once, and answered ones never do", function()
    reset_stubs()
    local mod = load_mod()
    local _, first = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY - 0.1)
    eq("no numbers during the wait", world.labels_made, 0)
    idle(0.2)
    check("armed", mod.armed == true)
    for i, button in ipairs(first) do
        local label = label_of(button)
        check("label " .. i, label ~= nil)
        if label ~= nil then
            eq("label text " .. i, label.Text, tostring(i))
            check("not focusable " .. i, label.CanBeFocused == false)
            check("ignores layout " .. i, label.IgnoreLayoutGroups == true)
            local rect = rawget(label, "_rect")
            eq("left of the button " .. i, rawget(rect, "_anchor"), GUI.Anchor.CenterLeft)
            eq("right edge on the button's left edge " .. i, rawget(rect, "_pivot"), GUI.Pivot.CenterRight)
            eq("in the margin " .. i, rawget(rect, "_size").X, mod.LABEL_WIDTH)
        end
    end
    world.subscriber = {}
    idle(0.2)
    for i, button in ipairs(first) do
        check("kept while typing " .. i, label_of(button) ~= nil and label_of(button).Visible == true)
    end
    world.subscriber = nil
    tick()
    tick({ "D1", })
    for i, button in ipairs(first) do
        check("hidden right after the pick " .. i, label_of(button) ~= nil and label_of(button).Visible == false)
    end
    local _, second = create_dialog({ options = options(3), })
    tick()
    idle(1)
    eq("labels made", world.labels_made, 5)
    for i, button in ipairs(second) do
        eq("one label " .. i, count_labels(button), 1)
        check("shown " .. i, label_of(button) ~= nil and label_of(button).Visible == true)
    end
    for i, button in ipairs(first) do eq("still one old label " .. i, count_labels(button), 1) end
end)

test("ShowNumbers off: no labels, the keys still work", function()
    reset_stubs({ show_numbers = false, })
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("no labels", world.labels_made, 0)
    check("no label child", label_of(buttons[1]) == nil)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
end)

test("a label failure is logged once and the keys go on working", function()
    reset_stubs({ label_fails = true, })
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    eq("picked again", world.selected[2], 0)
    eq("logged once", printed_count("could not show the number keys"), 1)
end)

test("cl_reloadlua: the hook and patch replace themselves, the old labels go first, no second label", function()
    reset_stubs()
    load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(0.6)
    for i, button in ipairs(buttons) do eq("a label before the reload " .. i, count_labels(button), 1) end
    local mod = load_mod()
    local n = 0
    for _ in pairs(world.hooks.think) do n = n + 1 end
    eq("one think hook", n, 1)
    n = 0
    for _ in pairs(world.patches) do n = n + 1 end
    eq("one patch", n, 1)
    tick()
    -- The reloaded mod first sees the box now: the old numbers go before its keys work.
    for i, button in ipairs(buttons) do eq("no label on the first scan " .. i, count_labels(button), 0) end
    idle(mod.REPLY_DELAY + 0.1)
    for i, button in ipairs(buttons) do eq("one label once armed " .. i, count_labels(button), 1) end
    -- No interact key in the window: a pop-up, dimmed; the numpad picks.
    check("dimmed (a pop-up)", is_dim(buttons[1]))
    tick({ "NumPad2", })
    eq("picked after reload", world.selected[1], 1)
end)

test("the relay is made once and reused", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("two picks", #world.selected, 2)
    eq("second pick index", world.selected[2], 1)
    eq("one relay", #world.relays, 1)
end)

test("OnEnterPressed read as a delegate userdata: its Invoke is called", function()
    reset_stubs({ enter_as_delegate = true, })
    local mod = load_mod()
    talk({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D3", })
    eq("third reply", world.selected[1], 2)
end)

local RELAY_FAILURES = {
    { "the relay box cannot be made", { relay_fails = true, }, },
    { "the relay has no OnEnterPressed", { no_enter = true, }, },
    { "Buttons cannot be made settable", { unlock_fails = true, }, },
    { "the hotbar cannot be patched", { patch_fails = true, }, },
    { "GUI.MessageBox.Type cannot be read", { no_box_type = true, }, },
}

for _, case in ipairs(RELAY_FAILURES) do
    test("the mod turns off with one console line when " .. case[1], function()
        reset_stubs(case[2])
        local mod = load_mod()
        talk({ options = options(2), })
        tick()
        idle(mod.REPLY_DELAY + 0.1)
        eq("hotbar used", tick({ "D1", }), true)
        tick({ "NumPad1", })
        eq("no pick", #world.selected, 0)
        check("off", mod.enabled == false)
        eq("one line", printed_count("is off until the next load"), 1)
        for _, box in ipairs(world.relays) do check("no relay box left open", not is_open(box)) end
    end)
end

test("think errors are logged once and leave the hotbar working", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    world.dialog_error = true
    tick()
    tick()
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
    eq("logged once", printed_count("conversation check error"), 1)
end)

test("the reply list is read again only when it changed", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    -- Two walks the first time: the once-per-load walk for labels an earlier load left, then the scan.
    eq("one scan and the one-time label walk", world.scans, 2)
    idle(mod.REPLY_DELAY + 1)
    eq("still one scan", world.scans, 2)
    tick({ "D1", })
    tick()
    eq("a scan after the answer", world.scans, 3)
    idle(1)
    eq("none while nothing changes", world.scans, 3)
    create_dialog({ options = options(2), })
    tick()
    eq("a scan for the new step", world.scans, 4)
end)

test("round end forgets the conversation: the hotbar works and a new delay runs", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed", mod.armed == true)
    fire("roundEnd")
    check("not armed", mod.armed == false)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
    eq("waits again", tick({ "D1", }), true)
    -- The interact key is forgotten too: the box is a pop-up now.
    idle(mod.REPLY_DELAY + 0.1)
    check("armed again", mod.armed == true)
    eq("a pop-up: plain 1 uses the hotbar", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
    tick({ "NumPad1", })
    eq("the numpad picks", world.selected[1], 0)
end)

test("nothing happens with no conversation open", function()
    reset_stubs()
    load_mod()
    new_message_box(MESSAGE_BOX_TYPE.Default, nil)
    idle(1)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no relay", #world.relays, 0)
    eq("no scans", world.scans, 0)
end)

test("with typed message box types, a conversation under a vote is found", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), })
    new_message_box(MESSAGE_BOX_TYPE.Vote, nil)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed", mod.armed == true)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
end)

test("only replies 1 to 10 get a number", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(12), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("tenth shows 0", label_of(buttons[10]) and label_of(buttons[10]).Text, "0")
    check("no number on 11", label_of(buttons[11]) == nil)
    check("no number on 12", label_of(buttons[12]) == nil)
    eq("ten labels", world.labels_made, 10)
end)

test("ShowNumbers turned off and on mid-conversation changes the shown replies", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("shown", label_of(buttons[1]).Visible == true)
    world.settings.ShowNumbers = false
    tick()
    check("hidden when turned off", label_of(buttons[1]).Visible == false and label_of(buttons[2]).Visible == false)
    world.settings.ShowNumbers = true
    tick()
    check("shown when turned on", label_of(buttons[1]).Visible == true and label_of(buttons[2]).Visible == true)
end)

test("a pop-up: plain 1 at 1 s, 5 s and 60 s uses the hotbar and picks nothing; its numbers are dimmed", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = create_dialog({ options = options(3), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed after 0.5 s like any conversation", mod.armed == true)
    check("the number row does not pick", mod.row_keys == false)
    check("numbers shown", label_of(buttons[1]) ~= nil and label_of(buttons[1]).Visible == true)
    for i = 1, 3 do check("dimmed " .. i, is_dim(buttons[i])) end
    idle(0.4)
    eq("hotbar used at 1 s", tick({ "D1", }), true)
    idle(4)
    eq("hotbar used at 5 s", tick({ "D1", }), true)
    idle(55)
    eq("hotbar used at 60 s", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("a pop-up: Alt+1 picks and the hotbar is skipped; the numbers are normal while Alt is held", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("dimmed without Alt", is_dim(buttons[1]))
    world.alt = true
    tick()
    check("normal with Alt held", not is_dim(buttons[1]) and not is_dim(buttons[2]))
    eq("normal is the label's own color", label_of(buttons[1]).TextColor, world.normal_color)
    eq("Alt+1: hotbar skipped", tick({ "D1", }), false)
    eq("Alt+1: first reply", world.selected[1], 0)
end)

test("a pop-up: the numbers change color only when Alt changes, not every tick", function()
    reset_stubs()
    local mod = load_mod()
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    local painted = world.paints
    eq("two dimmed labels painted once", painted, 2)
    idle(1)
    eq("no repaint while nothing changes", world.paints, painted)
    world.alt = true
    idle(1)
    eq("one repaint per label when Alt goes down", world.paints, painted + 2)
    world.alt = false
    idle(1)
    eq("one repaint per label when Alt goes up", world.paints, painted + 4)
end)

test("a pop-up answered with the numpad: plain numbers work in the same conversation after that", function()
    reset_stubs()
    local mod = load_mod()
    local box = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "NumPad1", })
    eq("answered", world.selected[1], 0)
    local box2, second = create_dialog({ options = options(3), })
    eq("same box", box2, box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("the number row picks now", mod.row_keys == true)
    check("normal numbers", not is_dim(second[1]))
    eq("plain 3: hotbar skipped", tick({ "D3", }), false)
    eq("third reply of the continuation", world.clicked[2], second[3])
end)

test("a pop-up: Alt pressed in the same tick as the digit gives the hotbar the key and picks nothing", function()
    reset_stubs()
    local mod = load_mod()
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    world.alt = true
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
    eq("next tick with Alt still held: hotbar skipped", tick({ "D1", }), false)
    eq("then it picks", world.selected[1], 0)
end)

test("Numpad mode: the number row never picks, with or without Alt, in an asked-for conversation too", function()
    reset_stubs({ keys_mode = "Numpad", })
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("dimmed", is_dim(buttons[1]))
    world.alt = true
    tick()
    check("still dimmed with Alt", is_dim(buttons[1]))
    eq("Alt+1: hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("AltNumbers in an asked-for conversation: dimmed until Alt is held", function()
    reset_stubs({ keys_mode = "AltNumbers", })
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("dimmed without Alt", is_dim(buttons[1]))
    world.alt = true
    tick()
    check("normal with Alt", not is_dim(buttons[1]))
end)

test("a talk the player started: plain numbers pick and the numbers are not dimmed", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("not dimmed", not is_dim(buttons[1]) and not is_dim(buttons[2]))
    eq("no paint for normal new labels", world.paints, 0)
end)

test("interact, then a box 1.5 s later: asked for (plain numbers after 0.5 s, not restarted)", function()
    reset_stubs()
    local mod = load_mod()
    world.focused = {}
    tick({ "Use", })
    world.focused = nil
    idle(1.5)
    create_dialog({ options = options(2), })
    tick()
    idle(0.2)
    eq("a key during the wait uses the hotbar", tick({ "D1", }), true)
    idle(0.35)
    check("armed 0.5 s after it appeared, not restarted", mod.armed == true)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
end)

test("interact 2.5 s before the box: a pop-up", function()
    reset_stubs()
    local mod = load_mod()
    world.focused = {}
    tick({ "Use", })
    world.focused = nil
    idle(2.5)
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed", mod.armed == true)
    eq("plain 1: hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("a pop-up answered by mouse or key: its continuation is asked for; continued again it stays so", function()
    reset_stubs()
    local mod = load_mod()
    local box, first = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    mouse_click(first[2])
    tick()
    local _, second = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("mouse answer: plain numbers pick", mod.row_keys == true)
    tick({ "D2", })
    eq("picked in the continuation", world.clicked[2], second[2])
    local box3, third = create_dialog({ options = options(2), })
    eq("same box", box3, box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("key answer: plain numbers pick", mod.row_keys == true)
    -- Continued again before the player answers: the box was answered before, so it stays asked for.
    local _, fourth = create_dialog({ options = options(2), })
    check("third set disabled unanswered", third[1].CanBeFocused == false)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("still asked for", mod.row_keys == true)
    check("fourth live", fourth[1].CanBeFocused == true)
end)

test("a multiplayer pop-up answered by mouse: its continuation is asked for", function()
    reset_stubs()
    local mod = load_mod()
    local _, first = create_dialog({ options = options(2), action_id = 1, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    mouse_click(first[1])
    tick()
    create_dialog({ options = options(2), action_id = 2, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("plain numbers pick", mod.row_keys == true)
end)

test("an answered pop-up going on in a new box (new event sprite) is asked for", function()
    reset_stubs()
    local mod = load_mod()
    local _, first = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    mouse_click(first[1])
    tick()
    local box = create_dialog({ options = options(2), new_sprite = true, })
    tick()
    idle(0.4)
    finish_closing()
    tick()
    check("the new box is shown", box.Closed == false)
    idle(mod.REPLY_DELAY + 0.1)
    check("plain numbers pick", mod.row_keys == true)
end)

test("a mouse answer closes the box, and a new box within 2 s is asked for", function()
    reset_stubs()
    local mod = load_mod()
    local old, first = create_dialog({ options = options(2), closing = { 1, }, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    mouse_click(first[2])
    check("the box closes", old.Closed == true)
    tick()
    finish_closing()
    idle(1)
    local box = create_dialog({ options = options(2), })
    check("a new box", box ~= old)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("asked for: plain numbers pick", mod.row_keys == true)
    eq("plain 1: hotbar skipped", tick({ "D1", }), false)
    eq("picked", world.selected[2], 0)
end)

test("a mouse answer in the same box hides the old numbers at once", function()
    reset_stubs()
    local mod = load_mod()
    local _, first = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("shown", label_of(first[1]).Visible == true)
    mouse_click(first[2])
    tick()
    check("hidden on the next tick", label_of(first[1]).Visible == false and label_of(first[2]).Visible == false)
    local _, second = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("old ones stay hidden", label_of(first[1]).Visible == false)
    check("new ones shown", label_of(second[1]) ~= nil and label_of(second[1]).Visible == true)
end)

test("a DrawOnTop in-game box is not the shown one: the conversation after it is found", function()
    reset_stubs()
    local mod = load_mod()
    local _, values = new_message_box(MESSAGE_BOX_TYPE.InGame, nil)
    values.DrawOnTop = true
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed", mod.armed == true)
    eq("hotbar skipped", tick({ "D2", }), false)
    eq("picked", world.selected[1], 1)
end)

test("a label whose text block fails leaves no bare rect on the button, so later scans see every reply", function()
    reset_stubs({ label_fails = true, })
    local mod = load_mod()
    local box, first = talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("logged", printed_count("could not show the number keys"), 1)
    eq("no bare rect left", #(world.loose[first[1]] or {}), 0)
    tick({ "D1", })
    eq("picked", world.selected[1], 0)
    local box2, second = create_dialog({ options = options(3), })
    eq("same box", box2, box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    eq("every new reply found", mod.armed and #second, 3)
    tick({ "D3", })
    eq("third reply of the continuation", world.clicked[2], second[3])
end)

test("a pop-up continued before any answer stays a pop-up", function()
    reset_stubs()
    local mod = load_mod()
    create_dialog({ options = options(2), })
    tick()
    idle(0.5)
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("armed", mod.armed == true)
    check("the number row does not pick", mod.row_keys == false)
end)

test("after a talk ends, a later unrelated conversation is a pop-up again", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = options(2), closing = { 0, }, })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D1", })
    eq("picked", world.selected[1], 0)
    idle(0.1)
    finish_closing()
    idle(5)
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("the number row does not pick", mod.row_keys == false)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no second pick", #world.selected, 1)
end)

local INTERACT_FAILURES = {
    { "the interact key cannot be read", { interact_fails = true, }, },
    { "InputType.Use is missing", { no_input_type = true, }, },
    { "Character is missing", { no_character = true, }, },
}

for _, case in ipairs(INTERACT_FAILURES) do
    test("when " .. case[1] .. ": logged once, every conversation is a pop-up", function()
        reset_stubs(case[2])
        local mod = load_mod()
        idle(1)
        eq("no think error with no conversation", printed_count("conversation check error"), 0)
        talk({ options = options(2), })
        tick()
        idle(mod.REPLY_DELAY + 0.1)
        check("armed", mod.armed == true)
        check("the number row does not pick", mod.row_keys == false)
        tick({ "NumPad2", })
        eq("the numpad picks", world.selected[1], 1)
        eq("logged once", printed_count("could not read the interact key"), 1)
        check("still on", mod.enabled == true)
    end)
end

-- Panel fixes ------------------------------------------------------------------------------------------------------

-- Arms a pop-up (no talk) with `n` replies; returns its buttons.
local function armed_popup(mod, n)
    local _, buttons = create_dialog({ options = options(n or 2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    return buttons
end

-- Arms a talk with `n` replies; returns its box and buttons.
local function armed_talk(mod, n, opts)
    opts = opts or {}
    opts.options = options(n or 2)
    local box, buttons = talk(opts)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    return box, buttons
end

local NO_TALKS = {
    { "E on a door or a cabinet (no focused character)", function() end, },
    { "E typed in the chat", function()
        world.focused = {}
        world.subscriber = {}
    end, },
    { "E with the console open", function()
        world.focused = {}
        world.blocking_menu = true
    end, },
}

for _, case in ipairs(NO_TALKS) do
    test(case[1] .. " is no talk: the conversation 1 s later is a pop-up", function()
        reset_stubs()
        local mod = load_mod()
        case[2]()
        tick({ "Use", })
        world.focused, world.subscriber, world.blocking_menu = nil, nil, false
        idle(1)
        armed_popup(mod)
        check("armed", mod.armed == true)
        check("the number row does not pick", mod.row_keys == false)
        eq("plain 1: hotbar used", tick({ "D1", }), true)
        eq("no pick", #world.selected, 0)
    end)
end

test("E on a focused character is a talk", function()
    reset_stubs()
    local mod = load_mod()
    world.focused = {}
    tick({ "Use", })
    world.focused = nil
    idle(1)
    armed_popup(mod)
    check("the number row picks", mod.row_keys == true)
end)

test("an input-blocking menu (console, tab menu, store) stops the keys and dims the numbers; normal after", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    check("normal before", not is_dim(buttons[1]))
    world.blocking_menu = true
    tick()
    check("not armed", mod.armed == false)
    check("dimmed while blocked", is_dim(buttons[1]) and is_dim(buttons[2]))
    check("still shown", label_of(buttons[1]).Visible == true)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
    world.blocking_menu = false
    tick()
    check("normal again", not is_dim(buttons[1]))
end)

test("another box over the conversation dims the numbers; normal after it closes", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    local cover = new_message_box(MESSAGE_BOX_TYPE.Default, nil)
    tick()
    check("dimmed while covered", is_dim(buttons[1]))
    cover.Close()
    tick()
    check("normal again", not is_dim(buttons[1]))
end)

test("InputBlockingMenuOpen unreadable: input counts as blocked, said once", function()
    reset_stubs()
    local mod = load_mod()
    world.blocking_error = true
    talk({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("not armed", mod.armed == false)
    eq("hotbar used", tick({ "D1", }), true)
    tick({ "NumPad1", })
    eq("no pick", #world.selected, 0)
    eq("said once", printed_count("could not read InputBlockingMenuOpen"), 1)
    check("still on", mod.enabled == true)
end)

test("an answered box whose replies were dead for 30 s judges its next set afresh", function()
    reset_stubs()
    local mod = load_mod()
    local box = armed_talk(mod)
    tick({ "D1", })
    eq("answered", world.selected[1], 0)
    idle(29)
    local box2 = create_dialog({ options = options(2), })
    eq("same box", box2, box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("within 30 s: still asked for", mod.row_keys == true)
    tick({ "D1", })
    eq("answered again", world.selected[2], 0)
    idle(31)
    create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("after 30 s dead: a pop-up", mod.row_keys == false)
    eq("plain 1: hotbar used", tick({ "D1", }), true)
    eq("no third pick", #world.selected, 2)
end)

test("a page read for over 30 s before its Continue arrow is pressed stays part of the talk", function()
    reset_stubs()
    local mod = load_mod()
    local box = talk({ options = {}, })
    tick()
    idle(45)
    press_continue(box)
    idle(1)
    eq("same box", create_dialog({ options = options(2), }), box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("still asked for", mod.row_keys == true)
    tick({ "D2", })
    eq("plain 2 picks", world.selected[1], 1)
end)

test("a pressed Continue arrow does not hold the 30 s clock", function()
    reset_stubs()
    local mod = load_mod()
    local box = talk({ options = {}, })
    tick()
    press_continue(box)
    idle(31)
    eq("same box", create_dialog({ options = options(2), }), box)
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    check("a pop-up", mod.row_keys == false)
    eq("plain 1: hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("a new page after the 30 s does not bring the old talk back; a new talk does", function()
    for _, again in ipairs({ false, true, }) do
        reset_stubs()
        local mod = load_mod()
        local box = armed_talk(mod)
        tick({ "D1", })
        idle(31)
        local page = again and talk({ options = {}, }) or create_dialog({ options = {}, })
        eq("same box", page, box)
        tick()
        idle(5)
        press_continue(box)
        idle(1)
        create_dialog({ options = options(2), })
        tick()
        idle(mod.REPLY_DELAY + 0.1)
        eq(again and "asked for again" or "a pop-up", mod.row_keys, again)
    end
end)

test("a pop-up: Alt let go in the same tick as the digit gives the hotbar the key and picks nothing", function()
    reset_stubs()
    local mod = load_mod()
    armed_popup(mod)
    world.alt = true
    tick()
    check("the number row picks with Alt", mod.row_keys == true)
    world.alt = false
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("a click that fails turns the mod off once: the hotbar is free, the numbers gone, no second click", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    world.click_error = true
    tick({ "D1", })
    eq("one click run", world.click_runs, 1)
    check("off", mod.enabled == false)
    eq("one line", printed_count("a reply's click failed"), 1)
    eq("said off once", printed_count("is off until the next load"), 1)
    check("numbers gone", label_of(buttons[1]).Visible == false and label_of(buttons[2]).Visible == false)
    eq("hotbar used", tick({ "D1", }), true)
    tick({ "NumPad1", })
    eq("still one click run", world.click_runs, 1)
end)

test("one think error releases the keys, hides the numbers and forgets the conversation; then it goes on", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    world.dialog_error = true
    tick()
    check("keys released", mod.armed == false)
    check("numbers hidden", label_of(buttons[1]).Visible == false)
    world.dialog_error = false
    tick()
    check("still on", mod.enabled == true)
    idle(mod.REPLY_DELAY + 0.1)
    check("armed again after a new wait", mod.armed == true)
    tick({ "NumPad2", })
    eq("picks", world.selected[1], 1)
    eq("logged once", printed_count("conversation check error"), 1)
end)

test("think errors: 9 in a row and a pass do not turn it off; 10 in a row do, and no engine call follows", function()
    reset_stubs()
    local mod = load_mod()
    eq("ten in a row", mod.MAX_THINK_ERRORS, 10)
    armed_talk(mod)
    world.dialog_error = true
    idle(9 / 60)
    world.dialog_error = false
    tick()
    world.dialog_error = true
    idle(9 / 60)
    check("still on after 9, a pass, 9", mod.enabled == true)
    tick()
    check("off after 10 in a row", mod.enabled == false)
    eq("one line", printed_count("failed 10 ticks in a row"), 1)
    local calls = world.engine_calls
    idle(1)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no engine call after", world.engine_calls, calls)
end)

test("a dimmed number stays dimmed while the mouse is held on its reply (pressed and hover-selected)", function()
    reset_stubs()
    local mod = load_mod()
    local buttons = armed_popup(mod)
    local label = label_of(buttons[1])
    eq("pressed dimmed", label.PressedTextColor.A, 153)
    eq("hover-selected dimmed", label.HoverSelectedTextColor.A, 153)
    world.alt = true
    tick()
    eq("pressed normal with Alt", label.PressedTextColor, world.normal_color)
end)

test("Color missing: said once; no number where it would be dimmed, plain numbers still shown", function()
    reset_stubs({ no_color = true, })
    local mod = load_mod()
    eq("said once", printed_count("Color is not readable"), 1)
    local buttons = armed_popup(mod)
    check("no number on a pop-up", label_of(buttons[1]) == nil or label_of(buttons[1]).Visible == false)
    world.alt = true
    tick()
    check("shown with Alt", label_of(buttons[1]) ~= nil and label_of(buttons[1]).Visible == true)
    world.alt = false
    tick()
    check("gone again without Alt", label_of(buttons[1]).Visible == false)
    tick({ "NumPad1", })
    eq("the numpad still picks", world.selected[1], 0)
end)

test("a label shown again gets its text set", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    label_of(buttons[1]).Text = "x"
    world.settings.ShowNumbers = false
    tick()
    world.settings.ShowNumbers = true
    tick()
    eq("text set again", label_of(buttons[1]).Text, "1")
end)

test("after a label failure, the labels made before it are hidden at once and stay hidden", function()
    reset_stubs({ label_fails_after = 1, })
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    check("the first label made, and hidden", label_of(buttons[1]) ~= nil and label_of(buttons[1]).Visible == false)
    eq("failure logged", printed_count("could not show the number keys"), 1)
    world.command = true
    tick()
    world.command = false
    tick()
    check("still hidden after a block", label_of(buttons[1]).Visible == false)
    tick({ "D2", })
    eq("picked", world.selected[1], 1)
end)

test("a setting whose Value raises keeps its last good value, said once", function()
    reset_stubs({ keys_mode = "Numpad", show_numbers = false, })
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    world.setting_error.Keys = true
    world.setting_error.ShowNumbers = true
    idle(0.5)
    eq("Keys kept: plain 1 uses the hotbar", tick({ "D1", }), true)
    check("ShowNumbers kept: no numbers", label_of(buttons[1]) == nil)
    eq("Keys said once", printed_count("could not read the setting Keys"), 1)
    eq("ShowNumbers said once", printed_count("could not read the setting ShowNumbers"), 1)
end)

test("a setting whose Value raises from the start uses its default", function()
    reset_stubs({ keys_mode = "Numpad", })
    world.setting_error.Keys = true
    local mod = load_mod()
    armed_talk(mod)
    eq("Numbers: plain 1 picks", tick({ "D1", }), false)
    eq("picked", world.selected[1], 0)
end)

test("userdata lists (Count, 0-based) for MessageBoxes and the children", function()
    reset_stubs({ userdata_lists = true, })
    local mod = load_mod()
    check("MessageBoxes is userdata-like", type(GUI.MessageBox.MessageBoxes) == "table"
        and GUI.MessageBox.MessageBoxes.Count == 0)
    armed_talk(mod, 3)
    tick({ "D2", })
    eq("second reply", world.selected[1], 1)
    local _, more = create_dialog({ options = options(2), })
    tick()
    idle(mod.REPLY_DELAY + 0.1)
    tick({ "D2", })
    eq("second reply of the continuation", world.clicked[2], more[2])
end)

test("CrewManager missing: the mod is off, said once", function()
    reset_stubs({ no_crew = true, })
    local mod = load_mod()
    eq("said once", printed_count("is off until the next load"), 1)
    check("off", mod.enabled == false)
    talk({ options = options(2), })
    idle(mod.REPLY_DELAY + 0.1)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("a menu state that is not a boolean: no pick", function()
    for _, field in ipairs({ "command", "blocking_menu", }) do
        reset_stubs()
        local mod = load_mod()
        armed_talk(mod)
        world[field] = nil
        tick()
        tick({ "NumPad1", })
        eq(field .. ": no pick", #world.selected, 0)
    end
end)

test("a hook that cannot be added turns the mod off, the one already added included", function()
    reset_stubs({ hook_fails = "roundEnd", })
    local mod = load_mod()
    eq("said once", printed_count("could not add its hooks"), 1)
    eq("no loaded line", printed_count("loaded (v"), 0)
    check("off", mod.enabled == false)
    talk({ options = options(2), })
    idle(mod.REPLY_DELAY + 0.1)
    eq("hotbar used", tick({ "D1", }), true)
    eq("no pick", #world.selected, 0)
end)

test("ConfigService missing: Numbers and numbers shown, no 'not found' line", function()
    reset_stubs({ no_config = true, })
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    check("numbers shown", label_of(buttons[1]) ~= nil and label_of(buttons[1]).Visible == true)
    tick({ "D1", })
    eq("picked", world.selected[1], 0)
    eq("no line", printed_count("not found"), 0)
end)

test("a set with only a Continue button is not read again every tick", function()
    reset_stubs()
    local mod = load_mod()
    talk({ options = {}, })
    tick()
    local scans = world.scans
    idle(mod.REPLY_DELAY + 1)
    eq("no scans while nothing changes", world.scans, scans)
end)

test("a live change of Keys repaints the shown numbers", function()
    reset_stubs()
    local mod = load_mod()
    local _, buttons = armed_talk(mod)
    check("normal in Numbers", not is_dim(buttons[1]))
    world.settings.Keys = "Numpad"
    tick()
    check("dimmed in Numpad", is_dim(buttons[1]) and is_dim(buttons[2]))
    world.settings.Keys = "Numbers"
    tick()
    check("normal again", not is_dim(buttons[1]))
end)

real_print(string.format("Number Key Replies tests: %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
