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

## Install tools in the container

Keep it for good (added to the image):

```sh
claude-docker install apt-get install -y default-jdk-headless
claude-docker install npx playwright install --with-deps chromium
```

Just for the session that's running (use a second terminal in the same project):

```sh
claude-docker exec apt install -y default-jdk
claude-docker exec bash
```

`claude-docker install` shows what you've added. `claude-docker install --clear` removes it all.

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
