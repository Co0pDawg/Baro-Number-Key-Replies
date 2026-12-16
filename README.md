# Number Key Replies

A Barotrauma mod: answer conversations with the number keys.

While a conversation shows reply options, **1** picks the first reply, **2** the second, and so on, with **0** for the tenth. The pick works exactly like a mouse click on that reply, so the conversation goes on, closes or sends your answer in multiplayer just as it would with the mouse.

It works for every conversation in the game and in the DLCs, including conversations that continue in the same window, such as the outpost manager's menus.

## What else to know

- **A number means "this key answers now".** Once the keys can pick, each of the first ten replies shows its key, a small number to the left of the reply's text. While there is no number, the keys don't answer. Turn the numbers off with the **Show reply numbers** setting.
- **The hotbar waits.** While the number row picks replies, the game's hotbar keys are switched off as a whole, so pressing 2 picks the second reply and does not also use the item in hotbar slot 2. This covers every hotbar key, also ones you rebound to other keys. As soon as the replies are answered or gone, the hotbar keys work again.
- **A wait before the keys answer.**
  - When you start the talk yourself (the interact key, E by default), or the conversation goes on after you answered, the keys answer half a second after the replies appear.
  - A conversation that pops up by itself, for example in the middle of a fight, waits 2 seconds. Each number-row key you press during those 2 seconds starts the wait again, so if you are busy pressing hotbar keys it never takes one as an answer. Stop pressing number keys for 2 seconds and the numbers appear.
  - During any wait, the hotbar works as usual. The numpad keys also wait, but pressing them does not start the wait again.
- **Not while typing.** The keys do nothing while you type in the chat or any text box, while the command menu or the pause menu is open, or while another window is open (in-game notifications, votes and hints don't count). A conversation waiting behind a notification is not on screen yet, so the keys leave it alone until it shows.

## Settings

In **Settings → Mods → Number Key Replies** (both are read while you play, and apply to the replies on screen):

| Setting | Values | Default |
|---|---|---|
| Reply keys | **Numbers**: the number row and the numpad. **AltNumbers**: the number row while Alt is held, and the numpad (the number row alone stays with the hotbar). **Numpad**: the numpad only (the number row always stays with the hotbar; if you bound hotbar slots to numpad keys, a numpad key does both). | Numbers |
| Show reply numbers | On / off | On |

## Requirements

- Barotrauma **1.15.38.1**.
- **Lua For Barotrauma** (LuaCs), enabled.
- **Multiplayer:** the server's mod list must include Number Key Replies, because LuaCs runs only the mods the server lists. Each player who wants the keys also needs Lua For Barotrauma. The mod runs on your own game only; it changes nothing on the server.

## Troubleshooting

Open the console with **F3**. A line starting with `[Number Key Replies]` says what went wrong. If the mod could not set itself up, it says so once and turns itself off until the next load; the hotbar then works as usual.

## Testing

`TESTING.md` lists the in-game checks. The offline tests run with `lua tests/run_tests.lua` and, on the MoonSharp interpreter the game uses, `pwsh -NoProfile -File tools/run_moonsharp.ps1`.

## License

MIT, see `LICENSE`.
