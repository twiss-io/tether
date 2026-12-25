# Tether hands-free guide

## Start a conversation

On Mac, tap Control–Option–T to begin, hold it for a single request, or use the menu bar for Live mode. Leave **Speak Replies** off for visual replies. Press Escape twice to stop voice and Mac control. Coding jobs have separate controls in Agents.

For an opt-in wake phrase, choose **Listen for Hey Tether** from the menu bar. Change the name in **Settings → Voice** before starting. The microphone and local speech recognizer stay active in this mode. Unaddressed speech is discarded before command dispatch. Say “Hey Tether, open Notes” or say “Hey Tether” and give a command within seven seconds. A question already on screen takes a direct answer. Stop instructions can interrupt without the wake phrase. This is speech recognition, not speaker identification.

On iPhone, start hands-free from chat. The microphone session normally stops when the app leaves the foreground. Use **Settings → Voice & language** to edit rules or opt into **Keep listening in background**. Start hands-free while connected in the foreground. Background listening lasts up to 15 minutes per departure, including while locked. Say “Hey Tether, open Notes” in a single utterance. Every command requires the phrase, except “stop listening”. Nearby voices can also trigger commands. Background speech is transcribed on the phone, spoken replies are muted and approvals require returning to Tether. Disconnection, interruption or a pending approval ends the background session. iOS may also interrupt audio. Hold-to-talk remains foreground-only. This cannot launch Tether from a terminated state.

Check **Settings → Notifications** for task alerts. See the [developer push setup](job-push.md) for optional APNs delivery.

Choose **Settings → Voice → Listen for follow-ups** on Mac to allow one more request within ten seconds after a successful turn. This is off by default because nearby voices can also be picked up. Say “stop” to end the window. The microphone stays on in wake mode. Sustained quiet reduces how much audio is passed to recognition.

Choose a language under **Voice** on Mac or **Voice & language** on iPhone. Restart listening for it to take effect. Try Singapore English for “Open Notes lah” or Mandarin for “打开日历”. These are separate recognition profiles. Apple may need to download the language model.

## Try these requests

| Say | Expected result |
|---|---|
| Open Safari and then open Notes | Queues two independent actions in order. Dictation stays intact. |
| Stop that, open Safari instead | Cancels current work and replaces the remaining voice queue. A pending approval must be answered independently. |
| Which app am I using? | Identifies the foreground application when available. |
| What have I selected? | Checks for selected text in a supported app. |
| What do you remember about Orion? | Retrieves relevant facts saved for this device. Replace Orion with your project. |
| Show queue | Lists pending requests. |
| No, I meant Calendar | Changes the last queued open command. If already sent, issues a follow-up. |
| Cancel last task | Removes the last pending request. |
| Skip that | Stops the current task and advances to the next on cancellation. |
| Stop everything | Clears this voice queue and requests cancellation of the current task. |
| When I say work mode, open Safari and then open Notes | Offers to save a local rule. Say “save shortcut” after the prompt. |
| Undo that | Restores the last supported volume or window change from the same device within ten minutes, if unchanged. |
| Explain this | Asks the agent to inspect the current context. Selected text can reach your configured AI. |
| Show details | Repeats the pending question with visible details. Some prompts still need review in the app. |

Queue capacity is 20 pending requests. A failed task clears subsequent work. For vocabulary, enter a rule such as “Twists = Twiss” in Voice settings. Use short aliases for open, launch and find commands. Rules do not rewrite approval answers.

## Working with context

For a preference, save “My preferred browser is Safari” in Mac Memory. Try a web search. Naming a different browser in a command takes precedence. For project context, save a specific fact about a project and mention that name in the next question. Facts stay scoped to the originating device.

Choose the viewfinder in Mac chat or the iPhone screen viewer, drag a rectangle and ask about it. Leave that window in place. The crop is read when the assistant inspects it. Area questions require a compatible brain with image tools. The region tool returns the selected area without adding a full-screen receipt. The phone's existing screen stream still shows the display.

Open **Settings → Permissions → Trusted actions** on Mac to revoke exceptions. With **Ask Before Acting** on, you can grant 30 days of trust for scrolling, mute or pause per requesting device. A routine cannot use that trust. This setting does not replace Apple's permission dialogs.

## Mac controls

- **Agents** assigns Claude Code and Codex to allowed folders. Monitor steps, review, compare results and retry. Try “Ask Codex in Tether to run tests” if exactly one allowed folder is named Tether. Confirm with “start job”. The dashboard handles longer instructions.
- **Automations** can notify on app launch, display connection, wake, low battery, file changes, new folder entries, coding results or text appearing on a public HTTPS page. Optional app launches must be configured by hand. Page checks use a five-minute interval and read up to 1 MB without login, redirects or JavaScript. Tether must be running and the Mac awake.
- Try “Watch my downloads”, “Tell me when a coding job fails”, “Schedule my morning briefing” and “Show my evening briefing”. These briefings cover available calendar events, routines and jobs on the Mac.
- **Memory** supports search, editing and categories. Temporary facts expire after 24 hours and are removed on the next access. Existing transcripts remain.
- **Settings → Phones & Folders** offers launch at login and keeping the Mac awake on external power. Both are optional.
- Say “Go private” on the Mac or choose **Enter Private Mode**. Tether pauses voice, remote connections, automations and new jobs, and asks current jobs to stop. In-flight changes can remain. Choose **Resume Tether** locally to exit. Past conversations are retained.

Physical input during supported automation pauses further actions at the next checkpoint. Resume with “Continue” after the prompt. Running system calls and independent Freefall actions cannot be paused this way.

## Files and personal information

The Mac tools offer single-document moves and renames without replacement, duplicate reports, Finder tags, Reminders, contact lookup and clipboard cleanup. Use explicit requests and the named choice in the approval. Tether does not continuously collect the clipboard. “Share clipboard” passes eligible text to the configured AI. Apple permission dialogs may also appear.

## Chat history on both devices

Install the updated app on both devices. On the Mac, open **Settings → Phones & Folders** and turn on **Sync chat history** beside your own phone. This lets that phone read past and future completed Mac chats, including sensitive text. Leave it off for phones that should not see your Mac conversations.

Open the Chats list on the connected phone. Completed text appears after a reply finishes and missed exchanges are added on reconnect. Existing requests are matched by ID. The open chat stays selected. Each device keeps the most recent 400 requests for that Mac on disk, including jobs. Screenshots, job transcripts, pending prompts and exchanges over 64 KB are excluded from history transfer. Phone-originated requests still appear on the Mac when received. Older phone messages without a recorded device identity cannot be sent back automatically.

Right-click a chat on Mac or hold it on iPhone to rename, pin, archive or move it to Trash. These edits sync for eligible shared chats. When reconnecting, the newest edit to each field wins. Use the Archived and Trash tabs to find a conversation again. Restore from Trash while it remains in the retained history. Trash is not permanent erasure. Clearing the entire local history in iPhone Settings remains local.

When you open the same synced chat and switch devices, Tether can include excerpts from up to six completed exchanges with your next assistant request. Session tokens, live audio, coding jobs and permissions stay on the original device. Turning sync off stops future copies and leaves existing ones intact.

## iPhone after installing the new build

- Add **Tether shortcuts** on the Home or Lock Screen and choose Talk, Screen, Activity or Status. Status opens the connection details in Tether. The Home Screen widget shows a time-stamped summary of the last reported connection and task counts. iOS controls refresh timing. The shared widget record contains no chat text or pairing secret.
- Select **Talk to Tether** in Shortcuts for the Action Button, or add the Tether control in Control Centre.
- Live Activities show job phase, steps and pending questions. A single running task can be stopped after authentication.
- In Settings, pair or select a Mac. Each Mac has a separate history. Finish active work, voice, screen sharing and drafts before switching. **Ask My Mac** accepts an optional unique Mac name.
- On Mac, right-click a conversation and select **Send text copy to iPhone**. Confirm the phone. The latest 20 completed local exchanges can be copied. Agent sessions, live voice, screenshots, pending prompts and steps stay on the Mac.

## Files and clipboard

Update both devices. On Mac, go to Settings → Phones & Folders and expand Files, clipboard & automations under the paired phone. Pick a dedicated folder. Browsing and downloading are enabled for that folder and visible subfolders. Uploads and clipboard access have separate switches, off initially. The coding-agent folder list is independent.

On iPhone, open the Files tab. Search the current folder, tap a file to save a copy with Files, or choose Upload from Files. Each file can be up to 32 MB. A folder shows up to 1,000 entries. Hidden files and symbolic links are excluded. Uploads create new files only. If disconnected, reconnect and check the destination before retrying. Cancelling after the final chunk has reached the Mac cannot undo a completed save.

Clipboard buttons copy plain text once, up to 64 KB, replacing the destination clipboard. iOS may ask for permission to paste. Turn access off if you're working with sensitive text. Neither files nor clipboard text are submitted as chat instructions.

## Agent views and automations

On the Mac, open Agents to filter coding jobs by project, agent and date. Check requests waiting for approval, including those outside your filters. On iPhone, use the Agents tab for jobs initiated on that phone. Mac coding logs do not sync to the phone.

In Mac Automations, choose a template or start a rule, pick a trigger, select when the rule is allowed to run, then arrange the actions. Test with a dedicated folder and a notification first. Event rules can launch up to four chosen apps in order. Leave Tether running and the Mac awake.


## Navigating on iPhone

Home keeps chat and voice together. Tap the waveform in the toolbar for Activity. From other tabs the bottom accessory opens Activity or starts hands-free on Home. Switching away from Home stops listening. Screen opens a display picker before viewing begins. After choosing a display, turn on Control only if you need to send input.

Activity lists running request IDs from the connected Mac. A task from another device can show the agent and whether it needs attention. The other device’s prompt, job output and approval controls stay there.

To manage automations on your phone, enable **Allow viewing and managing automations** for that phone in Mac Settings → Phones & Folders → Files, clipboard & automations. The Automations tab can pause or enable existing rules and create a Mac alert for coding job outcomes, low battery, wake or display connection. Mac alerts are separate from iPhone push notifications.
