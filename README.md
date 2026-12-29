<p align="center"><img src="docs/poster.jpg" alt="Blank" width="720"></p>

# Blank (beta)

A free Mac browser that starts loading before you press Enter, keeps the ads out, and leaves the window to the page. Written in Swift, with SwiftUI and Liquid Glass around Apple's WebKit.

**[Download the beta](https://github.com/rickyqh/blank/releases/latest)** · [Website](https://rickyqh.github.io/blank/) · [Watch the film](https://rickyqh.github.io/blank/blank-beta.mp4)

![The features of Blank, one after another](docs/features.webp)

## What it does

- **Loads ahead.** Pause while typing, or rest the mouse on a link, and the page is already loading.
- **Blocks ads and trackers.** 224,699 rules are built in. The shield turns them off for a site.
- **One slim bar.** Tabs, address and buttons share one row, which can also hide.
- **Profiles.** Each has its own sign-ins, history, tabs, colour and passwords. The private one keeps nothing.
- **Passwords.** Locked by the security chip in your Mac and opened with Touch ID or your Mac password.
- **Passkeys.** Blank makes its own, one set per profile, in the same security chip.
- **Shows the wait.** The corner tells you how long each page took to appear.

## Install

You need a Mac with Apple silicon and macOS 26 or later. So far it has only been tested on macOS 27.

1. Download `Blank-beta.zip` from [Releases](https://github.com/rickyqh/blank/releases) and open it.
2. Move Blank to your Applications folder and open it.
3. macOS stops it the first time, because the beta isn't registered with Apple yet. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. Only do that for apps you trust.

## Good to know

- It's a beta, so keep your usual browser around.
- Google sign-in may not work. Google decides which browsers it lets in, and Blank doesn't pretend to be another one.
- Searches start while you type, so your search engine can receive unfinished ones. Settings has a switch for loading ahead.
- Passkeys that macOS already keeps for you don't open in Blank, because Apple approves browsers for that one by one. Blank offers to open the page in Safari, or you can add a new passkey in Blank.
- Saved passwords and passkeys only open on the Mac that saved them, so keep another way to sign in. Site names and user names in that file aren't locked.

Something broken? [Open an issue](https://github.com/rickyqh/blank/issues).

## Build it yourself

You need Xcode 27 or its command line tools. In Terminal, in this folder:

```sh
zsh "Build Blank.command"
```

It builds Blank, checks it, and puts it in the Applications folder of your home folder. While it runs, it builds again each time you save a change.

| File | What it holds |
| --- | --- |
| `Sources/Blank/Views.swift` | Everything you see |
| `Sources/Blank/Browser.swift` | Tabs, history, suggestions, loading ahead |
| `Sources/Blank/Web.swift` | Web pages, popups, downloads |
| `Sources/Blank/Vault.swift`, `Resources/login.js` | Passwords |
| `Sources/Blank/Passkeys.swift`, `Resources/passkey.js` | Passkeys |
| `Sources/Blank/Blocker.swift`, `Resources/rules.zip` | Ad blocking |
| `Sources/Blank/Check.swift` | Tests that run after each build |

## Licence and credits

GPL-3.0, see [LICENSE](LICENSE). The ad rules are converted from these lists, with thanks to the people who keep them up to date: [EasyList and EasyPrivacy](https://easylist.to), [uBlock Origin filters](https://github.com/uBlockOrigin/uAssets), [Peter Lowe's list](https://pgl.yoyo.org/adservers/) and [HaGeZi's DNS blocklists](https://github.com/hagezi/dns-blocklists). The website and film use the [Geist](https://github.com/vercel/geist-font) typeface under the Open Font License.
