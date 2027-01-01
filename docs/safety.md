# Safety and privacy

What Hansom can use, when it asks you, what leaves your Mac and what stays on it. The short version is in the [README](../README.md#safety).

## Which apps it can use

Every app except Finder is off until you turn it on, and Hansom can't see or use one that is off. The password managers it knows, such as 1Password, Bitwarden, Enpass and Apple's Passwords, are always off.

A browser that is on includes every site you're signed in to.

## When it asks you

Hansom is built to ask before it deletes, sends, books, pays, confirms, signs in or runs a Terminal command.

From Finder it's built not to open files that can run commands, such as scripts and installers: you open those yourself.

It can make mistakes:

- A delete button with an unclear name can get past this check.
- A file opened from a browser or a mail isn't checked this way.
- A Terminal command you allow can reach other apps and files.

## What leaves your Mac

Hansom reads one app at a time, and only apps you turned on: the one you are in when you ask, then those the task needs.

This goes to the AI provider you chose:

- your request
- the text of that app, with a picture of it when Hansom needs one
- the names of the apps you turned on (up to 200), also when they are closed, so that it knows which one you mean
- the names of your open browsers
- the name of the app you are in, if it is turned off
- in a follow-up in the same conversation, it can send your earlier requests, the answers, notes and last steps again, file names included

How long the provider keeps them depends on its own rules.

Also good to know:

- Hansom never sends video.
- Finder is on from the start, but what its windows show stays on your Mac until Hansom opens Finder or a folder for your task.
- If you turn on an AI site such as Google AI Mode, Hansom types questions there too.
- If another agent gave Hansom a task, it gets the answer.
- With **Let my assistant work in a document** enabled, approving a matching code shares the text and selection of that one document with your assistant. Its provider and account rules apply. Click or type in the approved editor to end access, or press Esc twice anywhere. The session also ends on disconnection or after ten minutes. A changed document or selection invalidates the approved observation.
- Point previews a crop from one allowed app on your Mac. **Ask** sends the preview and your question to your configured provider. If you ask for information that needs the web, Hansom can start a browser task with your question and a description of the selected item. The browser task can read the source page and search public listings under your usual app and AI website permissions. The destination menu remembers the last recipient you chose. With ChatGPT, Claude or Google AI Mode selected, **Open chat** uses this Mac’s clipboard to put the picture and your typed or spoken question in that site’s message box in an allowed browser. The clipboard is overwritten during this handoff. Review the draft there and press Return to send. The browser must expose an editable message box and accept image pastes. Signed-in compatibility can vary by site and browser. **Search with Google Lens** uploads the image to Google when clicked. **Copy Image** puts the same picture on this Mac’s clipboard for use elsewhere. For an editable item, **Edit text** sends the field text to your provider and shows a replacement for review. **Search for text** sends the visible search terms to Google. Hansom drops its in-memory preview when you remove the selection. A copy you put on the clipboard stays there until replaced.

## Your API key

Hansom keeps it in the Mac's Keychain and sends it only to the provider you chose.

It protects that connection with [post-quantum encryption](https://docs.rs/rustls/latest/rustls/manual/_05_defaults/index.html) where the provider supports it, as Bedrock, Gemini and OpenRouter do. With a ChatGPT plan, OpenAI's Codex makes the connection. If it isn't on your Mac yet, Hansom downloads it from OpenAI when you sign in.

## New versions

Once a day Hansom asks GitHub whether there is a new version. It sends nothing about you or your tasks; as with any website, GitHub sees your IP address. A new version installs only when you press **Update**, and only if it is signed by us. You can turn the daily check off in **General**.

## Your voice

Hansom turns your speech into text on your Mac. It doesn't save or send the recording. The text becomes your request.

## Task logs

Hansom saves a log of each task on your Mac, in `~/Library/Logs/Hansom/runs`. A log has your request, the text Hansom read in the app, what it did and its answer, so it can hold private text. It has no pictures and no sound.

In **General > Keep task logs** you choose **Never**, **30 days** (the default) or **Forever**. Hansom deletes old logs only while it's open, and doesn't send log files anywhere.

They are in [OpenTelemetry](https://opentelemetry.io)'s format, so tools like [OTel Desktop Viewer](https://github.com/CtrlSpice/otel-desktop-viewer) can open them on your Mac.

## Usage

Beside the logs, Hansom keeps a line for each task: your request, its time, websites, steps, tokens, model and your vote. When its log is deleted, it goes too.

The cost is an estimate from the public prices on [models.dev](https://models.dev). The time saved is an estimate from research: 50 seconds for each website and 3 for each step that worked, less the time Hansom took. What failed or was wrong only takes time off.
