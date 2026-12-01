# Postie fork: plan

Base: [igorkulman/Postie](https://github.com/igorkulman/Postie) (MIT, SwiftUI, macOS 26, Xcode 27).
Design: [Mail Client Design canvas](https://claude.ai/artifact/TDCauoHKxJvDnQaqVVwdyk).

Good news first: the mail view in the design *is* Postie's layout (your reference screenshot is Postie's own).
So step 1 is mostly about making the app yours and safe to use every day. The real new work is step 2.

---

## Step 1: Your own Postie, usable daily

**Status: done (2026-12-01).** What was actually set up:
- Bundle ID `com.webroids.postie`, signing team `R94HN6992C` (C-Pictures GmbH, same as Lotse). This Mac is registered in that developer account.
- Google Cloud project `webroids-postie` (org c-pictures.ch, which holds webroids.com). Gmail + People API on, consent screen Internal, iOS client "Postie macOS".
- `Configuration/Google.xcconfig` now includes `Google.local.xcconfig` (upstream never read it).
- Sparkle: automatic checks off, menu item and toggle removed. `SUPublicEDKey` is still Igor's; replace it before publishing our own updates.
- Release: Archive, export as Developer ID, copy to /Applications. Not notarized (fine for this Mac only).
- Known: `ConversationListLayoutTests/insertedNotification()` also fails on unchanged upstream.
- Sidebar footer slot (1.5) skipped; add it with 2.4.

Goal: a build that signs in to your Google Workspace account, updates only from you, and looks like the design's mail view. No AI yet.

### 1.1 Fork and set up the repo
- Fork on GitHub, clone, keep the original as `upstream`:
  `git remote add upstream https://github.com/igorkulman/Postie.git`
- Rule for every later change: put new code in **new files/folders** (`Postie/Claude/`, `Postie/Chat/`) and touch Postie's files as little as possible. Then `git fetch upstream && git merge upstream/main` stays easy.

### 1.2 Your own identity
- **Bundle ID:** change `sk.kulman.Postie` to your own (for example `com.yourcompany.postie`) in the Xcode target.
- **Signing:** your Apple Developer team in *Signing & Capabilities*. The Keychain access group in `Configuration/Postie.entitlements` follows your team automatically.
- Name: keep "Postie" for now, or rename later (window title in `PostieApp.swift`, `WelcomeView` text in `MailRootView.swift`, `Localizable.xcstrings`).

### 1.3 Your own Google OAuth client (most important)
Postie ships Igor's client ID in `Configuration/Google.xcconfig`. Don't use it.
1. Google Cloud Console, **in your Workspace organization**: new project.
2. Enable **Gmail API** and **People API** (contacts). Calendar API only if you want RSVP status.
3. OAuth consent screen: user type **Internal**. Then there is no "unverified app" warning and no 100-user cap for people in your Workspace, even with Gmail's restricted scopes.
4. Create an OAuth client of type **iOS** with your new bundle ID (Postie's README: the iOS type is also what macOS needs).
5. Copy `Configuration/Google.local.xcconfig.example` to `Google.local.xcconfig` and add your `GOOGLE_CLIENT_ID` and `GOOGLE_REVERSED_CLIENT_ID`. Never commit it.

### 1.4 Turn off Igor's auto-updates (must do)
`Configuration/Info.plist` points Sparkle at Igor's releases and trusts his signing key. Your fork would otherwise replace itself with his build.
- Quick fix: set `SUEnableAutomaticChecks` to `false` and remove *Check for Updates…* from `MailCommands.swift` and the toggle from Settings.
- Later, if you want updates: your own `SUFeedURL`, your own EdDSA key (`SUPublicEDKey`), and `scripts/package.sh` for releases.

### 1.5 Small UI polish to match the design
All small and optional; Postie already matches the mail view.
- **Welcome screen** (`MailRootView.swift`, `WelcomeView`): app icon instead of the envelope symbol, the "Postie talks to Gmail directly from your Mac…" line under the button.
- **Sidebar footer** (`MailComponents.swift`, `MailboxSidebar`): add an empty `safeAreaInset(edge: .bottom)` slot now. Step 2 shows "Claude connected" there.
- **Settings** (`SettingsView.swift`): put General first and widen the window a little; step 2 adds the Claude tab.

### 1.6 Ship it to yourself
- Product > Archive > Distribute > *Developer ID* (or just run a Release build locally).
- Move to /Applications, sign in, use it for a week before starting step 2.
- Run the existing tests (⌘U). They need no Google account.

**Done when:** you read and send your Workspace mail with your own build, and it no longer checks Igor's appcast.

---

## Step 2: Claude, chat view, and the connection to Claude on your Mac

Four parts, in this order. Each one can be shipped on its own.

### 2.1 Claude API foundation (`Postie/Claude/`)
There is no official Anthropic Swift SDK, so use plain `URLSession` against `POST https://api.anthropic.com/v1/messages`.
- `ClaudeClient.swift`: request/response types, `x-api-key` + `anthropic-version` headers, streaming for drafts, typed errors (429 retry, 5xx retry, 400 fail).
- API key stored in the **Keychain** (reuse the pattern in `AccountVault.swift`), entered in Settings > Claude.
- Model `claude-opus-5-5`. Set `output_config.effort` per feature: `low` for chips and classification, `medium` for drafts and search answers. (A cheaper model such as `claude-haiku-5-5` for the chips is your call; measure first.)
- Always check `stop_reason` before reading content; handle `refusal`. Enable server-side fallback (`anthropic-beta: server-side-fallback-2026-07-01`, `"fallbacks": "default"`).
- Prompt caching: keep the system prompt and your writing-style profile first and identical on every call, mark them with `cache_control`, put the email last.
- JSON results (reply chips, "needs reply?" classification) via structured outputs: `output_config.format` with a JSON schema.
- Privacy switch: Claude features are **off until you turn them on**, and mail with chosen labels (Finance, Legal…) is never sent.

### 2.2 In-app features (design: Mail view, Compose, Search)
| Feature | Where in Postie | Notes |
|---|---|---|
| Writing style | `Claude/StyleProfile.swift` | One call over ~30 recent Sent messages, stored locally, editable in Settings. |
| Auto-draft replies | hook into `GmailSync.swift` / `MailHub.swift` after new Inbox mail | Only for senders you have written to (`ContactBook`). Classify "needs reply" first, then draft. Save as a real **Gmail draft** through the existing draft code (`DraftSession`, `GmailSending`), so it also appears in Drafts. Mark with a ✦ in `MailThreadRow`. |
| Draft card in reader | `ThreadDetailView.swift` | Send / Edit (opens `ComposerView` with the draft) / Dismiss (deletes the draft). Never sends on its own. |
| Write with Claude | `ComposerView.swift` toolbar | Popover: "what should it say" + Shorter / Friendlier / Formal / Fix grammar. Replaces the editor's text; Undo works. |
| Ask in search | `ConversationListView.swift` `SearchHeader` | If the query reads like a question, run Gmail search as today, send the top ~10 results to Claude, show the short answer above the results with links. |

### 2.3 Chat view (design: Chat view, Settings > General)
- `@AppStorage("inboxViewMode")`: `mail` or `chat`. Toggle in the list header and in Settings > General.
- `Chat/ChatInboxView.swift` replaces the list + detail columns of `GmailInboxView` when mode is `chat`; the sidebar stays.
- **Group by person:** turn conversations into people using the other party's address (`GmailModels`, `ContactBook` for names). Newsletters and no-reply senders stay in Mail view.
- **Bubbles:** plain-text body with quoted history and signatures removed (new `Chat/QuoteStripper.swift`, unit-tested). Subject as a small label when it changes. Attachments as chips.
- **Sending:** the input sends a normal reply to the newest thread with that person, using the existing reply path, so it still arrives as email with your signature.
- Claude reply chips above the input (structured output, 3 short options); clicking one only fills the input.

### 2.4 Claude on your Mac via MCP (design: Settings > Claude)
Goal: Claude Desktop and Claude Code can search, read and draft your mail.
- **Helper tool:** a small command-line target `postie-mcp` inside the app bundle, built with the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk). Claude Desktop starts it over stdio.
- **Talks to the running app** through a local socket in a shared **App Group** folder (add the App Group entitlement to both targets). The helper holds no tokens; all Gmail access stays in Postie. If Postie isn't running, the helper opens it.
- **Tools:** `search_mail`, `list_inbox`, `read_thread`, `create_draft`, `archive`, `mark_read`, `send_draft`.
- **Permissions** in Settings > Claude: Allow / Ask first / Never per tool. `send_draft` defaults to *Ask first*: Postie shows its own confirmation window, and the helper waits for your click. Delete is not offered at all.
- **Activity log** of every call, shown in Settings.
- "Add to Claude Desktop" button writes the `mcpServers` entry into Claude Desktop's config (ask first), plus a Copy button for other clients.

### Tests to add
- QuoteStripper and person grouping (fixtures, like Postie's existing tests).
- ClaudeClient with a fake transport (same pattern as `Tests/GmailTestSupport.swift`).
- MCP permission rules: *Never* blocks, *Ask first* waits.

---

## Rough order and effort
1. Step 1: an afternoon to a day (mostly Google Cloud + signing).
2. 2.1 + auto-draft + draft card: first useful Claude feature.
3. 2.3 chat view: biggest UI work.
4. 2.2 rest (Write with Claude, Ask in search).
5. 2.4 MCP: independent; can move earlier if you want Claude Desktop access first.
