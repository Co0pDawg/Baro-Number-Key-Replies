-- luacheck config for Number Key Replies. Run from the repo root:
--   luacheck NumberKeyReplies tests
-- MoonSharp (the interpreter LuaCs uses) is close to Lua 5.2.
std = "lua52"
max_line_length = 120

-- Engine globals LuaCs provides; the mod reads them but never assigns them.
local luacs_globals = {
    "CLIENT", "SERVER", "Hook", "Timer", "LuaUserData", "ConfigService", "SettingBase", "SettingList",
    "GUI", "Vector2", "Color", "Character", "PlayerInput", "Keys", "InputType", "SoundPlayer",
}

-- The mod keeps everything local and returns its table (no global).
files["NumberKeyReplies/Lua"] = { read_globals = luacs_globals, }

-- The test runner assigns stubs for the same globals and swaps print to capture log lines.
local test_globals = { "print", }
for _, name in ipairs(luacs_globals) do test_globals[#test_globals + 1] = name end
files["tests"] = { globals = test_globals, }
