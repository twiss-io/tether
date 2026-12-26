# Tether user guide

[Overview](../README.md) · [Voice reference](hands-free-guide.md) · [Build instructions](developer-guide.md) · [Troubleshooting](#troubleshooting)

Tether runs actions on a Mac you control. The iPhone is a companion. If your Mac is asleep, offline or signed out, opening Tether on your phone cannot wake it or unlock it.

## Start on your Mac

Install the [Mac app](https://tether.twiss.app/) or follow [Run your first request](../README.md#run-your-first-request) to build it from source. Open one copy of Tether. Its Orbit icon lives in the menu bar. Closing the main window leaves the helper running. Quit from the menu when you want to stop it.

On first launch, read the permission descriptions and choose **Continue to Tether**. You can grant more access later. In **Chats**, type “Open Notes”. Next, try “Put Safari on the left and Notes on the right”. If you only need simple local actions, you can stop here.

### Update Tether for Mac

Tether checks GitHub for the latest stable Mac release on startup and every six hours. Checks send no chat, pairing or account data. Private Mode pauses checks. Open **Settings → Updates** to see the installed version, turn automatic checks off or check manually.

When a newer version is ready, choose **Update** at the bottom of the sidebar or in the menu bar. Review **What’s new** in Settings. Finish active jobs and screen sessions before choosing to restart. The updater verifies the signed feed and installer before installing. If you built from source or the release has no update feed, **Download** opens the Mac installer in your browser instead. Version 1.0.0 users need to download a newer build once to get the checker.

### Permissions by task

Open Mac **Settings → Permissions** in Tether. When macOS takes you to System Settings → Privacy & Security, enable only the capabilities you intend to use.

| Access | When it matters | How to check |
| --- | --- | --- |
| Local Network | Discovery and direct pairing | Both devices are on the same network and the phone says Connected |
| Camera on iPhone | Scanning a new pairing code | Tether can see the QR code displayed on your Mac |
| Microphone and Speech Recognition | Talking on the device doing the listening | The listening animation reacts and a transcript appears |
| Screen Recording | Live viewing and capturing task images | Reopen the Mac app after granting access, then choose Screen on iPhone |
| Accessibility | Pointer, keyboard and supported window operations | Control works in a blank Notes document |
| Automation | Asking one Mac app to operate another | Allow the particular app macOS names when you recognize the request |
| Calendar, Reminders, Contacts or Files and Folders | Tasks using those resources | Test with a disposable item before using personal data |
| Notifications | Alerts for tasks and questions | Enable in Tether and check system notification settings and Focus |

An Apple permission prompt may require a click. Tether cannot speak or click its way through system consent.

## Pair your phone

1. Unlock your iPhone. Put both devices on the same trusted Wi-Fi. Avoid isolated guest networks.
2. Choose **Pair a Phone** from the Mac menu or **Settings → Phones & Folders**.
3. In Tether on the phone, scan the code. Treat the QR image and pairing link like a temporary password.
4. Compare the codes on both screens and check the device name. Approve only your own device on the Mac.
5. Wait for **Connected** on Home. Send “Open Calendar” and check the result on your Mac.

A code is single-use and lasts two minutes. Closing the window invalidates it. **Refresh** starts a new pairing attempt. A phone can remember multiple Macs, but only one phone has an active session with a given Mac at a time.

To switch Macs, finish voice sessions, drafts and running work and close the viewer. Choose the other Mac in iPhone Settings. Each Mac has its own conversation history.

## Talk or type

**On Mac**, tap Control–Option–T to begin or hold it for a single request. In the menu, choose **Listen for Hey Tether** if you want an ongoing wake phrase. Say “Hey Tether, open Notes”. Use the overlay for quiet feedback. Press Escape twice to stop voice and Mac control. Stop independent coding jobs from Agents.

**On iPhone**, start from Home. Type a request, hold the mic for one turn or start hands-free. Use **Speak hands-free replies** for audible answers. This is separate from the Mac’s Speak Replies setting. For silent responses, switch it off. Check the selected audio output if you’re connected to Bluetooth.

Tether uses the active microphone on the device where the request starts. The iPhone recognizes speech locally and sends text to the paired Mac. The listening animation reflects input. A language model may need to be downloaded by the system first. Choose a language under **Voice** on Mac or **Voice & language** on iPhone and restart listening.

| Try saying | Expected behavior |
| --- | --- |
| “Open Safari and then open Notes” | Queues two actions |
| “What have I selected?” | Inspects the selection in a supported app |
| “Undo that” | Tries to reverse a recent supported volume or window change |
| “Show details” | Repeats a pending question with more context |
| “Stop everything” | Clears the current voice queue and asks the current task to stop |

By default, leaving the phone app ends hands-free listening. If you opt into **Keep listening in background**, start while connected in the foreground. A background session can last up to 15 minutes per departure. Use the wake phrase and command in one utterance. Spoken replies are muted and approvals require returning to Tether. Calls, disconnects, pending approvals or iOS can end listening. A wake phrase does not identify who spoke.

See the [hands-free guide](hands-free-guide.md) for vocabulary, shortcuts, language profiles, follow-ups and trust exceptions.

## Watch and control the Mac

1. On iPhone, choose **Screen**, then the display you want. Start in **View only**.
2. Pinch to inspect small text. Return to Fit for the whole display. Zooming on iPhone does not zoom the Mac.
3. To operate the Mac, tap **View only** and check for **Controlling**. Touch uses direct taps. Trackpad moves the pointer relative to your finger. Scroll with two fingers. Open the keyboard to type in the focused field.
4. Test in a blank document. Watch the Mac badge. Tap **Controlling** to return to viewing or close the viewer to stop the stream. You can also stop it from the Mac.

Screen Recording is the macOS name for capture permission. Tether streams the selected display as H.264 video. Live viewing does not save a movie. A separate task can leave a screenshot in history. The viewfinder lets you select a region for a question, while the live viewer still shows the full display. Keep sensitive windows out of view.

## Files and clipboard

On the Mac, expand **Settings → Phones & Folders → your phone → Files, clipboard & automations**. Choose a dedicated folder with **Choose folder…**. Start with a new folder containing a small text file. Keep keys, private projects and unrelated documents elsewhere.

- **Mac to iPhone.** Open **Files** in Tether. Pull down to refresh, open a subfolder or search the current folder. Tap a regular file and choose where to save it in the iOS Files picker. Choose On My iPhone if you need an offline copy.
- **iPhone to Mac.** Enable **Allow new uploads without replacing existing files** on Mac. On the phone, navigate to the intended folder, choose **Upload from Files**, pick a file, confirm its name and send it. Use a different name for duplicates. Check the destination after a cancellation or disconnection because the final chunk may already have arrived.
- **Limits.** Up to 32 MB per file and 1,000 entries per folder listing. Hidden files and symbolic links are excluded. Export a PDF or ZIP first for packages or folders. Choosing a new shared folder resets upload permission.
- **Clipboard.** Enable **Allow clipboard text in both directions** separately. Copy plain text and choose **Copy Mac text to iPhone** or **Copy iPhone text to Mac**. Each tap replaces the destination clipboard once. The limit is 64 KB of UTF-8 text. iOS may ask to allow paste. Avoid copying credentials while access is on.
- **Stop.** Use **Stop sharing** to remove folder access. Review the clipboard and automation switches separately. Local copies already saved on either device remain.

The shared folder limits what the Files tab can browse. Direct screen control, assistants and coding jobs have separate capabilities.

## Keep a conversation across devices

Turn on **Sync chat history** for the intended iPhone under **Phones & Folders**. Connect the phone and open Chats. Recent completed Mac chat text can be backfilled, including older messages. Renaming, archiving and moving shared conversations to Trash can affect both devices. Turning sync off leaves previous copies.

Coding jobs, their logs, screenshots and live approvals stay on their originating device. Expect differences between the two histories. To send a one-time text copy instead, right-click a Mac conversation and choose **Send text copy to iPhone**. Check the destination first.

## Assistants, agents and automations

**Choose an assistant.** Open **Settings → Brain** on Mac. Simple actions can run locally. For more complex requests, select an installed provider or configure a compatible endpoint. Providers can receive prompt text and task context, including images when supported. Check costs and avoid private content until you understand the setup.

**Run a coding job.** Install and sign in to Claude Code or Codex on Mac. Under **Phones & Folders → Folders for Claude Code and Codex**, add a disposable project. Select the agent and folder and ask “Run the tests and summarize failures.” Follow progress in **Agents** on the initiating device. Review any changes with version control before accepting them. Cancelling a process cannot undo earlier edits.

**Repeat a request.** Save a routine on Mac, test it while present, then choose a time when your Mac will be awake. For events, open **Automations** and try a notification when a new file appears in a test folder. Test the trigger and pause it before adding more actions. File and page checks depend on the Mac being awake and able to read the source.

**Manage from iPhone.** Enable **Allow viewing and managing automations** for that phone. The Automations tab lets you enable or pause rules and create supported Mac alerts. Enabling an existing rule can cause real actions on the Mac. A Mac alert is separate from an iPhone notification.

## Leave home

First verify the local connection. For remote access, deploy the [optional relay](../relay/README.md) on your own account and set a long, unique relay password. In **Phones & Folders → Away from Home**, enter the relay address and password. Turn it on, then reconnect the phone locally once. With the Mac awake, try a harmless command from cellular.

You can enable **Open Tether at login** and **Keep Mac awake on external power**. Closing the lid or choosing Sleep can still interrupt access. Do not forward the Mac’s listening port through your router.

Local task alerts depend on iOS delivering events while the app can run. Live Activities and widgets can show the last known status. Open the conversation for a current answer. Optional [developer push notifications](job-push.md) need separate configuration.

## Stay in control

Keep **Ask Before Acting** and **Ask Before Risky Actions** enabled. For supported prompts, say “Go ahead” once or “Don’t” to refuse. Review temporary exceptions in **Settings → Permissions**. Direct pointer input and external tools may act immediately.

Choose **Enter Private Mode** from the Mac menu to pause connections, voice and automations and request cancellation. Review any work already done. Choose **Resume Tether** to reconnect. If you lose a phone, **Revoke** it under Phones & Folders and review copies, notifications and any exposed credentials.

## Troubleshooting

| Symptom | First checks |
| --- | --- |
| No window | Look for the Orbit icon. Quit duplicate copies. Unlock the login Keychain and reopen Tether |
| Pairing expired or refused | Refresh the code, leave the window open and retry on the same trusted network |
| Another device is using this Mac | Disconnect the other phone before reconnecting this one |
| Screen blank or taps ignored | Reopen after granting Screen Recording. Check Accessibility, display choice and Controlling |
| Files empty or upload missing | Check the selected phone, folder and upload switch. Pull to refresh and try a small regular file |
| Phone has fewer chats | Check per-phone sync, selected Mac and whether the missing items are coding logs or images |
| Voice works but stays silent | Check Speak hands-free replies, foreground status, media volume and the current audio route |
| Local access works but cellular fails | Check Away from Home, relay password, the first local reconnect and whether the Mac is awake |
| A job never appears | Check CLI sign-in, the allowed project folder and which device initiated it |
| Keychain unavailable | Unlock the device and quit and reopen Tether. Check the signing team before considering a new pairing |

When reporting a problem, include the app revision, OS versions, which device initiated the action and a minimal reproduction with fake data. Keep QR codes, logs with prompts, personal documents and screenshots of real accounts out of public issues.
