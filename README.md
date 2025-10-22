# Automated Deployment Script

Bash script for deploying Dockerized applications to remote Linux servers. Handles environment setup, Docker deployment, and Nginx reverse proxy configuration.

## Table of Contents

- [Features](#features)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Usage](#usage)
- [How It Works](#how-it-works)
- [Troubleshooting](#troubleshooting)

## Features

- Fully automated deployment
- Error handling and validation
- Timestamped logging
- Idempotent (can run multiple times safely)
- Nginx reverse proxy setup
- Optional cleanup mode

## Prerequisites

### Local Machine

- Bash 4.0+
- Git
- SSH client
- rsync
- SSH key for server access

### Remote Server

- Ubuntu/Debian Linux
- SSH access with sudo
- Port 80 available

### Application

- Git repo accessible via HTTPS
- Personal Access Token (if private repo)
- Must have `Dockerfile` or `docker-compose.yml`

## Quick Start

1. Clone this repo:

   ```bash
   git clone <your-repo-url>
   cd hng13-stage1-devops
   ```

2. Make executable:

   ```bash
   chmod +x deploy.sh
   ```

3. Run:

   ```bash
   ./deploy.sh
   ```

4. Enter the prompted info:
   - Git repo URL
   - Personal Access Token
   - Branch (default: main)
   - SSH username
   - Server IP
   - SSH key path
   - App port

## Usage

### Deploy

```bash
./deploy.sh
```

### Remove Everything

```bash
./deploy.sh --cleanup
```

Cleanup removes:

- Docker containers and images
- Project files
- Nginx config

## How It Works

The script does these steps:

1. **Collect Parameters** - Prompts for repo URL, PAT, SSH details, port etc. Validates inputs.

2. **Clone/Update Repo** - Clones the repo with PAT auth, or pulls if it exists. Checks out the specified branch.

3. **Verify Docker Config** - Makes sure `Dockerfile` or `docker-compose.yml` exists before continuing.

4. **Test SSH** - Checks if it can connect to the remote server.

5. **Setup Environment** - On the server, installs Docker, Docker Compose, and Nginx if needed.

6. **Deploy App** - Transfers files via rsync, stops old containers, builds and runs new ones.

7. **Configure Nginx** - Sets up reverse proxy to forward port 80 to your app's port.

8. **Validate** - Checks that Docker is running, container is healthy, Nginx is working, and the app responds.

9. **Logging** - Everything is logged to `deploy_YYYYMMDD_HHMMSS.log`

## Exit Codes

| Code | Meaning               |
| ---- | --------------------- |
| 0    | Success               |
| 1    | General error         |
| 2    | Invalid repo URL      |
| 3-8  | Git errors            |
| 9    | No Docker config      |
| 10   | SSH failed            |
| 11   | Remote command failed |
| 12   | File transfer failed  |
| 130  | User interrupted      |

## Idempotency

You can run the script multiple times safely. It will:

- Update existing repo clone
- Remove old containers before deploying new ones
- Overwrite Nginx config
- Skip installing packages that are already there

## Troubleshooting

### SSH Issues

Check key permissions: `chmod 600 ~/.ssh/id_rsa`
Test manually: `ssh -i ~/.ssh/id_rsa user@server`

### Clone Fails

Verify PAT has repo access
Test: `git clone https://PAT@github.com/user/repo.git`

### Container Won't Start

Check logs: `ssh user@server "docker logs <container-name>"`
Verify port isn't already in use

### Nginx Issues

Check config: `sudo nginx -t`
View logs: `sudo tail /var/log/nginx/error.log`

### App Not Accessible

Check firewall: `sudo ufw status`
Verify container: `docker ps`
Test locally: `curl localhost:PORT`

### Logs

Deployment: `cat deploy_YYYYMMDD_HHMMSS.log`
Container: `ssh user@server "docker logs <name>"`
Nginx: `ssh user@server "sudo tail /var/log/nginx/error.log"`

## Example Usage

```bash
./deploy.sh
```

Sample inputs:

```
Git Repository URL: https://github.com/username/nodejs-app.git
Personal Access Token: ghp_xxxxxxxxxxxx
Branch name: main
SSH username: ubuntu
Server IP/hostname: 192.168.1.100
SSH key path: ~/.ssh/id_rsa
Application port: 3000
```

The script auto-detects whether to use `docker-compose` or standalone `Dockerfile`.

## Notes

- PAT is never logged or shown after input
- SSH key permissions are validated
- All inputs are checked before proceeding
- Log file saved with timestamp for debugging
- Script can be re-run to update deployment

## Author

Created for HNG DevOps Stage 1 task
