# claude-docker

Run Claude Code in Docker, with access to only the folder you start it from.

## Install

macOS / Linux:

```sh
curl -fsSL https://raw.githubusercontent.com/shalaga44/claude-docker/main/install.sh | bash
```

Windows (PowerShell):

```powershell
irm https://raw.githubusercontent.com/shalaga44/claude-docker/main/install.ps1 | iex
```

Needs Docker. Open a new terminal afterwards.

## Use

```sh
cd my-project
claude-docker
```

The first run builds the image and asks you to log in. After that it just starts.

Anything you add is passed to Claude, e.g. `claude-docker -p "explain this repo"`.

## Give Claude another folder

```sh
claude-docker --add-dir ~/.claude/projects
claude-docker --add-dir ~/notes:rw ~/docs
```

The folders are mounted into the container (read-only unless you add `:rw`) and passed to Claude's `--add-dir`. Secret hiding only applies to the project folder.

## Install tools in the container

The image only has the basics. Add what you need:

Java:

```sh
claude-docker install apt-get install -y default-jdk-headless
```

Playwright:

```sh
claude-docker install npx playwright install-deps chromium
claude-docker install runuser -u claude -- npx playwright install chromium
```

These are saved, so they're there every time you start. `claude-docker install` lists what you've added, and `claude-docker install --clear` removes it all.

To try something in the session that's already running (second terminal, same project), without saving it:

```sh
claude-docker exec apt install -y default-jdk
```

## Hide secrets

Add deny rules to your project's `.claude/settings.json`:

```json
{ "permissions": { "deny": ["Read(./.env)", "Read(./keys/**)", "Read(./**/*.pem)"] } }
```

Those files are hidden from the container completely. Claude can't read them any way.

## Uninstall

```sh
./install.sh --uninstall
```

On Windows: `.\install.ps1 --uninstall`
