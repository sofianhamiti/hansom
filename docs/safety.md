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
- If another agent gave the task, it gets the answer.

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
