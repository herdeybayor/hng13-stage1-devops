#!/bin/bash

# Deployment automation script
# Handles Docker deployments with Nginx reverse proxy

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Setup log file
LOG_FILE="deploy_$(date +%Y%m%d_%H%M%S).log"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Deployment variables
REPO_URL=""
PAT=""
BRANCH="main"
SSH_USER=""
SERVER_IP=""
SSH_KEY_PATH=""
APP_PORT=""
PROJECT_NAME=""
REPO_DIR=""

# Logging helpers
log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    echo "[$timestamp] [$level] $message" | tee -a "$LOG_FILE"
}

log_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
    log "INFO" "$*"
}

log_success() {
    echo -e "${GREEN}[OK]${NC} $*"
    log "SUCCESS" "$*"
}

log_warning() {
    echo -e "${YELLOW}[WARN]${NC} $*"
    log "WARNING" "$*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*" >&2
    log "ERROR" "$*"
}

error_exit() {
    log_error "$1"
    log_error "Deployment failed. Check $LOG_FILE for details."
    exit "${2:-1}"
}

cleanup_on_error() {
    log_warning "Something went wrong, cleaning up..."
    exit 1
}

trap cleanup_on_error ERR
trap 'echo ""; log_warning "Interrupted by user"; exit 130' INT TERM

# Input validation

validate_url() {
    local url="$1"
    if [[ ! "$url" =~ ^https?:// ]]; then
        return 1
    fi
    return 0
}

validate_ip() {
    local ip="$1"
    if [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        return 0
    fi
    # Also allow hostnames/domains
    if [[ "$ip" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(\.[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$ ]]; then
        return 0
    fi
    return 1
}

validate_port() {
    local port="$1"
    if [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]; then
        return 0
    fi
    return 1
}

validate_file_exists() {
    local file="$1"
    [[ -f "$file" ]]
}

# Get user input for deployment
collect_user_input() {
    echo ""
    log_info "Collecting deployment parameters..."
    echo ""
    
    # Get repo URL
    while true; do
        read -p "Git Repository URL: " REPO_URL
        if validate_url "$REPO_URL"; then
            break
        else
            echo "Invalid URL. Must start with http:// or https://"
        fi
    done
    
    # Get PAT
    while true; do
        read -sp "Personal Access Token: " PAT
        echo ""
        if [[ -n "$PAT" ]]; then
            break
        else
            echo "Token cannot be empty"
        fi
    done
    
    # Get branch
    read -p "Branch name (default: main): " BRANCH
    BRANCH="${BRANCH:-main}"
    
    # Get SSH details
    while true; do
        read -p "SSH username: " SSH_USER
        [[ -n "$SSH_USER" ]] && break
        echo "Username required"
    done
    
    while true; do
        read -p "Server IP/hostname: " SERVER_IP
        if validate_ip "$SERVER_IP"; then
            break
        else
            echo "Invalid IP or hostname"
        fi
    done
    
    while true; do
        read -p "SSH key path (e.g., ~/.ssh/id_rsa): " SSH_KEY_PATH
        SSH_KEY_PATH="${SSH_KEY_PATH/#\~/$HOME}"
        if validate_file_exists "$SSH_KEY_PATH"; then
            break
        else
            echo "SSH key not found: $SSH_KEY_PATH"
        fi
    done
    
    # Get app port
    while true; do
        read -p "Application port: " APP_PORT
        if validate_port "$APP_PORT"; then
            break
        else
            echo "Port must be between 1-65535"
        fi
    done
    
    PROJECT_NAME=$(basename "$REPO_URL" .git)
    REPO_DIR="${SCRIPT_DIR}/${PROJECT_NAME}"
    
    echo ""
    log_success "Parameters collected"
    log_info "Project: $PROJECT_NAME | Branch: $BRANCH | Target: ${SSH_USER}@${SERVER_IP}:${APP_PORT}"
    echo ""
}

# Clone or update repository

clone_or_update_repository() {
    log_info "Cloning/updating repository..."
    
    # Inject PAT into URL for authentication
    local auth_url
    if [[ "$REPO_URL" =~ ^https:// ]]; then
        auth_url=$(echo "$REPO_URL" | sed "s|https://|https://${PAT}@|")
    else
        error_exit "Only HTTPS URLs supported" 2
    fi
    
    if [[ -d "$REPO_DIR" ]]; then
        log_info "Repo exists, pulling latest..."
        cd "$REPO_DIR" || error_exit "Can't cd to $REPO_DIR" 3
        
        git fetch origin "$BRANCH" || error_exit "Fetch failed" 4
        git checkout "$BRANCH" || error_exit "Checkout failed: $BRANCH" 5
        git reset --hard "origin/$BRANCH" || error_exit "Reset failed" 6
        
        log_success "Updated to latest $BRANCH"
    else
        log_info "Cloning repository..."
        git clone -b "$BRANCH" "$auth_url" "$REPO_DIR" || error_exit "Clone failed" 7
        cd "$REPO_DIR" || error_exit "Can't cd to $REPO_DIR" 8
        log_success "Repository cloned"
    fi
    
    log_info "Commit: $(git rev-parse --short HEAD)"
}

# Check for Docker config files
verify_docker_config() {
    log_info "Checking for Docker config..."
    
    local has_dockerfile=false
    local has_compose=false
    
    if [[ -f "Dockerfile" ]]; then
        has_dockerfile=true
        log_success "Found Dockerfile"
    fi
    
    if [[ -f "docker-compose.yml" ]] || [[ -f "docker-compose.yaml" ]]; then
        has_compose=true
        log_success "Found docker-compose.yml"
    fi
    
    if [[ "$has_dockerfile" == false ]] && [[ "$has_compose" == false ]]; then
        error_exit "No Dockerfile or docker-compose.yml found" 9
    fi
    
    log_success "Docker config OK"
}

# Test SSH connection to server
test_ssh_connection() {
    log_info "Testing SSH connection..."
    
    if ssh -i "$SSH_KEY_PATH" -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "${SSH_USER}@${SERVER_IP}" "echo 'Connected'" &>/dev/null; then
        log_success "SSH connection OK"
        return 0
    else
        error_exit "Can't connect to ${SSH_USER}@${SERVER_IP}" 10
    fi
}

execute_remote_command() {
    local command="$1"
    local error_msg="${2:-Command failed}"
    
    ssh -i "$SSH_KEY_PATH" -o StrictHostKeyChecking=no \
        "${SSH_USER}@${SERVER_IP}" "$command" || error_exit "$error_msg" 11
}

# Setup Docker, Docker Compose, and Nginx on remote server
prepare_remote_environment() {
    log_info "Setting up remote environment..."
    
    log_info "Updating packages..."
    execute_remote_command "sudo apt-get update -qq" "Package update failed"
    
    log_info "Installing Docker..."
    execute_remote_command "
        if ! command -v docker &> /dev/null; then
            curl -fsSL https://get.docker.com -o get-docker.sh
            sudo sh get-docker.sh
            rm get-docker.sh
            sudo systemctl enable docker
            sudo systemctl start docker
            sudo usermod -aG docker $SSH_USER
        fi
    " "Docker installation failed"
    log_success "Docker ready"
    
    log_info "Installing Docker Compose..."
    execute_remote_command "
        if ! command -v docker-compose &> /dev/null; then
            sudo curl -L \"https://github.com/docker/compose/releases/latest/download/docker-compose-\$(uname -s)-\$(uname -m)\" -o /usr/local/bin/docker-compose
            sudo chmod +x /usr/local/bin/docker-compose
        fi
    " "Docker Compose installation failed"
    log_success "Docker Compose ready"
    
    log_info "Installing Nginx..."
    execute_remote_command "
        if ! command -v nginx &> /dev/null; then
            sudo apt-get install -y nginx
            sudo systemctl enable nginx
            sudo systemctl start nginx
        fi
    " "Nginx installation failed"
    log_success "Nginx ready"
    
    log_info "Checking versions..."
    execute_remote_command "docker --version && docker-compose --version && nginx -v" \
        "Version check failed"
}

# Deploy application to server
deploy_application() {
    log_info "Deploying application..."
    
    local remote_dir="/home/${SSH_USER}/${PROJECT_NAME}"
    
    log_info "Transferring files..."
    rsync -avz --delete -e "ssh -i $SSH_KEY_PATH -o StrictHostKeyChecking=no" \
        "$REPO_DIR/" "${SSH_USER}@${SERVER_IP}:${remote_dir}/" \
        || error_exit "File transfer failed" 12
    log_success "Files transferred"
    
    log_info "Building Docker containers..."
    
    execute_remote_command "
        cd $remote_dir
        
        # Clean up old stuff
        if docker ps -a | grep -q ${PROJECT_NAME}; then
            docker stop ${PROJECT_NAME} 2>/dev/null || true
            docker rm ${PROJECT_NAME} 2>/dev/null || true
        fi
        
        docker images | grep ${PROJECT_NAME} | awk '{print \$3}' | xargs -r docker rmi -f 2>/dev/null || true
        
        # Deploy based on config type
        if [[ -f docker-compose.yml ]] || [[ -f docker-compose.yaml ]]; then
            docker-compose down 2>/dev/null || true
            docker-compose up -d --build
        elif [[ -f Dockerfile ]]; then
            docker build -t ${PROJECT_NAME}:latest .
            docker run -d --name ${PROJECT_NAME} -p ${APP_PORT}:${APP_PORT} ${PROJECT_NAME}:latest
        fi
    " "Docker deployment failed"
    
    log_success "Containers deployed"
    
    log_info "Waiting for container startup..."
    sleep 5
    
    execute_remote_command "
        if docker ps | grep -q ${PROJECT_NAME}; then
            echo 'Running'
        else
            exit 1
        fi
    " "Container not running"
    
    log_success "Application deployed"
}

# Configure Nginx reverse proxy
configure_nginx() {
    log_info "Configuring Nginx..."
    
    local nginx_config="/etc/nginx/sites-available/${PROJECT_NAME}"
    local nginx_enabled="/etc/nginx/sites-enabled/${PROJECT_NAME}"
    
    execute_remote_command "
        sudo tee ${nginx_config} > /dev/null <<EOF
server {
    listen 80;
    server_name ${SERVER_IP};

    location / {
        proxy_pass http://localhost:${APP_PORT};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \\\$http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host \\\$host;
        proxy_cache_bypass \\\$http_upgrade;
        proxy_set_header X-Real-IP \\\$remote_addr;
        proxy_set_header X-Forwarded-For \\\$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \\\$scheme;
    }
}
EOF

        sudo ln -sf ${nginx_config} ${nginx_enabled}
        sudo nginx -t
        sudo systemctl reload nginx
    " "Nginx config failed"
    
    log_success "Nginx configured"
}

# Validate deployment
validate_deployment() {
    log_info "Validating deployment..."
    
    execute_remote_command "systemctl is-active docker" "Docker not running"
    log_success "Docker active"
    
    execute_remote_command "
        if docker ps | grep -q ${PROJECT_NAME}; then
            docker ps | grep ${PROJECT_NAME}
        else
            exit 1
        fi
    " "Container not running"
    log_success "Container healthy"
    
    execute_remote_command "systemctl is-active nginx" "Nginx not running"
    log_success "Nginx active"
    
    log_info "Testing endpoints..."
    execute_remote_command "
        curl -f -s -o /dev/null http://localhost:${APP_PORT} || exit 1
    " "App not responding"
    log_success "App responding on port ${APP_PORT}"
    
    execute_remote_command "
        curl -f -s -o /dev/null http://localhost || exit 1
    " "Nginx proxy failed"
    log_success "Nginx proxy working"
    
    log_success "Validation complete!"
}

# Clean up deployment
cleanup_deployment() {
    log_info "Cleaning up deployment..."
    
    execute_remote_command "
        cd /home/${SSH_USER}/${PROJECT_NAME} 2>/dev/null || exit 0
        
        if [[ -f docker-compose.yml ]] || [[ -f docker-compose.yaml ]]; then
            docker-compose down -v
        else
            docker stop ${PROJECT_NAME} 2>/dev/null || true
            docker rm ${PROJECT_NAME} 2>/dev/null || true
        fi
        
        docker images | grep ${PROJECT_NAME} | awk '{print \$3}' | xargs -r docker rmi -f
        rm -rf /home/${SSH_USER}/${PROJECT_NAME}
        
        sudo rm -f /etc/nginx/sites-available/${PROJECT_NAME}
        sudo rm -f /etc/nginx/sites-enabled/${PROJECT_NAME}
        sudo systemctl reload nginx
    " "Cleanup had warnings (normal)"
    
    log_success "Cleanup done"
}

# Main execution
main() {
    echo ""
    log_info "Automated Deployment Script"
    log_info "Log file: $LOG_FILE"
    echo ""
    
    if [[ "${1:-}" == "--cleanup" ]]; then
        log_warning "Running in cleanup mode"
        collect_user_input
        cleanup_deployment
        log_success "Resources removed"
        exit 0
    fi
    
    collect_user_input
    clone_or_update_repository
    verify_docker_config
    test_ssh_connection
    prepare_remote_environment
    deploy_application
    configure_nginx
    validate_deployment
    
    echo ""
    log_success "========================================="
    log_success "  DEPLOYMENT SUCCESSFUL!"
    log_success "========================================="
    log_info "Access your app at: http://${SERVER_IP}"
    log_info "Internal port: ${APP_PORT}"
    log_info "Logs: $LOG_FILE"
    echo ""
}

main "$@"

