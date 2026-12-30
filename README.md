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

- **You choose the apps.** All but Finder are off until you turn them on. A browser that is on includes every site you're signed in to.
- **It's built to ask first** before it deletes, sends, books, pays or signs in. It can miss one, so watch it.
- **Your AI provider sees what it works on:** your request, and the text and sometimes a picture of the app it is using.
- **The rest stays on your Mac:** your voice recording and the task logs, which can hold private text. Your API key is in the Keychain and goes only to your provider.

[Everything it reads, sends and keeps](docs/safety.md)

[Build it yourself](CONTRIBUTING.md) · [Report a problem](https://github.com/sofianhamiti/hansom/issues/new/choose) · [Security](SECURITY.md)

<details>
<summary>Remove Hansom</summary>

In its settings, turn off **Let other assistants give Hansom tasks** and remove the voice input under **Voice**. Then move Hansom to the Trash and delete `~/Library/Logs/Hansom`. In Keychain Access, delete the entries that start with "Hansom".

</details>

<sub>Hansom grew out of [Freefall](https://github.com/walidboulanouar/freefall) by Walid Boulanouar and its contributors. Speech uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) and NVIDIA's Parakeet v3 (CC BY 4.0). [MIT License](LICENSE).</sub>
