<!-- orc standards: stacks=; imports=lua.md; sha256=172d9281e74752b9e37f93398b4acd4bbd78a3d1d12dd6f0a708ed6ba20869f5 -->
# Coding standards

Builders follow the sections for the stacks they touch. Refuters check each diff against the Review checklist of every section whose stack the diff touches. The team may edit this file, but a re-apply (`tools/orc.mjs standards apply` in the setup checkout) then needs `--force`, which keeps a backup.

Contents:

- Lua (5.2 semantics, MoonSharp and LuaCs) (imported: lua.md)

## Lua (5.2 semantics, MoonSharp and LuaCs)

Rules for Lua scripts run by the MoonSharp interpreter, including mods loaded through LuaCs for Barotrauma (scripts in `Lua/Autorun`). luacheck enforces the mechanical rules; the interpreter is close to Lua 5.2, so write to 5.2, not 5.4.

### Tooling and formatting
- Run luacheck over the scripts, and keep them passing with default settings or with a `.luacheckrc` that records each deliberate exception. [4][5][7]
- List engine-provided globals (such as `Hook`, `Game`, `CLIENT` and `SERVER`) under `read_globals` in `.luacheckrc`, so warnings 111 to 113 about undefined globals keep catching real leaks. [4][5]
- Remove unused locals, arguments and loop variables (warnings 211 to 213); name an intentionally ignored loop variable `_`. [4][6][7]
- Indent with spaces, never tabs and never a mix. [6][7]
- State the formatter's indent width and string-quote style as the repo's choice, because the two style guides differ (2 or 3 spaces, single or double quotes): follow the repo's formatter config, and keep one style per file. [6][7]
- Use LF line endings. [7]

### Naming
- Use `snake_case` for local variables, functions and methods, unless the repo's existing convention says otherwise. [6][7]
- Reserve `UPPER_CASE` for true constants, and do not begin an uppercase name with an underscore. [7]
- Prefix functions that return a boolean with `is_` or `has_`. [6][7]
- Never name a parameter `arg`. [6]
- Name a module's file after the module, and name the method receiver `self`. [6]

### Language and API usage
- Declare every variable with `local`; an undeclared assignment creates a global that every other script can see. [4][6][7]
- Declare a variable close to its first use, and write `local function name()` rather than `local name = function()`. [6][7]
- Write for Lua 5.2: the 5.2 manual has no `//` operator, bitwise operators or integer subtype, and MoonSharp reports 99% compatibility with 5.2. Do not use `//`, `<const>` or `<close>`, which the 5.4 manual adds. [1][3][13]
- Do not rely on weak tables (`__mode`); MoonSharp does not support them. [2][3]
- Treat MoonSharp's own additions (the `|x| x + 1` lambda shorthand, `string.startsWith`, `string.contains`) as non-portable, and use them only in code that will never run on reference Lua. [2]
- Iterate with an explicit `pairs` or `ipairs`; in MoonSharp a bare `for ... in` over a table yields its values, not its keys. [2]
- Do not take `#` of a table that has holes; its length is only defined for a sequence, so keep a separate count field if `nil` can appear. [1][6]
- Build a table in one constructor, with a trailing comma on every field, using `key =` syntax for identifier keys and dot access for known fields. [7]
- Share code between files with `require` and a dotted path, which runs a file once and returns its cached result. [8]
- Give `require` a unique path such as `"AuthorName.ModName.Script"`; a bare `"Script"` can resolve to a file in a different enabled mod. [8]
- Put scripts that must run only while the mod is enabled in `Lua/Autorun`; `ForcedAutorun` runs even when the mod is disabled. [8]
- Expose at most one global table named after the mod, and keep everything else `local`; prefer returning values through `require` over cross-file globals. [8]
- Write Autorun top-level code so that running it again (`cl_reloadlua` on a client or in single player, `reloadlua` on a server, re-executes every script) does not duplicate hooks or state. [8]

### Hooks and patches (LuaCs)
- Register events with `Hook.Add(eventName, hookName, func)`; event names are case-insensitive, so use one spelling throughout. [9][12]
- Use `Hook.Patch` for patching game methods; `Hook.HookMethod` is deprecated. [12]
- Pass the optional `identifier` to `Hook.Patch` (unique per patched method), and keep it so `Hook.RemovePatch` can remove the patch later. [12]
- Name the class fully qualified (`"Barotrauma.Character"`), and pass `parameterTypes` to choose one overload; write an `out` parameter as `"out System.Single"`. [9][12]
- Give a patch callback the signature `function(instance, ptable)`; read parameters from `ptable` by parameter name. [9][12]
- Use `Hook.HookMethodType.After` to observe a call, and `Before` only to change arguments or skip the original; `Before` is the default. [9][12]
- Skip the original method only with `ptable.PreventExecution = true`, and say why in a comment. [9]
- Return nothing from a patch callback unless you mean to override the result: any returned value, even `nil`, replaces the original return value. [9]
- Keep patches few and narrow, because patching can be unstable depending on the method. [9]
- Gate side-specific code on the `CLIENT` and `SERVER` globals; `CLIENT` is also true in singleplayer, so test `Game.IsSingleplayer` (or `Game.IsMultiplayer`) when singleplayer matters. [10]

### Errors, logging and nulls
- Wrap calls that may raise (such as a `require` of an optional third-party script) in `pcall`, and check its first result before using the second. [1][8]
- Guard a value against `nil` before indexing it; indexing `nil` is the cause of "attempt to index a nil value". [11]
- Never pass `nil` to a C# method that expects an object; it surfaces as a `NullReferenceException` from the game code. [11]
- Call instance members on an instance, not on the static class table (`Item.ItemList[1].Drop()`, not `Item.Drop()`). [11]
- Read only fields that exist on a C# type; a missing field raises "Cannot access field" on userdata. [11]
- Return early on invalid input rather than nesting the main path. [6]

### Testing
- After each change, run `cl_reloadlua` (single player or client) or `reloadlua` (server) in the game console and confirm the console shows no `[LUA ERROR]` lines. [8][11]
- Try a short snippet with the `cl_lua` console command (single player or client; `lua` on a server) before putting it in a file. [8]

### Security
- Load chunks you did not write with `loadsafe` or `loadfilesafe`, which default to a sandboxed environment, not with `load`. [2]
- Do not `require` or `dofile` a path built from untrusted input, since `require` searches every enabled mod. [8]

### Review checklist
- [ ] luacheck passes on the changed files, and any new `.luacheckrc` exception is recorded with a reason.
- [ ] Every variable is declared `local`, and engine globals are declared as read-only in `.luacheckrc`.
- [ ] No Lua 5.3 or 5.4 syntax (`//`, bitwise operators, `<const>`, `<close>`) and no weak tables.
- [ ] Loops use explicit `pairs` or `ipairs`, and no `#` is applied to a table that can have holes.
- [ ] `require` paths are unique to the mod, and `Autorun` versus `ForcedAutorun` is chosen on purpose.
- [ ] Each `Hook.Patch` names a fully qualified class, passes `parameterTypes` for overloaded methods, and has an `identifier`.
- [ ] Patch callbacks return a value only when they mean to replace the original result, and `PreventExecution` is justified.
- [ ] Code that differs between client and server is gated on `CLIENT`, `SERVER` or `Game.IsSingleplayer`.
- [ ] Re-running the script through `cl_reloadlua` / `reloadlua` does not register duplicate hooks or accumulate state.
- [ ] Risky calls (optional `require`, C# calls that can receive `nil`) are guarded or wrapped in `pcall`.

### Sources

1. https://www.lua.org/manual/5.2/manual.html
2. https://www.moonsharp.org/moonluadifferences.html
3. https://github.com/moonsharp-devs/moonsharp
4. https://luacheck.readthedocs.io/en/stable/warnings.html
5. https://luacheck.readthedocs.io/en/stable/config.html
6. https://github.com/Olivine-Labs/lua-style-guide
7. https://github.com/luarocks/lua-style-guide
8. https://evilfactory.github.io/LuaCsForBarotrauma/lua-docs/manual/getting-started/
9. https://evilfactory.github.io/LuaCsForBarotrauma/lua-docs/manual/how-to-use-hooks/
10. https://evilfactory.github.io/LuaCsForBarotrauma/lua-docs/manual/networking/
11. https://evilfactory.github.io/LuaCsForBarotrauma/lua-docs/manual/common-questions/
12. https://evilfactory.github.io/LuaCsForBarotrauma/lua-docs/code/hook/
13. https://www.lua.org/manual/5.4/manual.html

Reviewed 2026-12-03.
