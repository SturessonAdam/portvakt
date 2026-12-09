# Portvakt

*Svenska: [README.md](README.md)*

A small macOS menu bar app that shows which dev servers are running, who started them and for how long. It exists because Claude Code sessions often leave servers running. The interface is in Swedish.

## What it shows

- **What Claude started:** everything Claude Code's Bash tool started that is still running, including processes without a port, such as hung servers and watch scripts.
- **Orphans:** dev processes whose parent is gone, such as a headless Chrome or a node server started with `nohup`.
- **What you started yourself:** dev servers from a terminal or mprocs, if they listen on a port.

Everything is grouped by git repo or worktree. The number in the menu bar counts what Claude started plus the orphans. Below the list are the open Claude sessions, oldest first.

**Stop** (*Stäng*) ends the whole process tree: SIGTERM first, then SIGKILL for anything still alive after three seconds. If a Claude session started the task, the session notices and replies briefly. Stopping several at once with *Stäng alla* (stop all) gives the session one notice instead of several.

## Requirements

- macOS 15 or later.
- Swift 6.2 or later. It comes with Xcode 26, or with the Command Line Tools for Xcode 26 if you don't want all of Xcode (`xcode-select --install`). Check with `swift --version`.
- Claude Code is only needed for the Claude part. Without it, the app still shows orphans and servers started from a terminal.

## Install

    git clone https://github.com/SturessonAdam/portvakt
    cd portvakt
    ./build.sh --install

The app is built on your own Mac, so macOS doesn't warn about an unidentified developer. It goes into `~/Applications` and adds itself as a login item on first launch. You can turn that off in the panel.

macOS may ask once whether the app can read your Desktop folder. The app uses this to find the git repo a server runs in. If you say no, servers are grouped by folder instead. The question may come back after a rebuild.

To update, run `git pull` and then `./build.sh --install`.

## Uninstall

Untick *Starta vid inloggning* (launch at login) in the panel, choose *Avsluta Portvakt* (quit), and delete `~/Applications/Portvakt.app`.

## Try it from the terminal

    .build/release/Portvakt --dump            # print what the app sees
    .build/release/Portvakt --stop <pid>      # stop a listed task by its root PID
    .build/release/Portvakt --render out.png  # render the panel to an image (buttons show as placeholders)
