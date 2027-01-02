<p align="center">
  <img src="docs/hero.png" alt="Patchino: keep your Mac apps up to date. The panel in the menu bar lists five apps with an update, one of them with a known security hole." width="100%">
</p>

# Patchino

Patchino shows every app on your Mac in one list, with its installed and latest version. Update apps with a click, or let Patchino do it for you.

- **Finds updates in many places:** the Homebrew catalog, the App Store, the app's own update feed and GitHub. You don't need Homebrew.
- **Updates by itself, if you want:** turn it on per app, or for all apps at once. An app you are using is left alone until you quit it.
- **Warns about known security holes:** a red shield means the version you have is unsafe, so you know what to update first.
- **Checks before it installs:** an app that Patchino downloads has to come from the same developer as the one you have, and macOS has to accept it.
- **Stays out of the way:** it lives in the menu bar and checks twice a day.
- **Keeps to itself:** no account and no tracking. [What leaves your Mac](#what-leaves-your-mac) is listed below.

Free and open source.

## Install

1. Download the disk image from the [latest release](https://github.com/rbressers/Patchino/releases/latest) and open it.
2. Drag Patchino to the Applications folder, and open it there.

Or with Homebrew:

    brew install --cask rbressers/tap/patchino

Requires macOS 15 or later on Apple silicon. Patchino keeps itself up to date.

At the first start, Patchino helps you allow what it needs from macOS: notifications, opening at login and, if you use Homebrew, App Management. Without App Management, Homebrew deletes and reinstalls an app instead of updating it in place. Right-click the icon in the menu bar and choose "Permissions…" to change this later.

## Good to know

- **What is new:** click the new version of an app to read what its developer says about it, if Patchino knows that.
- **More about an app:** click its name to open its website, its page in the App Store or its release on GitHub.
- **Open apps:** the Update button quits the app for you and opens it again afterwards. "Update All" and automatic updates leave open apps alone. If an app stays open for three days, a notification offers to restart and update it.
- **Apps that don't say who made them,** because they have no valid signature: Patchino can't check an update, so the button opens the website instead.
- **Automatic updates** wait until a version is three days old, because a broken or hacked one is often found out by then. Patchino doesn't wait when the version you have has a known security hole.
- **All apps at once:** turn on "Update all apps automatically" in the menu bar panel. Patchino then updates while nobody has used the keyboard or mouse for five minutes, and stops after the current app when you are back. Turn off the switch behind an app to leave that one out. The number in the menu bar then only counts the updates that need you.
- **New major versions** that may need a new license wait for your click.
- **An update you don't want:** right-click the app and choose "Skip Version". It is not installed automatically either, and you hear about the next one as usual.
- **App Store apps** are updated in the App Store. The button takes you there.
- **Going back:** a replaced app goes to the Trash, except when Homebrew, Microsoft AutoUpdate or an installer package does the update.
- **Apps for Intel processors** don't run on macOS 28 and later, apart from some old games. Such an app has the label "Intel", and "Intel apps" in the sidebar shows them together.
- **Notifications** tell you which apps were updated automatically, or why that failed. Turn on "Notify about new versions" in the menu bar panel to hear about other updates too, once per version.
- **After a restart:** turn on "Open at login" in the same place to keep automatic updates going. Checks missed during sleep or without a connection are caught up.
- **Patchino itself** updates from its own releases once its window is closed. Turn this off with the switch behind Patchino in the list.

## Where the latest version comes from

The Homebrew catalog, the App Store, the app's own update feed (Sparkle) and GitHub releases. The highest version wins.

Homebrew no longer follows some apps, mostly because macOS doesn't accept them. For those, Patchino asks GitHub about the repository that Homebrew got the app from, and the button opens the page of the newer version.

For an app without a known source, Patchino looks for a repository on GitHub, using links inside the app, its bundle ID and its name. A repository only counts if the installed version is one of its releases. This sends the name and bundle ID of those apps to GitHub. Apps without a result are searched again after a week. GitHub allows 60 requests an hour; after that, Patchino uses the last answer it got.

## What leaves your Mac

- **GitHub** gets the name and bundle ID of apps without a known source, to look for their releases. It also sees which apps you have that Homebrew no longer follows.
- **Apple** gets the bundle IDs of your App Store apps and your region, to look up the latest versions.
- **The developer of an app** sees a request when Patchino reads the app's update feed or downloads an update.
- **An AI agent**, and the company behind it, see all your apps with their known security holes. Only if you [turn that on](#ai-agents).

The Homebrew catalog and the list of security holes are downloaded whole and compared on your Mac.

## Known security holes

The shield before the installed version shows what security reports say about it:

- **Red:** it has a known security hole. These apps come first in the list. You also get a notification, once per hole, when a hole is used in attacks.
- **Green:** the app is in security reports, and this version is newer than every hole in them. New holes can still be found.
- **Gray:** unknown. Most apps are in no security report, or can't be linked to one with certainty.

A [daily job](KnownHoles/update.sh) on our own server makes the list from the [CVE List](https://github.com/CVEProject/cvelistV5) and the [holes that CISA knows are used in attacks](https://www.cisa.gov/known-exploited-vulnerabilities-catalog). Nobody checks it by hand, so a report only counts when the maker, the product and the way of counting versions all fit. Patchino downloads the whole list and compares it on your Mac, so this tells nobody which apps you have.

    python3 -m unittest discover KnownHoles

How the server is set up is in [KnownHoles](KnownHoles/README.md).

## AI agents

An AI agent can list your apps, advise what to update first, read release notes and start updates. Turn on "Let AI agents use Patchino" in the menu bar panel, and add Patchino to your agent as an MCP server. For Claude Code:

    claude mcp add --scope user patchino -- /Applications/Patchino.app/Contents/MacOS/Patchino --mcp

The agent sees all your apps with their known security holes, and so does the company behind it. It can start the updates that "Update All" would, for apps that are not open. The rest takes a click from you: new major versions, updates that need a password, App Store apps and Patchino itself. An agent can't remove apps or change settings.

The agent has to support version 2026-07-28 of the [Model Context Protocol](https://modelcontextprotocol.io/specification/2026-07-28).

## Releasing

    ./release.sh 1.0

This tests, builds, signs and notarizes the app and its disk image, and puts that on GitHub as a draft. The script lists what it needs.

After publishing it, put the new version and the checksum of the disk image in the [Homebrew tap](https://github.com/rbressers/homebrew-tap/blob/main/Casks/patchino.rb).

## Build it yourself

    ./build.sh && open build/Patchino.app
    swift test

A development build is never replaced by a release.

## License

[MIT](LICENSE)
