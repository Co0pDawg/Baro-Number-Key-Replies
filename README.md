# Number Key Replies

A Barotrauma mod: answer conversations with the number keys.

Subscribe on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3861810221).

While a conversation shows reply options, **1** picks the first reply, **2** the second, and so on, with **0** for the tenth. The pick works exactly like a mouse click on that reply, so the conversation goes on, closes or sends your answer in multiplayer just as it would with the mouse.

It works for every conversation in the game and in the DLCs, including conversations that continue in the same window, such as the outpost manager's menus.

## What else to know

- **What the numbers mean.** Once the keys can pick, each of the first ten replies shows its key, a small number to the left of the reply's text. A plain number: its number-row key answers now. A dimmed number: the number row alone does not answer now; hold **Alt** with it (not in Numpad mode), or use the numpad. Numbers are also dimmed while a menu or another window is over the conversation, when no key answers. No number: the keys don't answer. Turn the numbers off with the **Show reply numbers** setting.
- **Half a second first.** The keys answer half a second after the replies appear. Until then, the hotbar works as usual.
- **Pop-ups take Alt, so the hotbar stays yours.** When you start the talk yourself, or the conversation goes on after you answered, the plain number keys answer. Starting a talk means pressing the interact key (E by default) on a person, not while typing or in a menu. A conversation that pops up by itself, for example in the middle of a fight, or one opened by an object or an event, leaves the number row to the hotbar: answer it with **Alt + number**, or with the numpad. Its numbers are dimmed until you hold Alt. Once you answer it, what follows in that conversation takes the plain number keys, until the window has sat 30 seconds with nothing to answer or continue: replies after that count as a pop-up again.
- **The hotbar waits only while the number row answers.** While the number row picks replies (in a pop-up, only while Alt is held), the game's hotbar keys are switched off as a whole, so pressing 2 picks the second reply and does not also use the item in hotbar slot 2. This covers every hotbar key, also ones you rebound to other keys. As soon as the replies are answered or gone, or you let go of Alt in a pop-up, the hotbar keys work again.
- **Numpad keys bound to something else.** The mod does not stop the game's own use of the numpad. If a numpad key is bound to something else in the game (voice chat, for example), pressing it while the numbers show does both. A numpad key bound to a hotbar slot does both only while the number row does not pick; otherwise the hotbar is off and it only picks the reply.
- **Not while typing or in a menu.** The keys do nothing while you type in the chat or any text box, while the pause, settings, console, tab, store or other campaign menu or the command menu is open, or while another window is open (in-game notifications, votes and hints don't count). A conversation waiting behind a notification is not on screen yet, so the keys leave it alone until it shows.

## Settings

In **Settings → Mods → Number Key Replies** (both are read while you play, and apply to the replies on screen):

| Setting | Values | Default |
|---|---|---|
| Reply keys | **Numbers**: the number row and the numpad (in a pop-up, the number row only while Alt is held). **AltNumbers**: the number row while Alt is held, and the numpad (the number row alone stays with the hotbar). **Numpad**: the numpad only (the number row always stays with the hotbar; if you bound hotbar slots to numpad keys, a numpad key does both). | Numbers |
| Show reply numbers | On / off | On |

## Requirements

- Barotrauma **1.15.38.1**.
- **Lua For Barotrauma** (LuaCs), enabled.
- **Multiplayer:** the server's mod list must include Number Key Replies, because LuaCs runs only the mods the server lists. Each player who wants the keys also needs Lua For Barotrauma. The mod runs on your own game only; it changes nothing on the server.

## Troubleshooting

Open the console with **F3**. A line starting with `[Number Key Replies]` says what went wrong. If the mod could not set itself up, a reply's click failed, or its conversation check failed 10 ticks in a row, it says so once and turns itself off until the next load; the hotbar then works as usual.

## Testing

`TESTING.md` lists the in-game checks. The offline tests run with `lua tests/run_tests.lua` and, on the MoonSharp interpreter the game uses, `pwsh -NoProfile -File tools/run_moonsharp.ps1`.

## License

MIT, see `LICENSE`.

<sub>🤖 Generated with [Claude Code](https://claude.com/claude-code), built with [Orc-istration](https://github.com/Co0pDawg/Orc-istration) 🧌 in [Orca ADE](https://github.com/stablyai/orca) 🐋</sub>
