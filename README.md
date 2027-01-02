<p><img src="assets/title.svg" width="100%" alt="Sit back. Hansom drives your Mac. Ask Hansom yourself, or let your agents ask. It uses your mouse and keyboard in the apps you choose. Move the mouse to take over."></p>

<div align="center"><a href="https://github.com/sofianhamiti/hansom/releases/latest/download/Hansom.dmg"><img src="assets/download.svg" width="240" alt="Download for Mac"></a><br><sub>Apple silicon, macOS 14 or later · <a href="CHANGELOG.md">What is new</a></sub></div>

<p><img src="assets/hero.svg" width="100%" alt="A drawn example: Hansom fills in a café's booking page, asks before it presses Book now, then puts the booking in the calendar."></p>

<p><img src="assets/features.svg" width="100%" alt="Ask it yourself: type it, or hold a key and say it, and your voice stays on your Mac. Or let your agents ask: Claude Code and Codex can use it with no setup, and only you can say yes when it asks to send or delete. It reads the pages for you: it opens each one, compares them and shows the exact words its answer rests on. You choose which apps it can use: it's built to ask before it deletes, sends or pays, and it pauses when you move the mouse."></p>

Hansom operates the Mac apps you allow. Ask in its task bar using your chosen model, or let Claude Code or Codex plan a document edit and use Hansom to carry it out.

**This is an early version.** Hansom can miss a button that buys, sends or deletes. Watch it, and don't use it where a mistake would hurt.

✅ 🟡 ❌ ⚪ [See which apps work so far](workflows/README.md), and tell us how yours did.

## Try asking

> Find me a quiet place in Lisbon with fast Wi-Fi, March 13 to 17, under $200 a night

> Book a table for 4 on Friday, and put it in my calendar

A simple question takes about 5 seconds. Research takes half a minute to four minutes; say "quick look" or "dig deep" to change that. When it compares things, the answer quotes the words it went by, each checked against the page, usually with a link. Hansom uses your mouse and keyboard; move the mouse and it pauses. To go on working while it does, turn on **Work in the background** in **Settings → Experimental**. It is experimental: a few websites do not work this way yet.

## Install

1. [Download Hansom](https://github.com/sofianhamiti/hansom/releases/latest/download/Hansom.dmg), open the file and drag Hansom into Applications.
2. Open it. macOS says it was downloaded from the internet and that Apple checked it for malicious software. Press **Open**.
3. Allow **Accessibility**, so Hansom can read what is in an app and click and type for you, and **Screen Recording**, so it can see the app. Hansom opens the two lists one after the other, and you drag its icon into each. It restarts once.
4. Choose where to plan the task. To ask in Claude Code or Codex and use its existing account for a supported text document, choose **Claude Code or Codex**. To ask Hansom directly, connect your own provider. The options include Amazon Bedrock, Anthropic, Google Gemini, Microsoft Azure, OpenAI (also with a ChatGPT plan), OpenRouter, or a gateway such as LiteLLM. Or use a model on your Mac, with Ollama or LM Studio: then the AI runs on your Mac, but small models make more mistakes. Gemini, Azure, LM Studio and gateways are new, and we have not tried them with a real account or model yet: [tell us](https://github.com/sofianhamiti/hansom/issues/new/choose) how it goes. A simple task costs about 1 US cent with the model we test on, a search through many pages 15 to 30.
5. Turn on your browser or the apps you want Hansom to use. If you picked Claude Code or Codex as your planner, allow your text editor and start a new session in that assistant.

There is no Hansom account and no telemetry.

<details>
<summary>Connect a gateway</summary>

For LiteLLM or any other gateway that speaks OpenAI's chat format, choose **Other** in step 4. Enter its https address, usually ending in `/v1`, its key and a model that can see pictures. We test with GPT-6.1 Sol on Bedrock.

</details>

## Use

<table>
<tr><td><b>Start</b></td><td><kbd>⌥</kbd> <kbd>Space</kbd>, or click the bow tie in the menu bar</td></tr>
<tr><td><b>Talk</b></td><td>Hold the right <kbd>⌥</kbd> key to speak. The microphone pulses while you talk. Release to see and edit the transcript. On first use, click the microphone to set up voice.</td></tr>
<tr><td><b>Answer a confirmation</b></td><td>Click Yes or No. With the question focused, press Return for Yes or Esc for No. From another app, use the Open Hansom shortcut to focus the question.</td></tr>
<tr><td><b>Correct a task</b></td><td>Hold the talk key while Hansom works, say the change and let go. The bar shows your words for 2 seconds, then Hansom goes on with them. Keep the pointer on the bar to take longer. Type to edit them, press Return to send them at once, or press Esc to keep the task paused.</td></tr>
<tr><td><b>Point</b></td><td>Click the crosshair, drag around what you want to ask about, and release. Click the preview to adjust it. Type or speak your question. Choose Hansom, ChatGPT, Claude or Google AI Mode beside the preview. For a web chat, Hansom tries to fill the message box. Check the picture and question there, then press Return to send. If the site cannot accept the handoff, use Copy Image to paste it yourself. Hansom can answer from the picture or look things up in your browser. The same menu offers Google Lens and Copy Image.</td></tr>
<tr><td><b>Pause</b></td><td>Move the mouse, click or type. When it works behind your windows: go to its app</td></tr>
<tr><td><b>Continue or stop</b></td><td>With the paused panel focused and its field empty, press <kbd>Return</kbd> to continue or <kbd>Esc</kbd> to stop. If you typed a correction, Return sends it and Esc keeps it as a draft. From another app, press Esc twice quickly to stop.</td></tr>
<tr><td><b>Usage</b></td><td>Right-click the bow tie: time saved, tasks, cost and what went wrong. Under each answer you can say if it was good</td></tr>
</table>

**Delegate a Mac task.** With **Connect local assistants** enabled, open a new Claude Code or Codex session and ask:

> Use Hansom to compare the three flats in my open tabs. Which one is best for working from home?

In this mode Hansom uses its configured provider and your assistant gets back what Hansom found. When Hansom asks to delete, send or pay, only you can say yes, on your screen.

**Task guides.** In **Settings → Experimental**, search the app and workflow guides. Click a name to read its instructions and turn on the guides you want in the bar. Use **+** to import your own Markdown file (up to 8 KiB). In the bar, open the book to attach one app guide and one workflow guide. You can see the receiving provider and remove either guide before sending. Guides apply to the task you type or speak and its corrections. Choose again for the next task.

**Use your assistant’s own planner.** Under **Settings → Assistants**, turn on **Let my assistant work in a document** and allow your editor under **Apps**. Select a passage in TextEdit and ask in a new Claude Code or Codex session, “Use Hansom to shorten this selection.” Match the code in the two apps before approving. Your assistant can read the approved document and edit its selection. This works in small native text documents, including unsaved TextEdit windows. The limit is 12,000 UTF-16 units. Use your assistant as usual during the session. Click or type in the approved editor to take back control, or press Esc twice anywhere.

<details>
<summary>Turn this off, or connect another assistant</summary>

Both are in the settings, under **Assistants**. Turn off **Connect local assistants** to disconnect. For another MCP client, choose **Copy MCP Settings** and enter the command and arguments in that client’s configuration. OpenCode has not been verified with Hansom.

</details>

## Safety

- **You choose the apps.** All but Finder are off until you turn them on. A browser that is on includes every site you're signed in to.
- **It's built to ask first** before it deletes, sends, books, pays or signs in. It can miss one, so watch it.
- **Your AI provider sees what it works on:** your request, the names of the apps you allow, and the text and sometimes a picture of the app it is using.
- **The rest stays on your Mac:** your voice recording and the task logs, which can hold private text. Your API key is in the Keychain and goes only to your provider.

[Everything it reads, sends and keeps](docs/safety.md)

[Build it yourself](CONTRIBUTING.md) · [Report a problem](https://github.com/sofianhamiti/hansom/issues/new/choose) · [Security](SECURITY.md)

<details>
<summary>Remove Hansom</summary>

In its settings, turn off **Connect local assistants** and remove the voice input under **Voice**. Then move Hansom to the Trash and delete `~/Library/Logs/Hansom`. In Keychain Access, delete the entries that start with "Hansom".

</details>

<sub>Hansom grew out of [Freefall](https://github.com/walidboulanouar/freefall) by Walid Boulanouar and its contributors. Speech uses [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) and NVIDIA's Parakeet v3 (CC BY 4.0). [MIT License](LICENSE).</sub>
