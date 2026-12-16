# In-game test script

Agents can't launch the game, so these checks are done by a person. Mark each line **pass** or **fail** from your own run. Checks 1 to 5 cover what the offline tests cannot show: the game's own click relay, the interact key, and the order in which the hotbar and the mod run.

## Setup

1. Install the mod: copy (or link) the `NumberKeyReplies` folder into `<Barotrauma install>\LocalMods\NumberKeyReplies`. In **Settings → Mods**, enable **Lua For Barotrauma** and **Number Key Replies**.
2. Use a copy of a campaign save, or a new single-player campaign, docked at an outpost. For check 10 you need the DLC with an outpost manager.
3. Put two different usable items in hotbar slots **1** and **2** (for example a flashlight in slot 1 and a ration or bandage in slot 2), so you can see when a number key uses one.
4. Open the console with **F3**. `cl_reloadlua` reloads the Lua after a change to the mod files.

## Checks

A **talk you start** is one you open with the interact key (**E** by default) on a character. A **pop-up** is a conversation that opens by itself; to get one on demand, open the console, run `triggerevent <identifier>` with an event that talks to you (the console suggests identifiers as you type), and close the console.

| # | Do | Expect |
|---|---|---|
| 0 | Start the round. Scroll through the console. | The line `[Number Key Replies] loaded (v0.1.0).` No red lines mentioning `Number Key Replies`. |
| 1 | Start a talk with an outpost NPC until a conversation shows **two or more replies**. Watch the replies, then press **2** once the numbers show. | About half a second after the replies appear, each shows its number (1, 2, ...) just left of its text, without moving the text. **2** chooses the **second** reply (the conversation follows that reply, the same as clicking it), with the click sound. No empty message box flashes up. The console shows no `[Number Key Replies]` line. |
| 2 | Same as check 1, watching hotbar slot 2 while you press **2**. | The item in hotbar slot 2 is **not** used, equipped or selected. |
| 3 | Right after the reply is answered (or the conversation has closed), press **2** again. | The hotbar works again at once: the item in slot 2 is used or equipped. |
| 4 | Start a talk and press **1** the moment its replies appear, before the numbers show. Then, once the numbers show, press **1** again. | First press: no reply is chosen and the item in hotbar slot 1 is used as usual. Second press: the first reply is chosen and the hotbar does nothing. |
| 5 | Pop-up while pressing hotbar keys: get a pop-up with replies, and from the moment it appears press **1** or **2** about once a second for 5 seconds. Then stop pressing number keys. | Every press uses the hotbar item in that slot; no reply is chosen and no numbers show while you keep pressing. About 2 seconds after your last press the numbers appear; **1** then chooses the first reply. |
| 6 | Get a pop-up with replies and press nothing. | The numbers appear about 2 seconds after the replies (not half a second). |
| 7 | Answer a reply with the **mouse** in a conversation that then goes on with new replies in the same window. | The new replies show their numbers about half a second after they appear (a continuation of your answer, not a pop-up). The answered replies show no numbers. |
| 8 | With numbered replies shown, press **NumPad 2** with Num Lock on. Open question, note what you see: on the next conversation, turn Num Lock **off** and press **NumPad 1**. | Num Lock on: the second reply is chosen. Num Lock off: write down whether the first reply was chosen, or whether the key acted as its arrow/navigation key instead. |
| 9 | With numbered replies shown, open the chat and type `12`. Then close the chat, open the pause menu (**Esc**) and press **1**. Then close it, open the crew command menu and press **1**. | Typing: the text appears in the chat, no reply is chosen, and the numbers stay on the replies. Pause menu: nothing is chosen. Command menu: the command menu's own option 1 reacts, not the reply. |
| 10 | DLC: talk to the **outpost manager** and pick **Arrange a trade** with its number key. Go through its nested replies, picking the **second** reply at least once with **2**, then leave the conversation with its key. | Every key picks the reply with that number, at each level, and the hotbar never reacts while numbers are shown. |
| 11 | In **Settings → Mods → Number Key Replies**, set **Reply keys** to **AltNumbers**. With numbered replies shown, press **2**, then hold **Alt** and press **2**. Then press **NumPad 1** on the next conversation, without Alt. | **2** alone: the hotbar slot 2 item is used and no reply is chosen. **Alt+2**: the second reply is chosen and the hotbar does nothing. **NumPad 1**: the first reply is chosen. |
| 12 | Set **Reply keys** to **Numpad**. With numbered replies shown, press **1** on the number row, then **NumPad 1**. | Number row: the hotbar slot 1 item is used and no reply is chosen. NumPad 1: the first reply is chosen. Set it back to **Numbers**. |
| 13 | With numbered replies shown, open the pause menu, turn **Show reply numbers** off, close the menus, press **1**. On the next conversation turn it back on while the replies are shown. | Off: the numbers disappear from the shown replies, and **1** still picks the first reply. On again: the numbers come back on the shown replies. |
| 14 | Get a conversation with 11 or more replies, if one exists (otherwise skip). | Only the first ten show numbers (1 to 9, then 0); the rest show none. |
| 15 | With a conversation showing numbered replies, run `cl_reloadlua` in the console, close the console and wait 2 seconds, then press **2**. | Each reply shows one number, not two. The second reply is chosen. No red lines in the console. |
| 16 | Multiplayer: from the main menu, **Host server** with Lua For Barotrauma and Number Key Replies enabled. Have a second player join from another PC, with Lua For Barotrauma enabled. The joined player starts a talk with an outpost NPC that shows replies and presses **2** once the numbers show. | The numbers show about half a second after the replies (the talk counts as started by the player, despite the network delay). The server takes the **second** reply (the conversation goes on as for that reply, for both players), and the joined player's hotbar slot 2 item is not used. |
| 17 | Single player: with a conversation showing replies, end the round (or quit to the main menu and load the save again). In the next round, start a talk with replies and press **1** once the numbers show. | The first reply is chosen; nothing is left over from the last round. |

Report the results in the PR, or to the orchestrator, as `# pass/fail note`.
