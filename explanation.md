## Why AI Chat appeared without keyboard focus

The launcher uses a nonactivating panel. With Codex frontmost, the palette could accept typing while Codex remained the foreground app. Selecting AI Chat released the palette’s keyboard focus. Tinycast switched from accessory to regular activation policy to present the titled chat window, but its `NSApp.activate()` request did not bring the app into the foreground. The `orderFrontRegardless()` fallback raised the window without making it key.

The trace showed the chat window visible on the active Space with `ComposerTextView` as its first responder, while Tinycast remained inactive and its key window was unset. Codex therefore received the next keystroke. The failure reproduced whether the palette opened from the menu bar or its shortcut. Raising the chat before dismissing the palette and deferring the raise by one main-queue turn both failed to transfer focus on their own. The direct AI Chat hotkey, with the palette closed, did activate Tinycast and make the chat window key.

## How the fix transfers focus

The launcher dismisses the palette and opens the titled chat window on the next main-queue turn. If the window is visible and Tinycast is still inactive after its normal raise attempt, it uses `NSWorkspace.openApplication` to ask macOS to reopen the running app. The reopen event explicitly targets the existing AI Chat window, so the usual reopen priority for Settings does not interfere. The direct hotkey keeps its synchronous path, and the window-ordering fallback still brings the chat forward.

The menu-bar reproduction was verified with Codex frontmost. After opening AI Chat from the launcher, the first typed character appeared in the chat composer without a click.
