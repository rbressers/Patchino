# Working on Patchino

Patchino is for everyone with a Mac, not for the Mac it is developed on. The README says what it does and how to build, test and release it.

## Generic, never per app

Support mechanisms, not apps. A mechanism is something many apps share: an update feed, a package format, a catalog, the updater of a vendor that registers its own apps.

- When one app goes wrong, find the property that causes it and handle that property. The fix has to work for an app you have never seen.
- Decide from what is on the Mac or in a public source: the bundle, its signature, a feed, a catalog. Names, bundle IDs and download addresses of single apps stay out of the code, and so do lists of exceptions.
- App names are fine as test data, and in a comment that explains a format.
- Before you build something, check that it helps an ordinary Mac: other apps, no Homebrew, another language or region, a user who is not an administrator.
- Keep personal data out of the repository: names, email addresses, home folders, lists of installed apps.

## Workflow

1. Every feature or fix starts as a GitHub issue: the problem, the proposal, and when it is done.
2. It gets its own branch from the latest `master` and its own pull request, which refers to the issue. One subject per pull request.
3. `swift test` passes. New logic comes with a test.
4. The pull request says what was tested, and also what was not.
5. The maintainer decides about merging, releasing and making anything public. Ask first.

Everything in the repository is in English: code, interface, commits, issues, pull requests.

Several agents can work here at once, so give each branch its own git worktree, and leave the worktrees and branches of others alone.

## Interface

Keep it quiet. Leave out an option that does not apply, without a text about why. One button does whatever is needed, such as opening the App Store or asking for the password.

## Security

Patchino replaces other people's apps, sometimes as root. Doubt means: do not install.

- Install an update only after checking that it comes from the same developer as the installed app and that macOS accepts it.
- Another program of the user can change every file that user can write. What runs as root has to check a copy that only root can change.
- Code that runs as root needs a security review and a test as root before it is merged.
- Tell the user, in the app, about any data that leaves the Mac.

## Code

- Only Apple's frameworks. Discuss a dependency in the issue first.
- Comments say why, in one line. A deliberate limit is written as `// shortcut: <the limit>, <when to upgrade>`.
