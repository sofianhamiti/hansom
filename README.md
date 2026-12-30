<p><img src="assets/title.svg" width="100%" alt="Sit back. Hansom drives your Mac. Ask Hansom yourself, or let your agents ask. It uses your mouse and keyboard in the apps you choose. Move the mouse to take over."></p>

<div align="center"><a href="https://github.com/sofianhamiti/hansom/releases/latest/download/Hansom.dmg"><img src="assets/download.svg" width="240" alt="Download for Mac"></a><br><sub>Version 0.1.24 · Apple silicon, macOS 14 or later</sub></div>

<p><img src="assets/hero.svg" width="100%" alt="A drawn example: Hansom fills in a café's booking page, asks before it presses Book now, then puts the booking in the calendar."></p>

<p><img src="assets/features.svg" width="100%" alt="Ask it yourself: type it, or hold a key and say it, and your voice stays on your Mac. Or let your agents ask: Claude Code and Codex can use it with no setup, and only you can say yes when it asks to send or delete. It reads the pages for you: it opens each one, compares them and shows the exact words its answer rests on. You choose which apps it can use: it's built to ask before it deletes, sends or pays, and it pauses when you move the mouse."></p>

**This is an early version.** Hansom can miss a button that buys, sends or deletes. Watch it, and don't use it where a mistake would hurt.

## Try asking

> Find me a quiet place in Lisbon with fast Wi-Fi, March 13 to 17, under $200 a night

> Book a table for 4 on Friday, and put it in my calendar

A simple question takes about 5 seconds. Research takes half a minute to four minutes; say "quick look" or "dig deep" to change that. When it compares things, the answer quotes the words it went by, each checked against the page, usually with a link. Hansom uses your mouse and keyboard; move the mouse and it pauses. To go on working while it does, turn on **Work in the background** in the settings. It is experimental: a few websites do not work this way yet.

## Install

1. [Download Hansom](https://github.com/sofianhamiti/hansom/releases/latest/download/Hansom.dmg), open the file and drag Hansom into Applications.
2. Open it. Apple hasn't checked Hansom, so macOS will say it "could not verify" it. If you trust this download, press **Done**, then go to **System Settings > Privacy & Security** and press **Open Anyway** and confirm that you want to open it.
3. Allow **Accessibility**, so Hansom can read what is in an app and click and type for you, and **Screen Recording**, so it can see the app. Hansom opens the two lists one after the other, and you drag its icon into each. It restarts once.
4. Choose your AI provider and connect your own account: Amazon Bedrock, Anthropic, Google Gemini, Microsoft Azure, OpenAI (also with a ChatGPT plan), OpenRouter, or a gateway such as LiteLLM. Or use a model on your Mac, with Ollama or LM Studio: then the AI runs on your Mac, but small models make more mistakes. Gemini, Azure, LM Studio and gateways are new, and we have not tried them with a real account or model yet: [tell us](https://github.com/sofianhamiti/hansom/issues/new/choose) how it goes. A simple task costs about 1 US cent with the model we test on, a search through many pages 15 to 30.
5. Turn on your browser, or any other app it may use. Then start your first task.

There is no Hansom account and no telemetry.

<details>
<summary>Use Terminal instead of Open Anyway, or connect a gateway</summary>

After dragging Hansom into Applications, this opens it without the warning:

```bash
xattr -dr com.apple.quarantine /Applications/Hansom.app && open /Applications/Hansom.app
```

For LiteLLM or any other gateway that speaks OpenAI's chat format, choose **Other** in step 4. Enter its https address, usually ending in `/v1`, its key and a model that can see pictures. We test with GPT-6.1 Sol on Bedrock.

</details>

## Use

<table>
<tr><td><b>Start</b></td><td><kbd>⌥</kbd> <kbd>Space</kbd>, or click the bow tie in the menu bar</td></tr>
<tr><td><b>Talk</b></td><td>Hold the right <kbd>⌥</kbd> key. Download Voice input in the settings first</td></tr>
<tr><td><b>Pause</b></td><td>Move the mouse, click or type. When it works behind your windows: go to its app</td></tr>
<tr><td><b>Stop</b></td><td>Press <kbd>Esc</kbd> twice</td></tr>
<tr><td><b>Usage</b></td><td>Right-click the bow tie: time saved, tasks, cost and what went wrong. Under each answer you can say if it was good</td></tr>
</table>

**From your AI assistant:** open Hansom once and it adds itself to Claude Code and Codex. Any other assistant that uses MCP can be connected too. Then ask in a new session:

> Use Hansom to compare the three flats in my open tabs. Which one is best for working from home?

Your assistant gets back what Hansom found. When Hansom asks to delete, send or pay, only you can say yes, on your screen.

<details>
<summary>Turn this off, or connect another assistant</summary>

Both are in the settings, under **Assistants**. Turn off **Let other assistants give Hansom tasks**, or press **Copy MCP Settings** and paste them into another assistant that uses MCP.

</details>

## Safety

- **Apps:** every app except Finder is off until you turn it on, and Hansom can't see or use one that is off. Password managers are always off. A browser that is on includes every site you're signed in to.
- **Asking:** it's built to ask before it deletes, sends, books, pays, confirms, signs in or runs a Terminal command. From Finder it's built not to open files that can run commands, such as scripts and installers: you open those yourself. It can make mistakes: a delete button with an unclear name can get past this check, a file opened from a browser or a mail isn't checked this way, and a Terminal command you allow can reach other apps and files.
- **What leaves your Mac:** Hansom reads one app at a time, and only apps you turned on: the one you are in when you ask, then those the task needs. The text of that app goes to the AI provider you chose, with a picture of it when Hansom needs one. So do your request, the names of your open browsers, and the name of the app you are in if it is turned off. Finder is on from the start, but what its windows show stays on your Mac until Hansom opens Finder or a folder for your task. A follow-up in the same conversation can send your earlier requests, the answers, notes and last steps again, file names included. How long the provider keeps them depends on its own rules. Hansom never sends video. If you turn on an AI site such as Google AI Mode, it types questions there too. If another agent gave the task, it gets the answer.
- **Your API key:** Hansom keeps it in the Mac's Keychain and sends it only to the provider you chose. It protects that connection with [post-quantum encryption](https://docs.rs/rustls/latest/rustls/manual/_05_defaults/index.html) where the provider supports it, as Bedrock, Gemini and OpenRouter do. With a ChatGPT plan, OpenAI's Codex makes the connection.
- **Your voice:** Hansom turns your speech into text on your Mac. It doesn't save or send the recording. The text becomes your request.
- **Task logs:** Hansom saves a log of each task on your Mac, in `~/Library/Logs/Hansom/runs`. A log has your request, the text Hansom read in the app, what it did and its answer, so it can hold private text. It has no pictures and no sound. In **General > Keep task logs** you choose **Never**, **30 days** (the default) or **Forever**. Hansom deletes old logs only while it's open, and doesn't send log files anywhere. They are in [OpenTelemetry](https://opentelemetry.io)'s format, so tools like [OTel Desktop Viewer](https://github.com/CtrlSpice/otel-desktop-viewer) can open them on your Mac.
- **Usage:** beside the logs, Hansom keeps a line for each task: your request, its time, websites, steps, tokens, model and your vote. When its log is deleted, it goes too. The cost is an estimate from the public prices on [models.dev](https://models.dev), and the time saved one from research: 50 seconds for each website and 3 for each step that worked, less the time Hansom took. What failed or was wrong only takes time off.

[Build it yourself](CONTRIBUTING.md) · [Report a problem](https://github.com/sofianhamiti/hansom/issues/new/choose) · [Security](SECURITY.md)

<details>
<summary>Remove Hansom</summary>

In its settings, turn off **Let other assistants give Hansom tasks** and remove the voice input under **Voice**. Then move Hansom to the Trash and delete `~/Library/Logs/Hansom`. In Keychain Access, delete the entries that start with "Hansom".

</details>

<sub>Hansom grew out of [Freefall](https://github.com/walidboulanouar/freefall) by Walid Boulanouar and its contributors. Speech uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) and NVIDIA's Parakeet v3 (CC BY 4.0). [MIT License](LICENSE).</sub>
