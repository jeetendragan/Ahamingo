<img src="images/icon.png" width="84" alt="">

# Ahamingo

**Point at it. Know what it is.**

**Website:** [jeetendragan.github.io/Ahamingo](https://jeetendragan.github.io/Ahamingo/)

Ahamingo is a menu bar app for the Mac. Point at a name, company, word or sentence in any app, or select it, and press **⌘1**. A small menu offers what you're likely to want, such as explaining it, asking about it or fixing it. The answer opens in a card beside what you're reading, with its sources.

<img src="images/overview.png" alt="An article with the words EUV lithography selected. Below them, Ahamingo's menu offers to explain them, two suggested questions and a box to ask anything. Beside the article, a card explains the words, with links, sources and follow-up questions. The pointer rests on a linked source in the card, and its Wikipedia page is open to the right of the card, scrolled to the passage, which is highlighted in yellow.">

_Select something, press ⌘1 and pick what you want. The answer opens in a card. Rest the pointer on a linked source, and its page opens beside the card with the passage highlighted. The steps are shown together here; [watch them one by one](https://jeetendragan.github.io/Ahamingo/#sources)._

<img src="images/sum.png" width="480" alt="A note about a team trip with the sum 12*189*3+860 selected. Ahamingo's menu is open below it, and its first option, already highlighted, is the answer: = 7,664.">

_Select a sum and press ⌘1. The answer is already there, and Return copies it._

<img src="images/claim.jpg" width="600" alt="A post on X by UberFacts, with its words selected: A day on Venus is longer than a year on Venus. Beside it, Ahamingo's card answers the question Is this true? Yes: Venus takes about 243 Earth days to turn once and about 224.7 to orbit the Sun. Both numbers are links, and the sources are listed below.">

_Not sure about a post? Select it and ask "Is this true?" The answer links the pages behind it._

## What it does

- **Explain** the word under your pointer or the text you selected, using the page around it to get the right meaning.
- **Ask** your own question about what's on screen, typed or spoken.
- **Fix text in place.** Select something you wrote and fix the spelling, tighten it, or say how to change it. You see the change before Return puts it in, and ⌘Z takes it back.
- **Open sources** in a preview beside the card. A linked source scrolls to the passage behind the claim, and cookie pop-ups are answered with the fewest cookies the site allows.
- **Go deeper.** Select words inside a card and press ⌘1 again. Esc closes the top card.
- **Save to Notes**, do quick sums, and reopen previous chats.

Nothing runs until you pick it. Cards stay with the window or tab you opened them in, and hide while you're elsewhere.

⌘1 is also "first tab" in most browsers. Change the shortcut in **Settings › General** if you use that.

## What you need

- macOS 14 or later. It has been tested on macOS 27 with Apple silicon; older versions and Intel Macs are untested.
- For the free model, memory and disk space:

| Your Mac's memory | Model it picks | Download |
|---|---|---|
| 32 GB or more | gemma4:26b | about 19 GB |
| 16 GB up to 32 GB | gemma4:e4b | about 6.6 GB |
| Less than 16 GB | gemma4:e2b | about 4.6 GB |

Leave a few GB free on top of that. The [benchmark](Benchmark/) covers the 26b model; the two smaller ones haven't been measured yet and will make more mistakes.

You can use Claude instead of a model on your Mac, with your own [Claude API key](https://platform.claude.com/settings/keys). You pay Anthropic for what you use.

## Install

1. Download `Ahamingo.zip` from the [latest release](https://github.com/jeetendragan/Ahamingo/releases/latest), open it, and move **Ahamingo** to your Applications folder. The download is for Macs with Apple silicon.
2. Open it. macOS says it can't check the app, because Ahamingo isn't registered with Apple yet. Click **Done**, not Move to Trash.
3. Open **System Settings › Privacy & Security**, scroll down to the message about Ahamingo, click **Open Anyway** and confirm. The button is there for about an hour after you try to open the app, and you do this once.

If you'd rather not, build it yourself with Apple's Command Line Tools 26 or later (`xcode-select --install`):

```bash
git clone https://github.com/jeetendragan/Ahamingo.git
cd Ahamingo
./build.sh && open "/Applications/Ahamingo.app"
```

The first time it opens, a welcome tour sets everything up:

1. **Accessibility** lets Ahamingo read the text under your pointer. It's required.
2. **Screen Recording** helps with PDFs, images and Chrome. It's optional, and so is **Microphone**, for spoken questions.
3. **The free model** downloads in the background with [Ollama](https://ollama.com), which runs it, and [SearXNG](https://docs.searxng.org), which searches the web for it.

### Updating

When there's a new version, a small pink dot appears on the menu bar icon, and a short note in the main window and on one card a day says what's new. **Later** puts the note away for a week. After you choose to update, Ahamingo downloads it, checks that it really comes from us, and opens again. Chats, settings and permissions stay. Nothing is installed until you click.

Versions 1.0.0 to 1.0.2 can't do this. To move on from one of them, quit Ahamingo, then follow the install steps above once more and choose **Replace**.

To remove Ahamingo, quit it, then delete `/Applications/Ahamingo.app` and `~/Library/Application Support/Context Lens` (the app's earlier name). Models are in `~/.ollama`.

### Keeping permissions across rebuilds

Without a signing certificate, macOS treats every build as a new app and asks for permissions again. To avoid that, create a self-signed code-signing certificate named `Context Lens Dev` in Keychain Access (Certificate Assistant › Create a Certificate). `build.sh` uses it automatically.

## Privacy

Ahamingo reads the screen only when you use a shortcut or its menu commands. It has no account, and nothing is sent to its makers unless you press **Send** on feedback.

| | |
|---|---|
| **With a model on your Mac** | What you look at stays on your Mac, unless you send it as feedback. The words it searches for go to search engines, and it may open result pages to read them. |
| **With Claude** | The text around your pointer, the app and window name, the page address and a small picture around the pointer go to Anthropic. You can turn the picture off. |
| **For photos and maps** | The name of a person or place a card is about goes to Wikipedia or Apple Maps. |
| **To check for updates** | When it opens and once a day, Ahamingo fetches one small file from GitHub. The request is the same from every Mac: it has no name, ID, version or settings in it. Like any website, GitHub sees your internet address. GitHub shows us only how many times the file was fetched. Turn it off in **Settings › General**. |
| **When you send feedback** | Thumbs up or down opens a preview of everything that would be sent: what you looked at, your question, the answer, its sources, your note, the model and the app version. Edit or remove any of it, then press Send or Cancel. It goes over a secure connection to a database at Cloudflare that only the people who make Ahamingo can open, and it's deleted within 30 days. Your name, the app or page you were in and screenshots aren't included. Feedback has no name on it, so one entry can't be found and deleted early. |
| **Kept on your Mac** | Previous chats, usage stats and your keys. Delete chats and stats, or stop keeping them, in **Settings › Privacy**. |
| **Never read** | Password fields. |

## How it works

A global shortcut reads the screen through the macOS Accessibility API, with on-screen text recognition as a fallback. It's a plain Swift package with no package dependencies. [CLAUDE.md](CLAUDE.md) has notes for working on the code.

## License

[MIT](LICENSE). The cookie pop-up rules in `Resources/Autoconsent` are DuckDuckGo's, under the [Mozilla Public License 2.0](Resources/Autoconsent/LICENSE).
